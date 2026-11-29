import Foundation
import LanguageServerProtocol
import LanguageServerProtocolTransport
import Subprocess
import System
import Testing

@testable import SwiftLSP

private final class SourceKitTestClient: MessageHandler {
  func handle(_ notification: some NotificationType) {}

  func handle<Request: RequestType>(
    _ request: Request, id: RequestID,
    reply: @escaping @Sendable (LSPResult<Request.Response>) -> Void
  ) {
    reply(.failure(.unknown("Client did not advertise support for \(Request.method)")))
  }
}

@Test
func boundedRequestsNavigateRealSourceKitAndExitCleanly() async throws {
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
    .appendingPathComponent(UUID().uuidString)
  let source = root.appendingPathComponent("Sources/Fixture/Source.swift")
  try FileManager.default.createDirectory(
    at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
  defer {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }
  let manifest = """
    // swift-tools-version: 6.2
    import PackageDescription
    let package = Package(name: "NavigationFixture", targets: [.target(name: "Fixture")])
    """
  let contents = "func greeting() -> String { \"hello\" }\n\nlet message = greeting()\n"
  try manifest.write(
    to: root.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
  try contents.write(to: source, atomically: true, encoding: .utf8)
  try await withThrowingTaskGroup(of: Void.self) { group in
    group.addTask { try await navigateSourceKit(root: root, source: source, contents: contents) }
    group.addTask {
      let processDeadline: Duration = .seconds(60)
      try await Task.sleep(for: processDeadline)
      throw LSPRequestError.timedOut
    }
    defer { group.cancelAll() }
    try await group.next()
  }
  #expect(try String(contentsOf: source, encoding: .utf8) == contents)
}

private func navigateSourceKit(root: URL, source: URL, contents: String) async throws {
  let input = Pipe()
  let output = Pipe()
  let connection = JSONRPCConnection(
    name: "sourcekit-integration", protocol: .lspProtocol,
    receiveFD: output.fileHandleForReading, sendFD: input.fileHandleForWriting)
  let stderrLimit = 64 * 1024
  let result = try await Subprocess.run(
    .path("/usr/bin/xcrun"), arguments: ["sourcekit-lsp"],
    input: .fileDescriptor(
      FileDescriptor(rawValue: input.fileHandleForReading.fileDescriptor),
      closeAfterSpawningProcess: false),
    output: .fileDescriptor(
      FileDescriptor(rawValue: output.fileHandleForWriting.fileDescriptor),
      closeAfterSpawningProcess: false),
    error: .string(limit: stderrLimit)
  ) { _ in
    try input.fileHandleForReading.close()
    try output.fileHandleForWriting.close()
    connection.start(receiveHandler: SourceKitTestClient())
    defer { connection.close() }
    let requests = LSPRequests(connection: connection)
    let initialized = try await requests.send(
      InitializeRequest(
        processId: Int(ProcessInfo.processInfo.processIdentifier), rootURI: DocumentURI(root),
        capabilities: ClientCapabilities(), workspaceFolders: nil))
    #expect(initialized.capabilities.definitionProvider != nil)
    connection.send(InitializedNotification())
    let document = TextDocumentIdentifier(DocumentURI(source))
    connection.send(
      DidOpenTextDocumentNotification(
        textDocument: TextDocumentItem(
          uri: document.uri, language: .swift, version: 1, text: contents)))
    let call = Position(line: 2, utf16index: 15)
    let declaration = Position(line: 0, utf16index: 5)
    let repeatedQueries = 2
    for _ in 0..<repeatedQueries {
      let response = try await requests.send(
        DefinitionRequest(textDocument: document, position: call))
      guard case .locations(let locations) = response else {
        Issue.record("Expected declaration locations")
        continue
      }
      let location = try #require(locations.first)
      let returnedFile = try #require(location.uri.fileURL)
      #expect(returnedFile.resolvingSymlinksInPath() == source.resolvingSymlinksInPath())
      #expect(location.range.lowerBound == declaration)
    }
    connection.send(DidCloseTextDocumentNotification(textDocument: document))
    _ = try await requests.send(ShutdownRequest())
    connection.send(ExitNotification())
  }
  #expect(result.terminationStatus == .exited(0), "\(result.standardError)")
}
