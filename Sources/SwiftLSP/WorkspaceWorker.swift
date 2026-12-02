import ArgumentParser
import Darwin
import Foundation
import LanguageServerProtocol
import SwiftLSPCore

enum WorkerConfigurationError: Error { case invalidIdleTimeout }

struct WorkspaceWorker: Sendable {
  static let defaultIdleTimeout: Duration = .seconds(900)

  let endpoint: SessionEndpoint
  let handshake: SessionHandshake
  let idleTimeout: Duration

  init(runtimeDirectory: URL, handshake: SessionHandshake, idleTimeout: Duration) throws {
    guard idleTimeout >= .zero else { throw WorkerConfigurationError.invalidIdleTimeout }
    self.endpoint = try SessionEndpoint(directory: runtimeDirectory, identity: handshake.identity)
    self.handshake = handshake
    self.idleTimeout = idleTimeout
  }

  func run(onReady: @escaping @Sendable (WorkerStatus) throws -> Void = { _ in }) async throws {
    let workspace = URL(fileURLWithPath: handshake.identity.canonicalWorkspace)
    try await SourceKitProcess.withSession(workspace: workspace, toolchain: handshake.sourceKit) {
      session in
      let documents = DocumentStore(sink: session)
      let status = WorkerStatus(
        handshake: handshake, workerPID: getpid(), sourceKitPID: session.processIdentifier,
        phase: .ready, readiness: session.readiness())
      do {
        try await SessionSockets.withAsyncListener(endpoint: endpoint) { listener in
          try onReady(status)
          try await serveClients(
            listener: listener, status: status, session: session, documents: documents)
        }
        await documents.closeAll()
      } catch {
        await documents.closeAll()
        throw error
      }
    }
  }

  private static let maximumConcurrentClients = 32

  private static func isTransientAcceptError(operation: String, code: Int32) -> Bool {
    ["setsockopt", "getpeereid", "accept"].contains(operation)
      && [EINVAL, ECONNRESET, ENOTCONN, EPIPE, ECONNABORTED].contains(code)
  }

  private enum ClientOutcome: Sendable { case handled, rejected, stop }

  private enum WorkerEvent: Sendable {
    case accepted(SocketChannel)
    case acceptIdle
    case clientFinished(ClientOutcome)
  }

  private func serveClients(
    listener: SessionListener, status: WorkerStatus,
    session: SourceKitSession, documents: DocumentStore
  ) async throws {
    try await withThrowingTaskGroup(of: WorkerEvent.self) { group in
      let acceptCancellation = SocketCancellation()
      var activeClients = 0
      var acceptInFlight = false
      var stopping = false
      var lastActivity = ContinuousClock.now

      func scheduleAcceptIfNeeded() -> Bool {
        guard !stopping, !acceptInFlight, activeClients < Self.maximumConcurrentClients else {
          return true
        }
        let timeout: Duration
        if activeClients == 0 {
          let remaining = idleTimeout - lastActivity.duration(to: .now)
          guard remaining > .zero else { return false }
          timeout = remaining
        } else {
          timeout = idleTimeout > .zero ? idleTimeout : .seconds(1)
        }
        acceptInFlight = true
        group.addTask {
          do {
            let channel = try await listener.accept(
              timeout: timeout, cancellation: acceptCancellation)
            return .accepted(channel)
          } catch SocketError.timedOut, SocketError.unsafePeer, SocketError.peerClosed {
            return .acceptIdle
          } catch SocketError.system(let operation, let code)
            where Self.isTransientAcceptError(operation: operation, code: code)
          {
            return .acceptIdle
          } catch is CancellationError {
            try Task.checkCancellation()
            return .acceptIdle
          }
        }
        return true
      }

      guard scheduleAcceptIfNeeded() else { return }
      while let event = try await group.next() {
        try Task.checkCancellation()
        switch event {
        case .accepted(let channel):
          acceptInFlight = false
          lastActivity = .now
          activeClients += 1
          group.addTask {
            let outcome = await serve(
              channel, status: status, session: session, documents: documents)
            return .clientFinished(outcome)
          }
        case .acceptIdle:
          acceptInFlight = false
        case .clientFinished(let outcome):
          activeClients -= 1
          if outcome == .stop {
            stopping = true
            acceptCancellation.cancel()
          }
          if outcome != .rejected { lastActivity = .now }
        }
        if !scheduleAcceptIfNeeded() && activeClients == 0 && !acceptInFlight { break }
      }
    }
  }

