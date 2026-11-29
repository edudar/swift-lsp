import SwiftLSPCore
import Testing

@Test
func positionConvertsNonBMPScalar() throws {
  let position = try SourcePosition(line: 1, column: 3)
  let wire = try position.utf16Coordinates(in: "🌊x")
  #expect(wire.line == 0)
  #expect(wire.character == 3)
}

@Test
func combiningScalarsRemainSeparateColumns() throws {
  let position = try SourcePosition.fromUTF16(line: 0, character: 1, in: "e\u{301}")
  #expect(position.column == 2)
}

@Test(arguments: ["\n", "\r\n", "\r"])
func lineEndingsPreserveTrailingEmptyLine(separator: String) throws {
  let position = try SourcePosition(line: 2, column: 1)
  let wire = try position.utf16Coordinates(in: "first" + separator)
  #expect(wire.line == 1)
  #expect(wire.character == 0)
}

@Test
func emptyDocumentHasAValidStartPosition() throws {
  let position = try SourcePosition(line: 1, column: 1)
  #expect(try position.utf16Coordinates(in: "").character == 0)
}

@Test
func surrogateInteriorIsRejected() {
  #expect(throws: PositionError.splitSurrogate) {
    try SourcePosition.fromUTF16(line: 0, character: 1, in: "🌊")
  }
}

@Test
func nonPositiveCoordinatesAreRejected() {
  #expect(throws: PositionError.nonPositiveCoordinate) {
    try SourcePosition(line: 0, column: 1)
  }
}

@Test
func missingLineIsRejected() throws {
  let position = try SourcePosition(line: 2, column: 1)
  #expect(throws: PositionError.lineOutOfBounds) {
    try position.utf16Coordinates(in: "one line")
  }
}

@Test
func columnBeyondEndIsRejected() throws {
  let position = try SourcePosition(line: 1, column: 3)
  #expect(throws: PositionError.columnOutOfBounds) {
    try position.utf16Coordinates(in: "x")
  }
}

@Test
func inverseConversionIncludesLineAndColumnBases() throws {
  let position = try SourcePosition.fromUTF16(line: 1, character: 3, in: "first\n🌊x")
  #expect(try position == SourcePosition(line: 2, column: 3))
}

@Test
func maximumWireLineIsRejectedWithoutOverflow() {
  #expect(throws: PositionError.lineOutOfBounds) {
    try SourcePosition.fromUTF16(line: Int.max, character: 0, in: "text")
  }
}
