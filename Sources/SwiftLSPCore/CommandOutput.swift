package enum NavigationOperation: String, Codable, Sendable {
  case definition, hover, symbols, references, implementations
  case workspaceSymbols = "workspace-symbols"
  case status
}

/// Named bounds for indexed navigation queries.
package enum ResultLimits {
  package static let defaultLimit = 200
  package static let maximumLimit = 1000

  /// Clamps a requested limit into `0...maximumLimit`.
  package static func clamp(_ limit: Int) -> Int {
    max(0, min(limit, maximumLimit))
  }
}

package enum ResultCoverage: String, Codable, Sendable {
  case complete, incomplete, truncated
}

package enum CommandExit: Int32, Sendable {
  case success = 0
  case invalidInput = 2
  case sessionUnavailable = 3
  case serverFailure = 4
  case unsupported = 5
  case cancelled = 130
}

package enum CommandFailureCode: String, Codable, Sendable {
  case invalidInput = "invalid_input"
  case sessionUnavailable = "session_unavailable"
  case serverFailure = "server_failure"
  case unsupported
  case cancelled

  package var exitStatus: CommandExit {
    switch self {
    case .invalidInput: .invalidInput
    case .sessionUnavailable: .sessionUnavailable
    case .serverFailure: .serverFailure
    case .unsupported: .unsupported
    case .cancelled: .cancelled
    }
  }
}

/// The payload is operation-specific; positions use the declared public coordinate convention.
package struct CommandSuccess<Payload: Encodable & Sendable>: Encodable, Sendable {
  private let schemaVersion = 1
  private let coordinateBase = 1
  private let positionEncoding = "unicode-scalar"
  package let operation: NavigationOperation
  package let coverage: ResultCoverage
  package let data: Payload

  package init(operation: NavigationOperation, coverage: ResultCoverage, data: Payload) {
    self.operation = operation
    self.coverage = coverage
    self.data = data
  }
}

package struct FailureReason: Codable, Equatable, Sendable {
  package let code: CommandFailureCode
  package let message: String

  package init(code: CommandFailureCode, message: String) {
    self.code = code
    self.message = message
  }
}

package struct CommandFailure: Error, Encodable, Sendable {
  private let schemaVersion = 1
  package let operation: NavigationOperation
  package let error: FailureReason

  package init(operation: NavigationOperation, error: FailureReason) {
    self.operation = operation
    self.error = error
  }
}

package struct DefinitionLocation: Codable, Equatable, Sendable {
  package let file: String
  package let range: SourceRange

  package init(file: String, range: SourceRange) {
    self.file = file
    self.range = range
  }
}

package struct DefinitionPayload: Codable, Equatable, Sendable {
  package let locations: [DefinitionLocation]

  package init(locations: [DefinitionLocation]) {
    self.locations = locations
  }
}

package enum HoverFormat: String, Codable, Equatable, Sendable {
  case markdown
  case plaintext
}

package struct HoverPayload: Codable, Equatable, Sendable {
  package let contents: String?
  package let format: HoverFormat?
  package let range: SourceRange?

  package init(contents: String?, format: HoverFormat? = nil, range: SourceRange? = nil) {
    self.contents = contents
    self.format = format
    self.range = range
  }
}

package struct DocumentSymbolItem: Codable, Equatable, Sendable {
  package let name: String
  package let kind: String
  package let detail: String?
  package let range: SourceRange
  package let selectionRange: SourceRange
  package let children: [DocumentSymbolItem]

  package init(
    name: String, kind: String, detail: String? = nil,
    range: SourceRange, selectionRange: SourceRange, children: [DocumentSymbolItem] = []
  ) {
    self.name = name
    self.kind = kind
    self.detail = detail
    self.range = range
    self.selectionRange = selectionRange
    self.children = children
  }
}

package struct SymbolsPayload: Codable, Equatable, Sendable {
  package let file: String
  package let symbols: [DocumentSymbolItem]

  package init(file: String, symbols: [DocumentSymbolItem]) {
    self.file = file
    self.symbols = symbols
  }
}

package struct ReferencesPayload: Codable, Equatable, Sendable {
  package let locations: [DefinitionLocation]

  package init(locations: [DefinitionLocation]) {
    self.locations = locations
  }
}

package struct ImplementationsPayload: Codable, Equatable, Sendable {
  package let locations: [DefinitionLocation]

  package init(locations: [DefinitionLocation]) {
    self.locations = locations
  }
}

package struct WorkspaceSymbolItem: Codable, Equatable, Sendable {
  package let name: String
  package let kind: String
  package let containerName: String?
  package let file: String
  package let range: SourceRange?

  package init(
    name: String, kind: String, containerName: String? = nil,
    file: String, range: SourceRange? = nil
  ) {
    self.name = name
    self.kind = kind
    self.containerName = containerName
    self.file = file
    self.range = range
  }
}

package struct WorkspaceSymbolsPayload: Codable, Equatable, Sendable {
  package let query: String
  package let symbols: [WorkspaceSymbolItem]

  package init(query: String, symbols: [WorkspaceSymbolItem]) {
    self.query = query
    self.symbols = symbols
  }
}

package enum IndexState: String, Codable, Equatable, Sendable {
  case idle
  case indexing
  case unknown
}

package struct IndexedCapabilities: Codable, Equatable, Sendable {
  package let references: Bool
  package let implementations: Bool
  package let workspaceSymbols: Bool

  package init(
    references: Bool = false,
    implementations: Bool = false,
    workspaceSymbols: Bool = false
  ) {
    self.references = references
    self.implementations = implementations
    self.workspaceSymbols = workspaceSymbols
  }

  /// Returns whether the server advertised support for `operation`.
  package func supports(_ operation: NavigationOperation) -> Bool {
    switch operation {
    case .definition, .hover, .symbols, .status:
      true
    case .references:
      references
    case .implementations:
      implementations
    case .workspaceSymbols:
      workspaceSymbols
    }
  }
}

package struct IndexReadiness: Codable, Equatable, Sendable {
  package let state: IndexState
  package let activeTasks: [String]
  package let capabilities: IndexedCapabilities

  package init(
    state: IndexState = .unknown,
    activeTasks: [String] = [],
    capabilities: IndexedCapabilities = IndexedCapabilities()
  ) {
    self.state = state
    self.activeTasks = activeTasks
    self.capabilities = capabilities
  }
}

package enum SessionPhase: String, Codable, Equatable, Sendable {
  case ready
  case stopping
  case stopped
}

package struct StatusPayload: Codable, Equatable, Sendable {
  package let identity: SessionIdentity
  package let clientVersion: String?
  package let sourceKit: SourceKitIdentity?
  package let workerPID: Int32?
  package let sourceKitPID: Int32?
  package let phase: SessionPhase
  package let readiness: IndexReadiness?

  package init(
    identity: SessionIdentity, clientVersion: String? = nil, sourceKit: SourceKitIdentity? = nil,
    workerPID: Int32? = nil, sourceKitPID: Int32? = nil, phase: SessionPhase,
    readiness: IndexReadiness? = nil
  ) {
    self.identity = identity
    self.clientVersion = clientVersion
    self.sourceKit = sourceKit
    self.workerPID = workerPID
    self.sourceKitPID = sourceKitPID
    self.phase = phase
    self.readiness = readiness
  }
}
