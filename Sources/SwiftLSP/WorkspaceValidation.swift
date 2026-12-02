import ArgumentParser
import Foundation
import SwiftLSPCore

enum WorkspaceValidation {
  /// Validates workspace path syntax, harness name, and directory existence, returning the canonical identity.
  static func sessionIdentity(workspace: String, harness: String) throws -> SessionIdentity {
    guard workspace.hasPrefix("/"), !workspace.utf8.contains(0) else {
      throw ValidationError("Workspace must be an absolute path without NUL bytes")
    }
    guard let selectedHarness = Harness(rawValue: harness) else {
      throw ValidationError("Harness must be codex or antigravity")
    }
    let root = URL(fileURLWithPath: workspace).standardizedFileURL.resolvingSymlinksInPath()
    var directory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: root.path, isDirectory: &directory),
      directory.boolValue
    else {
      throw ValidationError("Workspace must be an existing directory")
    }
    return SessionIdentity(canonicalWorkspace: root.path, harness: selectedHarness)
  }

  /// Resolves a source path inside the canonical workspace and verifies it is an existing regular file.
  static func sourceFile(file: String, inWorkspace workspacePath: String) throws -> URL {
    guard !file.utf8.contains(0) else {
      throw ValidationError("Source path must not contain NUL bytes")
    }
    let root = URL(fileURLWithPath: workspacePath).standardizedFileURL.resolvingSymlinksInPath()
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
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: source.path),
      (attributes[.type] as? FileAttributeType) == .typeRegular
    else {
      throw ValidationError("Source must be an existing regular file")
    }
    return source
  }
}
