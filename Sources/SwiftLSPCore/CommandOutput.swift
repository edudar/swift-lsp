package enum NavigationOperation: String, Codable, Sendable {
  case definition, hover, symbols, status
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

  package init(
    identity: SessionIdentity, clientVersion: String? = nil, sourceKit: SourceKitIdentity? = nil,
    workerPID: Int32? = nil, sourceKitPID: Int32? = nil, phase: SessionPhase
  ) {
    self.identity = identity
    self.clientVersion = clientVersion
    self.sourceKit = sourceKit
    self.workerPID = workerPID
    self.sourceKitPID = sourceKitPID
    self.phase = phase
  }
}
