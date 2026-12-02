import ArgumentParser
import Foundation
import SwiftLSPCore

/// Output format for CLI command results.
enum OutputFormat: String, ExpressibleByArgument, Sendable {
  case json
  case readable
}

/// Shared session and output options for public CLI subcommands.
struct SessionOptions: ParsableArguments {
  private static let maximumIdleSeconds = 86_400

  @Option(help: "Output format (json or readable).")
  var format: OutputFormat = .json

  @Option(help: "Override the runtime socket directory.")
  var runtimeDirectory: String?

  @Option(help: "Worker idle lifetime in seconds.")
  var idleSeconds: Int = Int(WorkspaceWorker.defaultIdleTimeout.components.seconds)

  /// Validates and returns the runtime socket directory URL.
  func resolvedRuntimeDirectory() throws -> URL {
    guard let runtimeDirectory else { return SessionEndpoint.defaultRuntimeDirectory() }
    guard runtimeDirectory.hasPrefix("/"), !runtimeDirectory.utf8.contains(0) else {
      throw ValidationError("Runtime directory must be an absolute path without NUL bytes")
    }
    return URL(fileURLWithPath: runtimeDirectory, isDirectory: true)
  }

  /// Validates and returns the worker idle timeout duration.
  func resolvedIdleTimeout() throws -> Duration {
    guard (0...Self.maximumIdleSeconds).contains(idleSeconds) else {
      throw ValidationError("Idle lifetime must be between zero and one day")
    }
    return .seconds(idleSeconds)
  }
}

/// Workspace and harness options for workspace-scoped subcommands.
struct WorkspaceArguments: ParsableArguments {
  @Option(help: "Absolute path to the Swift workspace root.")
  var workspace: String

  @Option(help: "Calling harness identifier (codex or antigravity).")
  var harness: String
}

/// Shared execution, error mapping, and output formatting helpers for CLI subcommands.
enum CLIOutput {
  /// Runs a CLI subcommand body, emitting formatted errors and exiting with `CommandExit` on failure.
  static func execute(
    operation: NavigationOperation,
    format: OutputFormat,
    body: () async throws -> Void
  ) async throws {
    do {
      try await body()
    } catch let exitCode as ExitCode {
      throw exitCode
    } catch let cleanExit as CleanExit {
      throw cleanExit
    } catch {
      let failure = commandFailure(for: error, operation: operation)
      switch format {
      case .json:
        try emitJSON(failure)
      case .readable:
        let line = "error [\(failure.error.code.rawValue)]: \(failure.error.message)\n"
        try FileHandle.standardError.write(contentsOf: Data(line.utf8))
      }
      throw ExitCode(failure.error.code.exitStatus.rawValue)
    }
  }

  /// Maps an error into a `CommandFailure` for the given operation.
  static func commandFailure(for error: Error, operation: NavigationOperation) -> CommandFailure {
    if let failure = error as? CommandFailure {
      return failure
    }
    let reason: FailureReason
    switch error {
    case let validation as ValidationError:
      reason = FailureReason(code: .invalidInput, message: validation.message)
    case let position as PositionError:
      reason = FailureReason(code: .invalidInput, message: String(describing: position))
    case let endpoint as SessionEndpointError:
      switch endpoint {
      case .invalidDirectory, .socketPathTooLong:
        reason = FailureReason(code: .invalidInput, message: String(describing: endpoint))
      case .unsafeDirectory, .filesystem:
        reason = FailureReason(code: .sessionUnavailable, message: String(describing: endpoint))
      }
    case is SessionClientError, is SocketError, is SessionAcquisitionError,
      is SourceKitToolchainError, is ClientExecutableError:
      reason = FailureReason(code: .sessionUnavailable, message: String(describing: error))
    case is CancellationError:
      reason = FailureReason(code: .cancelled, message: "Operation cancelled")
    default:
      reason = FailureReason(code: .serverFailure, message: String(describing: error))
    }
    return CommandFailure(operation: operation, error: reason)
  }

  /// Extracts a `WorkerResult` from a `WorkerReply` or throws a mapped `CommandFailure`.
  static func requireResult(
    from reply: WorkerReply,
    operation: NavigationOperation
  ) throws -> WorkerResult {
    if let workerError = reply.error {
      let code: CommandFailureCode =
        switch workerError {
        case .invalidRequest: .invalidInput
        case .incompatible, .readinessRequired: .sessionUnavailable
        case .unsupported: .unsupported
        case .serverFailure: .serverFailure
        }
      throw CommandFailure(
        operation: operation,
        error: FailureReason(code: code, message: reply.message ?? "Worker request failed"))
    }
    guard let result = reply.result else {
      throw CommandFailure(
        operation: operation,
        error: FailureReason(
          code: .serverFailure, message: reply.message ?? "Worker returned no result"))
    }
    return result
  }

