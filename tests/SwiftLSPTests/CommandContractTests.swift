import Foundation
import LanguageServerProtocol
import SwiftLSPCore
import Testing

@testable import SwiftLSP

@Test
func successEncodesPublicCoordinatesAndPartialCoverage() throws {
  let position = try SourcePosition(line: 2, column: 3)
  let result = CommandSuccess(operation: .definition, coverage: .incomplete, data: [position])
  let json = try #require(
    JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
  #expect(json["schemaVersion"] as? Int == 1)
  #expect(json["coordinateBase"] as? Int == 1)
  #expect(json["positionEncoding"] as? String == "unicode-scalar")
  #expect(json["coverage"] as? String == "incomplete")
  let positions = try #require(json["data"] as? [[String: Int]])
  #expect(positions == [["line": 2, "column": 3]])
  #expect(json["error"] == nil)
}

@Test
func failureHasAMachineCodeAndNoSuccessPayload() throws {
  let result = CommandFailure(
    operation: .hover, error: FailureReason(code: .sessionUnavailable, message: "Session expired")
  )
  let json = try #require(
    JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any])
  let error = try #require(json["error"] as? [String: String])
  #expect(error["code"] == "session_unavailable")
  #expect(error["message"] == "Session expired")
  #expect(json["data"] == nil)
}

@Test
func failureCodesHaveDistinctExitStatuses() {
  #expect(CommandFailureCode.invalidInput.exitStatus == .invalidInput)
  #expect(CommandFailureCode.sessionUnavailable.exitStatus == .sessionUnavailable)
  #expect(CommandFailureCode.serverFailure.exitStatus == .serverFailure)
  #expect(CommandFailureCode.unsupported.exitStatus == .unsupported)
  #expect(CommandFailureCode.cancelled.exitStatus == .cancelled)
}

@Test
func harnessesDoNotShareWorkspaceIdentity() {
  let codex = SessionIdentity(canonicalWorkspace: "/workspace/package", harness: .codex)
  let antigravity = SessionIdentity(canonicalWorkspace: "/workspace/package", harness: .antigravity)
  #expect(codex != antigravity)
}

@Test
func workspaceQueriesReuseTheSameLogicalIdentity() {
  let first = SessionIdentity(canonicalWorkspace: "/workspace/package", harness: .codex)
  let second = SessionIdentity(canonicalWorkspace: "/workspace/package", harness: .codex)
  #expect(Set([first, second]).count == 1)
}

@Test
func differentWorkspacesHaveDifferentIdentitiesWithinOneHarness() {
  let first = SessionIdentity(canonicalWorkspace: "/workspace/first", harness: .codex)
  let second = SessionIdentity(canonicalWorkspace: "/workspace/second", harness: .codex)
  #expect(first != second)
}

@Test
func navigationPayloadsRoundTripThroughJSON() throws {
  let range = SourceRange(
    start: try SourcePosition(line: 1, column: 2),
    end: try SourcePosition(line: 1, column: 5))
  let definition = DefinitionPayload(locations: [
    DefinitionLocation(file: "/workspace/Sources/A.swift", range: range)
  ])
  let hover = HoverPayload(contents: "func greet()", format: .markdown, range: range)
  let symbols = SymbolsPayload(
    file: "/workspace/Sources/A.swift",
    symbols: [
      DocumentSymbolItem(
        name: "greet", kind: "function", detail: "() -> Void",
        range: range, selectionRange: range)
    ])
  let status = StatusPayload(
    identity: SessionIdentity(canonicalWorkspace: "/workspace", harness: .codex),
    clientVersion: "1.0.0",
    sourceKit: SourceKitIdentity(
      developerDirectory: "/Xcode", executable: "/Xcode/sourcekit-lsp", fingerprint: "abc"),
    workerPID: 100, sourceKitPID: 200, phase: .ready)

  let encoder = JSONEncoder()
  let decoder = JSONDecoder()
  #expect(
    try decoder.decode(DefinitionPayload.self, from: encoder.encode(definition)) == definition)
  #expect(try decoder.decode(HoverPayload.self, from: encoder.encode(hover)) == hover)
  #expect(try decoder.decode(SymbolsPayload.self, from: encoder.encode(symbols)) == symbols)
  #expect(try decoder.decode(StatusPayload.self, from: encoder.encode(status)) == status)
}

