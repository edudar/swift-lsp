package enum Harness: String, Codable, Hashable, Sendable {
  case codex
  case antigravity
}

/// The caller resolves workspace symlinks before constructing this logical ownership key.
/// Toolchain and worker protocol compatibility are checked separately before reuse.
package struct SessionIdentity: Encodable, Hashable, Sendable {
  package let canonicalWorkspace: String
  package let harness: Harness

  package init(canonicalWorkspace: String, harness: Harness) {
    self.canonicalWorkspace = canonicalWorkspace
    self.harness = harness
  }
}
