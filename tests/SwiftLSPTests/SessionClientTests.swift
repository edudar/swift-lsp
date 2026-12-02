import Darwin
import Dispatch
import Foundation
import SwiftLSPCore
import Synchronization
import Testing

@testable import SwiftLSP

private final class SessionClientBundle: NSObject {}

private func makeClientFixture(
  _ body: @Sendable (URL, SessionEndpoint, SessionHandshake) async throws -> Void
) async throws {
  let root = URL(fileURLWithPath: "/private/tmp/slsp-\(UUID().uuidString)")
  let workspace = root.appendingPathComponent("workspace")
  let runtime = root.appendingPathComponent("runtime")
  try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true)
  defer {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }
  let identity = SessionIdentity(canonicalWorkspace: workspace.path, harness: .codex)
  let handshake = SessionHandshake(
    identity: identity,
    clientVersion: "0.1.0-test",
    sourceKit: SourceKitIdentity(
      developerDirectory: "/developer", executable: "/sourcekit-lsp", fingerprint: "fixture"))
  let endpoint = try SessionEndpoint(directory: runtime, identity: identity)
  try await body(workspace, endpoint, handshake)
}

private func startMockWorker(
  endpoint: SessionEndpoint,
  handshake: SessionHandshake,
  workerPID: Int32 = 42_001
) throws -> (status: WorkerStatus, task: Task<Void, Error>) {
  let status = WorkerStatus(
    handshake: handshake, workerPID: workerPID, sourceKitPID: workerPID + 1, phase: .ready)
  let ready = DispatchSemaphore(value: 0)
  let startupError = Mutex<Error?>(nil)
  let task = Task {
    do {
      try await SessionSockets.withAsyncListener(endpoint: endpoint) { listener in
        ready.signal()
        while true {
          let channel = try await listener.accept(timeout: .seconds(30))
          defer { do { try channel.close() } catch {} }
          let requestData = try await channel.perform { try $0.readFrame() }
          let request = try JSONDecoder().decode(WorkerRequest.self, from: requestData)
          do {
            try handshake.validate(peer: request.handshake)
          } catch is SessionMismatch {
            let reply = WorkerReply(status: status, error: .incompatible)
            try await channel.perform { try $0.writeFrame(JSONEncoder().encode(reply)) }
            continue
          }
          if request.operation == .stop {
            let stopping = WorkerStatus(
              handshake: handshake, workerPID: workerPID, sourceKitPID: workerPID + 1,
              phase: .stopping)
            try await channel.perform {
              try $0.writeFrame(JSONEncoder().encode(WorkerReply(status: stopping)))
            }
            return
          }
          try await channel.perform {
            try $0.writeFrame(JSONEncoder().encode(WorkerReply(status: status)))
          }
        }
      }
    } catch {
      startupError.withLock { $0 = error }
      ready.signal()
      throw error
    }
  }
  let waitResult = ready.wait(timeout: .now() + .seconds(10))
  if waitResult == .timedOut {
    task.cancel()
    throw SessionClientError.startupTimedOut
  }
  if let error = startupError.withLock({ $0 }) {
    throw error
  }
  return (status, task)
}

@Test
func clientSpawnsReusesInspectsAndStopsWorker() async throws {
  try await makeClientFixture { _, endpoint, handshake in
    let spawnCount = Mutex(0)
    let tasks = Mutex<[Task<Void, Error>]>([])
    defer {
      for task in tasks.withLock({ $0 }) { task.cancel() }
    }
    let client = SessionClient(endpoint: endpoint, handshake: handshake) {
      targetEndpoint, targetHandshake, _, _ in
      let count = spawnCount.withLock {
        $0 += 1
        return $0
      }
      let started = try startMockWorker(
        endpoint: targetEndpoint, handshake: targetHandshake, workerPID: Int32(50_000 + count))
      tasks.withLock { $0.append(started.task) }
      return started.status
    }

    #expect(try await client.inspectStatus() == nil)
    #expect(spawnCount.withLock { $0 } == 0)
    #expect(try await client.stopSession() == nil)
    #expect(spawnCount.withLock { $0 } == 0)

    let first = try await client.send(operation: .status)
    #expect(first.status.workerPID == 50_001)
    #expect(spawnCount.withLock { $0 } == 1)

    let second = try await client.send(operation: .status)
    #expect(second.status.workerPID == 50_001)
    #expect(spawnCount.withLock { $0 } == 1)

    let inspected = try await client.inspectStatus()
    #expect(inspected?.workerPID == 50_001)
    #expect(inspected?.phase == .ready)

    let stopped = try await client.stopSession()
    #expect(stopped?.phase == .stopping)
    for task in tasks.withLock({ $0 }) { _ = try await task.value }
    #expect(try await client.inspectStatus() == nil)
  }
}

