import Darwin
import Foundation
import SwiftLSPCore
import Synchronization
import Testing

@testable import SwiftLSP

private func withWorkerConfiguration(
  _ operation: @Sendable (WorkspaceWorker) async throws -> Void
) async throws {
  let root = URL(fileURLWithPath: "/private/tmp/slsp-\(UUID().uuidString)")
  let project = root.appendingPathComponent("project")
  try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
  defer {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }
  let handshake = SessionHandshake(
    identity: SessionIdentity(canonicalWorkspace: project.path, harness: .codex),
    clientVersion: "fixture", sourceKit: try await SourceKitToolchain.resolve())
  let fixtureIdleTimeout: Duration = .seconds(600)
  let worker = try WorkspaceWorker(
    runtimeDirectory: root.appendingPathComponent("ipc"), handshake: handshake,
    idleTimeout: fixtureIdleTimeout)
  try await operation(worker)
}

private func control(
  _ worker: WorkspaceWorker, operation: WorkerOperation, handshake: SessionHandshake? = nil
) async throws -> WorkerReply {
  try await SessionSockets.withConnection(endpoint: worker.endpoint) { channel in
    try channel.writeFrame(
      JSONEncoder().encode(
        WorkerRequest(
          handshake: handshake ?? worker.handshake, operation: operation)))
    return try JSONDecoder().decode(WorkerReply.self, from: channel.readFrame())
  }
}

private func withRunningWorker(
  _ operation: @Sendable (WorkspaceWorker, WorkerStatus) async throws -> Void
) async throws {
  try await withWorkerConfiguration { worker in
    let ready = AsyncStream<WorkerStatus>.makeStream()
    let task = Task {
      defer { ready.continuation.finish() }
      try await worker.run { ready.continuation.yield($0) }
    }
    var events = ready.stream.makeAsyncIterator()
    guard let status = await events.next() else {
      try await task.value
      Issue.record("Worker ended without becoming ready")
      return
    }
    do {
      try await operation(worker, status)
      let stopped = try await control(worker, operation: .stop)
      #expect(stopped.error == nil)
      #expect(stopped.status.phase == .stopping)
      try await task.value
    } catch {
      task.cancel()
      do { try await task.value } catch is CancellationError {} catch { Issue.record(error) }
      throw error
    }
    #expect(!FileManager.default.fileExists(atPath: worker.endpoint.socket.path))
    let result = kill(status.sourceKitPID, 0)
    let code = errno
    #expect(result == -1)
    #expect(code == ESRCH)
  }
}

@Test
func workspaceWorkerReusesOneServerAcrossSocketClients() async throws {
  try await withRunningWorker { worker, ready in
    let first = try await control(worker, operation: .status)
    let second = try await control(worker, operation: .status)
    #expect(first.error == nil)
    #expect(second.error == nil)
    #expect(first.status.sourceKitPID == ready.sourceKitPID)
    #expect(second.status.sourceKitPID == ready.sourceKitPID)
    try worker.handshake.validate(peer: second.status.handshake)
  }
}

@Test
func incompatibleClientDoesNotStopWorkspaceWorker() async throws {
  try await withRunningWorker { worker, ready in
    let incompatible = SessionHandshake(
      identity: worker.handshake.identity, clientVersion: "different",
      sourceKit: worker.handshake.sourceKit)
    let rejected = try await control(worker, operation: .stop, handshake: incompatible)
    #expect(rejected.error == .incompatible)
    let healthy = try await control(worker, operation: .status)
    #expect(healthy.error == nil)
    #expect(healthy.status.sourceKitPID == ready.sourceKitPID)
  }
}

@Test
func malformedClientDoesNotStopWorkspaceWorker() async throws {
  try await withRunningWorker { worker, ready in
    let rejected = try await SessionSockets.withConnection(endpoint: worker.endpoint) { channel in
      try channel.writeFrame(Data("not JSON".utf8))
      return try JSONDecoder().decode(WorkerReply.self, from: channel.readFrame())
    }
    #expect(rejected.error == .invalidRequest)
    let healthy = try await control(worker, operation: .status)
    #expect(healthy.status.sourceKitPID == ready.sourceKitPID)
  }
}

@Test
func zeroIdleLifetimeExpiresWithoutLeavingAnEndpointOrServer() async throws {
  try await withWorkerConfiguration { configuration in
    let worker = try WorkspaceWorker(
      runtimeDirectory: configuration.endpoint.directory, handshake: configuration.handshake,
      idleTimeout: .zero)
    let observed = Mutex<WorkerStatus?>(nil)
    try await worker.run { status in observed.withLock { $0 = status } }
    let status = try #require(observed.withLock { $0 })
    #expect(!FileManager.default.fileExists(atPath: worker.endpoint.socket.path))
    let result = kill(status.sourceKitPID, 0)
    let code = errno
    #expect(result == -1)
    #expect(code == ESRCH)
  }
}
