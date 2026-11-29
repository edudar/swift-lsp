import Darwin
import Foundation
import Subprocess
import SwiftLSPCore
import Synchronization
import Testing

@testable import SwiftLSP

private func withEmptySourceKitWorkspace(
  _ operation: @Sendable (URL) async throws -> Void
) async throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }
  try await operation(root)
}

@Test
func throwingSessionOperationReapsOwnedSourceKitProcess() async throws {
  enum OperationFailure: Error { case rejected }
  try await withEmptySourceKitWorkspace { root in
    let toolchain = try await SourceKitToolchain.resolve()
    let process = Mutex<Int32?>(nil)
    await #expect(throws: OperationFailure.rejected) {
      try await SourceKitProcess.withSession(workspace: root, toolchain: toolchain) { session in
        process.withLock { $0 = session.processIdentifier }
        #expect(getpgid(session.processIdentifier) == session.processIdentifier)
        throw OperationFailure.rejected
      }
    }
    let identifier = try #require(process.withLock { $0 })
    let status = kill(identifier, 0)
    let code = errno
    #expect(status == -1)
    #expect(code == ESRCH)
  }
}

@Test
func cancelledSessionScopeReapsOwnedSourceKitProcess() async throws {
  try await withEmptySourceKitWorkspace { root in
    let toolchain = try await SourceKitToolchain.resolve()
    let started = AsyncStream<Int32>.makeStream()
    let idle = AsyncStream<Void>.makeStream()
    defer {
      started.continuation.finish()
      idle.continuation.finish()
    }
    let task = Task {
      try await SourceKitProcess.withSession(workspace: root, toolchain: toolchain) { session in
        started.continuation.yield(session.processIdentifier)
        for await _ in idle.stream {}
        try Task.checkCancellation()
      }
    }
    var events = started.stream.makeAsyncIterator()
    let identifier = try #require(await events.next())
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    let status = kill(identifier, 0)
    let code = errno
    #expect(status == -1)
    #expect(code == ESRCH)
  }
}

@Test
func failedLaunchReturnsErrorWithoutStartingOperation() async throws {
  try await withEmptySourceKitWorkspace { root in
    let toolchain = SourceKitIdentity(
      developerDirectory: root.path, executable: root.appendingPathComponent("missing-server").path,
      fingerprint: "fixture")
    await #expect(throws: SubprocessError.self) {
      try await SourceKitProcess.withSession(workspace: root, toolchain: toolchain) { _ in
        Issue.record("Failed launch started an operation")
      }
    }
  }
}
