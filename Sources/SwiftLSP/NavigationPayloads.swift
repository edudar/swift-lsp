import Foundation
import LanguageServerProtocol
import SwiftLSPCore

/// Normalized payload paired with its result coverage.
struct BoundedResult<Payload: Equatable & Sendable>: Equatable, Sendable {
  let payload: Payload
  let coverage: ResultCoverage
}

enum NavigationPayloads {
  private static let symbolKindNames: [SymbolKind: String] = [
    .file: "file",
    .module: "module",
    .namespace: "namespace",
    .package: "package",
    .class: "class",
    .method: "method",
    .property: "property",
    .field: "field",
    .constructor: "constructor",
    .enum: "enum",
    .interface: "interface",
    .function: "function",
    .variable: "variable",
    .constant: "constant",
    .string: "string",
    .number: "number",
    .boolean: "boolean",
    .array: "array",
    .object: "object",
    .key: "key",
    .null: "null",
    .enumMember: "enumMember",
    .struct: "struct",
    .event: "event",
    .operator: "operator",
    .typeParameter: "typeParameter",
  ]

  /// Converts an LSP UTF-16 range to a one-based Unicode-scalar range in `text`.
  static func sourceRange(from range: Range<Position>, in text: String) throws -> SourceRange {
    let start = try SourcePosition.fromUTF16(
      line: range.lowerBound.line, character: range.lowerBound.utf16index, in: text)
    let end = try SourcePosition.fromUTF16(
      line: range.upperBound.line, character: range.upperBound.utf16index, in: text)
    return SourceRange(start: start, end: end)
  }

  /// Normalizes a `textDocument/definition` response into canonical file paths and scalar ranges.
  static func definition(
    from response: LocationsOrLocationLinksResponse?,
    readText: (URL) throws -> String = { try String(contentsOf: $0, encoding: .utf8) }
  ) throws -> DefinitionPayload {
    let (locations, _) = try normalizeLocationResponse(response, limit: nil, readText: readText)
    return DefinitionPayload(locations: locations)
  }

  /// Normalizes a `textDocument/hover` response against the queried document `text`.
  static func hover(from response: HoverResponse?, in text: String) throws -> HoverPayload {
    guard let response else { return HoverPayload(contents: nil) }
    let range = try response.range.map { try sourceRange(from: $0, in: text) }
    switch response.contents {
    case .markupContent(let markup):
      let format: HoverFormat = markup.kind == .markdown ? .markdown : .plaintext
      return HoverPayload(contents: markup.value, format: format, range: range)
    case .markedStrings(let strings):
      let joined = strings.map { item in
        switch item {
        case .markdown(let value): value
        case .codeBlock(let language, let value): "```\(language)\n\(value)\n```"
        }
      }.joined(separator: "\n\n")
      return HoverPayload(contents: joined, format: .markdown, range: range)
    }
  }

  /// Normalizes a `textDocument/documentSymbol` response against the queried document `text`.
  static func symbols(
    from response: DocumentSymbolResponse?, file: String, in text: String
  ) throws -> SymbolsPayload {
    guard let response else { return SymbolsPayload(file: file, symbols: []) }
    switch response {
    case .documentSymbols(let symbols):
      return SymbolsPayload(
        file: file, symbols: try symbols.map { try symbolItem(from: $0, in: text) })
    case .symbolInformation(let infos):
      let items = try infos.map { info in
        let range = try sourceRange(from: info.location.range, in: text)
        return DocumentSymbolItem(
          name: info.name, kind: symbolKindName(info.kind), detail: info.containerName,
          range: range, selectionRange: range)
      }
      return SymbolsPayload(file: file, symbols: items)
    }
  }

  /// Normalizes a `textDocument/references` response into canonical paths, scalar ranges, and bounded coverage.
  static func references(
    from response: [Location]?,
    limit: Int = ResultLimits.defaultLimit,
    readText: (URL) throws -> String = { try String(contentsOf: $0, encoding: .utf8) }
  ) throws -> BoundedResult<ReferencesPayload> {
    guard let response else {
      return BoundedResult(payload: ReferencesPayload(locations: []), coverage: .complete)
    }
    let (locations, coverage) = try boundedLocations(
      response, limit: limit, readText: readText
    ) { ($0.uri, $0.range) }
    return BoundedResult(payload: ReferencesPayload(locations: locations), coverage: coverage)
  }

  /// Normalizes a `textDocument/implementation` response into canonical paths, scalar ranges, and bounded coverage.
  static func implementations(
    from response: LocationsOrLocationLinksResponse?,
    limit: Int = ResultLimits.defaultLimit,
    readText: (URL) throws -> String = { try String(contentsOf: $0, encoding: .utf8) }
  ) throws -> BoundedResult<ImplementationsPayload> {
    let (locations, coverage) = try normalizeLocationResponse(
      response, limit: limit, readText: readText)
    return BoundedResult(payload: ImplementationsPayload(locations: locations), coverage: coverage)
  }

