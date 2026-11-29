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

  func send<Request: RequestType>(_ request: Request) async throws -> Request.Response {
    try await requests.send(request)
  }

  func notify(_ notification: some NotificationType) {
    connection.send(notification)
  }
}

enum SourceKitProcessError: Error {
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
      connection.start(receiveHandler: SourceKitClient())
      defer { connection.close() }
      let requests = LSPRequests(connection: connection)
      var capabilities = ClientCapabilities()
      capabilities.general = GeneralClientCapabilities(positionEncodings: [.utf16])
      let initialized = try await requests.send(
        InitializeRequest(
          processId: Int(ProcessInfo.processInfo.processIdentifier),
          rootURI: DocumentURI(workspace),
          capabilities: capabilities, workspaceFolders: nil))
      if let encoding = initialized.capabilities.positionEncoding, encoding != .utf16 {
        throw SourceKitProcessError.unsupportedPositionEncoding(encoding.rawValue)
      }
      connection.send(InitializedNotification())
      let session = SourceKitSession(
        processIdentifier: execution.processIdentifier.value,
        capabilities: initialized.capabilities, connection: connection, requests: requests)
      let value = try await body(session)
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

private final class SourceKitClient: MessageHandler {
  // No progress or diagnostic consumption is advertised by this read-only client yet.
  func handle(_ notification: some NotificationType) {}

  func handle<Request: RequestType>(
    _ request: Request, id: RequestID,
    reply: @escaping @Sendable (LSPResult<Request.Response>) -> Void
  ) {
    reply(.failure(.methodNotFound(Request.method)))
  }
}
