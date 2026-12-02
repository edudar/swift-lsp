import Darwin
import Foundation
import SwiftLSPCore

enum SessionClientError: Error, Equatable {
  case acquisitionContentionTimedOut
  case incompatibleWorker(SessionIdentity)
  case startupFailed(String)
  case startupTimedOut
  case invalidReply(String)
}

/// Acquires, reuses, and recovers workspace worker sessions over a private Unix socket.
struct SessionClient: Sendable {
  typealias WorkerLauncher =
    @Sendable (SessionEndpoint, SessionHandshake, Duration, SocketCancellation) throws ->
    WorkerStatus

  private enum AcquisitionOutcome: Sendable { case ready, contended }

  private static let maxAcquisitionAttempts = 60
  private static let maxSpawnAttempts = 3
  private static let contentionBackoff: Duration = .milliseconds(50)
  private static let maxStopWaitAttempts = 200
  private static let stopPollInterval: Duration = .milliseconds(25)
  private static let maxReadinessLineBytes = 64 * 1024

  let endpoint: SessionEndpoint
  let handshake: SessionHandshake
  let idleTimeout: Duration
  let startupTimeout: Duration
  private let spawnWorker: WorkerLauncher

  init(
    endpoint: SessionEndpoint,
    handshake: SessionHandshake,
    idleTimeout: Duration = WorkspaceWorker.defaultIdleTimeout,
    startupTimeout: Duration = .seconds(30),
    spawnWorker: WorkerLauncher? = nil
  ) {
    self.endpoint = endpoint
    self.handshake = handshake
    self.idleTimeout = idleTimeout
    self.startupTimeout = startupTimeout
    self.spawnWorker =
      spawnWorker ?? { endpoint, handshake, idleTimeout, cancellation in
        try Self.spawnDetachedWorker(
          endpoint: endpoint, handshake: handshake, idleTimeout: idleTimeout,
          cancellation: cancellation, startupTimeout: startupTimeout)
      }
  }

  /// Sends a worker request, acquiring or replacing a worker if needed.
  func send(operation: WorkerOperation, query: WorkerDocumentQuery? = nil) async throws
    -> WorkerReply
  {
    let request = WorkerRequest(handshake: handshake, operation: operation, query: query)
    var spawnCount = 0

    for _ in 0..<Self.maxAcquisitionAttempts {
      try Task.checkCancellation()
      do {
        let reply = try await exchange(request)
        if reply.error == .incompatible {
          try validateIdentity(reply.status.handshake)
        } else {
          return reply
        }
      } catch let error as SocketError where Self.isMissingOrRefusedSocket(error) {
        // Fall through to lock-serialized recovery and startup.
      }

      let outcome = try await ensureWorkerReady(allowSpawn: spawnCount < Self.maxSpawnAttempts)
      switch outcome {
      case .contended:
        try await Task.sleep(for: Self.contentionBackoff)
      case .ready:
        spawnCount += 1
      }
    }
    throw SessionClientError.acquisitionContentionTimedOut
  }

  /// Queries a running worker's status without spawning a new worker.
  func inspectStatus() async throws -> WorkerStatus? {
    let request = WorkerRequest(handshake: handshake, operation: .status)
    do {
      return try await exchange(request).status
    } catch let error as SocketError where Self.isMissingOrRefusedSocket(error) {
      return nil
    }
  }

  /// Stops a running worker if present, returning its stopping status or `nil` if none is running.
  func stopSession() async throws -> WorkerStatus? {
    let request = WorkerRequest(handshake: handshake, operation: .stop)
    do {
      let reply = try await exchange(request)
      if reply.error == .incompatible {
        try validateIdentity(reply.status.handshake)
        let stopReply = try await exchange(
          WorkerRequest(handshake: reply.status.handshake, operation: .stop))
        return stopReply.status
      }
      return reply.status
    } catch let error as SocketError where Self.isMissingOrRefusedSocket(error) {
      if case .system("connect", ECONNREFUSED) = error {
        try await cleanStaleSocketUnderLock()
      }
      return nil
    }
  }

  private func exchange(_ request: WorkerRequest) async throws -> WorkerReply {
    try await SessionSockets.withConnection(endpoint: endpoint) { channel in
      try Self.exchangeSync(request, over: channel)
    }
  }

  private func ensureWorkerReady(allowSpawn: Bool) async throws -> AcquisitionOutcome {
    try await withSocketIO { cancellation in
      do {
        return try endpoint.withAcquisitionLock {
          try cancellation.check()
          if let probe = try Self.probeWorker(
            endpoint: endpoint, handshake: handshake, cancellation: cancellation)
          {
            if probe.error != .incompatible {
              return .ready
            }
            try validateIdentity(probe.status.handshake)
            try Self.stopAndWaitForCleanup(
              endpoint: endpoint, workerHandshake: probe.status.handshake,
              cancellation: cancellation)
          } else {
            try endpoint.removeStaleSocketIfPresent()
          }
          guard allowSpawn else {
            throw SessionClientError.startupFailed("Worker failed to stay ready after spawning")
          }
          _ = try spawnWorker(endpoint, handshake, idleTimeout, cancellation)
          return .ready
        }
      } catch SessionAcquisitionError.inProgress {
        return .contended
      }
    }
  }

