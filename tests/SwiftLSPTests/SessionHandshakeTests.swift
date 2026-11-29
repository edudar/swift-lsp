import Foundation
import SwiftLSPCore
import Testing

private let handshakeJSON = """
  {
    "identity": {"canonicalWorkspace": "/workspace/package", "harness": "codex"},
    "protocolVersion": 1,
    "clientVersion": "0.1.0",
    "sourceKit": {
      "developerDirectory": "/toolchain/Developer",
      "executable": "/toolchain/sourcekit-lsp",
      "fingerprint": "sha256:fixture-a"
    }
  }
  """

private func decodedHandshake(_ json: String = handshakeJSON) throws -> SessionHandshake {
  try JSONDecoder().decode(SessionHandshake.self, from: Data(json.utf8))
}

@Test
func matchingHandshakeAcceptsDecodedPeer() throws {
  let expected = SessionHandshake(
    identity: SessionIdentity(canonicalWorkspace: "/workspace/package", harness: .codex),
    clientVersion: "0.1.0",
    sourceKit: SourceKitIdentity(
      developerDirectory: "/toolchain/Developer", executable: "/toolchain/sourcekit-lsp",
      fingerprint: "sha256:fixture-a"))
  let peer = try decodedHandshake()
  try expected.validate(peer: peer)
  let encoded = try JSONEncoder().encode(expected)
  #expect(try JSONDecoder().decode(SessionHandshake.self, from: encoded) == peer)
}

@Test(arguments: [
  ("/workspace/package", "/workspace/other"),
  ("codex", "antigravity"),
])
func handshakeRejectsDifferentLogicalOwner(change: (String, String)) throws {
  let expected = try decodedHandshake()
  let peer = try decodedHandshake(handshakeJSON.replacingOccurrences(of: change.0, with: change.1))
  #expect(throws: SessionMismatch.identity) { try expected.validate(peer: peer) }
}

@Test(arguments: [
  ("/toolchain/Developer", "/other/Developer"),
  ("/toolchain/sourcekit-lsp", "/other/sourcekit-lsp"),
  ("sha256:fixture-a", "sha256:fixture-b"),
])
func handshakeRejectsDifferentSourceKit(change: (String, String)) throws {
  let expected = try decodedHandshake()
  let peer = try decodedHandshake(handshakeJSON.replacingOccurrences(of: change.0, with: change.1))
  #expect(throws: SessionMismatch.sourceKit) { try expected.validate(peer: peer) }
}

@Test
func handshakeRejectsDifferentClientVersion() throws {
  let expected = try decodedHandshake()
  let peer = try decodedHandshake(handshakeJSON.replacingOccurrences(of: "0.1.0", with: "0.2.0"))
  #expect(throws: SessionMismatch.clientVersion) { try expected.validate(peer: peer) }
}

@Test
func handshakeRejectsDifferentWireVersion() throws {
  let expected = try decodedHandshake()
  let peer = try decodedHandshake(
    handshakeJSON.replacingOccurrences(of: "\"protocolVersion\": 1", with: "\"protocolVersion\": 2")
  )
  #expect(throws: SessionMismatch.protocolVersion) { try expected.validate(peer: peer) }
}