  private func serve(
    _ channel: SocketChannel, status: WorkerStatus,
    session: SourceKitSession, documents: DocumentStore
  ) async -> ClientOutcome {
    defer { do { try channel.close() } catch {} }
    do {
      let bytes = try await channel.perform { try $0.readFrame() }
      let request: WorkerRequest
      do {
        request = try JSONDecoder().decode(WorkerRequest.self, from: bytes)
      } catch is DecodingError {
        try await reply(channel, status: status, error: .invalidRequest)
        return .rejected
      }
      do { try handshake.validate(peer: request.handshake) } catch is SessionMismatch {
        try await reply(channel, status: status, error: .incompatible)
        return .rejected
      }
      switch request.operation {
      case .stop:
        let stopping = statusSnapshot(from: status, phase: .stopping, session: session)
        try await reply(channel, status: stopping)
        return .stop
      case .status:
        try await reply(channel, status: statusSnapshot(from: status, session: session))
        return .handled
      case .definition, .hover, .symbols, .references, .implementations, .workspaceSymbols:
        return try await handleNavigation(
          channel, status: status, operation: request.operation, query: request.query,
          session: session, documents: documents)
      }
    } catch is CancellationError {
      return .rejected
    } catch SocketError.peerClosed, SocketError.invalidFrame, SocketError.timedOut {
      return .rejected
    } catch SocketError.system(_, let code) where [EPIPE, ECONNRESET, ENOTCONN].contains(code) {
      return .rejected
    } catch {
      return .rejected
    }
  }

  static func navigationOperation(for operation: WorkerOperation) -> NavigationOperation? {
    switch operation {
    case .definition: .definition
    case .hover: .hover
    case .symbols: .symbols
    case .references: .references
    case .implementations: .implementations
    case .workspaceSymbols: .workspaceSymbols
    case .status, .stop: nil
    }
  }

  static func isIndexedOperation(_ operation: WorkerOperation) -> Bool {
    switch operation {
    case .references, .implementations, .workspaceSymbols: true
    case .definition, .hover, .symbols, .status, .stop: false
    }
  }

  static func validateCapabilities(
    _ capabilities: IndexedCapabilities, for operation: WorkerOperation
  ) -> WorkerFailure? {
    guard let navOp = navigationOperation(for: operation), capabilities.supports(navOp) else {
      return .unsupported
    }
    return nil
  }

  static func evaluateReadiness(
    _ readiness: IndexReadiness, requireReady: Bool
  ) -> WorkerFailure? {
    if requireReady && readiness.state != .idle {
      return .readinessRequired
    }
    return nil
  }

  static func resolveCoverage(
    truncation: ResultCoverage,
    readinessBefore: IndexReadiness,
    readinessAfter: IndexReadiness
  ) -> ResultCoverage {
    if readinessBefore.state != .idle || readinessAfter.state != .idle {
      return .incomplete
    }
    return truncation
  }

  static func shouldSynchronizeIndex(
    for operation: WorkerOperation, readiness: IndexReadiness
  ) -> Bool {
    isIndexedOperation(operation) && readiness.state == .idle
  }

  private func statusSnapshot(
    from status: WorkerStatus, phase: WorkerPhase? = nil, session: SourceKitSession
  ) -> WorkerStatus {
    WorkerStatus(
      handshake: handshake, workerPID: status.workerPID, sourceKitPID: status.sourceKitPID,
      phase: phase ?? status.phase, readiness: session.readiness())
  }

