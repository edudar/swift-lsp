import Foundation
import LanguageServerProtocol
import SwiftLSPCore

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
    guard let response else { return DefinitionPayload(locations: []) }
    var textCache: [URL: String] = [:]
    func text(for url: URL) throws -> String {
      if let cached = textCache[url] { return cached }
      let loaded = try readText(url)
      textCache[url] = loaded
      return loaded
    }

    switch response {
    case .locations(let locations):
      let items = try locations.compactMap { location -> DefinitionLocation? in
        guard let url = location.uri.fileURL?.standardizedFileURL.resolvingSymlinksInPath() else {
          return nil
        }
        let content = try text(for: url)
        let range = try sourceRange(from: location.range, in: content)
        return DefinitionLocation(file: url.path, range: range)
      }
      return DefinitionPayload(locations: items)
    case .locationLinks(let links):
      let items = try links.compactMap { link -> DefinitionLocation? in
        guard let url = link.targetUri.fileURL?.standardizedFileURL.resolvingSymlinksInPath()
        else { return nil }
        let content = try text(for: url)
        let range = try sourceRange(from: link.targetSelectionRange, in: content)
        return DefinitionLocation(file: url.path, range: range)
      }
      return DefinitionPayload(locations: items)
    }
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
