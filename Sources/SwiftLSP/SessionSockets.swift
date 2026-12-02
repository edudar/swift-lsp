import Darwin
import Foundation

/// Scoped I/O: listeners and channels are valid only inside their callbacks.
enum SessionSockets {
  static func withListener<Value: Sendable>(
    endpoint: SessionEndpoint, body: @escaping @Sendable (SessionListener) throws -> Value
  ) async throws -> Value {
    try await withSocketIO { cancellation in
      let listener = try SessionListener(endpoint: endpoint, cancellation: cancellation)
      let outcome = Result { try body(listener) }
      try listener.close()
      return try outcome.get()
    }
  }

  /// Opens a scoped listener for async accept loops, closing and unlinking on exit.
  static func withAsyncListener<Value: Sendable>(
    endpoint: SessionEndpoint,
    body: @escaping @Sendable (SessionListener) async throws -> Value
  ) async throws -> Value {
    let cancellation = SocketCancellation()
    return try await withTaskCancellationHandler {
      try Task.checkCancellation()
      let listener = try await withSocketIO { _ in
        try SessionListener(endpoint: endpoint, cancellation: cancellation)
      }
      do {
        let value = try await body(listener)
        try listener.close()
        return value
      } catch {
        do { try listener.close() } catch {}
        throw error
      }
    } onCancel: {
      cancellation.cancel()
    }
  }

  static func withConnection<Value: Sendable>(
    endpoint: SessionEndpoint, body: @escaping @Sendable (SocketChannel) throws -> Value
  ) async throws -> Value {
    try await withSocketIO { cancellation in
      try withSyncConnection(endpoint: endpoint, cancellation: cancellation, body: body)
    }
  }

  static func withSyncConnection<Value>(
    endpoint: SessionEndpoint, cancellation: SocketCancellation,
    body: (SocketChannel) throws -> Value
  ) throws -> Value {
    try endpoint.prepareDirectory()
    let node = try socketNode(endpoint.socket.path)
    guard node.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK), node.st_uid == getuid(),
      node.st_mode & mode_t(0o777) == mode_t(0o600)
    else { throw SocketError.unsafeEndpoint }
    let handle = try newSocket()
    let result = withUnixAddress(endpoint) { Darwin.connect(handle.fileDescriptor, $0, $1) }
    if result != 0 {
      guard errno == EINPROGRESS else {
        throw SocketError.system(operation: "connect", code: errno)
      }
      let deadline = ContinuousClock.now.advanced(by: .seconds(30))
      try waitForSocket(
        handle: handle, cancellation: cancellation, events: Int16(POLLOUT), deadline: deadline)
      var code: Int32 = 0
      var size = socklen_t(MemoryLayout.size(ofValue: code))
      guard getsockopt(handle.fileDescriptor, SOL_SOCKET, SO_ERROR, &code, &size) == 0 else {
        throw SocketError.system(operation: "getsockopt", code: errno)
      }
      guard code == 0 else { throw SocketError.system(operation: "connect", code: code) }
    }
    let channel = try SocketChannel(handle: handle, cancellation: cancellation)
    let outcome = Result { try body(channel) }
    try channel.close()
    return try outcome.get()
  }
}

final class SessionListener: Sendable {
  private let handle: FileHandle
  private let endpoint: SessionEndpoint
  private let cancellation: SocketCancellation
  private let device: dev_t
  private let inode: ino_t

  init(endpoint: SessionEndpoint, cancellation: SocketCancellation) throws {
    try endpoint.prepareDirectory()
    let handle = try newSocket()
    guard withUnixAddress(endpoint, { Darwin.bind(handle.fileDescriptor, $0, $1) }) == 0 else {
      throw SocketError.system(operation: "bind", code: errno)
    }
    let node = try socketNode(endpoint.socket.path)
    self.handle = handle
    self.endpoint = endpoint
    self.cancellation = cancellation
    self.device = node.st_dev
    self.inode = node.st_ino
    do {
      guard fchmodat(AT_FDCWD, endpoint.socket.path, mode_t(0o600), AT_SYMLINK_NOFOLLOW) == 0 else {
        throw SocketError.system(operation: "chmod", code: errno)
      }
      let maximumQueuedClients: Int32 = 16
      guard listen(handle.fileDescriptor, maximumQueuedClients) == 0 else {
        throw SocketError.system(operation: "listen", code: errno)
      }
    } catch {
      try close()
      throw error
    }
  }

