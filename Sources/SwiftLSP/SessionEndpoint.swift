import CryptoKit
import Darwin
import Foundation
import SwiftLSPCore

enum SessionEndpointError: Error, Equatable {
  case invalidDirectory
  case socketPathTooLong
  case unsafeDirectory
  case filesystem(operation: String, code: Int32)
}

struct SessionEndpoint: Sendable {
  let directory: URL
  let socket: URL

  init(directory: URL, identity: SessionIdentity) throws {
    guard directory.isFileURL, !directory.path.utf8.contains(0) else {
      throw SessionEndpointError.invalidDirectory
    }
    self.directory = directory.standardizedFileURL
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    let digest = SHA256.hash(data: try encoder.encode(identity))
    // A 128-bit prefix keeps the address short. Workers must still verify the full identity.
    let addressBytes = 16
    let name = digest.prefix(addressBytes).map { String(format: "%02x", $0) }.joined()
    self.socket = self.directory.appendingPathComponent(name + ".sock")
    let maximumPathBytes = MemoryLayout.size(ofValue: sockaddr_un().sun_path)
    guard socket.path.utf8.count < maximumPathBytes else {
      throw SessionEndpointError.socketPathTooLong
    }
  }

  static func defaultRuntimeDirectory() -> URL {
    URL(fileURLWithPath: "/private/tmp/swift-lsp-\(getuid())", isDirectory: true)
  }

  func prepareDirectory() throws {
    if mkdir(directory.path, mode_t(0o700)) != 0, errno != EEXIST {
      throw SessionEndpointError.filesystem(operation: "mkdir", code: errno)
    }
    var status = stat()
    guard lstat(directory.path, &status) == 0 else {
      throw SessionEndpointError.filesystem(operation: "lstat", code: errno)
    }
    guard status.st_mode & mode_t(S_IFMT) == mode_t(S_IFDIR),
      status.st_uid == getuid(), status.st_mode & mode_t(0o777) == mode_t(0o700)
    else {
      throw SessionEndpointError.unsafeDirectory
    }
  }

  /// Unlinks a verified user-owned stale socket file. Must only be called under acquisition lock
  /// after confirming no live worker is listening.
  func removeStaleSocketIfPresent() throws {
    var node = stat()
    if lstat(socket.path, &node) != 0 {
      if errno == ENOENT { return }
      throw SessionEndpointError.filesystem(operation: "lstat", code: errno)
    }
    guard node.st_mode & mode_t(S_IFMT) == mode_t(S_IFSOCK),
      node.st_uid == getuid(), node.st_mode & mode_t(0o777) == mode_t(0o600)
    else {
      throw SocketError.unsafeEndpoint
    }
    if unlink(socket.path) != 0, errno != ENOENT {
      throw SessionEndpointError.filesystem(operation: "unlink", code: errno)
    }
  }
}