  private func cleanStaleSocketUnderLock() async throws {
    try await withSocketIO { cancellation in
      do {
        try endpoint.withAcquisitionLock {
          try cancellation.check()
          if try Self.probeWorker(
            endpoint: endpoint, handshake: handshake, cancellation: cancellation) == nil
          {
            try endpoint.removeStaleSocketIfPresent()
          }
        }
      } catch SessionAcquisitionError.inProgress {
        // Another caller is actively managing the endpoint.
      }
    }
  }

  private func validateIdentity(_ peer: SessionHandshake) throws {
    guard peer.identity == handshake.identity else {
      throw SessionClientError.incompatibleWorker(peer.identity)
    }
  }

  private static func probeWorker(
    endpoint: SessionEndpoint, handshake: SessionHandshake, cancellation: SocketCancellation
  ) throws -> WorkerReply? {
    do {
      return try SessionSockets.withSyncConnection(
        endpoint: endpoint, cancellation: cancellation
      ) { channel in
        try exchangeSync(WorkerRequest(handshake: handshake, operation: .status), over: channel)
      }
    } catch let error as SocketError where isMissingOrRefusedSocket(error) {
      return nil
    }
  }

  private static func stopAndWaitForCleanup(
    endpoint: SessionEndpoint, workerHandshake: SessionHandshake, cancellation: SocketCancellation
  ) throws {
    do {
      _ = try SessionSockets.withSyncConnection(endpoint: endpoint, cancellation: cancellation) {
        channel in
        try exchangeSync(
          WorkerRequest(handshake: workerHandshake, operation: .stop), over: channel)
      }
    } catch let error as SocketError where isMissingOrRefusedSocket(error) {
      try endpoint.removeStaleSocketIfPresent()
      return
    }
    for _ in 0..<maxStopWaitAttempts {
      try cancellation.check()
      if try probeWorker(
        endpoint: endpoint, handshake: workerHandshake, cancellation: cancellation) == nil
      {
        try endpoint.removeStaleSocketIfPresent()
        return
      }
      usleep(useconds_t(stopPollInterval.components.attoseconds / 1_000_000_000_000))
    }
    throw SessionClientError.startupTimedOut
  }

  private static func exchangeSync(_ request: WorkerRequest, over channel: SocketChannel) throws
    -> WorkerReply
  {
    try channel.writeFrame(try JSONEncoder().encode(request))
    return try JSONDecoder().decode(WorkerReply.self, from: channel.readFrame())
  }

  private static func isMissingOrRefusedSocket(_ error: SocketError) -> Bool {
    switch error {
    case .system("lstat", ENOENT), .system("connect", ENOENT), .system("connect", ECONNREFUSED):
      true
    default:
      false
    }
  }

  private static func spawnDetachedWorker(
    endpoint: SessionEndpoint,
    handshake: SessionHandshake,
    idleTimeout: Duration,
    cancellation: SocketCancellation,
    startupTimeout: Duration
  ) throws -> WorkerStatus {
    let executable = try ClientExecutable.current().url
    let process = Process()
    let stdoutPipe = Pipe()
    process.executableURL = executable
    process.arguments = [
      "_worker",
      "--workspace", handshake.identity.canonicalWorkspace,
      "--harness", handshake.identity.harness.rawValue,
      "--runtime-directory", endpoint.directory.path,
      "--idle-seconds", String(max(0, Int(idleTimeout.components.seconds))),
    ]
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = stdoutPipe
    process.standardError = FileHandle.nullDevice
    try process.run()
    do { try stdoutPipe.fileHandleForWriting.close() } catch {}
    let readHandle = stdoutPipe.fileHandleForReading
    defer { do { try readHandle.close() } catch {} }

    let lineData: Data
    do {
      lineData = try readReadinessLine(
        from: readHandle, cancellation: cancellation, timeout: startupTimeout)
    } catch SocketError.timedOut {
      process.terminate()
      throw SessionClientError.startupTimedOut
    } catch is CancellationError {
      process.terminate()
      throw CancellationError()
    } catch {
      process.terminate()
      throw error
    }

    if lineData.isEmpty {
      process.waitUntilExit()
      throw SessionClientError.startupFailed(
        "Worker exited with status \(process.terminationStatus) before becoming ready")
    }
    do {
      return try JSONDecoder().decode(WorkerStatus.self, from: lineData)
    } catch {
      process.terminate()
      throw SessionClientError.invalidReply(String(describing: error))
    }
  }

  private static func readReadinessLine(
    from handle: FileHandle, cancellation: SocketCancellation, timeout: Duration
  ) throws -> Data {
    let deadline = ContinuousClock.now.advanced(by: timeout)
    var buffer = Data()
    var byte: UInt8 = 0
    while buffer.count < maxReadinessLineBytes {
      try waitForSocket(
        handle: handle, cancellation: cancellation, events: Int16(POLLIN), deadline: deadline)
      let count = Darwin.read(handle.fileDescriptor, &byte, 1)
      if count == 1 {
        if byte == UInt8(ascii: "\n") { return buffer }
        buffer.append(byte)
      } else if count == 0 {
        return Data()
      } else if errno != EINTR, errno != EAGAIN {
        throw SocketError.system(operation: "read", code: errno)
      }
    }
    throw SessionClientError.invalidReply("Worker readiness line exceeded limit")
  }
}