  private func handleNavigation(
    _ channel: SocketChannel, status: WorkerStatus,
    operation: WorkerOperation, query: WorkerDocumentQuery?,
    session: SourceKitSession, documents: DocumentStore
  ) async throws -> ClientOutcome {
    let currentStatus = statusSnapshot(from: status, session: session)
    let capabilities = IndexedCapabilities(serverCapabilities: session.capabilities)
    if let failure = Self.validateCapabilities(capabilities, for: operation) {
      try await reply(
        channel, status: currentStatus, error: failure,
        message: "\(operation.rawValue) is not supported by SourceKit-LSP")
      return .handled
    }

    let sourceURL: URL?
    if operation == .workspaceSymbols {
      sourceURL = nil
    } else {
      guard let query, let file = query.file else {
        try await reply(
          channel, status: currentStatus, error: .invalidRequest, message: "Missing query file")
        return .rejected
      }
      do {
        sourceURL = try WorkspaceValidation.sourceFile(
          file: file, inWorkspace: handshake.identity.canonicalWorkspace)
      } catch let error as ValidationError {
        try await reply(
          channel, status: currentStatus, error: .invalidRequest, message: error.message)
        return .rejected
      }
    }

    let isIndexed = Self.isIndexedOperation(operation)
    let requireReady = query?.requireReady ?? false
    let readinessBefore = session.readiness()
    if isIndexed, let failure = Self.evaluateReadiness(readinessBefore, requireReady: requireReady)
    {
      try await reply(
        channel, status: currentStatus, error: failure,
        message: "Index is not ready (state: \(readinessBefore.state.rawValue))")
      return .handled
    }

    do {
      let synchronizeIndex = Self.shouldSynchronizeIndex(
        for: operation, readiness: readinessBefore)
      let (result, truncationCoverage) = try await navigateWhileConnected(
        channel: channel, operation: operation, sourceURL: sourceURL, query: query,
        synchronizeIndex: synchronizeIndex, session: session, documents: documents)
      let readinessAfter = session.readiness()
      let updatedStatus = statusSnapshot(from: status, session: session)
      if isIndexed, let failure = Self.evaluateReadiness(readinessAfter, requireReady: requireReady)
      {
        try await reply(
          channel, status: updatedStatus, error: failure,
          message: "Index is not ready (state: \(readinessAfter.state.rawValue))")
        return .handled
      }
      let coverage =
        isIndexed
        ? Self.resolveCoverage(
          truncation: truncationCoverage, readinessBefore: readinessBefore,
          readinessAfter: readinessAfter)
        : truncationCoverage
      try await reply(channel, status: updatedStatus, result: result, coverage: coverage)
      return .handled
    } catch let error as ValidationError {
      try await reply(
        channel, status: statusSnapshot(from: status, session: session), error: .invalidRequest,
        message: error.message)
      return .rejected
    } catch is CancellationError, SocketError.peerClosed {
      return .rejected
    } catch {
      try await reply(
        channel, status: statusSnapshot(from: status, session: session), error: .serverFailure,
        message: String(describing: error))
      return .handled
    }
  }

  private func navigateWhileConnected(
    channel: SocketChannel, operation: WorkerOperation, sourceURL: URL?,
    query: WorkerDocumentQuery?, synchronizeIndex: Bool,
    session: SourceKitSession, documents: DocumentStore
  ) async throws -> (result: WorkerResult, coverage: ResultCoverage) {
    try await withThrowingTaskGroup(of: (WorkerResult, ResultCoverage)?.self) { group in
      group.addTask {
        try await Self.navigate(
          operation: operation, sourceURL: sourceURL, query: query,
          synchronizeIndex: synchronizeIndex, session: session, documents: documents)
      }
      group.addTask {
        try await channel.waitForDisconnect()
        throw SocketError.peerClosed
      }
      defer { group.cancelAll() }
      while let outcome = try await group.next() {
        if let result = outcome { return result }
      }
      throw CancellationError()
    }
  }