@Test
func definitionNormalizationConvertsUTF16PositionsAndLocationLinks() throws {
  let targetURL = URL(fileURLWithPath: "/workspace/Sources/Target.swift")
  let text = "let 🌊 = 1\nfunc greet() {}\n"
  let response = LocationsOrLocationLinksResponse.locationLinks([
    LocationLink(
      targetUri: DocumentURI(targetURL),
      targetRange: Position(line: 1, utf16index: 0)..<Position(line: 1, utf16index: 15),
      targetSelectionRange: Position(line: 1, utf16index: 5)..<Position(line: 1, utf16index: 10))
  ])
  let payload = try NavigationPayloads.definition(from: response) { url in
    #expect(url.path == targetURL.standardizedFileURL.resolvingSymlinksInPath().path)
    return text
  }
  let expectedRange = SourceRange(
    start: try SourcePosition(line: 2, column: 6),
    end: try SourcePosition(line: 2, column: 11))
  #expect(
    payload
      == DefinitionPayload(locations: [
        DefinitionLocation(
          file: targetURL.standardizedFileURL.resolvingSymlinksInPath().path, range: expectedRange)
      ]))
}

@Test
func hoverNormalizationHandlesMarkupAndNonBMPColumns() throws {
  let text = "let 🌊name = 1\n"
  let response = HoverResponse(
    contents: .markupContent(
      MarkupContent(kind: .markdown, value: "```swift\nlet 🌊name: Int\n```")),
    range: Position(line: 0, utf16index: 4)..<Position(line: 0, utf16index: 10))
  let payload = try NavigationPayloads.hover(from: response, in: text)
  let expectedRange = SourceRange(
    start: try SourcePosition(line: 1, column: 5),
    end: try SourcePosition(line: 1, column: 10))
  #expect(
    payload
      == HoverPayload(
        contents: "```swift\nlet 🌊name: Int\n```", format: .markdown, range: expectedRange))
}

@Test
func symbolsNormalizationMapsHierarchyAndSymbolKinds() throws {
  let text = "struct Box {\n  let 🌊x: Int\n}\n"
  let child = DocumentSymbol(
    name: "🌊x", detail: "Int", kind: .property,
    range: Position(line: 1, utf16index: 2)..<Position(line: 1, utf16index: 13),
    selectionRange: Position(line: 1, utf16index: 6)..<Position(line: 1, utf16index: 9))
  let parent = DocumentSymbol(
    name: "Box", kind: .struct,
    range: Position(line: 0, utf16index: 0)..<Position(line: 2, utf16index: 1),
    selectionRange: Position(line: 0, utf16index: 7)..<Position(line: 0, utf16index: 10),
    children: [child])
  let payload = try NavigationPayloads.symbols(
    from: .documentSymbols([parent]), file: "/workspace/Sources/Box.swift", in: text)
  #expect(payload.file == "/workspace/Sources/Box.swift")
  let firstSymbol = try #require(payload.symbols.first)
  #expect(firstSymbol.kind == "struct")
  let firstChild = try #require(firstSymbol.children.first)
  #expect(firstChild.kind == "property")
  #expect(
    firstChild.selectionRange
      == SourceRange(
        start: try SourcePosition(line: 2, column: 7),
        end: try SourcePosition(line: 2, column: 9)))
}

