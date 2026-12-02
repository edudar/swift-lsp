import SwiftLSPCore

enum WorkerOperation: String, Codable, Sendable {
  case status, stop, definition, hover, symbols, references, implementations, workspaceSymbols
}

enum WorkerPhase: String, Codable, Sendable { case ready, stopping }

enum WorkerFailure: String, Codable, Sendable {
  case incompatible, invalidRequest, serverFailure
}

/// File and optional one-based position parameters for document-scoped worker queries.
struct WorkerDocumentQuery: Codable, Equatable, Sendable {
  let file: String
  let position: SourcePosition?

  init(file: String, position: SourcePosition? = nil) {
    self.file = file
    self.position = position
  }
}

struct WorkerRequest: Codable, Sendable {
  let handshake: SessionHandshake
  let operation: WorkerOperation
  let query: WorkerDocumentQuery?

  init(
    handshake: SessionHandshake, operation: WorkerOperation,
    query: WorkerDocumentQuery? = nil
  ) {
    self.handshake = handshake
    self.operation = operation
    self.query = query
  }
}

struct WorkerStatus: Codable, Sendable {
  let handshake: SessionHandshake
  let workerPID: Int32
  let sourceKitPID: Int32
  let phase: WorkerPhase
  let readiness: IndexReadiness?

  init(
    handshake: SessionHandshake, workerPID: Int32, sourceKitPID: Int32,
    phase: WorkerPhase, readiness: IndexReadiness? = nil
  ) {
    self.handshake = handshake
    self.workerPID = workerPID
    self.sourceKitPID = sourceKitPID
    self.phase = phase
    self.readiness = readiness
  }
}

/// Normalized navigation response returned by a worker query.
enum WorkerResult: Codable, Equatable, Sendable {
  case definition(DefinitionPayload)
  case hover(HoverPayload)
  case symbols(SymbolsPayload)
  case references(ReferencesPayload)
  case implementations(ImplementationsPayload)
  case workspaceSymbols(WorkspaceSymbolsPayload)
}

struct WorkerReply: Codable, Sendable {
  let status: WorkerStatus
  let result: WorkerResult?
  let error: WorkerFailure?
  let message: String?

  init(
    status: WorkerStatus, result: WorkerResult? = nil, error: WorkerFailure? = nil,
    message: String? = nil
  ) {
    self.status = status
    self.result = result
    self.error = error
    self.message = message
  }
}
