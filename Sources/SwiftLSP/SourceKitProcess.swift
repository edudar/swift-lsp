import Foundation
import LanguageServerProtocol
import LanguageServerProtocolTransport
import Subprocess
import SwiftLSPCore
import System

struct SourceKitSession: Sendable {
  let processIdentifier: Int32
  let capabilities: ServerCapabilities
  fileprivate let connection: JSONRPCConnection
  fileprivate let requests: LSPRequests
  fileprivate let progress: IndexProgressTracker

  /// Returns the current index readiness snapshot for this session.
  func readiness() -> IndexReadiness {
    progress.readiness(capabilities: IndexedCapabilities(serverCapabilities: capabilities))
  }

  func send<Request: RequestType>(_ request: Request) async throws -> Request.Response {
    try await requests.send(request)
  }

  func notify(_ notification: some NotificationType) {
    connection.send(notification)
  }
}

enum SourceKitProcessError: Error, Equatable {
  case disconnected
  case exitTimedOut
  case terminated(String, String)
  case unsupportedPositionEncoding(String)
}

enum SourceKitProcess {
  /// Owns initialization, the operation scope, shutdown, and the child process group.
  /// The initialized session is valid only while `body` runs.
  @concurrent static func withSession<Value: Sendable>(
    workspace: URL, toolchain: SourceKitIdentity,
    body: @escaping @Sendable (SourceKitSession) async throws -> Value
  ) async throws -> Value {
    try Task.checkCancellation()
    let shutdown = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    return try await withThrowingTaskGroup(of: Value?.self) { group in
      group.addTask {
        defer { shutdown.continuation.finish() }
        return try await run(
          workspace: workspace, toolchain: toolchain,
          shutdown: shutdown.continuation, body: body)
      }
      group.addTask {
        for await _ in shutdown.stream {
          try await Task.sleep(for: shutdownDeadline)
          throw SourceKitProcessError.exitTimedOut
        }
        return nil
      }
      defer { group.cancelAll() }
      while let completed = try await group.next() {
        if let value = completed { return value }
      }
      throw CancellationError()
    }
  }

  private static func perform<Value: Sendable>(
    body: @escaping @Sendable () async throws -> Value,
    disconnected: AsyncStream<Void>
  ) async throws -> Value {
    do {
      return try await withThrowingTaskGroup(of: Value?.self) { group in
        group.addTask { .some(try await body()) }
        group.addTask {
          for await _ in disconnected { throw SourceKitProcessError.disconnected }
          try Task.checkCancellation()
          throw SourceKitProcessError.disconnected
        }
        defer { group.cancelAll() }
        while let result = try await group.next() {
          if let value = result { return value }
        }
        throw CancellationError()
      }
    } catch {
      try Task.checkCancellation()
      throw error
    }
  }

  static var clientCapabilities: ClientCapabilities {
    var capabilities = ClientCapabilities()
    capabilities.general = GeneralClientCapabilities(positionEncodings: [.utf16])
    capabilities.window = WindowClientCapabilities(workDoneProgress: true)
    return capabilities
  }

  private static let shutdownDeadline: Duration = .seconds(5)

  private static func run<Value: Sendable>(
    workspace: URL, toolchain: SourceKitIdentity,
    shutdown: AsyncStream<Void>.Continuation,
    body: @escaping @Sendable (SourceKitSession) async throws -> Value
  ) async throws -> Value {
    let input = Pipe()
    let output = Pipe()
    var options = PlatformOptions()
    options.createSession = true
    options.teardownSequence = [
      .gracefulShutDown(toProcessGroup: true, allowedDurationToNextStep: shutdownDeadline)
    ]
    let stderrLimit = 64 * 1024
    let result = try await Subprocess.run(
      .path(.init(toolchain.executable)),
      environment: .inherit.updating(["DEVELOPER_DIR": toolchain.developerDirectory]),
      platformOptions: options,
      input: .fileDescriptor(
        FileDescriptor(rawValue: input.fileHandleForReading.fileDescriptor),
        closeAfterSpawningProcess: false),
      output: .fileDescriptor(
        FileDescriptor(rawValue: output.fileHandleForWriting.fileDescriptor),
        closeAfterSpawningProcess: false),
      error: .string(limit: stderrLimit)
    ) { execution in
      try input.fileHandleForReading.close()
      try output.fileHandleForWriting.close()
      let connection = JSONRPCConnection(
        name: "sourcekit", protocol: .lspProtocol,
        receiveFD: output.fileHandleForReading, sendFD: input.fileHandleForWriting)
      let progress = IndexProgressTracker()
      let disconnected = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
      connection.start(receiveHandler: SourceKitClient(progress: progress)) {
        disconnected.continuation.yield(())
        disconnected.continuation.finish()
      }
      defer { connection.close() }
      let requests = LSPRequests(connection: connection)
      let initialized = try await requests.send(
        InitializeRequest(
          processId: Int(ProcessInfo.processInfo.processIdentifier),
          rootURI: DocumentURI(workspace.resolvingSymlinksInPath()),
          capabilities: clientCapabilities, workspaceFolders: nil))
      if let encoding = initialized.capabilities.positionEncoding, encoding != .utf16 {
        throw SourceKitProcessError.unsupportedPositionEncoding(encoding.rawValue)
      }
      connection.send(InitializedNotification())
      let session = SourceKitSession(
        processIdentifier: execution.processIdentifier.value,
        capabilities: initialized.capabilities, connection: connection, requests: requests,
        progress: progress)
      let value = try await perform(
        body: { try await body(session) }, disconnected: disconnected.stream)
      _ = try await requests.send(ShutdownRequest(), timeout: shutdownDeadline)
      connection.send(ExitNotification())
      shutdown.yield(())
      return value
    }
    guard result.terminationStatus == .exited(0) else {
      throw SourceKitProcessError.terminated("\(result.terminationStatus)", result.standardError)
    }
    return result.closureResult
  }

}

final class SourceKitClient: MessageHandler {
  private let progress: IndexProgressTracker

  init(progress: IndexProgressTracker) {
    self.progress = progress
  }

  func handle(_ notification: some NotificationType) {
    if let progressNotification = notification as? WorkDoneProgress {
      progress.handle(progressNotification)
    }
  }

  func handle<Request: RequestType>(
    _ request: Request, id: RequestID,
    reply: @escaping @Sendable (LSPResult<Request.Response>) -> Void
  ) {
    if let create = request as? CreateWorkDoneProgressRequest,
      let response = VoidResponse() as? Request.Response
    {
      progress.create(token: create.token)
      reply(.success(response))
      return
    }
    reply(.failure(.methodNotFound(Request.method)))
  }
}