@Test
func indexedOperationsAndPayloadsRoundTripThroughJSON() throws {
  #expect(NavigationOperation.references.rawValue == "references")
  #expect(NavigationOperation.implementations.rawValue == "implementations")
  #expect(NavigationOperation.workspaceSymbols.rawValue == "workspace-symbols")
  #expect(WorkerOperation.references.rawValue == "references")
  #expect(WorkerOperation.implementations.rawValue == "implementations")
  #expect(WorkerOperation.workspaceSymbols.rawValue == "workspaceSymbols")

  let range = SourceRange(
    start: try SourcePosition(line: 1, column: 2),
    end: try SourcePosition(line: 1, column: 6))
  let location = DefinitionLocation(file: "/workspace/Sources/A.swift", range: range)
  let references = ReferencesPayload(locations: [location])
  let implementations = ImplementationsPayload(locations: [location])
  let workspaceSymbols = WorkspaceSymbolsPayload(
    query: "Greet",
    symbols: [
      SwiftLSPCore.WorkspaceSymbolItem(
        name: "Greeter", kind: "struct", containerName: "Module",
        file: "/workspace/Sources/A.swift", range: range),
      SwiftLSPCore.WorkspaceSymbolItem(
        name: "greet", kind: "function",
        file: "/workspace/Sources/B.swift"),
    ])
  let readiness = IndexReadiness(
    state: .indexing,
    activeTasks: ["indexing-1"],
    capabilities: IndexedCapabilities(
      references: true, implementations: false, workspaceSymbols: true))
  let status = StatusPayload(
    identity: SessionIdentity(canonicalWorkspace: "/workspace", harness: .codex),
    phase: .ready,
    readiness: readiness)

  let encoder = JSONEncoder()
  let decoder = JSONDecoder()
  #expect(
    try decoder.decode(ReferencesPayload.self, from: encoder.encode(references)) == references)
  #expect(
    try decoder.decode(ImplementationsPayload.self, from: encoder.encode(implementations))
      == implementations)
  #expect(
    try decoder.decode(WorkspaceSymbolsPayload.self, from: encoder.encode(workspaceSymbols))
      == workspaceSymbols)
  #expect(try decoder.decode(StatusPayload.self, from: encoder.encode(status)) == status)
}

@Test
func indexedCapabilitiesCheckMatchesAdvertisedOperations() {
  let capabilities = IndexedCapabilities(
    references: true, implementations: false, workspaceSymbols: true)
  #expect(capabilities.supports(.definition))
  #expect(capabilities.supports(.hover))
  #expect(capabilities.supports(.symbols))
  #expect(capabilities.supports(.status))
  #expect(capabilities.supports(.references))
  #expect(!capabilities.supports(.implementations))
  #expect(capabilities.supports(.workspaceSymbols))
  #expect(ResultLimits.clamp(-5) == 0)
  #expect(ResultLimits.clamp(ResultLimits.maximumLimit + 50) == ResultLimits.maximumLimit)
}

@Test
func referencesNormalizationConvertsUTF16AndTruncatesAtLimit() throws {
  let targetURL = URL(fileURLWithPath: "/workspace/Sources/Refs.swift")
  let canonicalPath = targetURL.standardizedFileURL.resolvingSymlinksInPath().path
  let text = "let 🌊 = 1\nlet a = 🌊\nlet b = 🌊\n"
  let locations = [
    Location(
      uri: DocumentURI(targetURL),
      range: Position(line: 0, utf16index: 4)..<Position(line: 0, utf16index: 6)),
    Location(
      uri: DocumentURI(targetURL),
      range: Position(line: 1, utf16index: 8)..<Position(line: 1, utf16index: 10)),
    Location(
      uri: DocumentURI(targetURL),
      range: Position(line: 2, utf16index: 8)..<Position(line: 2, utf16index: 10)),
  ]

  let bounded = try NavigationPayloads.references(from: locations, limit: 2) { _ in text }
  #expect(bounded.coverage == .truncated)
  #expect(
    bounded.payload
      == ReferencesPayload(locations: [
        DefinitionLocation(
          file: canonicalPath,
          range: SourceRange(
            start: try SourcePosition(line: 1, column: 5),
            end: try SourcePosition(line: 1, column: 6))),
        DefinitionLocation(
          file: canonicalPath,
          range: SourceRange(
            start: try SourcePosition(line: 2, column: 9),
            end: try SourcePosition(line: 2, column: 10))),
      ]))

  let complete = try NavigationPayloads.references(from: locations, limit: 3) { _ in text }
  #expect(complete.coverage == .complete)
  #expect(complete.payload.locations.count == 3)
}

