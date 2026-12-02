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
  @Option var idleSeconds: Int = Int(WorkspaceWorker.defaultIdleTimeout.components.seconds)

  mutating func run() async throws {
    guard runtimeDirectory.hasPrefix("/"), !runtimeDirectory.utf8.contains(0) else {
      throw ValidationError("Runtime directory must be an absolute path without NUL bytes")
    }
    let identity = try WorkspaceValidation.sessionIdentity(workspace: workspace, harness: harness)
    let maximumIdleSeconds = 86_400
    guard (0...maximumIdleSeconds).contains(idleSeconds) else {
      throw ValidationError("Idle lifetime must be between zero and one day")
    }
    let executable = try ClientExecutable.current()
    let handshake = SessionHandshake(
      identity: identity,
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
