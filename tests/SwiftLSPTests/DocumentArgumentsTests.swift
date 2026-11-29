import ArgumentParser
import Foundation
import SwiftLSPCore
import Testing

@testable import SwiftLSP

private func arguments(_ harness: String = "codex", column: String = "1") throws
  -> DocumentArguments
{
  try DocumentArguments.parse([
    "--workspace", "/workspace/package", "--harness", harness,
    "--file", "Sources/Example.swift", "--line", "1", "--column", column,
  ])
}

@Test
func relativeSourceResolvesWithinWorkspace() throws {
  let request = try arguments().documentRequest()
  #expect(request.source.path == "/workspace/package/Sources/Example.swift")
  #expect(request.identity.harness == .codex)
}

@Test
func unknownHarnessIsRejected() throws {
  let parsed = try arguments("unknown")
  #expect(throws: ValidationError.self) { try parsed.documentRequest() }
}

@Test
func nonPositiveCLIColumnIsRejected() throws {
  let parsed = try arguments(column: "0")
  #expect(throws: PositionError.self) { try parsed.documentRequest() }
}

@Test
func sourceCannotEscapeWorkspace() throws {
  var parsed = try arguments()
  parsed.file = "../outside.swift"
  #expect(throws: ValidationError.self) { try parsed.documentRequest() }
}
