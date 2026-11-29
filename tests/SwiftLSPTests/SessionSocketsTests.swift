import Darwin
import Foundation
import SwiftLSPCore
import Testing

@testable import SwiftLSP

private func withEndpointFixture(
  _ operation: @Sendable (SessionEndpoint) async throws -> Void
) async throws {
  let root = URL(fileURLWithPath: "/private/tmp/slsp-\(UUID().uuidString)")
  let endpoint = try SessionEndpoint(
    directory: root,
    identity: SessionIdentity(canonicalWorkspace: "/workspace/package", harness: .codex))
  try endpoint.prepareDirectory()
  defer {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }
  try await operation(endpoint)
}

@Test
func fullHandshakeRoundTripsThroughPrivateEndpoint() async throws {
  try await withEndpointFixture { endpoint in
    let expected = SessionHandshake(
      identity: SessionIdentity(canonicalWorkspace: "/workspace/package", harness: .codex),
      clientVersion: "fixture",
      sourceKit: SourceKitIdentity(
        developerDirectory: "/developer", executable: "/server", fingerprint: "fixture"))
    let ready = AsyncStream<Void>.makeStream()
    let server = Task {
      defer { ready.continuation.finish() }
      try await SessionSockets.withListener(endpoint: endpoint) { listener in
        let attributes = try FileManager.default.attributesOfItem(atPath: endpoint.socket.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        ready.continuation.yield(())
        try listener.withClient { channel in
          let peer = try JSONDecoder().decode(SessionHandshake.self, from: channel.readFrame())
          try expected.validate(peer: peer)
          try channel.writeFrame(JSONEncoder().encode(expected))
        }
      }
    }
    defer { server.cancel() }
    var events = ready.stream.makeAsyncIterator()
    guard await events.next() != nil else {
      try await server.value
      Issue.record("Listener ended before becoming ready")
      return
    }
    let peer = try await SessionSockets.withConnection(endpoint: endpoint) { channel in
      try channel.writeFrame(JSONEncoder().encode(expected))
      return try JSONDecoder().decode(SessionHandshake.self, from: channel.readFrame())
    }
    try expected.validate(peer: peer)
    try await server.value
    #expect(!FileManager.default.fileExists(atPath: endpoint.socket.path))
  }
}

@Test
func listenerRefusesExistingFileWithoutUnlinkingIt() async throws {
  try await withEndpointFixture { endpoint in
    let marker = Data("untouched".utf8)
    try marker.write(to: endpoint.socket)
    await #expect(throws: SocketError.system(operation: "bind", code: EADDRINUSE)) {
      _ = try await SessionSockets.withListener(endpoint: endpoint) { _ in
        Issue.record("Unexpected listener")
      }
    }
    let actual = try Data(contentsOf: endpoint.socket)
    #expect(actual == marker)
  }
}

@Test
func listenerCleanupRefusesAReplacedEndpoint() async throws {
  try await withEndpointFixture { endpoint in
    let replacement = Data("replacement".utf8)
    await #expect(throws: SocketError.endpointChanged) {
      try await SessionSockets.withListener(endpoint: endpoint) { _ in
        try FileManager.default.removeItem(at: endpoint.socket)
        try replacement.write(to: endpoint.socket)
      }
    }
    let actual = try Data(contentsOf: endpoint.socket)
    #expect(actual == replacement)
  }
}

@Test
func competingListenerCannotReplaceActiveEndpoint() async throws {
  try await withEndpointFixture { endpoint in
    let ready = AsyncStream<Void>.makeStream()
    let server = Task {
      defer { ready.continuation.finish() }
      try await SessionSockets.withListener(endpoint: endpoint) { listener in
        ready.continuation.yield(())
        _ = try listener.withClient { _ in Issue.record("Unexpected client") }
      }
    }
    defer { server.cancel() }
    var events = ready.stream.makeAsyncIterator()
    guard await events.next() != nil else {
      try await server.value
      Issue.record("Listener ended before becoming ready")
      return
    }
    await #expect(throws: SocketError.system(operation: "bind", code: EADDRINUSE)) {
      _ = try await SessionSockets.withListener(endpoint: endpoint) { _ in
        Issue.record("Competing listener bound")
      }
    }
    server.cancel()
    await #expect(throws: CancellationError.self) { try await server.value }
    #expect(!FileManager.default.fileExists(atPath: endpoint.socket.path))
  }
}

@Test
func connectionRejectsRegularFileEndpoint() async throws {
  try await withEndpointFixture { endpoint in
    try Data("not a socket".utf8).write(to: endpoint.socket)
    await #expect(throws: SocketError.unsafeEndpoint) {
      _ = try await SessionSockets.withConnection(endpoint: endpoint) { _ in
        Issue.record("Connected to a regular file")
      }
    }
  }
}
