package enum NavigationOperation: String, Encodable, Sendable {
  case definition, hover, symbols, status
}

package enum ResultCoverage: String, Encodable, Sendable {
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

package enum CommandFailureCode: String, Encodable, Sendable {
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

package struct FailureReason: Encodable, Sendable {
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
