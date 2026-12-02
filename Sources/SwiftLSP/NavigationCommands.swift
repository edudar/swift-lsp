import ArgumentParser
import Foundation
import SwiftLSPCore

/// Navigates to the definition of the symbol at a source position.
struct DefinitionCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "definition",
    abstract: "Resolve definition locations for a symbol at a 1-based line and column.")

  @OptionGroup var document: DocumentArguments
  @OptionGroup var options: SessionOptions

  mutating func run() async throws {
    let document = self.document
    let options = self.options
    try await CLIOutput.execute(operation: .definition, format: options.format) {
      let request = try document.documentRequest()
      let client = try await CLIOutput.makeSessionClient(
        identity: request.identity, options: options)
      let reply = try await client.send(
        operation: .definition,
        query: WorkerDocumentQuery(file: request.source.path, position: request.position))
      guard
        case .definition(let payload) = try CLIOutput.requireResult(
          from: reply, operation: .definition)
      else {
        throw CommandFailure(
          operation: .definition,
          error: FailureReason(code: .serverFailure, message: "Unexpected worker reply"))
      }
      try CLIOutput.emitSuccess(
        operation: .definition,
        data: payload,
        format: options.format,
        readable: CLIOutput.formatReadable)
    }
  }
}

/// Fetches hover documentation and type information at a source position.
struct HoverCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "hover",
    abstract: "Fetch hover information for a symbol at a 1-based line and column.")

  @OptionGroup var document: DocumentArguments
  @OptionGroup var options: SessionOptions

  mutating func run() async throws {
    let document = self.document
    let options = self.options
    try await CLIOutput.execute(operation: .hover, format: options.format) {
      let request = try document.documentRequest()
      let client = try await CLIOutput.makeSessionClient(
        identity: request.identity, options: options)
      let reply = try await client.send(
        operation: .hover,
        query: WorkerDocumentQuery(file: request.source.path, position: request.position))
      guard
        case .hover(let payload) = try CLIOutput.requireResult(
          from: reply, operation: .hover)
      else {
        throw CommandFailure(
          operation: .hover,
          error: FailureReason(code: .serverFailure, message: "Unexpected worker reply"))
      }
      try CLIOutput.emitSuccess(
        operation: .hover,
        data: payload,
        format: options.format,
        readable: CLIOutput.formatReadable)
    }
  }
}

/// Lists document symbols for a Swift source file.
struct SymbolsCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "symbols",
    abstract: "List document symbols in a Swift source file.")

  @OptionGroup var workspace: WorkspaceArguments
  @Option(help: "Path to the Swift source file inside the workspace.")
  var file: String
  @OptionGroup var options: SessionOptions

  mutating func run() async throws {
    let workspace = self.workspace
    let file = self.file
    let options = self.options
    try await CLIOutput.execute(operation: .symbols, format: options.format) {
      let identity = try WorkspaceValidation.sessionIdentity(
        workspace: workspace.workspace, harness: workspace.harness)
      let source = try WorkspaceValidation.sourceFile(
        file: file, inWorkspace: identity.canonicalWorkspace)
      let client = try await CLIOutput.makeSessionClient(identity: identity, options: options)
      let reply = try await client.send(
        operation: .symbols,
        query: WorkerDocumentQuery(file: source.path))
      guard
        case .symbols(let payload) = try CLIOutput.requireResult(
          from: reply, operation: .symbols)
      else {
        throw CommandFailure(
          operation: .symbols,
          error: FailureReason(code: .serverFailure, message: "Unexpected worker reply"))
      }
      try CLIOutput.emitSuccess(
        operation: .symbols,
        data: payload,
        format: options.format,
        readable: CLIOutput.formatReadable)
    }
  }
}

/// Reports the status of a workspace worker session without spawning one.
struct StatusCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "status",
    abstract: "Inspect the running worker session for a workspace and harness.")

  @OptionGroup var workspace: WorkspaceArguments
  @OptionGroup var options: SessionOptions

  mutating func run() async throws {
    let workspace = self.workspace
    let options = self.options
    try await CLIOutput.execute(operation: .status, format: options.format) {
      let identity = try WorkspaceValidation.sessionIdentity(
        workspace: workspace.workspace, harness: workspace.harness)
      let client = try await CLIOutput.makeSessionClient(identity: identity, options: options)
      let workerStatus = try await client.inspectStatus()
      let payload = CLIOutput.statusPayload(
        from: workerStatus, identity: identity, defaultPhase: .stopped)
      try CLIOutput.emitSuccess(
        operation: .status,
        data: payload,
        format: options.format,
        readable: CLIOutput.formatReadable)
    }
  }
}

/// Stops a running workspace worker session if present.
struct StopCommand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "stop",
    abstract: "Stop the running worker session for a workspace and harness.")

  @OptionGroup var workspace: WorkspaceArguments
  @OptionGroup var options: SessionOptions

  mutating func run() async throws {
    let workspace = self.workspace
    let options = self.options
    try await CLIOutput.execute(operation: .status, format: options.format) {
      let identity = try WorkspaceValidation.sessionIdentity(
        workspace: workspace.workspace, harness: workspace.harness)
      let client = try await CLIOutput.makeSessionClient(identity: identity, options: options)
      let workerStatus = try await client.stopSession()
      let payload = CLIOutput.statusPayload(
        from: workerStatus, identity: identity, defaultPhase: .stopped)
      try CLIOutput.emitSuccess(
        operation: .status,
        data: payload,
        format: options.format,
        readable: CLIOutput.formatReadable)
    }
  }
}
