import Darwin
import Foundation
import SwiftLSPCore
import Synchronization
import Testing

@testable import SwiftLSP

private func withWorkerConfiguration(
  _ operation: @Sendable (WorkspaceWorker) async throws -> Void
) async throws {
  let root = URL(fileURLWithPath: "/private/tmp/slsp-\(UUID().uuidString)")
  let project = root.appendingPathComponent("project")
  try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
  defer {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }
  let handshake = SessionHandshake(
    identity: SessionIdentity(canonicalWorkspace: project.path, harness: .codex),
    clientVersion: "fixture", sourceKit: try await SourceKitToolchain.resolve())
  let fixtureIdleTimeout: Duration = .seconds(600)
  let worker = try WorkspaceWorker(
    runtimeDirectory: root.appendingPathComponent("ipc"), handshake: handshake,
    idleTimeout: fixtureIdleTimeout)
  try await operation(worker)
}

private func control(
  _ worker: WorkspaceWorker, operation: WorkerOperation, query: WorkerDocumentQuery? = nil,
  handshake: SessionHandshake? = nil
) async throws -> WorkerReply {
  try await SessionSockets.withConnection(endpoint: worker.endpoint) { channel in
    try channel.writeFrame(
      JSONEncoder().encode(
        WorkerRequest(
          handshake: handshake ?? worker.handshake, operation: operation, query: query)))
    return try JSONDecoder().decode(WorkerReply.self, from: channel.readFrame())
  }
}

private func withRunningWorker(
  _ operation: @Sendable (WorkspaceWorker, WorkerStatus) async throws -> Void
) async throws {
  try await withWorkerConfiguration { worker in
    let ready = AsyncStream<WorkerStatus>.makeStream()
    let task = Task {
      defer { ready.continuation.finish() }
      try await worker.run { ready.continuation.yield($0) }
    }
    var events = ready.stream.makeAsyncIterator()
    guard let status = await events.next() else {
      try await task.value
      Issue.record("Worker ended without becoming ready")
      return
    }
    do {
      try await operation(worker, status)
      let stopped = try await control(worker, operation: .stop)
      #expect(stopped.error == nil)
      #expect(stopped.status.phase == .stopping)
      try await task.value
    } catch {
      task.cancel()
      do { try await task.value } catch is CancellationError {} catch { Issue.record(error) }
      throw error
    }
    #expect(!FileManager.default.fileExists(atPath: worker.endpoint.socket.path))
    let result = kill(status.sourceKitPID, 0)
    let code = errno
    #expect(result == -1)
    #expect(code == ESRCH)
  }
}

@Test
func workspaceWorkerReusesOneServerAcrossSocketClients() async throws {
  try await withRunningWorker { worker, ready in
    let first = try await control(worker, operation: .status)
    let second = try await control(worker, operation: .status)
    #expect(first.error == nil)
    #expect(second.error == nil)
    #expect(first.status.sourceKitPID == ready.sourceKitPID)
    #expect(second.status.sourceKitPID == ready.sourceKitPID)
    try worker.handshake.validate(peer: second.status.handshake)
  }
}

@Test
func incompatibleClientDoesNotStopWorkspaceWorker() async throws {
  try await withRunningWorker { worker, ready in
    let incompatible = SessionHandshake(
      identity: worker.handshake.identity, clientVersion: "different",
      sourceKit: worker.handshake.sourceKit)
    let rejected = try await control(worker, operation: .stop, handshake: incompatible)
    #expect(rejected.error == .incompatible)
    let healthy = try await control(worker, operation: .status)
    #expect(healthy.error == nil)
    #expect(healthy.status.sourceKitPID == ready.sourceKitPID)
  }
}

@Test
func malformedClientDoesNotStopWorkspaceWorker() async throws {
  try await withRunningWorker { worker, ready in
    let rejected = try await SessionSockets.withConnection(endpoint: worker.endpoint) { channel in
      try channel.writeFrame(Data("not JSON".utf8))
      return try JSONDecoder().decode(WorkerReply.self, from: channel.readFrame())
    }
    #expect(rejected.error == .invalidRequest)
    let healthy = try await control(worker, operation: .status)
    #expect(healthy.status.sourceKitPID == ready.sourceKitPID)
  }
}

@Test
func zeroIdleLifetimeExpiresWithoutLeavingAnEndpointOrServer() async throws {
  try await withWorkerConfiguration { configuration in
    let worker = try WorkspaceWorker(
      runtimeDirectory: configuration.endpoint.directory, handshake: configuration.handshake,
      idleTimeout: .zero)
    let observed = Mutex<WorkerStatus?>(nil)
    try await worker.run { status in observed.withLock { $0 = status } }
    let status = try #require(observed.withLock { $0 })
    #expect(!FileManager.default.fileExists(atPath: worker.endpoint.socket.path))
    let result = kill(status.sourceKitPID, 0)
    let code = errno
    #expect(result == -1)
    #expect(code == ESRCH)
  }
}

