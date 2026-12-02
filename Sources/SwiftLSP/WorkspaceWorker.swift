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
        phase: .ready)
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
        let stopping = WorkerStatus(
          handshake: handshake, workerPID: status.workerPID, sourceKitPID: status.sourceKitPID,
          phase: .stopping)
        try await reply(channel, status: stopping)
        return .stop
      case .status:
        try await reply(channel, status: status)
        return .handled
      case .definition, .hover, .symbols:
        return try await handleNavigation(
          channel, status: status, operation: request.operation, query: request.query,
          session: session, documents: documents)
      case .references, .implementations, .workspaceSymbols:
        try await reply(
          channel, status: status, error: .serverFailure,
          message: "\(request.operation.rawValue) is not yet implemented in worker")
        return .handled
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

  private func handleNavigation(
    _ channel: SocketChannel, status: WorkerStatus,
    operation: WorkerOperation, query: WorkerDocumentQuery?,
    session: SourceKitSession, documents: DocumentStore
  ) async throws -> ClientOutcome {
    guard let query else {
      try await reply(channel, status: status, error: .invalidRequest, message: "Missing query")
      return .rejected
    }
    let sourceURL: URL
    do {
      sourceURL = try WorkspaceValidation.sourceFile(
        file: query.file, inWorkspace: handshake.identity.canonicalWorkspace)
    } catch let error as ValidationError {
      try await reply(channel, status: status, error: .invalidRequest, message: error.message)
      return .rejected
    }
    do {
      let result = try await navigateWhileConnected(
        channel: channel, operation: operation, sourceURL: sourceURL, position: query.position,
        session: session, documents: documents)
      try await reply(channel, status: status, result: result)
      return .handled
    } catch let error as ValidationError {
      try await reply(channel, status: status, error: .invalidRequest, message: error.message)
      return .rejected
    } catch is CancellationError, SocketError.peerClosed {
      return .rejected
    } catch {
      try await reply(
        channel, status: status, error: .serverFailure, message: String(describing: error))
      return .handled
    }
  }

  private func navigateWhileConnected(
    channel: SocketChannel, operation: WorkerOperation, sourceURL: URL,
    position: SourcePosition?, session: SourceKitSession, documents: DocumentStore
  ) async throws -> WorkerResult {
    try await withThrowingTaskGroup(of: WorkerResult?.self) { group in
      group.addTask {
        try await Self.navigate(
          operation: operation, sourceURL: sourceURL, position: position,
          session: session, documents: documents)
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
    operation: WorkerOperation, sourceURL: URL, position: SourcePosition?,
    session: SourceKitSession, documents: DocumentStore
  ) async throws -> WorkerResult {
    let document = try await documents.synchronize(file: sourceURL)
    let identifier = TextDocumentIdentifier(document.uri)
    switch operation {
    case .definition:
      let lspPosition = try Self.lspPosition(
        from: position, operation: "Definition", in: document, sourceURL: sourceURL)
      let response = try await session.send(
        DefinitionRequest(textDocument: identifier, position: lspPosition))
      let payload = try NavigationPayloads.definition(from: response) { targetURL in
        targetURL == sourceURL
          ? document.text : try String(contentsOf: targetURL, encoding: .utf8)
      }
      return .definition(payload)
    case .hover:
      let lspPosition = try Self.lspPosition(
        from: position, operation: "Hover", in: document, sourceURL: sourceURL)
      let response = try await session.send(
        HoverRequest(textDocument: identifier, position: lspPosition))
      return .hover(try NavigationPayloads.hover(from: response, in: document.text))
    case .symbols:
      let response = try await session.send(DocumentSymbolRequest(textDocument: identifier))
      return .symbols(
        try NavigationPayloads.symbols(from: response, file: sourceURL.path, in: document.text))
    case .status, .stop, .references, .implementations, .workspaceSymbols:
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
    result: WorkerResult? = nil, error: WorkerFailure? = nil, message: String? = nil
  ) async throws {
    let payload = try JSONEncoder().encode(
      WorkerReply(status: status, result: result, error: error, message: message))
    try await channel.perform { try $0.writeFrame(payload) }
  }
}