  func withClient<Value>(timeout: Duration = .seconds(30), _ body: (SocketChannel) throws -> Value)
    throws -> Value
  {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    while true {
      try waitForSocket(
        handle: handle, cancellation: cancellation, events: Int16(POLLIN), deadline: deadline)
      let descriptor = Darwin.accept(handle.fileDescriptor, nil, nil)
      if descriptor >= 0 {
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        let channel = try SocketChannel(handle: handle, cancellation: cancellation)
        let outcome = Result { try body(channel) }
        try channel.close()
        return try outcome.get()
      }
      if errno != EINTR, errno != EAGAIN {
        throw SocketError.system(operation: "accept", code: errno)
      }
    }
  }

  /// Accepts one client connection asynchronously, returning a channel with its own cancellation.
  func accept(
    timeout: Duration = .seconds(30),
    cancellation acceptCancellation: SocketCancellation? = nil
  ) async throws -> SocketChannel {
    let additionalCancellations = [self.cancellation, acceptCancellation].compactMap(\.self)
    return try await withSocketIO { ioCancellation in
      let deadline = ContinuousClock.now.advanced(by: timeout)
      while true {
        try waitForSocket(
          handle: self.handle, cancellation: ioCancellation,
          additionalCancellations: additionalCancellations,
          events: Int16(POLLIN), deadline: deadline)
        let descriptor = Darwin.accept(self.handle.fileDescriptor, nil, nil)
        if descriptor >= 0 {
          let clientHandle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
          do {
            return try SocketChannel(handle: clientHandle, cancellation: SocketCancellation())
          } catch {
            do { try clientHandle.close() } catch {}
            throw error
          }
        }
        if ![EINTR, EAGAIN, ECONNABORTED, ECONNRESET].contains(errno) {
          throw SocketError.system(operation: "accept", code: errno)
        }
      }
    }
  }

  func close() throws {
    let cleanup = Result {
      var node = stat()
      if lstat(endpoint.socket.path, &node) != 0 {
        if errno == ENOENT { return }
        throw SocketError.system(operation: "lstat", code: errno)
      }
      guard node.st_dev == device, node.st_ino == inode,
        node.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK)
      else { throw SocketError.endpointChanged }
      guard unlink(endpoint.socket.path) == 0 else {
        throw SocketError.system(operation: "unlink", code: errno)
      }
    }
    try handle.close()
    try cleanup.get()
  }
}

private func newSocket() throws -> FileHandle {
  let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
  guard descriptor >= 0 else { throw SocketError.system(operation: "socket", code: errno) }
  let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
  try configureSocket(handle)
  return handle
}

private func socketNode(_ path: String) throws -> stat {
  var node = stat()
  guard lstat(path, &node) == 0 else { throw SocketError.system(operation: "lstat", code: errno) }
  return node
}

private func withUnixAddress<Value>(
  _ endpoint: SessionEndpoint, _ body: (UnsafePointer<sockaddr>, socklen_t) -> Value
) -> Value {
  var address = sockaddr_un()
  let length = socklen_t(MemoryLayout.size(ofValue: address))
  address.sun_len = UInt8(length)
  address.sun_family = sa_family_t(AF_UNIX)
  withUnsafeMutableBytes(of: &address.sun_path) {
    $0.copyBytes(from: Array(endpoint.socket.path.utf8) + [0])
  }
  return withUnsafePointer(to: &address) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { body($0, length) }
  }
}
