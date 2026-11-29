import Foundation
import SwiftLSPCore
import Testing

@testable import SwiftLSP

private func withFingerprintFixture(_ operation: (URL) throws -> Void) throws {
  let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
  defer {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }
  let file = root.appendingPathComponent("server")
  try Data("abc".utf8).write(to: file)
  try operation(file)
}

@Test
func serverFingerprintHasStableWireRepresentation() throws {
  try withFingerprintFixture { file in
    let actual = try SourceKitToolchain.fingerprint(executable: file, metadata: Data())
    #expect(actual == "sha256:af933b62650d045f4df869152e91baeed9bda67fe73e026167ff1ad5b66bbf6f")
  }
}

@Test
func replacingServerOrToolchainMetadataChangesFingerprint() throws {
  try withFingerprintFixture { file in
    let original = try SourceKitToolchain.fingerprint(executable: file, metadata: Data())
    let metadataChanged = try SourceKitToolchain.fingerprint(
      executable: file, metadata: Data("new compiler".utf8))
    #expect(metadataChanged != original)
    try Data("replacement server".utf8).write(to: file)
    let executableChanged = try SourceKitToolchain.fingerprint(executable: file, metadata: Data())
    #expect(executableChanged != original)
  }
}

@Test
func fingerprintRejectsMissingExecutable() throws {
  let missing = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
  #expect(throws: (any Error).self) {
    try SourceKitToolchain.fingerprint(executable: missing, metadata: Data())
  }
}

@Test
func selectedToolchainResolvesToExecutableServer() async throws {
  let identity = try await SourceKitToolchain.resolve()
  #expect(identity.developerDirectory.hasPrefix("/"))
  #expect(identity.executable.hasPrefix("/"))
  #expect(FileManager.default.isExecutableFile(atPath: identity.executable))
  #expect(identity.fingerprint.hasPrefix("sha256:"))
}
