package enum PositionError: Error, Equatable {
  case nonPositiveCoordinate
  case lineOutOfBounds
  case columnOutOfBounds
  case splitSurrogate
}

/// One-based lines and Unicode-scalar columns, including the position after the last scalar.
package struct SourcePosition: Codable, Hashable, Sendable {
  package let line: Int
  package let column: Int

  package init(line: Int, column: Int) throws {
    guard line > 0, column > 0 else { throw PositionError.nonPositiveCoordinate }
    self.line = line
    self.column = column
  }

  package init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    let line = try container.decode(Int.self, forKey: .line)
    let column = try container.decode(Int.self, forKey: .column)
    try self.init(line: line, column: column)
  }

  package func utf16Coordinates(in text: String) throws -> (line: Int, character: Int) {
    let scalars = try sourceLine(in: text).unicodeScalars
    guard column - 1 <= scalars.count else { throw PositionError.columnOutOfBounds }
    let character = scalars.prefix(column - 1).reduce(0) { $0 + String($1).utf16.count }
    return (line - 1, character)
  }

  package static func fromUTF16(line: Int, character: Int, in text: String) throws -> Self {
    guard line >= 0, character >= 0 else { throw PositionError.nonPositiveCoordinate }
    guard line < Int.max else { throw PositionError.lineOutOfBounds }
    let start = try Self(line: line + 1, column: 1)
    var offset = 0
    var column = 1
    for scalar in try start.sourceLine(in: text).unicodeScalars {
      if offset == character { return try Self(line: line + 1, column: column) }
      offset += String(scalar).utf16.count
      guard offset <= character else { throw PositionError.splitSurrogate }
      column += 1
    }
    guard offset == character else { throw PositionError.columnOutOfBounds }
    return try Self(line: line + 1, column: column)
  }

  private func sourceLine(in text: String) throws -> Substring {
    let lines = text.split(omittingEmptySubsequences: false) {
      $0 == "\n" || $0 == "\r\n" || $0 == "\r"
    }
    guard line <= lines.count else { throw PositionError.lineOutOfBounds }
    return lines[line - 1]
  }
}

/// One-based Unicode-scalar source span.
package struct SourceRange: Codable, Hashable, Sendable {
  package let start: SourcePosition
  package let end: SourcePosition

  package init(start: SourcePosition, end: SourcePosition) {
    self.start = start
    self.end = end
  }
}