@Test
func implementationsNormalizationHandlesLocationLinksAndTruncation() throws {
  let targetURL = URL(fileURLWithPath: "/workspace/Sources/Impl.swift")
  let canonicalPath = targetURL.standardizedFileURL.resolvingSymlinksInPath().path
  let text = "struct 🌊Impl: Proto {}\nstruct Second: Proto {}\n"
  let response = LocationsOrLocationLinksResponse.locationLinks([
    LocationLink(
      targetUri: DocumentURI(targetURL),
      targetRange: Position(line: 0, utf16index: 0)..<Position(line: 0, utf16index: 22),
      targetSelectionRange: Position(line: 0, utf16index: 7)..<Position(line: 0, utf16index: 13)),
    LocationLink(
      targetUri: DocumentURI(targetURL),
      targetRange: Position(line: 1, utf16index: 0)..<Position(line: 1, utf16index: 23),
      targetSelectionRange: Position(line: 1, utf16index: 7)..<Position(line: 1, utf16index: 13)),
  ])

  let bounded = try NavigationPayloads.implementations(from: response, limit: 1) { _ in text }
  #expect(bounded.coverage == .truncated)
  #expect(
    bounded.payload
      == ImplementationsPayload(locations: [
        DefinitionLocation(
          file: canonicalPath,
          range: SourceRange(
            start: try SourcePosition(line: 1, column: 8),
            end: try SourcePosition(line: 1, column: 13)))
      ]))
}

@Test
func workspaceSymbolsNormalizationHandlesBothItemShapesAndTruncation() throws {
  let firstURL = URL(fileURLWithPath: "/workspace/Sources/First.swift")
  let secondURL = URL(fileURLWithPath: "/workspace/Sources/Second.swift")
  let firstPath = firstURL.standardizedFileURL.resolvingSymlinksInPath().path
  let secondPath = secondURL.standardizedFileURL.resolvingSymlinksInPath().path
  let text = "struct 🌊Box {}\n"
  let response: [LanguageServerProtocol.WorkspaceSymbolItem] = [
    .symbolInformation(
      SymbolInformation(
        name: "🌊Box",
        kind: .struct,
        location: Location(
          uri: DocumentURI(firstURL),
          range: Position(line: 0, utf16index: 7)..<Position(line: 0, utf16index: 12)),
        containerName: "Demo")),
    .workspaceSymbol(
      WorkspaceSymbol(
        name: "Second",
        kind: .class,
        containerName: nil,
        location: .uri(.init(uri: DocumentURI(secondURL))))),
    .workspaceSymbol(
      WorkspaceSymbol(
        name: "Third",
        kind: .function,
        location: .location(
          Location(
            uri: DocumentURI(firstURL),
            range: Position(line: 0, utf16index: 0)..<Position(line: 0, utf16index: 6))))),
  ]

  let bounded = try NavigationPayloads.workspaceSymbols(
    from: response, query: "Box", limit: 2
  ) { _ in text }
  #expect(bounded.coverage == .truncated)
  #expect(
    bounded.payload
      == WorkspaceSymbolsPayload(
        query: "Box",
        symbols: [
          SwiftLSPCore.WorkspaceSymbolItem(
            name: "🌊Box", kind: "struct", containerName: "Demo", file: firstPath,
            range: SourceRange(
              start: try SourcePosition(line: 1, column: 8),
              end: try SourcePosition(line: 1, column: 12))),
          SwiftLSPCore.WorkspaceSymbolItem(
            name: "Second", kind: "class", containerName: nil, file: secondPath, range: nil),
        ]))
}