  private static func navigate(
    operation: WorkerOperation, sourceURL: URL?, query: WorkerDocumentQuery?,
    synchronizeIndex: Bool, session: SourceKitSession, documents: DocumentStore
  ) async throws -> (result: WorkerResult, coverage: ResultCoverage) {
    // Wait for background indexing and indexstore-db loading when idle so cold
    // indexed queries do not return empty results before progress starts.
    if synchronizeIndex {
      _ = try await session.send(SynchronizeRequest(index: true))
    }
    if operation == .workspaceSymbols {
      let searchQuery = query?.query ?? ""
      let limit = query?.limit ?? ResultLimits.defaultLimit
      let response = try await session.send(WorkspaceSymbolsRequest(query: searchQuery))
      let bounded = try NavigationPayloads.workspaceSymbols(
        from: response, query: searchQuery, limit: limit)
      return (.workspaceSymbols(bounded.payload), bounded.coverage)
    }
    guard let sourceURL else { throw ValidationError("Missing query file") }
    let document = try await documents.synchronize(file: sourceURL)
    let identifier = TextDocumentIdentifier(document.uri)
    let readText: (URL) throws -> String = { targetURL in
      targetURL == sourceURL
        ? document.text : try String(contentsOf: targetURL, encoding: .utf8)
    }
    switch operation {
    case .definition:
      let lspPosition = try Self.lspPosition(
        from: query?.position, operation: "Definition", in: document, sourceURL: sourceURL)
      let response = try await session.send(
        DefinitionRequest(textDocument: identifier, position: lspPosition))
      let payload = try NavigationPayloads.definition(from: response, readText: readText)
      return (.definition(payload), .complete)
    case .hover:
      let lspPosition = try Self.lspPosition(
        from: query?.position, operation: "Hover", in: document, sourceURL: sourceURL)
      let response = try await session.send(
        HoverRequest(textDocument: identifier, position: lspPosition))
      return (.hover(try NavigationPayloads.hover(from: response, in: document.text)), .complete)
    case .symbols:
      let response = try await session.send(DocumentSymbolRequest(textDocument: identifier))
      return (
        .symbols(
          try NavigationPayloads.symbols(from: response, file: sourceURL.path, in: document.text)),
        .complete
      )
    case .references:
      let lspPosition = try Self.lspPosition(
        from: query?.position, operation: "References", in: document, sourceURL: sourceURL)
      let includeDeclaration = query?.includeDeclaration ?? true
      let limit = query?.limit ?? ResultLimits.defaultLimit
      let response = try await session.send(
        ReferencesRequest(
          textDocument: identifier, position: lspPosition,
          context: ReferencesContext(includeDeclaration: includeDeclaration)))
      let bounded = try NavigationPayloads.references(
        from: response, limit: limit, readText: readText)
      return (.references(bounded.payload), bounded.coverage)
    case .implementations:
      let lspPosition = try Self.lspPosition(
        from: query?.position, operation: "Implementations", in: document, sourceURL: sourceURL)
      let limit = query?.limit ?? ResultLimits.defaultLimit
      let response = try await session.send(
        ImplementationRequest(textDocument: identifier, position: lspPosition))
      let bounded = try NavigationPayloads.implementations(
        from: response, limit: limit, readText: readText)
      return (.implementations(bounded.payload), bounded.coverage)
    case .status, .stop, .workspaceSymbols:
      throw ValidationError("Unsupported navigation operation")
    }
  }

  private static func lspPosition(
    from position: SourcePosition?, operation: String, in document: SynchronizedDocument,
    sourceURL: URL
  ) throws -> Position {
    guard let position else { throw ValidationError("\(operation) query requires a position") }
    do {
      let utf16 = try position.utf16Coordinates(in: document.text)
      return Position(line: utf16.line, utf16index: utf16.character)
    } catch is PositionError {
      throw ValidationError("Position out of bounds for \(sourceURL.path)")
    }
  }

  private func reply(
    _ channel: SocketChannel, status: WorkerStatus,
    result: WorkerResult? = nil, coverage: ResultCoverage? = nil,
    error: WorkerFailure? = nil, message: String? = nil
  ) async throws {
    let payload = try JSONEncoder().encode(
      WorkerReply(
        status: status, result: result, coverage: coverage, error: error, message: message))
    try await channel.perform { try $0.writeFrame(payload) }
  }
}
