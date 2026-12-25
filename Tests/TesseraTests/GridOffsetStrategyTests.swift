// By Dennis Müller

import CoreGraphics
import Foundation
@testable import Tessera
@testable import TesseraCore
@testable import TesseraPlacementEngines
import Testing

@Test func `row shift fraction one applies full cell shift`() {
  let size = CGSize(width: 200, height: 200)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 2, rows: 2),
    offsetStrategy: .rowShift(fraction: 1),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(placed.count == 4)
  #expect(placed[0].position == CGPoint(x: 50, y: 50))
  #expect(placed[1].position == CGPoint(x: 150, y: 50))
  #expect(placed[2].position == CGPoint(x: 150, y: 150))
  #expect(placed[3].position == CGPoint(x: 50, y: 150))
}

@Test func `row shift supports values greater than one`() {
  let size = CGSize(width: 200, height: 200)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 4, rows: 2),
    offsetStrategy: .rowShift(fraction: 1.25),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(placed.count == 8)
  #expect(placed[4].position == CGPoint(x: 87.5, y: 150))
  #expect(placed[7].position == CGPoint(x: 37.5, y: 150))
}

@Test func `checker shift fraction one applies full cell shift`() {
  let size = CGSize(width: 200, height: 200)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 2, rows: 2),
    offsetStrategy: .checkerShift(fraction: 1),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(placed.count == 4)
  #expect(placed[0].position == CGPoint(x: 50, y: 50))
  #expect(placed[1].position == CGPoint(x: 50, y: 150))
  #expect(placed[2].position == CGPoint(x: 150, y: 50))
  #expect(placed[3].position == CGPoint(x: 150, y: 150))
}

@Test func `row shift zero does not force even row count under wrapping`() {
  let size = CGSize(width: 300, height: 300)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 3, rows: 3),
    offsetStrategy: .rowShift(fraction: 0),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(placed.count == 9)
}

@Test func `column shift zero does not force even column count under wrapping`() {
  let size = CGSize(width: 300, height: 300)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 3, rows: 3),
    offsetStrategy: .columnShift(fraction: 0),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(placed.count == 9)
}

@Test func `checker shift zero does not force even counts under wrapping`() {
  let size = CGSize(width: 300, height: 300)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 3, rows: 3),
    offsetStrategy: .checkerShift(fraction: 0),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(placed.count == 9)
}

@Test func `row shift non zero forces even row count under wrapping`() {
  let size = CGSize(width: 300, height: 300)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 3, rows: 3),
    offsetStrategy: .rowShift(fraction: 0.25),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(placed.count == 12)
}

@Test func `column shift non zero forces even column count under wrapping`() {
  let size = CGSize(width: 300, height: 300)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 3, rows: 3),
    offsetStrategy: .columnShift(fraction: 0.25),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(placed.count == 12)
}

@Test func `checker shift non zero forces even counts under wrapping`() {
  let size = CGSize(width: 300, height: 300)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 3, rows: 3),
    offsetStrategy: .checkerShift(fraction: 0.25),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(placed.count == 16)
}

@Test func `fixed sizing with non zero checker shift does not force even visible counts under wrapping`() {
  let configuration = PlacementModel.Grid(
    sizing: .fixed(
      cellSize: CGSize(width: 40, height: 40),
      origin: CGPoint(x: 10, y: 10),
    ),
    offsetStrategy: .checkerShift(fraction: 0.25),
  )

  let resolvedGrid = GridShapePlacementEngine.resolveGrid(
    for: CGSize(width: 70, height: 70),
    configuration: configuration,
    edgeBehavior: .seamlessWrapping,
  )
  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: CGSize(width: 70, height: 70),
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(resolvedGrid.columnCount == 3)
  #expect(resolvedGrid.rowCount == 3)
  #expect(placed.count == 9)
}

@Test func `row shift negative acts as zero`() {
  let size = CGSize(width: 300, height: 300)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 3, rows: 3),
    offsetStrategy: .rowShift(fraction: -1),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(placed.count == 9)
  #expect(placed[3].position == CGPoint(x: 50, y: 150))
}

