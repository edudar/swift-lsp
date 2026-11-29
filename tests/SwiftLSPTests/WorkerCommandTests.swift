import Darwin
import Foundation
import Subprocess
import SwiftLSPCore
import Synchronization
import Testing

@testable import SwiftLSP

private final class WorkerCommandBundle: NSObject {}

private enum WorkerShutdown: Sendable { case stop, terminate }

@Test(arguments: [WorkerShutdown.stop, .terminate])
private func workerExecutableServesClientsAndCleansUp(mode: WorkerShutdown) async throws {
  let binary = Bundle(for: WorkerCommandBundle.self).bundleURL.deletingLastPathComponent()
    .appendingPathComponent("swift-lsp")
  try #require(FileManager.default.isExecutableFile(atPath: binary.path))
  let root = URL(fileURLWithPath: "/private/tmp/slsp-\(UUID().uuidString)")
  let project = root.appendingPathComponent("project")
  let runtime = root.appendingPathComponent("ipc")
  try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
  defer {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }
  try await withThrowingTaskGroup(of: Void.self) { group in
    group.addTask {
      let logLimit = 64 * 1024
      let fixtureIdleSeconds = "600"
      let observedPID = Mutex<Int32?>(nil)
      let result = try await Subprocess.run(
        .path(.init(binary.path)),
        arguments: [
          "_worker", "--workspace", project.path, "--harness", "codex",
          "--runtime-directory", runtime.path, "--idle-seconds", fixtureIdleSeconds,
        ],
        input: .none, output: .sequence, error: .string(limit: logLimit)
      ) { execution in
        var lines = execution.standardOutput.strings().makeAsyncIterator()
        let line = try await lines.next()
        guard let line else {
          Issue.record("Worker exited without readiness")
          return
        }
        let ready = try JSONDecoder().decode(WorkerStatus.self, from: Data(line.utf8))
        observedPID.withLock { $0 = ready.sourceKitPID }
        #expect(ready.workerPID == execution.processIdentifier.value)
        #expect(ready.workerPID != getpid())
        #expect(ready.sourceKitPID != ready.workerPID)
        #expect(ready.handshake.clientVersion.hasPrefix(SwiftLSP.clientVersion + "+build."))
        let endpoint = try SessionEndpoint(directory: runtime, identity: ready.handshake.identity)
        let repeatedClients = 2
        for _ in 0..<repeatedClients {
          let status = try await exchange(endpoint, handshake: ready.handshake, operation: .status)
          #expect(status.error == nil)
          #expect(status.status.sourceKitPID == ready.sourceKitPID)
        }
        switch mode {
        case .stop:
          let stopped = try await exchange(endpoint, handshake: ready.handshake, operation: .stop)
          #expect(stopped.status.phase == .stopping)
        case .terminate:
          try execution.send(signal: .terminate)
        }
      }
      let expectedExit: Int32 = mode == .stop ? 0 : 130
      #expect(result.terminationStatus == .exited(expectedExit), "\(result.standardError)")
      let sourceKitPID = try #require(observedPID.withLock { $0 })
      let state = kill(sourceKitPID, 0)
      let code = errno
      #expect(state == -1)
      #expect(code == ESRCH)
    }
    group.addTask {
      let processDeadline: Duration = .seconds(60)
      try await Task.sleep(for: processDeadline)
      throw SourceKitProcessError.exitTimedOut
    }
    defer { group.cancelAll() }
    try await group.next()
  }
}

private func exchange(
  _ endpoint: SessionEndpoint, handshake: SessionHandshake, operation: WorkerOperation
) async throws -> WorkerReply {
  try await SessionSockets.withConnection(endpoint: endpoint) { channel in
    try channel.writeFrame(
      JSONEncoder().encode(WorkerRequest(handshake: handshake, operation: operation)))
    return try JSONDecoder().decode(WorkerReply.self, from: channel.readFrame())
  }
}
