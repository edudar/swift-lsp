import Darwin
import Foundation
import SwiftLSPCore
import Testing

@testable import SwiftLSP

private func runtimeDirectory() -> URL {
  URL(fileURLWithPath: "/private/tmp").appendingPathComponent("slsp-\(UUID().uuidString)")
}

private func removeFixture(_ path: URL) {
  do { try FileManager.default.removeItem(at: path) } catch { Issue.record(error) }
}

private func endpoint(_ root: URL, harness: Harness = .codex) throws -> SessionEndpoint {
  try SessionEndpoint(
    directory: root,
    identity: SessionIdentity(canonicalWorkspace: "/workspace/package", harness: harness)
  )
}

@Test
func stableEndpointDoesNotUseRandomizedSwiftHashing() throws {
  let first = try endpoint(runtimeDirectory())
  let second = try endpoint(runtimeDirectory())
  #expect(first.socket.lastPathComponent == "672e35f90dc9773acf07db3eadd4fb40.sock")
  #expect(first.socket.lastPathComponent == second.socket.lastPathComponent)
}

@Test
func harnessesHaveDifferentSocketNames() throws {
  let root = runtimeDirectory()
  #expect(try endpoint(root).socket != endpoint(root, harness: .antigravity).socket)
}

@Test
func endpointCreatesPrivateDirectoryAndCanPrepareAgain() throws {
  let root = runtimeDirectory()
  defer { removeFixture(root) }
  let address = try endpoint(root)
  try address.prepareDirectory()
  try address.prepareDirectory()
  let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
  let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
  #expect(permissions.intValue == 0o700)
}

@Test
func endpointRefusesExistingPublicDirectoryWithoutChangingIt() throws {
  let root = runtimeDirectory()
  try FileManager.default.createDirectory(
    at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o755]
  )
  defer { removeFixture(root) }
  let address = try endpoint(root)
  #expect(throws: SessionEndpointError.unsafeDirectory) { try address.prepareDirectory() }
  let attributes = try FileManager.default.attributesOfItem(atPath: root.path)
  #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o755)
}

@Test
func endpointRefusesDirectorySymlink() throws {
  let root = runtimeDirectory()
  let target = runtimeDirectory()
  try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
  defer { removeFixture(target) }
  try FileManager.default.createSymbolicLink(at: root, withDestinationURL: target)
  defer { removeFixture(root) }
  let address = try endpoint(root)
  #expect(throws: SessionEndpointError.unsafeDirectory) { try address.prepareDirectory() }
}

@Test
func endpointRejectsAnAddressLongerThanTheUnixSocketField() {
  let maximum = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
  let root = URL(fileURLWithPath: "/private/tmp/" + String(repeating: "x", count: maximum))
  #expect(throws: SessionEndpointError.socketPathTooLong) { try endpoint(root) }
}

@Test
func workspacesHaveDifferentSocketNames() throws {
  let root = runtimeDirectory()
  let other = try SessionEndpoint(
    directory: root,
    identity: SessionIdentity(canonicalWorkspace: "/workspace/other", harness: .codex)
  )
  #expect(try endpoint(root).socket != other.socket)
}

@Test
func endpointRejectsNonFileDirectoryURLs() throws {
  let root = try #require(URL(string: "https://example.invalid/runtime"))
  #expect(throws: SessionEndpointError.invalidDirectory) { try endpoint(root) }
}

@Test
func defaultRuntimeDirectoryFitsUnixSocketLimitAndPreparesPrivately() throws {
  let directory = SessionEndpoint.defaultRuntimeDirectory()
  let address = try endpoint(directory)
  let maximumPathBytes = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
  #expect(address.socket.path.utf8.count < maximumPathBytes)
  try address.prepareDirectory()
  let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
  let permissions = try #require(attributes[.posixPermissions] as? NSNumber)
  #expect(permissions.intValue == 0o700)
}

@Test
func removeStaleSocketRemovesVerifiedSocketAndRejectsRegularFile() throws {
  let root = runtimeDirectory()
  defer { removeFixture(root) }
  let address = try endpoint(root)
  try address.prepareDirectory()

  let marker = Data("untouched".utf8)
  try marker.write(to: address.socket)
  #expect(throws: SocketError.unsafeEndpoint) { try address.removeStaleSocketIfPresent() }
  #expect(try Data(contentsOf: address.socket) == marker)
  try FileManager.default.removeItem(at: address.socket)

  let descriptor = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
  try #require(descriptor >= 0)
  defer { close(descriptor) }
  var sockAddress = sockaddr_un()
  sockAddress.sun_len = UInt8(MemoryLayout.size(ofValue: sockAddress))
  sockAddress.sun_family = sa_family_t(AF_UNIX)
  withUnsafeMutableBytes(of: &sockAddress.sun_path) {
    $0.copyBytes(from: Array(address.socket.path.utf8) + [0])
  }
  let length = socklen_t(MemoryLayout.size(ofValue: sockAddress))
  let bound = withUnsafePointer(to: &sockAddress) {
    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
      Darwin.bind(descriptor, $0, length)
    }
  }
  try #require(bound == 0)
  try #require(fchmodat(AT_FDCWD, address.socket.path, mode_t(0o600), AT_SYMLINK_NOFOLLOW) == 0)
  close(descriptor)

  try address.removeStaleSocketIfPresent()
  #expect(!FileManager.default.fileExists(atPath: address.socket.path))
}
