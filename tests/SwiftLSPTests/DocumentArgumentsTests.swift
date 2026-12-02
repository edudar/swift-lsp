import ArgumentParser
import Foundation
import SwiftLSPCore
import Testing

@testable import SwiftLSP

private func withTemporaryWorkspace(
  _ body: (URL, URL) throws -> Void
) throws {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent("swift-lsp-args-\(UUID().uuidString)")
  let source = root.appendingPathComponent("Sources/Example.swift")
  try FileManager.default.createDirectory(
    at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
  try Data("let value = 1\n".utf8).write(to: source)
  defer {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }
  try body(root, source)
}

private func arguments(
  workspace: String, harness: String = "codex", file: String = "Sources/Example.swift",
  column: String = "1"
) throws -> DocumentArguments {
  try DocumentArguments.parse([
    "--workspace", workspace, "--harness", harness,
    "--file", file, "--line", "1", "--column", column,
  ])
}

@Test
func relativeSourceResolvesWithinWorkspace() throws {
  try withTemporaryWorkspace { root, source in
    let request = try arguments(workspace: root.path).documentRequest()
    #expect(request.source.path == source.path)
    #expect(request.identity.harness == .codex)
  }
}

@Test
func unknownHarnessIsRejected() throws {
  try withTemporaryWorkspace { root, _ in
    let parsed = try arguments(workspace: root.path, harness: "unknown")
    #expect(throws: ValidationError.self) { try parsed.documentRequest() }
  }
}

@Test
func nonPositiveCLIColumnIsRejected() throws {
  try withTemporaryWorkspace { root, _ in
    let parsed = try arguments(workspace: root.path, column: "0")
    #expect(throws: PositionError.self) { try parsed.documentRequest() }
  }
}

@Test
func sourceCannotEscapeWorkspace() throws {
  try withTemporaryWorkspace { root, _ in
    let parsed = try arguments(workspace: root.path, file: "../outside.swift")
    #expect(throws: ValidationError.self) { try parsed.documentRequest() }
  }
}

@Test
func missingWorkspaceDirectoryIsRejected() throws {
  let missing = "/tmp/swift-lsp-missing-\(UUID().uuidString)"
  let parsed = try arguments(workspace: missing)
  #expect(throws: ValidationError.self) { try parsed.documentRequest() }
}

@Test
func workspacePointingToRegularFileIsRejected() throws {
  try withTemporaryWorkspace { _, source in
    let parsed = try arguments(workspace: source.path, file: "Example.swift")
    #expect(throws: ValidationError.self) { try parsed.documentRequest() }
  }
}

@Test
func missingSourceFileIsRejected() throws {
  try withTemporaryWorkspace { root, _ in
    let parsed = try arguments(workspace: root.path, file: "Sources/Missing.swift")
    #expect(throws: ValidationError.self) { try parsed.documentRequest() }
  }
}

@Test
func sourcePointingToDirectoryIsRejected() throws {
  try withTemporaryWorkspace { root, _ in
    let parsed = try arguments(workspace: root.path, file: "Sources")
    #expect(throws: ValidationError.self) { try parsed.documentRequest() }
  }
}

@Test
func nulByteInSourcePathIsRejected() throws {
  try withTemporaryWorkspace { root, _ in
    let parsed = try arguments(workspace: root.path, file: "Sources/Example.swift\0")
    #expect(throws: ValidationError.self) { try parsed.documentRequest() }
  }
}