private func writeSwiftPackageFixture(at workspace: URL, sourceContents: String) throws -> URL {
  let manifest = """
    // swift-tools-version: 6.2
    import PackageDescription
    let package = Package(name: "WorkerFixture", targets: [.target(name: "Fixture")])
    """
  try manifest.write(
    to: workspace.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
  let source = workspace.appendingPathComponent("Sources/Fixture/Source.swift")
  try FileManager.default.createDirectory(
    at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
  try sourceContents.write(to: source, atomically: true, encoding: .utf8)
  return source
}

@Test
func workspaceWorkerServesDefinitionHoverAndSymbols() async throws {
  try await withRunningWorker { worker, _ in
    let workspace = URL(fileURLWithPath: worker.handshake.identity.canonicalWorkspace)
    let source = try writeSwiftPackageFixture(
      at: workspace,
      sourceContents: """
        /// Returns a greeting.
        func greeting() -> String { "hello" }

        let message = greeting()
        """)
    let callPosition = try SourcePosition(line: 4, column: 15)
    let declarationStart = try SourcePosition(line: 2, column: 6)

    let defReply = try await control(
      worker, operation: .definition,
      query: WorkerDocumentQuery(file: "Sources/Fixture/Source.swift", position: callPosition))
    #expect(defReply.error == nil)
    guard case .definition(let defPayload) = defReply.result else {
      Issue.record("Expected definition payload, got \(String(describing: defReply.result))")
      return
    }
    let firstLocation = try #require(defPayload.locations.first)
    #expect(
      URL(fileURLWithPath: firstLocation.file).resolvingSymlinksInPath()
        == source.resolvingSymlinksInPath())
    #expect(firstLocation.range.start == declarationStart)

    let hoverReply = try await control(
      worker, operation: .hover,
      query: WorkerDocumentQuery(file: source.path, position: callPosition))
    #expect(hoverReply.error == nil)
    guard case .hover(let hoverPayload) = hoverReply.result else {
      Issue.record("Expected hover payload, got \(String(describing: hoverReply.result))")
      return
    }
    let hoverText = try #require(hoverPayload.contents)
    #expect(hoverText.contains("greeting"))

    let symbolsReply = try await control(
      worker, operation: .symbols,
      query: WorkerDocumentQuery(file: "Sources/Fixture/Source.swift"))
    #expect(symbolsReply.error == nil)
    guard case .symbols(let symbolsPayload) = symbolsReply.result else {
      Issue.record("Expected symbols payload, got \(String(describing: symbolsReply.result))")
      return
    }
    let names = symbolsPayload.symbols.map(\.name)
    #expect(names.contains { $0.contains("greeting") })
    #expect(names.contains("message"))
  }
}

@Test
func workspaceWorkerSynchronizesSavedFileChanges() async throws {
  try await withRunningWorker { worker, _ in
    let workspace = URL(fileURLWithPath: worker.handshake.identity.canonicalWorkspace)
    let source = try writeSwiftPackageFixture(
      at: workspace, sourceContents: "func alpha() -> Int { 1 }\n")

    let firstReply = try await control(
      worker, operation: .symbols, query: WorkerDocumentQuery(file: source.path))
    #expect(firstReply.error == nil)
    guard case .symbols(let firstSymbols) = firstReply.result else {
      Issue.record("Expected initial symbols payload")
      return
    }
    #expect(firstSymbols.symbols.map(\.name).contains { $0.contains("alpha") })

    try "func beta() -> Int { 2 }\n".write(to: source, atomically: true, encoding: .utf8)

    let secondReply = try await control(
      worker, operation: .symbols, query: WorkerDocumentQuery(file: source.path))
    #expect(secondReply.error == nil)
    guard case .symbols(let secondSymbols) = secondReply.result else {
      Issue.record("Expected updated symbols payload")
      return
    }
    let updatedNames = secondSymbols.symbols.map(\.name)
    #expect(updatedNames.contains { $0.contains("beta") })
    #expect(!updatedNames.contains { $0.contains("alpha") })
  }
}

@Test
func workspaceWorkerRejectsNavigationQueryOutsideWorkspace() async throws {
  try await withRunningWorker { worker, _ in
    let reply = try await control(
      worker, operation: .symbols, query: WorkerDocumentQuery(file: "/etc/hosts"))
    #expect(reply.error == .invalidRequest)
  }
}

@Test
func workspaceWorkerRequestRoundTripAndSourceValidation() async throws {
  let root = URL(fileURLWithPath: "/private/tmp/slsp-\(UUID().uuidString)")
  let project = root.appendingPathComponent("project")
  try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
  defer {
    do { try FileManager.default.removeItem(at: root) } catch { Issue.record(error) }
  }
  let source = try writeSwiftPackageFixture(
    at: project, sourceContents: "func alpha() -> Int { 1 }\n")
  let handshake = SessionHandshake(
    identity: SessionIdentity(canonicalWorkspace: project.path, harness: .codex),
    clientVersion: "fixture", sourceKit: try await SourceKitToolchain.resolve())
  let callPosition = try SourcePosition(line: 1, column: 6)
  let defRequest = WorkerRequest(
    handshake: handshake, operation: .definition,
    query: WorkerDocumentQuery(file: "Sources/Fixture/Source.swift", position: callPosition))
  let decodedDef = try JSONDecoder().decode(
    WorkerRequest.self, from: JSONEncoder().encode(defRequest))
  #expect(decodedDef.operation == .definition)
  #expect(decodedDef.query == defRequest.query)

  let resolvedRelative = try WorkspaceValidation.sourceFile(
    file: "Sources/Fixture/Source.swift", inWorkspace: handshake.identity.canonicalWorkspace)
  #expect(resolvedRelative == source.standardizedFileURL.resolvingSymlinksInPath())

  let resolvedAbsolute = try WorkspaceValidation.sourceFile(
    file: source.path, inWorkspace: handshake.identity.canonicalWorkspace)
  #expect(resolvedAbsolute == source.standardizedFileURL.resolvingSymlinksInPath())
}

@Test
func workspaceWorkerServesConcurrentClientsWhileAnotherClientIsIdle() async throws {
  try await withRunningWorker { worker, ready in
    let connected = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)
    let idleClient = Task {
      defer { connected.continuation.finish() }
      return try await SessionSockets.withConnection(endpoint: worker.endpoint) { channel in
        connected.continuation.yield(())
        release.wait()
        try channel.writeFrame(
          JSONEncoder().encode(WorkerRequest(handshake: worker.handshake, operation: .status)))
        return try JSONDecoder().decode(WorkerReply.self, from: channel.readFrame())
      }
    }
    defer { release.signal() }
    var connectedEvents = connected.stream.makeAsyncIterator()
    guard await connectedEvents.next() != nil else {
      _ = try await idleClient.value
      Issue.record("Idle client did not connect")
      return
    }
    let concurrentReply = try await control(worker, operation: .status)
    #expect(concurrentReply.error == nil)
    #expect(concurrentReply.status.sourceKitPID == ready.sourceKitPID)

    release.signal()
    let idleReply = try await idleClient.value
    #expect(idleReply.error == nil)
    #expect(idleReply.status.sourceKitPID == ready.sourceKitPID)
  }
}

