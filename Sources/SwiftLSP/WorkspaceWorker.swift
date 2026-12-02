import ArgumentParser
import Darwin
import Dispatch
import Foundation
import LanguageServerProtocol
import SwiftLSPCore
import Synchronization

enum WorkerConfigurationError: Error { case invalidIdleTimeout }

struct WorkspaceWorker: Sendable {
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
        try await SessionSockets.withListener(endpoint: endpoint) { listener in
          try onReady(status)
          var lastActivity = ContinuousClock.now
          while true {
            let remaining = idleTimeout - lastActivity.duration(to: .now)
            guard remaining > .zero else { return }
            do {
              let outcome = try listener.withClient(timeout: remaining) {
                try serve($0, status: status, session: session, documents: documents)
              }
              switch outcome {
              case .stop: return
              case .handled: lastActivity = .now
              case .rejected: continue
              }
            } catch SocketError.timedOut {
              continue
            } catch SocketError.unsafePeer {
              continue
            }
          }
        }
        await documents.closeAll()
      } catch {
        await documents.closeAll()
        throw error
      }
    }
  }

  private enum ClientOutcome { case handled, rejected, stop }

  private func serve(
    _ channel: SocketChannel, status: WorkerStatus,
    session: SourceKitSession, documents: DocumentStore
  ) throws -> ClientOutcome {
    do {
      let bytes = try channel.readFrame()
      let request: WorkerRequest
      do {
        request = try JSONDecoder().decode(WorkerRequest.self, from: bytes)
      } catch is DecodingError {
        try reply(channel, status: status, error: .invalidRequest)
        return .rejected
      }
      do { try handshake.validate(peer: request.handshake) } catch is SessionMismatch {
        try reply(channel, status: status, error: .incompatible)
        return .rejected
      }
      switch request.operation {
      case .stop:
        let stopping = WorkerStatus(
          handshake: handshake, workerPID: status.workerPID, sourceKitPID: status.sourceKitPID,
          phase: .stopping)
        try reply(channel, status: stopping)
        return .stop
      case .status:
        try reply(channel, status: status)
        return .handled
      case .definition, .hover, .symbols:
        return try handleNavigation(
          channel, status: status, operation: request.operation, query: request.query,
          session: session, documents: documents)
      }
    } catch SocketError.peerClosed {
      return .rejected
    } catch SocketError.invalidFrame {
      return .rejected
    } catch SocketError.timedOut {
      return .rejected
    } catch SocketError.system(_, let code) where [EPIPE, ECONNRESET, ENOTCONN].contains(code) {
      return .rejected
    }
  }

  private func handleNavigation(
    _ channel: SocketChannel, status: WorkerStatus,
    operation: WorkerOperation, query: WorkerDocumentQuery?,
    session: SourceKitSession, documents: DocumentStore
  ) throws -> ClientOutcome {
    guard let query else {
      try reply(channel, status: status, error: .invalidRequest, message: "Missing query")
      return .rejected
    }
    let sourceURL: URL
    do {
      sourceURL = try WorkspaceValidation.sourceFile(
        file: query.file, inWorkspace: handshake.identity.canonicalWorkspace)
    } catch let error as ValidationError {
      try reply(channel, status: status, error: .invalidRequest, message: error.message)
      return .rejected
    }
    do {
      let result = try awaitResult {
        try await Self.navigate(
          operation: operation, sourceURL: sourceURL, position: query.position,
          session: session, documents: documents)
      }
      try reply(channel, status: status, result: result)
      return .handled
    } catch let error as ValidationError {
      try reply(channel, status: status, error: .invalidRequest, message: error.message)
      return .rejected
    } catch {
      try reply(
        channel, status: status, error: .serverFailure, message: String(describing: error))
      return .handled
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
    case .status, .stop:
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

  /// Bridges a synchronous socket-worker thread (off the cooperative pool) to async LSP work.
  private func awaitResult<Value: Sendable>(
    _ operation: @escaping @Sendable () async throws -> Value
  ) throws -> Value {
    let semaphore = DispatchSemaphore(value: 0)
    let outcome = Mutex<Result<Value, any Error>?>(nil)
    Task {
      let result: Result<Value, any Error>
      do {
        result = .success(try await operation())
      } catch {
        result = .failure(error)
      }
      outcome.withLock { $0 = result }
      semaphore.signal()
    }
    semaphore.wait()
    guard let result = outcome.withLock({ $0 }) else { throw CancellationError() }
    return try result.get()
  }

  private func reply(
    _ channel: SocketChannel, status: WorkerStatus,
    result: WorkerResult? = nil, error: WorkerFailure? = nil, message: String? = nil
  ) throws {
    try channel.writeFrame(
      JSONEncoder().encode(
        WorkerReply(status: status, result: result, error: error, message: message)))
  }
}
