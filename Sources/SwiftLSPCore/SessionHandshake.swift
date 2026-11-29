package struct SourceKitIdentity: Codable, Hashable, Sendable {
  package let developerDirectory: String
  package let executable: String
  package let fingerprint: String

  package init(developerDirectory: String, executable: String, fingerprint: String) {
    self.developerDirectory = developerDirectory
    self.executable = executable
    self.fingerprint = fingerprint
  }
}

package enum SessionMismatch: Error, Equatable {
  case identity, protocolVersion, clientVersion, sourceKit
}

/// The caller canonicalizes paths and resolves toolchain identity before acquisition.
package struct SessionHandshake: Codable, Hashable, Sendable {
  package let identity: SessionIdentity
  package let protocolVersion: Int
  package let clientVersion: String
  package let sourceKit: SourceKitIdentity

  package init(identity: SessionIdentity, clientVersion: String, sourceKit: SourceKitIdentity) {
    self.identity = identity
    self.protocolVersion = 1
    self.clientVersion = clientVersion
    self.sourceKit = sourceKit
  }

  package func validate(peer: SessionHandshake) throws {
    guard identity == peer.identity else { throw SessionMismatch.identity }
    guard protocolVersion == peer.protocolVersion else { throw SessionMismatch.protocolVersion }
    guard clientVersion == peer.clientVersion else { throw SessionMismatch.clientVersion }
    guard sourceKit == peer.sourceKit else { throw SessionMismatch.sourceKit }
  }
}
