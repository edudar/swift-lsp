import ArgumentParser
import Foundation
import SwiftLSPCore

struct DocumentArguments: ParsableArguments {
  @Option var workspace: String
  @Option var harness: String
  @Option var file: String
  @Option var line: Int
  @Option var column: Int

  func documentRequest() throws -> DocumentRequest {
    guard let selectedHarness = Harness(rawValue: harness) else {
      throw ValidationError("Harness must be codex or antigravity")
    }
    guard workspace.hasPrefix("/") else {
      throw ValidationError("Workspace must be an absolute path")
    }
    let root = URL(fileURLWithPath: workspace).standardizedFileURL.resolvingSymlinksInPath()
    let candidate =
      file.hasPrefix("/")
      ? URL(fileURLWithPath: file) : root.appendingPathComponent(file)
    let source = candidate.standardizedFileURL.resolvingSymlinksInPath()
    let rootComponents = root.pathComponents
    guard source.pathComponents.starts(with: rootComponents),
      source.pathComponents.count > rootComponents.count
    else {
      throw ValidationError("Source must be inside the selected workspace")
    }
    return DocumentRequest(
      identity: SessionIdentity(canonicalWorkspace: root.path, harness: selectedHarness),
      source: source, position: try SourcePosition(line: line, column: column)
    )
  }
}

struct DocumentRequest: Sendable {
  let identity: SessionIdentity
  let source: URL
  let position: SourcePosition
}
