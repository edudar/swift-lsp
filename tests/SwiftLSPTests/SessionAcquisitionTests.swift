import Darwin
import Foundation
import SwiftLSPCore
import Testing

@testable import SwiftLSP

private func acquisitionEndpoint(harness: Harness = .codex, directory: URL) throws
  -> SessionEndpoint
{
  try SessionEndpoint(
    directory: directory,
    identity: SessionIdentity(canonicalWorkspace: "/workspace/package", harness: harness)
  )
}

private func withAcquisitionFixture(_ operation: (URL) throws -> Void) throws {
  let directory = URL(fileURLWithPath: "/private/tmp/slsp-\(UUID().uuidString)")
  defer {
    do { try FileManager.default.removeItem(at: directory) } catch { Issue.record(error) }
  }
  try operation(directory)
}

@Test
func concurrentAcquisitionIsRejectedAndLockIsReusable() throws {
  try withAcquisitionFixture { directory in
    let first = try acquisitionEndpoint(directory: directory)
    let second = try acquisitionEndpoint(directory: directory)
    try first.withAcquisitionLock {
      #expect(throws: SessionAcquisitionError.inProgress) {
        try second.withAcquisitionLock { Issue.record("Contending startup ran") }
      }
    }
    let value = try second.withAcquisitionLock { "acquired" }
    #expect(value == "acquired")
  }
}

@Test
func throwingStartupReleasesAcquisitionLock() throws {
  enum StartupFailure: Error { case rejected }
  try withAcquisitionFixture { directory in
    let endpoint = try acquisitionEndpoint(directory: directory)
    #expect(throws: StartupFailure.rejected) {
      try endpoint.withAcquisitionLock { throw StartupFailure.rejected }
    }
    try endpoint.withAcquisitionLock {}
  }
}

@Test
func differentHarnessesAcquireIndependently() throws {
  try withAcquisitionFixture { directory in
    let codex = try acquisitionEndpoint(directory: directory)
    let antigravity = try acquisitionEndpoint(harness: .antigravity, directory: directory)
    try codex.withAcquisitionLock {
      try antigravity.withAcquisitionLock {}
    }
  }
}

@Test
func acquisitionRefusesSymlinkLockWithoutChangingTarget() throws {
  try withAcquisitionFixture { directory in
    let endpoint = try acquisitionEndpoint(directory: directory)
    try endpoint.prepareDirectory()
    let target = directory.appendingPathComponent("target")
    try Data("untouched".utf8).write(to: target)
    let lock = endpoint.socket.deletingPathExtension().appendingPathExtension("lock")
    try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: target)
    #expect(throws: (any Error).self) {
      try endpoint.withAcquisitionLock { Issue.record("Unsafe startup ran") }
    }
    #expect(try String(contentsOf: target, encoding: .utf8) == "untouched")
  }
}

@Test
func acquisitionRefusesPublicLockFile() throws {
  try withAcquisitionFixture { directory in
    let endpoint = try acquisitionEndpoint(directory: directory)
    try endpoint.prepareDirectory()
    let lock = endpoint.socket.deletingPathExtension().appendingPathExtension("lock")
    try Data().write(to: lock)
    try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: lock.path)
    #expect(throws: SessionAcquisitionError.unsafeLock) {
      try endpoint.withAcquisitionLock { Issue.record("Unsafe startup ran") }
    }
  }
}

@Test
func acquisitionRefusesHardLinkedLockFile() throws {
  try withAcquisitionFixture { directory in
    let endpoint = try acquisitionEndpoint(directory: directory)
    try endpoint.prepareDirectory()
    let target = directory.appendingPathComponent("target")
    try Data().write(to: target)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: target.path)
    let lock = endpoint.socket.deletingPathExtension().appendingPathExtension("lock")
    try FileManager.default.linkItem(at: target, to: lock)
    #expect(throws: SessionAcquisitionError.unsafeLock) {
      try endpoint.withAcquisitionLock { Issue.record("Unsafe startup ran") }
    }
  }
}

@Test
func acquisitionRefusesFIFOLockWithoutBlocking() throws {
  try withAcquisitionFixture { directory in
    let endpoint = try acquisitionEndpoint(directory: directory)
    try endpoint.prepareDirectory()
    let lock = endpoint.socket.deletingPathExtension().appendingPathExtension("lock")
    try #require(mkfifo(lock.path, mode_t(0o600)) == 0)
    #expect(throws: SessionAcquisitionError.unsafeLock) {
      try endpoint.withAcquisitionLock { Issue.record("Unsafe startup ran") }
    }
  }
}