  /// Normalizes a `workspace/symbol` response into canonical paths, optional scalar ranges, and bounded coverage.
  static func workspaceSymbols(
    from response: [LanguageServerProtocol.WorkspaceSymbolItem]?,
    query: String,
    limit: Int = ResultLimits.defaultLimit,
    readText: (URL) throws -> String = { try String(contentsOf: $0, encoding: .utf8) }
  ) throws -> BoundedResult<WorkspaceSymbolsPayload> {
    guard let response else {
      return BoundedResult(
        payload: WorkspaceSymbolsPayload(query: query, symbols: []), coverage: .complete)
    }
    let effectiveLimit = ResultLimits.clamp(limit)
    var textCache: [URL: String] = [:]
    var items: [SwiftLSPCore.WorkspaceSymbolItem] = []

    for entry in response {
      let normalized = extractWorkspaceSymbol(entry)
      guard let url = canonicalFileURL(for: normalized.uri) else { continue }
      if items.count >= effectiveLimit {
        return BoundedResult(
          payload: WorkspaceSymbolsPayload(query: query, symbols: items), coverage: .truncated)
      }
      let sourceRange: SourceRange? =
        if let lspRange = normalized.range {
          try sourceRange(
            from: lspRange, in: cachedText(for: url, cache: &textCache, readText: readText))
        } else {
          nil
        }
      items.append(
        SwiftLSPCore.WorkspaceSymbolItem(
          name: normalized.name, kind: symbolKindName(normalized.kind),
          containerName: normalized.containerName, file: url.path, range: sourceRange))
    }

    return BoundedResult(
      payload: WorkspaceSymbolsPayload(query: query, symbols: items), coverage: .complete)
  }

  private static func normalizeLocationResponse(
    _ response: LocationsOrLocationLinksResponse?,
    limit: Int?,
    readText: (URL) throws -> String
  ) throws -> (locations: [DefinitionLocation], coverage: ResultCoverage) {
    guard let response else { return ([], .complete) }
    switch response {
    case .locations(let locations):
      return try boundedLocations(locations, limit: limit, readText: readText) {
        ($0.uri, $0.range)
      }
    case .locationLinks(let links):
      return try boundedLocations(links, limit: limit, readText: readText) {
        ($0.targetUri, $0.targetSelectionRange)
      }
    }
  }

  private static func boundedLocations<Item>(
    _ items: [Item],
    limit: Int?,
    readText: (URL) throws -> String,
    extract: (Item) -> (uri: DocumentURI, range: Range<Position>)
  ) throws -> (locations: [DefinitionLocation], coverage: ResultCoverage) {
    let effectiveLimit = limit.map(ResultLimits.clamp)
    var textCache: [URL: String] = [:]
    var results: [DefinitionLocation] = []

    for item in items {
      let (uri, lspRange) = extract(item)
      guard let url = canonicalFileURL(for: uri) else { continue }
      if let effectiveLimit, results.count >= effectiveLimit {
        return (results, .truncated)
      }
      let content = try cachedText(for: url, cache: &textCache, readText: readText)
      let range = try sourceRange(from: lspRange, in: content)
      results.append(DefinitionLocation(file: url.path, range: range))
    }
    return (results, .complete)
  }

  private static func extractWorkspaceSymbol(
    _ entry: LanguageServerProtocol.WorkspaceSymbolItem
  ) -> (
    name: String, kind: SymbolKind, containerName: String?, uri: DocumentURI,
    range: Range<Position>?
  ) {
    switch entry {
    case .symbolInformation(let info):
      (info.name, info.kind, info.containerName, info.location.uri, info.location.range)
    case .workspaceSymbol(let symbol):
      switch symbol.location {
      case .location(let location):
        (symbol.name, symbol.kind, symbol.containerName, location.uri, location.range)
      case .uri(let container):
        (symbol.name, symbol.kind, symbol.containerName, container.uri, nil)
      }
    }
  }

  private static func canonicalFileURL(for uri: DocumentURI) -> URL? {
    uri.fileURL?.standardizedFileURL.resolvingSymlinksInPath()
  }

  private static func cachedText(
    for url: URL,
    cache: inout [URL: String],
    readText: (URL) throws -> String
  ) throws -> String {
    if let cached = cache[url] { return cached }
    let loaded = try readText(url)
    cache[url] = loaded
    return loaded
  }

  private static func symbolItem(
    from symbol: DocumentSymbol, in text: String
  ) throws -> DocumentSymbolItem {
    let range = try sourceRange(from: symbol.range, in: text)
    let selectionRange = try sourceRange(from: symbol.selectionRange, in: text)
    let children = try (symbol.children ?? []).map { try symbolItem(from: $0, in: text) }
    return DocumentSymbolItem(
      name: symbol.name, kind: symbolKindName(symbol.kind), detail: symbol.detail,
      range: range, selectionRange: selectionRange, children: children)
  }

  private static func symbolKindName(_ kind: SymbolKind) -> String {
    symbolKindNames[kind] ?? "unknown(\(kind.rawValue))"
  }
}
