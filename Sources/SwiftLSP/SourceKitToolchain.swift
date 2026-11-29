import CryptoKit
import Foundation
import Subprocess
import SwiftLSPCore

enum SourceKitToolchainError: Error {
  case timedOut
  case commandFailed(String, String)
  case invalidOutput
}

enum SourceKitToolchain {
  /// Resolves the invoking environment's selected Xcode and hashes the server off actors.
  @concurrent static func resolve() async throws -> SourceKitIdentity {
    let directory = try await command("/usr/bin/xcode-select", arguments: ["-p"])
    let executable = try await command("/usr/bin/xcrun", arguments: ["--find", "sourcekit-lsp"])
    guard directory.hasPrefix("/"), executable.hasPrefix("/"),
      !directory.contains("\0"), !executable.contains("\0")
    else { throw SourceKitToolchainError.invalidOutput }
    let developer = URL(fileURLWithPath: directory).resolvingSymlinksInPath()
    let server = URL(fileURLWithPath: executable).resolvingSymlinksInPath()
    let xcodeVersion = try await command("/usr/bin/xcodebuild", arguments: ["-version"])
    let swiftVersion = try await command("/usr/bin/xcrun", arguments: ["swift", "--version"])
    let metadata = try JSONEncoder().encode([xcodeVersion, swiftVersion])
    return SourceKitIdentity(
      developerDirectory: developer.path, executable: server.path,
      fingerprint: try fingerprint(executable: server, metadata: metadata))
  }

  /// Hashes metadata and executable bytes using bounded reads at the filesystem boundary.
  static func fingerprint(executable: URL, metadata: Data) throws -> String {
    let file = try FileHandle(forReadingFrom: executable)
    let result = Result {
      var digest = SHA256()
      digest.update(data: Data("\(metadata.count):".utf8))
      digest.update(data: metadata)
      let readSize = 64 * 1024
      while let bytes = try file.read(upToCount: readSize), !bytes.isEmpty {
        try Task.checkCancellation()
        digest.update(data: bytes)
      }
      return "sha256:" + digest.finalize().map { String(format: "%02x", $0) }.joined()
    }
    try file.close()
    return try result.get()
  }

  private static func command(_ executable: String, arguments: Arguments) async throws -> String {
    try await withThrowingTaskGroup(of: String.self) { group in
      group.addTask {
        let outputLimit = 16 * 1024
        let result = try await Subprocess.run(
          .path(.init(executable)), arguments: arguments,
          output: .string(limit: outputLimit), error: .string(limit: outputLimit))
        guard result.terminationStatus == .exited(0) else {
          throw SourceKitToolchainError.commandFailed(executable, result.standardError)
        }
        let text = result.standardOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw SourceKitToolchainError.invalidOutput }
        return text
      }
      group.addTask {
        let deadline: Duration = .seconds(30)
        try await Task.sleep(for: deadline)
        throw SourceKitToolchainError.timedOut
      }
      defer { group.cancelAll() }
      guard let result = try await group.next() else { throw SourceKitToolchainError.invalidOutput }
      return result
    }
  }

}
