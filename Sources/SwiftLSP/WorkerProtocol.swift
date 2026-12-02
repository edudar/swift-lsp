import SwiftLSPCore

enum WorkerOperation: String, Codable, Sendable {
  case status, stop, definition, hover, symbols, references, implementations, workspaceSymbols
}

enum WorkerPhase: String, Codable, Sendable { case ready, stopping }

enum WorkerFailure: String, Codable, Sendable {
  case incompatible, invalidRequest, serverFailure, unsupported, readinessRequired
}

/// Parameters for document-scoped and indexed worker queries.
struct WorkerDocumentQuery: Codable, Equatable, Sendable {
  let file: String?
  let position: SourcePosition?
  let query: String?
  let limit: Int?
  let includeDeclaration: Bool?
  let requireReady: Bool?

  init(
    file: String? = nil,
    position: SourcePosition? = nil,
    query: String? = nil,
    limit: Int? = nil,
    includeDeclaration: Bool? = nil,
    requireReady: Bool? = nil
  ) {
    self.file = file
    self.position = position
    self.query = query
    self.limit = limit
    self.includeDeclaration = includeDeclaration
    self.requireReady = requireReady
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
  let coverage: ResultCoverage?
  let error: WorkerFailure?
  let message: String?

  init(
    status: WorkerStatus, result: WorkerResult? = nil, coverage: ResultCoverage? = nil,
    error: WorkerFailure? = nil, message: String? = nil
  ) {
    self.status = status
    self.result = result
    self.coverage = coverage
    self.error = error
    self.message = message
  }
}
