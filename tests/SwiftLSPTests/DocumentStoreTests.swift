import Foundation
import LanguageServerProtocol
import Synchronization
import Testing

@testable import SwiftLSP

private final class RecordingNotificationSink: DocumentNotificationSink {
  enum Event: Equatable, Sendable {
    case didOpen(uri: DocumentURI, version: Int, text: String)
    case didChange(uri: DocumentURI, version: Int, text: String)
    case didClose(uri: DocumentURI)
  }

  private let recorded = Mutex<[Event]>([])

  var events: [Event] {
    recorded.withLock { $0 }
  }

  func sendDidOpen(uri: DocumentURI, version: Int, text: String) {
    recorded.withLock { $0.append(.didOpen(uri: uri, version: version, text: text)) }
  }

  func sendDidChange(uri: DocumentURI, version: Int, text: String) {
    recorded.withLock { $0.append(.didChange(uri: uri, version: version, text: text)) }
  }

  func sendDidClose(uri: DocumentURI) {
    recorded.withLock { $0.append(.didClose(uri: uri)) }
  }
}

private func withTemporarySourceFile(
  initialText: String,
  _ body: (URL) async throws -> Void
) async throws {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent("slsp-docstore-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
  defer {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }
  let file = root.appendingPathComponent("Sample.swift")
  try initialText.write(to: file, atomically: true, encoding: .utf8)
  try await body(file)
}

@Test
func documentStoreSendsDidOpenWithVersionOneOnFirstSync() async throws {
  try await withTemporarySourceFile(initialText: "let x = 1\n") { file in
    let sink = RecordingNotificationSink()
    let store = DocumentStore(sink: sink)

    let doc = try await store.synchronize(file: file)
    #expect(doc.uri == DocumentURI(file))
    #expect(doc.version == 1)
    #expect(doc.text == "let x = 1\n")
    #expect(sink.events == [.didOpen(uri: DocumentURI(file), version: 1, text: "let x = 1\n")])
  }
}

@Test
func documentStoreSkipsDidChangeWhenFileIsUnchangedOrTouchedWithSameContent() async throws {
  try await withTemporarySourceFile(initialText: "let x = 1\n") { file in
    let sink = RecordingNotificationSink()
    let store = DocumentStore(sink: sink)

    let first = try await store.synchronize(file: file)
    let second = try await store.synchronize(file: file)
    #expect(first == second)

    // Update modification timestamp without changing file contents.
    let future = Date().addingTimeInterval(10)
    try FileManager.default.setAttributes([.modificationDate: future], ofItemAtPath: file.path)
    let third = try await store.synchronize(file: file)
    #expect(third == first)
    #expect(sink.events.count == 1)
  }
}

@Test
func documentStoreSendsDidChangeWithMonotonicVersionsWhenContentChanges() async throws {
  try await withTemporarySourceFile(initialText: "let x = 1\n") { file in
    let sink = RecordingNotificationSink()
    let store = DocumentStore(sink: sink)

    _ = try await store.synchronize(file: file)

    try "let x = 2\n".write(to: file, atomically: true, encoding: .utf8)
    let second = try await store.synchronize(file: file)
    #expect(second.version == 2)
    #expect(second.text == "let x = 2\n")

    try "let x = 3\n".write(to: file, atomically: true, encoding: .utf8)
    let third = try await store.synchronize(file: file)
    #expect(third.version == 3)
    #expect(third.text == "let x = 3\n")

    let uri = DocumentURI(file)
    #expect(
      sink.events == [
        .didOpen(uri: uri, version: 1, text: "let x = 1\n"),
        .didChange(uri: uri, version: 2, text: "let x = 2\n"),
        .didChange(uri: uri, version: 3, text: "let x = 3\n"),
      ])
  }
}

@Test
func documentStoreCloseAndCloseAllEmitDidCloseAndResetTracking() async throws {
  try await withTemporarySourceFile(initialText: "let x = 1\n") { file in
    let sink = RecordingNotificationSink()
    let store = DocumentStore(sink: sink)
    let uri = DocumentURI(file)

    _ = try await store.synchronize(file: file)
    await store.close(file: file)
    // Re-opening after close emits didOpen again.
    _ = try await store.synchronize(file: file)
    await store.closeAll()

    #expect(
      sink.events == [
        .didOpen(uri: uri, version: 1, text: "let x = 1\n"),
        .didClose(uri: uri),
        .didOpen(uri: uri, version: 1, text: "let x = 1\n"),
        .didClose(uri: uri),
      ])
  }
}
