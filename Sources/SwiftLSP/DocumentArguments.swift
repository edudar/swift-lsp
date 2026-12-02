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
    let identity = try WorkspaceValidation.sessionIdentity(workspace: workspace, harness: harness)
    let source = try WorkspaceValidation.sourceFile(
      file: file, inWorkspace: identity.canonicalWorkspace)
    return DocumentRequest(
      identity: identity, source: source, position: try SourcePosition(line: line, column: column))
  }
}

struct DocumentRequest: Sendable {
  let identity: SessionIdentity
  let source: URL
  let position: SourcePosition
}