@Test
func workspaceWorkerHandlesConcurrentNavigationAndClientDisconnect() async throws {
  try await withRunningWorker { worker, ready in
    let workspace = URL(fileURLWithPath: worker.handshake.identity.canonicalWorkspace)
    let source = try writeSwiftPackageFixture(
      at: workspace,
      sourceContents: """
        /// Returns a greeting.
        func greeting() -> String { "hello" }

        let message = greeting()
        """)
    let callPosition = try SourcePosition(line: 4, column: 15)

    // Send a request and immediately close the client socket before reading any reply.
    try await SessionSockets.withConnection(endpoint: worker.endpoint) { channel in
      try channel.writeFrame(
        JSONEncoder().encode(
          WorkerRequest(
            handshake: worker.handshake, operation: .definition,
            query: WorkerDocumentQuery(file: source.path, position: callPosition))))
    }

    let concurrentCount = 4
    try await withThrowingTaskGroup(of: Void.self) { group in
      for index in 0..<concurrentCount {
        group.addTask {
          switch index % 3 {
          case 0:
            let reply = try await control(
              worker, operation: .definition,
              query: WorkerDocumentQuery(
                file: "Sources/Fixture/Source.swift", position: callPosition))
            #expect(reply.error == nil)
            guard case .definition(let payload) = reply.result else {
              Issue.record("Expected definition payload")
              return
            }
            #expect(!payload.locations.isEmpty)
          case 1:
            let reply = try await control(
              worker, operation: .hover,
              query: WorkerDocumentQuery(file: source.path, position: callPosition))
            #expect(reply.error == nil)
            guard case .hover(let payload) = reply.result else {
              Issue.record("Expected hover payload")
              return
            }
            #expect(payload.contents?.contains("greeting") == true)
          default:
            let reply = try await control(
              worker, operation: .symbols,
              query: WorkerDocumentQuery(file: "Sources/Fixture/Source.swift"))
            #expect(reply.error == nil)
            guard case .symbols(let payload) = reply.result else {
              Issue.record("Expected symbols payload")
              return
            }
            #expect(payload.symbols.map(\.name).contains { $0.contains("greeting") })
          }
        }
      }
      try await group.waitForAll()
    }

    let healthy = try await control(worker, operation: .status)
    #expect(healthy.error == nil)
    #expect(healthy.status.sourceKitPID == ready.sourceKitPID)
  }
}
