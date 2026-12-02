import Darwin
import Foundation
import Subprocess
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
    try await runWorkerSession(worker, operation)
  }
}

private func runWorkerSession(
  _ worker: WorkspaceWorker,
  _ operation: @Sendable (WorkspaceWorker, WorkerStatus) async throws -> Void
) async throws {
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

private func writeMultiTargetPackageFixture(
  at workspace: URL, toolchain: SourceKitIdentity
) async throws -> (coreFile: URL, appFile: URL) {
  let manifest = """
    // swift-tools-version: 6.2
    import PackageDescription
    let package = Package(
      name: "MultiTargetFixture",
      targets: [
        .target(name: "Core"),
        .target(name: "App", dependencies: ["Core"]),
      ]
    )
    """
  try manifest.write(
    to: workspace.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)

  let coreFile = workspace.appendingPathComponent("Sources/Core/Greeter.swift")
  try FileManager.default.createDirectory(
    at: coreFile.deletingLastPathComponent(), withIntermediateDirectories: true)
  try """
  public protocol Greeter {
    func greet(name: String) -> String
  }
  """.write(to: coreFile, atomically: true, encoding: .utf8)

  let appFile = workspace.appendingPathComponent("Sources/App/AppGreeter.swift")
  try FileManager.default.createDirectory(
    at: appFile.deletingLastPathComponent(), withIntermediateDirectories: true)
  try """
  import Core

  public struct FormalGreeter: Greeter {
    public init() {}
    public func greet(name: String) -> String { "Hello, \\(name)" }
  }

  public func runGreeting(with greeter: any Greeter) -> String {
    greeter.greet(name: "World")
  }
  """.write(to: appFile, atomically: true, encoding: .utf8)

  let swiftExecutable = URL(fileURLWithPath: toolchain.executable)
    .deletingLastPathComponent()
    .appendingPathComponent("swift")
  let buildOutputLimit = 256 * 1024
  let buildResult = try await Subprocess.run(
    .path(.init(swiftExecutable.path)),
    arguments: Arguments(["build", "--package-path", workspace.path]),
    environment: .inherit.updating(["DEVELOPER_DIR": toolchain.developerDirectory]),
    input: .none,
    output: .string(limit: buildOutputLimit),
    error: .string(limit: buildOutputLimit)
  )
  #expect(buildResult.terminationStatus.isSuccess)
  return (coreFile, appFile)
}

@Test
func workspaceWorkerReportsReadinessAndServesCrossTargetIndexedNavigation() async throws {
  try await withWorkerConfiguration { worker in
    let workspace = URL(fileURLWithPath: worker.handshake.identity.canonicalWorkspace)
    let (_, appFile) = try await writeMultiTargetPackageFixture(
      at: workspace, toolchain: worker.handshake.sourceKit)
    let canonicalAppPath = appFile.resolvingSymlinksInPath().path

    try await runWorkerSession(worker) { worker, _ in
      let statusReply = try await control(worker, operation: .status)
      #expect(statusReply.error == nil)
      let readiness = try #require(statusReply.status.readiness)
      #expect(readiness.capabilities.references)
      #expect(readiness.capabilities.implementations)
      #expect(readiness.capabilities.workspaceSymbols)

      let greetPosition = try SourcePosition(line: 2, column: 8)
      let referencesReply = try await control(
        worker, operation: .references,
        query: WorkerDocumentQuery(
          file: "Sources/Core/Greeter.swift", position: greetPosition, includeDeclaration: true))
      #expect(referencesReply.error == nil)
      #expect(referencesReply.coverage == .complete)
      guard case .references(let referencesPayload) = referencesReply.result else {
        Issue.record(
          "Expected references payload, got \(String(describing: referencesReply.result))")
        return
      }
      #expect(referencesPayload.locations.contains { $0.file == canonicalAppPath })

      let truncatedReply = try await control(
        worker, operation: .references,
        query: WorkerDocumentQuery(
          file: "Sources/Core/Greeter.swift", position: greetPosition, limit: 1))
      #expect(truncatedReply.error == nil)
      #expect(truncatedReply.coverage == .truncated)
      guard case .references(let truncatedPayload) = truncatedReply.result else {
        Issue.record("Expected truncated references payload")
        return
      }
      #expect(truncatedPayload.locations.count == 1)

      let protocolPosition = try SourcePosition(line: 1, column: 17)
      let implementationsReply = try await control(
        worker, operation: .implementations,
        query: WorkerDocumentQuery(file: "Sources/Core/Greeter.swift", position: protocolPosition))
      #expect(implementationsReply.error == nil)
      #expect(implementationsReply.coverage == .complete)
      guard case .implementations(let implementationsPayload) = implementationsReply.result else {
        Issue.record(
          "Expected implementations payload, got \(String(describing: implementationsReply.result))"
        )
        return
      }
      #expect(implementationsPayload.locations.contains { $0.file == canonicalAppPath })

      let workspaceSymbolsReply = try await control(
        worker, operation: .workspaceSymbols,
        query: WorkerDocumentQuery(query: "Greeter"))
      #expect(workspaceSymbolsReply.error == nil)
      #expect(workspaceSymbolsReply.coverage == .complete)
      guard case .workspaceSymbols(let workspaceSymbolsPayload) = workspaceSymbolsReply.result
      else {
        Issue.record(
          "Expected workspaceSymbols payload, got \(String(describing: workspaceSymbolsReply.result))"
        )
        return
      }
      let names = workspaceSymbolsPayload.symbols.map(\.name)
      #expect(names.contains { $0.contains("Greeter") })
      #expect(names.contains { $0.contains("FormalGreeter") })
    }
  }
}

@Test
func workspaceWorkerIndexedPolicyEnforcesCapabilitiesReadinessAndCoverage() {
  let none = IndexedCapabilities(references: false, implementations: false, workspaceSymbols: false)
  #expect(WorkspaceWorker.validateCapabilities(none, for: .references) == .unsupported)
  #expect(WorkspaceWorker.validateCapabilities(none, for: .implementations) == .unsupported)
  #expect(WorkspaceWorker.validateCapabilities(none, for: .workspaceSymbols) == .unsupported)
  #expect(WorkspaceWorker.validateCapabilities(none, for: .definition) == nil)
  #expect(WorkspaceWorker.validateCapabilities(none, for: .hover) == nil)
  #expect(WorkspaceWorker.validateCapabilities(none, for: .symbols) == nil)

  let idle = IndexReadiness(state: .idle, capabilities: none)
  let indexing = IndexReadiness(state: .indexing, activeTasks: ["Indexing"], capabilities: none)
  #expect(WorkspaceWorker.evaluateReadiness(idle, requireReady: true) == nil)
  #expect(WorkspaceWorker.evaluateReadiness(indexing, requireReady: false) == nil)
  #expect(WorkspaceWorker.evaluateReadiness(indexing, requireReady: true) == .readinessRequired)

  #expect(
    WorkspaceWorker.resolveCoverage(
      truncation: .truncated, readinessBefore: indexing, readinessAfter: idle) == .incomplete)
  #expect(
    WorkspaceWorker.resolveCoverage(
      truncation: .complete, readinessBefore: idle, readinessAfter: indexing) == .incomplete)
  #expect(
    WorkspaceWorker.resolveCoverage(
      truncation: .truncated, readinessBefore: idle, readinessAfter: idle) == .truncated)
  #expect(
    WorkspaceWorker.resolveCoverage(
      truncation: .complete, readinessBefore: idle, readinessAfter: idle) == .complete)

  #expect(WorkspaceWorker.shouldSynchronizeIndex(for: .references, readiness: idle))
  #expect(WorkspaceWorker.shouldSynchronizeIndex(for: .implementations, readiness: idle))
  #expect(WorkspaceWorker.shouldSynchronizeIndex(for: .workspaceSymbols, readiness: idle))
  #expect(!WorkspaceWorker.shouldSynchronizeIndex(for: .references, readiness: indexing))
  #expect(!WorkspaceWorker.shouldSynchronizeIndex(for: .definition, readiness: idle))
}