  /// Formats a `DefinitionPayload` for human-readable output.
  static func formatReadable(_ payload: DefinitionPayload) -> String {
    guard !payload.locations.isEmpty else { return "No definitions found." }
    return payload.locations.map { location in
      "\(location.file):\(location.range.start.line):\(location.range.start.column)"
    }.joined(separator: "\n")
  }

  /// Formats a `HoverPayload` for human-readable output.
  static func formatReadable(_ payload: HoverPayload) -> String {
    guard let contents = payload.contents, !contents.isEmpty else {
      return "No hover information."
    }
    return contents
  }

  /// Formats a `SymbolsPayload` for human-readable output.
  static func formatReadable(_ payload: SymbolsPayload) -> String {
    guard !payload.symbols.isEmpty else { return "No symbols found in \(payload.file)." }
    var lines: [String] = []
    appendSymbols(payload.symbols, depth: 0, to: &lines)
    return lines.joined(separator: "\n")
  }

  /// Formats a `StatusPayload` for human-readable output.
  static func formatReadable(_ payload: StatusPayload) -> String {
    var lines = [
      "phase: \(payload.phase.rawValue)",
      "workspace: \(payload.identity.canonicalWorkspace)",
      "harness: \(payload.identity.harness.rawValue)",
    ]
    if let workerPID = payload.workerPID {
      lines.append("workerPID: \(workerPID)")
    }
    if let sourceKitPID = payload.sourceKitPID {
      lines.append("sourceKitPID: \(sourceKitPID)")
    }
    return lines.joined(separator: "\n")
  }

  /// Converts an optional `WorkerStatus` into a public `StatusPayload`.
  static func statusPayload(
    from workerStatus: WorkerStatus?,
    identity: SessionIdentity,
    defaultPhase: SessionPhase = .stopped
  ) -> StatusPayload {
    guard let workerStatus else {
      return StatusPayload(identity: identity, phase: defaultPhase)
    }
    let phase: SessionPhase =
      switch workerStatus.phase {
      case .ready: .ready
      case .stopping: .stopping
      }
    return StatusPayload(
      identity: workerStatus.handshake.identity,
      clientVersion: workerStatus.handshake.clientVersion,
      sourceKit: workerStatus.handshake.sourceKit,
      workerPID: workerStatus.workerPID,
      sourceKitPID: workerStatus.sourceKitPID,
      phase: phase,
      readiness: workerStatus.readiness)
  }

  /// Writes a JSON-encoded `CommandSuccess` payload or readable text to stdout.
  static func emitSuccess<Payload: Encodable & Sendable>(
    operation: NavigationOperation,
    coverage: ResultCoverage = .complete,
    data: Payload,
    format: OutputFormat,
    readable: (Payload) -> String
  ) throws {
    switch format {
    case .json:
      try emitJSON(CommandSuccess(operation: operation, coverage: coverage, data: data))
    case .readable:
      let text = readable(data)
      var bytes = Data(text.utf8)
      if !text.hasSuffix("\n") {
        bytes.append(contentsOf: "\n".utf8)
      }
      try FileHandle.standardOutput.write(contentsOf: bytes)
    }
  }

  /// Builds a `SessionClient` for the given identity and options.
  static func makeSessionClient(
    identity: SessionIdentity,
    options: SessionOptions
  ) async throws -> SessionClient {
    let endpoint = try SessionEndpoint(
      directory: try options.resolvedRuntimeDirectory(), identity: identity)
    let executable = try ClientExecutable.current()
    let handshake = SessionHandshake(
      identity: identity,
      clientVersion: executable.signature,
      sourceKit: try await SourceKitToolchain.resolve())
    return SessionClient(
      endpoint: endpoint, handshake: handshake, idleTimeout: try options.resolvedIdleTimeout())
  }

  private static func appendSymbols(
    _ items: [DocumentSymbolItem],
    depth: Int,
    to lines: inout [String]
  ) {
    let indent = String(repeating: "  ", count: depth)
    for item in items {
      let start = item.selectionRange.start
      lines.append("\(indent)\(item.name) (\(item.kind)) \(start.line):\(start.column)")
      if !item.children.isEmpty {
        appendSymbols(item.children, depth: depth + 1, to: &lines)
      }
    }
  }

  private static func emitJSON<Value: Encodable>(_ value: Value) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
    var data = try encoder.encode(value)
    data.append(contentsOf: "\n".utf8)
    try FileHandle.standardOutput.write(contentsOf: data)
  }
}