@Test func `row shift na N acts as zero`() {
  let size = CGSize(width: 300, height: 300)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 3, rows: 3),
    offsetStrategy: .rowShift(fraction: Double.nan),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(placed.count == 9)
  #expect(placed[3].position == CGPoint(x: 50, y: 150))
}

@Test func `large row shift culls in finite but not in wrapping`() {
  let size = CGSize(width: 200, height: 200)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 4, rows: 4),
    offsetStrategy: .rowShift(fraction: 2),
  )

  let placedFinite = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .finite,
    configuration: configuration,
  )

  let placedWrapped = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeTestSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .seamlessWrapping,
    configuration: configuration,
  )

  #expect(placedFinite.count == 12)
  #expect(placedWrapped.count == 16)
}

@Test func `grid placement respects rotation range`() {
  let size = CGSize(width: 200, height: 100)

  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 2, rows: 1),
    offsetStrategy: .none,
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [makeRotationRangeSymbolDescriptor()],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .finite,
    configuration: configuration,
  )

  #expect(placed.count == 2)
  let expectedFirst = expectedRotationRadians(
    rangeDegrees: 0...180,
    baseSeed: configuration.seed,
    rowIndex: 0,
    columnIndex: 0,
    symbolIndex: 0,
  )
  let expectedSecond = expectedRotationRadians(
    rangeDegrees: 0...180,
    baseSeed: configuration.seed,
    rowIndex: 0,
    columnIndex: 1,
    symbolIndex: 1,
  )

  #expect(abs(placed[0].rotationRadians - expectedFirst) < 0.000001)
  #expect(abs(placed[1].rotationRadians - expectedSecond) < 0.000001)
}

private func makeTestSymbolDescriptor() -> ShapePlacementEngine.PlacementSymbolDescriptor {
  ShapePlacementEngine.PlacementSymbolDescriptor(
    id: UUID(),
    weight: 1,
    allowedRotationRangeDegrees: 0...0,
    resolvedScaleRange: 1...1,
    collisionShape: .circle(center: .zero, radius: 1),
  )
}

private func makeRotationRangeSymbolDescriptor() -> ShapePlacementEngine.PlacementSymbolDescriptor {
  ShapePlacementEngine.PlacementSymbolDescriptor(
    id: UUID(),
    weight: 1,
    allowedRotationRangeDegrees: 0...180,
    resolvedScaleRange: 1...1,
    collisionShape: .circle(center: .zero, radius: 1),
  )
}

private func expectedRotationRadians(
  rangeDegrees: ClosedRange<Double>,
  baseSeed: UInt64,
  rowIndex: Int,
  columnIndex: Int,
  symbolIndex: Int,
) -> Double {
  let lower = rangeDegrees.lowerBound
  let upper = rangeDegrees.upperBound
  guard upper > lower else {
    return lower * Double.pi / 180
  }

  let seed = gridRotationSeed(
    baseSeed: baseSeed,
    rowIndex: rowIndex,
    columnIndex: columnIndex,
    symbolIndex: symbolIndex,
  )
  var generator = SeededGenerator(seed: seed)
  let degrees = Double.random(in: lower...upper, using: &generator)
  return degrees * Double.pi / 180
}

private func gridRotationSeed(
  baseSeed: UInt64,
  rowIndex: Int,
  columnIndex: Int,
  symbolIndex: Int,
) -> UInt64 {
  var seed = baseSeed &* 0xD6E8_FEB8_6659_FD93
  seed ^= UInt64(truncatingIfNeeded: rowIndex) &* 0x9E37_79B9_7F4A_7C15
  seed ^= UInt64(truncatingIfNeeded: columnIndex) &* 0xBF58_476D_1CE4_E5B9
  seed ^= UInt64(truncatingIfNeeded: symbolIndex) &* 0x94D0_49BB_1331_11EB
  seed ^= seed >> 29
  return seed
}
