import LanguageServerProtocol
import SwiftLSPCore
import Synchronization
import Testing

@testable import SwiftLSP

@Test
func trackerStartsIdleWithEmptyActiveTasks() {
  let tracker = IndexProgressTracker()
  let capabilities = IndexedCapabilities(
    references: true, implementations: false, workspaceSymbols: true)
  let readiness = tracker.readiness(capabilities: capabilities)
  #expect(readiness.state == .idle)
  #expect(readiness.activeTasks.isEmpty)
  #expect(readiness.capabilities == capabilities)
}

@Test
func trackerTracksBeginReportAndEndLifecycle() {
  let tracker = IndexProgressTracker()
  let token = ProgressToken.string("index-1")
  tracker.create(token: token)
  #expect(tracker.readiness().state == .idle)

  tracker.handle(
    WorkDoneProgress(
      token: token,
      value: .begin(WorkDoneProgressBegin(title: "Indexing", message: "1/3 files"))))
  #expect(tracker.readiness().state == .indexing)
  #expect(tracker.readiness().activeTasks == ["Indexing: 1/3 files"])

  tracker.handle(
    WorkDoneProgress(
      token: token,
      value: .report(WorkDoneProgressReport(message: "2/3 files", percentage: 66))))
  #expect(tracker.readiness().state == .indexing)
  #expect(tracker.readiness().activeTasks == ["Indexing: 2/3 files"])

  tracker.handle(
    WorkDoneProgress(
      token: token,
      value: .report(WorkDoneProgressReport(message: nil, percentage: 90))))
  #expect(tracker.readiness().activeTasks == ["Indexing: 2/3 files"])

  tracker.handle(
    WorkDoneProgress(
      token: token,
      value: .end(WorkDoneProgressEnd(message: "Done"))))
  #expect(tracker.readiness().state == .idle)
  #expect(tracker.readiness().activeTasks.isEmpty)
}

@Test
func trackerTracksConcurrentTokensDeterministically() {
  let tracker = IndexProgressTracker()
  let first = ProgressToken.string("index-1")
  let second = ProgressToken.integer(2)

  tracker.handle(
    WorkDoneProgress(
      token: first,
      value: .begin(WorkDoneProgressBegin(title: "Indexing"))))
  tracker.handle(
    WorkDoneProgress(
      token: second,
      value: .begin(WorkDoneProgressBegin(title: "Preparing", message: "Target"))))

  let bothActive = tracker.readiness()
  #expect(bothActive.state == .indexing)
  #expect(bothActive.activeTasks == ["Indexing", "Preparing: Target"])

  tracker.handle(WorkDoneProgress(token: first, value: .end(WorkDoneProgressEnd())))
  let oneRemaining = tracker.readiness()
  #expect(oneRemaining.state == .indexing)
  #expect(oneRemaining.activeTasks == ["Preparing: Target"])

  tracker.handle(WorkDoneProgress(token: second, value: .end(WorkDoneProgressEnd())))
  let finished = tracker.readiness()
  #expect(finished.state == .idle)
  #expect(finished.activeTasks.isEmpty)
}

@Test
func trackerIgnoresUnknownTokenReportAndEnd() {
  let tracker = IndexProgressTracker()
  let unknown = ProgressToken.string("missing")

  tracker.handle(
    WorkDoneProgress(
      token: unknown,
      value: .report(WorkDoneProgressReport(message: "Still going"))))
  tracker.handle(
    WorkDoneProgress(
      token: unknown,
      value: .end(WorkDoneProgressEnd(message: "Done"))))

  let readiness = tracker.readiness()
  #expect(readiness.state == .idle)
  #expect(readiness.activeTasks.isEmpty)
}

@Test
func sourceKitClientHandlesWorkDoneProgressCreateAndNotifications() {
  let tracker = IndexProgressTracker()
  let client = SourceKitClient(progress: tracker)
  let token = ProgressToken.string("bg-index")

  let replyResult = Mutex<LSPResult<VoidResponse>?>(nil)
  client.handle(CreateWorkDoneProgressRequest(token: token), id: .number(1)) { result in
    replyResult.withLock { $0 = result }
  }

  let received = replyResult.withLock { $0 }
  guard case .success = received else {
    Issue.record(
      "Expected CreateWorkDoneProgressRequest to succeed, got \(String(describing: received))")
    return
  }

  client.handle(
    WorkDoneProgress(
      token: token,
      value: .begin(WorkDoneProgressBegin(title: "Background Indexing"))))
  #expect(tracker.readiness().state == .indexing)
  #expect(tracker.readiness().activeTasks == ["Background Indexing"])

  client.handle(WorkDoneProgress(token: token, value: .end(WorkDoneProgressEnd())))
  #expect(tracker.readiness().state == .idle)
  #expect(tracker.readiness().activeTasks.isEmpty)
}

@Test
func indexedCapabilitiesExtractsServerCapabilitiesVariants() {
  let empty = IndexedCapabilities(serverCapabilities: ServerCapabilities())
  #expect(!empty.references)
  #expect(!empty.implementations)
  #expect(!empty.workspaceSymbols)

  let booleans = IndexedCapabilities(
    serverCapabilities: ServerCapabilities(
      implementationProvider: .bool(false),
      referencesProvider: .bool(true),
      workspaceSymbolProvider: .bool(true)))
  #expect(booleans.references)
  #expect(!booleans.implementations)
  #expect(booleans.workspaceSymbols)

  let options = IndexedCapabilities(
    serverCapabilities: ServerCapabilities(
      implementationProvider: .value(TextDocumentAndStaticRegistrationOptions()),
      referencesProvider: .value(ReferenceOptions(workDoneProgress: true)),
      workspaceSymbolProvider: .value(WorkspaceSymbolOptions(workDoneProgress: true))))
  #expect(options.references)
  #expect(options.implementations)
  #expect(options.workspaceSymbols)
}

@Test
func clientCapabilitiesAdvertiseWorkDoneProgress() {
  let capabilities = SourceKitProcess.clientCapabilities
  #expect(capabilities.window?.workDoneProgress == true)
  #expect(capabilities.general?.positionEncodings == [.utf16])
}