@Test
func clientReplacesIncompatibleWorker() async throws {
  try await makeClientFixture { _, endpoint, handshake in
    let oldHandshake = SessionHandshake(
      identity: handshake.identity,
      clientVersion: "0.0.0-old",
      sourceKit: handshake.sourceKit)
    let oldWorker = try startMockWorker(
      endpoint: endpoint, handshake: oldHandshake, workerPID: 41_000)
    defer { oldWorker.task.cancel() }

    let tasks = Mutex<[Task<Void, Error>]>([])
    defer {
      for task in tasks.withLock({ $0 }) { task.cancel() }
    }
    let client = SessionClient(endpoint: endpoint, handshake: handshake) {
      targetEndpoint, targetHandshake, _, _ in
      let started = try startMockWorker(
        endpoint: targetEndpoint, handshake: targetHandshake, workerPID: 42_000)
      tasks.withLock { $0.append(started.task) }
      return started.status
    }

    let reply = try await client.send(operation: .status)
    #expect(reply.error == nil)
    #expect(reply.status.workerPID == 42_000)
    #expect(reply.status.handshake == handshake)
    try await oldWorker.task.value
    _ = try await client.stopSession()
    for task in tasks.withLock({ $0 }) { try await task.value }
  }
}

@Test
func clientCleansStaleSocketBeforeSpawning() async throws {
  try await makeClientFixture { _, endpoint, handshake in
    try endpoint.prepareDirectory()
    let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
    try #require(descriptor >= 0)
    var sockAddress = sockaddr_un()
    sockAddress.sun_len = UInt8(MemoryLayout.size(ofValue: sockAddress))
    sockAddress.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &sockAddress.sun_path) {
      $0.copyBytes(from: Array(endpoint.socket.path.utf8) + [0])
    }
    let length = socklen_t(MemoryLayout.size(ofValue: sockAddress))
    let bound = withUnsafePointer(to: &sockAddress) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.bind(descriptor, $0, length)
      }
    }
    try #require(bound == 0)
    try #require(fchmodat(AT_FDCWD, endpoint.socket.path, mode_t(0o600), AT_SYMLINK_NOFOLLOW) == 0)
    close(descriptor)

    let tasks = Mutex<[Task<Void, Error>]>([])
    defer {
      for task in tasks.withLock({ $0 }) { task.cancel() }
    }
    let client = SessionClient(endpoint: endpoint, handshake: handshake) {
      targetEndpoint, targetHandshake, _, _ in
      let started = try startMockWorker(
        endpoint: targetEndpoint, handshake: targetHandshake, workerPID: 43_000)
      tasks.withLock { $0.append(started.task) }
      return started.status
    }

    let reply = try await client.send(operation: .status)
    #expect(reply.status.workerPID == 43_000)
    _ = try await client.stopSession()
    for task in tasks.withLock({ $0 }) { try await task.value }
  }
}

@Test
func clientDoesNotUnlinkNonSocketEndpoint() async throws {
  try await makeClientFixture { _, endpoint, handshake in
    try endpoint.prepareDirectory()
    let marker = Data("untouched".utf8)
    try marker.write(to: endpoint.socket)
    let client = SessionClient(endpoint: endpoint, handshake: handshake) { _, _, _, _ in
      Issue.record("Should not spawn when endpoint is unsafe")
      throw SessionClientError.startupFailed("Unexpected spawn")
    }
    await #expect(throws: SocketError.unsafeEndpoint) {
      _ = try await client.send(operation: .status)
    }
    #expect(try Data(contentsOf: endpoint.socket) == marker)
  }
}

@Test
func clientRetriesWhenAcquisitionLockIsInProgress() async throws {
  try await makeClientFixture { _, endpoint, handshake in
    let tasks = Mutex<[Task<Void, Error>]>([])
    defer {
      for task in tasks.withLock({ $0 }) { task.cancel() }
    }
    let client = SessionClient(endpoint: endpoint, handshake: handshake) { _, _, _, _ in
      Issue.record("Contending client should attach to worker started by lock holder")
      throw SessionClientError.startupFailed("Unexpected spawn")
    }

    let replyTask = try endpoint.withAcquisitionLock {
      let task = Task { try await client.send(operation: .status) }
      let started = try startMockWorker(endpoint: endpoint, handshake: handshake, workerPID: 44_000)
      tasks.withLock { $0.append(started.task) }
      return task
    }

    let reply = try await replyTask.value
    #expect(reply.status.workerPID == 44_000)
    _ = try await client.stopSession()
    for task in tasks.withLock({ $0 }) { try await task.value }
  }
}
