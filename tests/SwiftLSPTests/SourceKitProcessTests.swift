import Darwin
import Foundation
import LanguageServerProtocol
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
    let (task, started) = idleSourceKit(workspace: root, toolchain: toolchain)
    defer { task.cancel() }
    var events = started.makeAsyncIterator()
    guard let identifier = await events.next() else {
      try await task.value
      Issue.record("Session completed without starting")
      return
    }
    task.cancel()
    await #expect(throws: CancellationError.self) { try await task.value }
    let status = kill(identifier, 0)
    let code = errno
    #expect(status == -1)
    #expect(code == ESRCH)
  }
}

private func idleSourceKit(
  workspace: URL, toolchain: SourceKitIdentity
) -> (Task<Void, any Error>, AsyncStream<Int32>) {
  let started = AsyncStream<Int32>.makeStream()
  let idle = AsyncStream<Void>.makeStream()
  let task = Task {
    defer {
      started.continuation.finish()
      idle.continuation.finish()
    }
    try await SourceKitProcess.withSession(workspace: workspace, toolchain: toolchain) { session in
      started.continuation.yield(session.processIdentifier)
      for await _ in idle.stream {}
      try Task.checkCancellation()
    }
  }
  return (task, started.stream)
}

@Test
func failedStartupFinishesTheStartedEventStream() async throws {
  try await withEmptySourceKitWorkspace { root in
    let toolchain = SourceKitIdentity(
      developerDirectory: root.path, executable: root.appendingPathComponent("missing-server").path,
      fingerprint: "fixture")
    let (task, started) = idleSourceKit(workspace: root, toolchain: toolchain)
    defer { task.cancel() }
    var events = started.makeAsyncIterator()
    #expect(await events.next() == nil)
    await #expect(throws: SubprocessError.self) { try await task.value }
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

@Test
func crashedSourceKitInterruptsActiveSessionScope() async throws {
  try await withEmptySourceKitWorkspace { root in
    let toolchain = try await SourceKitToolchain.resolve()
    let started = AsyncStream<Int32>.makeStream()
    let idle = AsyncStream<Void>.makeStream()
    let task = Task {
      defer {
        started.continuation.finish()
        idle.continuation.finish()
      }
      try await SourceKitProcess.withSession(workspace: root, toolchain: toolchain) { session in
        let source = root.appendingPathComponent("Source.swift")
        let text = "func value() {}"
        try text.write(to: source, atomically: true, encoding: .utf8)
        let document = TextDocumentIdentifier(DocumentURI(source))
        session.notify(
          DidOpenTextDocumentNotification(
            textDocument: TextDocumentItem(
              uri: document.uri, language: .swift, version: 1, text: text)))
        // Complete a round trip before killing the server, so startup writes have drained.
        _ = try await session.send(DocumentSymbolRequest(textDocument: document))
        started.continuation.yield(session.processIdentifier)
        for await _ in idle.stream {}
        try Task.checkCancellation()
      }
    }
    defer { task.cancel() }
    var events = started.stream.makeAsyncIterator()
    guard let identifier = await events.next() else {
      try await task.value
      Issue.record("No server started")
      return
    }
    try #require(kill(identifier, SIGKILL) == 0)
    await #expect(throws: SourceKitProcessError.disconnected) { try await task.value }
    let result = kill(identifier, 0)
    let code = errno
    #expect(result == -1)
    #expect(code == ESRCH)
  }
}
