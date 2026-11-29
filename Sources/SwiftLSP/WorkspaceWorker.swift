import Darwin
import Foundation
import SwiftLSPCore

enum WorkerConfigurationError: Error { case invalidIdleTimeout }

struct WorkspaceWorker: Sendable {
  let endpoint: SessionEndpoint
  let handshake: SessionHandshake
  let idleTimeout: Duration

  init(runtimeDirectory: URL, handshake: SessionHandshake, idleTimeout: Duration) throws {
    guard idleTimeout >= .zero else { throw WorkerConfigurationError.invalidIdleTimeout }
    self.endpoint = try SessionEndpoint(directory: runtimeDirectory, identity: handshake.identity)
    self.handshake = handshake
    self.idleTimeout = idleTimeout
  }

  func run(onReady: @escaping @Sendable (WorkerStatus) throws -> Void = { _ in }) async throws {
    let workspace = URL(fileURLWithPath: handshake.identity.canonicalWorkspace)
    try await SourceKitProcess.withSession(workspace: workspace, toolchain: handshake.sourceKit) {
      session in
      let status = WorkerStatus(
        handshake: handshake, workerPID: getpid(), sourceKitPID: session.processIdentifier,
        phase: .ready)
      try await SessionSockets.withListener(endpoint: endpoint) { listener in
        try onReady(status)
        var lastActivity = ContinuousClock.now
        while true {
          let remaining = idleTimeout - lastActivity.duration(to: .now)
          guard remaining > .zero else { return }
          do {
            let outcome = try listener.withClient(timeout: remaining) {
              try serve($0, status: status)
            }
            switch outcome {
            case .stop: return
            case .handled: lastActivity = .now
            case .rejected: continue
            }
          } catch SocketError.timedOut {
            continue
          } catch SocketError.unsafePeer {
            continue
          }
        }
      }
    }
  }

  private enum ClientOutcome { case handled, rejected, stop }

  private func serve(_ channel: SocketChannel, status: WorkerStatus) throws -> ClientOutcome {
    do {
      let bytes = try channel.readFrame()
      let request: WorkerRequest
      do {
        request = try JSONDecoder().decode(WorkerRequest.self, from: bytes)
      } catch is DecodingError {
        try reply(channel, status: status, error: .invalidRequest)
        return .rejected
      }
      do { try handshake.validate(peer: request.handshake) } catch is SessionMismatch {
        try reply(channel, status: status, error: .incompatible)
        return .rejected
      }
      if request.operation == .stop {
        let stopping = WorkerStatus(
          handshake: handshake, workerPID: status.workerPID, sourceKitPID: status.sourceKitPID,
          phase: .stopping)
        try reply(channel, status: stopping)
        return .stop
      }
      try reply(channel, status: status)
      return .handled
    } catch SocketError.peerClosed {
      return .rejected
    } catch SocketError.invalidFrame {
      return .rejected
    } catch SocketError.timedOut {
      return .rejected
    } catch SocketError.system(_, let code) where [EPIPE, ECONNRESET, ENOTCONN].contains(code) {
      return .rejected
    }
  }

  private func reply(_ channel: SocketChannel, status: WorkerStatus, error: WorkerFailure? = nil)
    throws
  {
    try channel.writeFrame(JSONEncoder().encode(WorkerReply(status: status, error: error)))
  }

}
