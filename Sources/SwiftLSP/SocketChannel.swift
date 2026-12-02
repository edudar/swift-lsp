import Darwin
import Dispatch
import Foundation

enum SocketError: Error, Equatable {
  case timedOut, peerClosed, invalidFrame, unsafePeer, unsafeEndpoint, endpointChanged
  case system(operation: String, code: Int32)
}

/// One reader and one writer per channel. The owner closes it at the I/O scope boundary.
/// A frame error invalidates the stream; callers must not reuse it.
final class SocketChannel: Sendable {
  private static let lengthFieldBytes = MemoryLayout<UInt32>.size
  static let maximumFrameBytes = 8 * 1024 * 1024
  let handle: FileHandle
  let cancellation: SocketCancellation

  init(handle: FileHandle, cancellation: SocketCancellation) throws {
    self.handle = handle
    self.cancellation = cancellation
    try configureSocket(handle)
    let descriptor = handle.fileDescriptor
    var user: uid_t = 0
    var group: gid_t = 0
    guard getpeereid(descriptor, &user, &group) == 0 else {
      throw SocketError.system(operation: "getpeereid", code: errno)
    }
    guard user == getuid() else { throw SocketError.unsafePeer }
  }

  func readFrame(timeout: Duration = .seconds(30)) throws -> Data {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    let header = try readExactly(Self.lengthFieldBytes, deadline: deadline)
    let count = header.reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
    guard count > 0, count <= Self.maximumFrameBytes else { throw SocketError.invalidFrame }
    return try readExactly(Int(count), deadline: deadline)
  }

  func writeFrame(_ payload: Data, timeout: Duration = .seconds(30)) throws {
    guard !payload.isEmpty, payload.count <= Self.maximumFrameBytes else {
      throw SocketError.invalidFrame
    }
    let deadline = ContinuousClock.now.advanced(by: timeout)
    var count = UInt32(payload.count).bigEndian
    let header = withUnsafeBytes(of: &count) { Data($0) }
    try writeAll(header, deadline: deadline)
    try writeAll(payload, deadline: deadline)
  }

  func close() throws { try handle.close() }

  /// Runs a synchronous blocking channel operation off the cooperative executor.
  func perform<Value: Sendable>(
    _ operation: @escaping @Sendable (SocketChannel) throws -> Value
  ) async throws -> Value {
    try await withTaskCancellationHandler {
      try Task.checkCancellation()
      return try await withCheckedThrowingContinuation { continuation in
        DispatchQueue.global(qos: .userInitiated).async {
          continuation.resume(with: Result { try operation(self) })
        }
      }
    } onCancel: {
      cancellation.cancel()
    }
  }

  /// Waits until the peer closes or errors the socket, or the task is cancelled.
  func waitForDisconnect() async throws {
    try await withSocketIO { ioCancellation in
      let pollMilliseconds: Int32 = 100
      while true {
        try ioCancellation.check()
        try self.cancellation.check()
        var descriptor = pollfd(fd: self.handle.fileDescriptor, events: Int16(POLLIN), revents: 0)
        let result = poll(&descriptor, 1, pollMilliseconds)
        if result > 0 {
          if descriptor.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0 { return }
          if descriptor.revents & Int16(POLLIN) != 0 {
            var byte: UInt8 = 0
            let peeked = recv(self.handle.fileDescriptor, &byte, 1, MSG_PEEK)
            if peeked == 0 { return }
            if peeked < 0, errno != EINTR, errno != EAGAIN { return }
            if peeked > 0 {
              // Peer sent unexpected extra bytes; watch only for hangup/error without spinning.
              while true {
                try ioCancellation.check()
                try self.cancellation.check()
                var errorPoll = pollfd(fd: self.handle.fileDescriptor, events: 0, revents: 0)
                let errorResult = poll(&errorPoll, 1, pollMilliseconds)
                if errorResult > 0,
                  errorPoll.revents & Int16(POLLHUP | POLLERR | POLLNVAL) != 0
                {
                  return
                } else if errorResult < 0, errno != EINTR {
                  return
                }
              }
            }
          }
        } else if result < 0, errno != EINTR {
          return
        }
      }
    }
  }

  private func readExactly(_ count: Int, deadline: ContinuousClock.Instant) throws -> Data {
    var bytes = [UInt8](repeating: 0, count: count)
    var offset = 0
    while offset < count {
      try waitForSocket(
        handle: handle, cancellation: cancellation, events: Int16(POLLIN), deadline: deadline)
      let received = bytes.withUnsafeMutableBytes {
        recv(handle.fileDescriptor, $0.baseAddress?.advanced(by: offset), count - offset, 0)
      }
      if received > 0 {
        offset += received
      } else if received == 0 {
        throw SocketError.peerClosed
      } else if errno != EINTR, errno != EAGAIN {
        throw SocketError.system(operation: "recv", code: errno)
      }
    }
    return Data(bytes)
  }

  private func writeAll(_ bytes: Data, deadline: ContinuousClock.Instant) throws {
    var offset = 0
    while offset < bytes.count {
      try cancellation.check()
      guard ContinuousClock.now < deadline else { throw SocketError.timedOut }
      let sent = bytes.withUnsafeBytes {
        Darwin.send(
          handle.fileDescriptor, $0.baseAddress?.advanced(by: offset), bytes.count - offset, 0)
      }
      if sent > 0 {
        offset += sent
      } else if sent == 0 {
        throw SocketError.peerClosed
      } else if errno == EAGAIN {
        try waitForSocket(
          handle: handle, cancellation: cancellation, events: Int16(POLLOUT), deadline: deadline)
      } else if errno != EINTR {
        throw SocketError.system(operation: "send", code: errno)
      }
    }
  }

}
