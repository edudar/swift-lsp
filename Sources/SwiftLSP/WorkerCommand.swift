import ArgumentParser
import Darwin
import Dispatch
import Foundation
import SwiftLSPCore

struct WorkerCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(commandName: "_worker", shouldDisplay: false)
  @Option var workspace: String
  @Option var harness: String
  @Option var runtimeDirectory: String
  @Option var idleSeconds: Int

  mutating func run() async throws {
    guard workspace.hasPrefix("/"), runtimeDirectory.hasPrefix("/"),
      !workspace.utf8.contains(0), !runtimeDirectory.utf8.contains(0)
    else {
      throw ValidationError(
        "Workspace and runtime directory must be absolute paths without NUL bytes")
    }
    guard let selectedHarness = Harness(rawValue: harness) else {
      throw ValidationError("Harness must be codex or antigravity")
    }
    let maximumIdleSeconds = 86_400
    guard (0...maximumIdleSeconds).contains(idleSeconds) else {
      throw ValidationError("Idle lifetime must be between zero and one day")
    }
    let project = URL(fileURLWithPath: workspace).standardizedFileURL.resolvingSymlinksInPath()
    var directory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: project.path, isDirectory: &directory),
      directory.boolValue
    else {
      throw ValidationError("Workspace must be an existing directory")
    }
    let executable = try ClientExecutable.current()
    let handshake = SessionHandshake(
      identity: SessionIdentity(canonicalWorkspace: project.path, harness: selectedHarness),
      clientVersion: executable.signature, sourceKit: try await SourceKitToolchain.resolve())
    let worker = try WorkspaceWorker(
      runtimeDirectory: URL(fileURLWithPath: runtimeDirectory), handshake: handshake,
      idleTimeout: .seconds(idleSeconds))
    let signals = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let subscriptions = [SIGINT, SIGTERM].map { number in
      let source = DispatchSource.makeSignalSource(signal: number, queue: .global())
      source.setEventHandler { signals.continuation.yield(()) }
      source.activate()
      return (number, source, Darwin.signal(number, SIG_IGN))
    }
    defer {
      for (number, source, previous) in subscriptions {
        source.cancel()
        Darwin.signal(number, previous)
      }
      signals.continuation.finish()
    }
    do {
      try await withThrowingTaskGroup(of: Void.self) { group in
        group.addTask {
          try await worker.run { status in
            var data = try JSONEncoder().encode(status)
            data.append(contentsOf: "\n".utf8)
            try FileHandle.standardOutput.write(contentsOf: data)
          }
        }
        group.addTask {
          for await _ in signals.stream { throw CancellationError() }
        }
        defer { group.cancelAll() }
        _ = try await group.next()
      }
    } catch is CancellationError {
      throw ExitCode(130)
    }
  }
}
