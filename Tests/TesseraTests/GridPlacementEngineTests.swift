// By Dennis Müller

import CoreGraphics
import Foundation
@testable import Tessera
@testable import TesseraPlacementEngines
import Testing

@Test func `grid placement returns empty when no symbols are provided`() {
  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: CGSize(width: 200, height: 120),
    symbolDescriptors: [],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .finite,
    configuration: PlacementModel.Grid(
      sizing: .count(columns: 4, rows: 3),
      offsetStrategy: .none,
      symbolOrder: .rowMajor,
      seed: 9,
    ),
  )

  #expect(placed.isEmpty)
}

@Test func `grid rotation varies across different seeds`() throws {
  let size = CGSize(width: 320, height: 200)
  let symbol = try makeGridSymbolDescriptor(
    id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000021")),
    allowedRotationRangeDegrees: 5...175,
  )

  let first = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [symbol],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .finite,
    configuration: PlacementModel.Grid(
      sizing: .count(columns: 6, rows: 4),
      offsetStrategy: .none,
      symbolOrder: .rowMajor,
      seed: 1,
    ),
  )
  let second = GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: [symbol],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .finite,
    configuration: PlacementModel.Grid(
      sizing: .count(columns: 6, rows: 4),
      offsetStrategy: .none,
      symbolOrder: .rowMajor,
      seed: 2,
    ),
  )

  #expect(first.count == second.count)
  #expect(first.map(\.rotationRadians) != second.map(\.rotationRadians))
}

@Test func `fixed grid resolve grid includes intersecting cells for positive origin`() {
  let configuration = PlacementModel.Grid(
    sizing: .fixed(
      cellSize: CGSize(width: 40, height: 40),
      origin: CGPoint(x: 15, y: 10),
    ),
  )

  let resolvedGrid = GridShapePlacementEngine.resolveGrid(
    for: CGSize(width: 95, height: 70),
    configuration: configuration,
    edgeBehavior: .finite,
  )

  #expect(resolvedGrid.sizingSource == .fixed)
  #expect(resolvedGrid.columnRange == -1..<2)
  #expect(resolvedGrid.rowRange == -1..<2)
  #expect(resolvedGrid.columnCount == 3)
  #expect(resolvedGrid.rowCount == 3)
  #expect(resolvedGrid.cellSize == CGSize(width: 40, height: 40))
  #expect(resolvedGrid.x(forLatticeColumn: -1) == -25)
  #expect(resolvedGrid.x(forLatticeColumn: 0) == 15)
  #expect(resolvedGrid.y(forLatticeRow: -1) == -30)
  #expect(resolvedGrid.y(forLatticeRow: 0) == 10)
}

@Test func `fixed grid resolve grid includes intersecting cells for negative origin`() {
  let configuration = PlacementModel.Grid(
    sizing: .fixed(
      cellSize: CGSize(width: 40, height: 30),
      origin: CGPoint(x: -12, y: -18),
    ),
  )

  let resolvedGrid = GridShapePlacementEngine.resolveGrid(
    for: CGSize(width: 95, height: 70),
    configuration: configuration,
    edgeBehavior: .finite,
  )

  #expect(resolvedGrid.sizingSource == .fixed)
  #expect(resolvedGrid.columnRange == 0..<3)
  #expect(resolvedGrid.rowRange == 0..<3)
  #expect(resolvedGrid.cellSize == CGSize(width: 40, height: 30))
  #expect(resolvedGrid.x(forLatticeColumn: 0) == -12)
  #expect(resolvedGrid.x(forLatticeColumn: 2) == 68)
  #expect(resolvedGrid.y(forLatticeRow: 0) == -18)
  #expect(resolvedGrid.y(forLatticeRow: 2) == 42)
}

@Test func `fixed grid resolve grid clamps tiny cell dimensions to minimum size`() {
  let configuration = PlacementModel.Grid(
    sizing: .fixed(
      cellSize: CGSize(width: 0.01, height: 0.25),
      origin: .zero,
    ),
  )

  let resolvedGrid = GridShapePlacementEngine.resolveGrid(
    for: CGSize(width: 64, height: 32),
    configuration: configuration,
    edgeBehavior: .finite,
  )

  #expect(resolvedGrid.cellSize == CGSize(width: 1, height: 1))
  #expect(resolvedGrid.columnRange == 0..<64)
  #expect(resolvedGrid.rowRange == 0..<32)
}

@Test func `fixed grid resolve grid caps visible window for large finite range`() {
  let configuration = PlacementModel.Grid(
    sizing: .fixed(
      cellSize: CGSize(width: 1, height: 1),
      origin: .zero,
    ),
  )

  let resolvedGrid = GridShapePlacementEngine.resolveGrid(
    for: CGSize(width: 5000, height: 5000),
    configuration: configuration,
    edgeBehavior: .finite,
  )

  #expect(resolvedGrid.columnCount == GridShapePlacementEngine.maximumFixedVisibleCellCountPerAxis)
  #expect(resolvedGrid.rowCount == GridShapePlacementEngine.maximumFixedVisibleCellCountPerAxis)
}

@Test func `fixed grid resolve grid clamps huge finite origins without overflow`() {
  let configuration = PlacementModel.Grid(
    sizing: .fixed(
      cellSize: CGSize(width: 40, height: 40),
      origin: CGPoint(
        x: CGFloat.greatestFiniteMagnitude,
        y: -CGFloat.greatestFiniteMagnitude,
      ),
    ),
  )

  let resolvedGrid = GridShapePlacementEngine.resolveGrid(
    for: CGSize(width: 120, height: 120),
    configuration: configuration,
    edgeBehavior: .finite,
  )

  #expect(resolvedGrid.columnCount == 1)
  #expect(resolvedGrid.rowCount == 1)
  #expect(resolvedGrid.columnRange.count == 1)
  #expect(resolvedGrid.rowRange.count == 1)
}

@Test func `fixed grid placement with huge finite origin returns safely`() throws {
  let symbol = try ShapePlacementEngine.PlacementSymbolDescriptor(
    id: #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000A0")),
    weight: 1,
    allowedRotationRangeDegrees: 0...0,
    resolvedScaleRange: 1...1,
    collisionShape: .circle(center: .zero, radius: 0.1),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: CGSize(width: 120, height: 120),
    symbolDescriptors: [symbol],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .finite,
    configuration: PlacementModel.Grid(
      sizing: .fixed(
        cellSize: CGSize(width: 40, height: 40),
        origin: CGPoint(
          x: CGFloat.greatestFiniteMagnitude,
          y: CGFloat.greatestFiniteMagnitude,
        ),
      ),
      symbolOrder: .rowMajor,
      seed: 7,
    ),
  )

  #expect(placed.isEmpty)
}

@Test func `fixed grid placement uses origin relative to placement bounds`() throws {
  let firstSymbolID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000090"))
  let secondSymbolID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000091"))
  let symbols = [
    ShapePlacementEngine.PlacementSymbolDescriptor(
      id: firstSymbolID,
      weight: 1,
      allowedRotationRangeDegrees: 5...175,
      resolvedScaleRange: 1...1,
      collisionShape: .circle(center: .zero, radius: 1),
    ),
    ShapePlacementEngine.PlacementSymbolDescriptor(
      id: secondSymbolID,
      weight: 1,
      allowedRotationRangeDegrees: 5...175,
      resolvedScaleRange: 1...1,
      collisionShape: .circle(center: .zero, radius: 1),
    ),
  ]

  let first = GridShapePlacementEngine.placeSymbolDescriptors(
    in: CGSize(width: 220, height: 80),
    symbolDescriptors: symbols,
    pinnedSymbolDescriptors: [],
    edgeBehavior: .finite,
    configuration: PlacementModel.Grid(
      sizing: .fixed(
        cellSize: CGSize(width: 40, height: 40),
        origin: .zero,
      ),
      symbolOrder: .randomWeightedPerCell,
      seed: 77,
    ),
    placementBounds: CGRect(x: 0, y: 0, width: 120, height: 40),
  )
  let second = GridShapePlacementEngine.placeSymbolDescriptors(
    in: CGSize(width: 220, height: 80),
    symbolDescriptors: symbols,
    pinnedSymbolDescriptors: [],
    edgeBehavior: .finite,
    configuration: PlacementModel.Grid(
      sizing: .fixed(
        cellSize: CGSize(width: 40, height: 40),
        origin: CGPoint(x: -40, y: 0),
      ),
      symbolOrder: .randomWeightedPerCell,
      seed: 77,
    ),
    placementBounds: CGRect(x: 40, y: 0, width: 120, height: 40),
  )

  let sharedFirst = placementSnapshots(in: first, xRange: 40..<120)
  let sharedSecond = placementSnapshots(in: second, xRange: 40..<120)

  #expect(sharedFirst == sharedSecond)
  #expect(sharedFirst.map(\.position) == [CGPoint(x: 60, y: 20), CGPoint(x: 100, y: 20)])
}

@Test func `fixed grid placement keeps only symbols that intersect the finite canvas`() throws {
  let symbol = try ShapePlacementEngine.PlacementSymbolDescriptor(
    id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000092")),
    weight: 1,
    allowedRotationRangeDegrees: 0...0,
    resolvedScaleRange: 1...1,
    collisionShape: .circle(center: .zero, radius: 1),
  )

  let placed = GridShapePlacementEngine.placeSymbolDescriptors(
    in: CGSize(width: 95, height: 70),
    symbolDescriptors: [symbol],
    pinnedSymbolDescriptors: [],
    edgeBehavior: .finite,
    configuration: PlacementModel.Grid(
      sizing: .fixed(
        cellSize: CGSize(width: 40, height: 40),
        origin: CGPoint(x: 15, y: 10),
      ),
      symbolOrder: .rowMajor,
      seed: 5,
    ),
  )

  // The left column and top row have visible cells, but their symbols miss the canvas.
  // The bottom row is centered on the edge, so half of each circle is visible.
  #expect(placed.map(\.position) == [
    CGPoint(x: 35, y: 30), CGPoint(x: 75, y: 30),
    CGPoint(x: 35, y: 70), CGPoint(x: 75, y: 70),
  ])
}

@Test func `grid weighted choice is deterministic for same seed and varies across seeds`() throws {
  let size = CGSize(width: 320, height: 240)
  let choiceSymbolID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000030"))
  let firstVariantID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000031"))
  let secondVariantID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000032"))
  let choiceSymbol = makeChoiceSymbolDescriptor(
    id: choiceSymbolID,
    strategy: .weightedRandom,
    choices: [
      makeGridSymbolDescriptor(
        id: firstVariantID,
        allowedRotationRangeDegrees: 0...0,
      ),
      makeGridSymbolDescriptor(
        id: secondVariantID,
        allowedRotationRangeDegrees: 0...0,
      ),
    ],
  )

  let first = placeGrid(
    size: size,
    symbolDescriptors: [choiceSymbol],
    seed: 7,
    columnCount: 6,
    rowCount: 5,
  )
  let second = placeGrid(
    size: size,
    symbolDescriptors: [choiceSymbol],
    seed: 7,
    columnCount: 6,
    rowCount: 5,
  )
  let third = placeGrid(
    size: size,
    symbolDescriptors: [choiceSymbol],
    seed: 8,
    columnCount: 6,
    rowCount: 5,
  )

  #expect(first.map(\.renderSymbolId) == second.map(\.renderSymbolId))
  #expect(first.map(\.renderSymbolId) != third.map(\.renderSymbolId))
  #expect(first.allSatisfy { $0.symbolId == choiceSymbolID })
}

@Test func `grid choice seed changes choice resolution for same placement seed`() throws {
  let size = CGSize(width: 320, height: 240)
  let firstVariantID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000033"))
  let secondVariantID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000034"))
  let choiceWithSeedA = try makeChoiceSymbolDescriptor(
    id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000035")),
    strategy: .weightedRandom,
    choiceSeed: 11,
    choices: [
      makeGridSymbolDescriptor(
        id: firstVariantID,
        allowedRotationRangeDegrees: 0...0,
      ),
      makeGridSymbolDescriptor(
        id: secondVariantID,
        allowedRotationRangeDegrees: 0...0,
      ),
    ],
  )
  let choiceWithSeedB = try makeChoiceSymbolDescriptor(
    id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000036")),
    strategy: .weightedRandom,
    choiceSeed: 29,
    choices: [
      makeGridSymbolDescriptor(
        id: firstVariantID,
        allowedRotationRangeDegrees: 0...0,
      ),
      makeGridSymbolDescriptor(
        id: secondVariantID,
        allowedRotationRangeDegrees: 0...0,
      ),
    ],
  )

  let withSeedAFirst = placeGrid(
    size: size,
    symbolDescriptors: [choiceWithSeedA],
    seed: 41,
    columnCount: 6,
    rowCount: 5,
  )
  let withSeedASecond = placeGrid(
    size: size,
    symbolDescriptors: [choiceWithSeedA],
    seed: 41,
    columnCount: 6,
    rowCount: 5,
  )
  let withSeedB = placeGrid(
    size: size,
    symbolDescriptors: [choiceWithSeedB],
    seed: 41,
    columnCount: 6,
    rowCount: 5,
  )

  #expect(withSeedAFirst.map(\.renderSymbolId) == withSeedASecond.map(\.renderSymbolId))
  #expect(withSeedAFirst.map(\.renderSymbolId) != withSeedB.map(\.renderSymbolId))
}

@Test func `grid sequence choice cycles across cells and supports nested choices`() throws {
  let size = CGSize(width: 240, height: 120)
  let rootID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000040"))
  let firstID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000041"))
  let nestedID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000042"))
  let nestedFirstID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000043"))
  let nestedSecondID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000044"))

  let nestedChoice = makeChoiceSymbolDescriptor(
    id: nestedID,
    strategy: .sequence,
    choices: [
      makeGridSymbolDescriptor(
        id: nestedFirstID,
        allowedRotationRangeDegrees: 0...0,
      ),
      makeGridSymbolDescriptor(
        id: nestedSecondID,
        allowedRotationRangeDegrees: 0...0,
      ),
    ],
  )
  let rootChoice = makeChoiceSymbolDescriptor(
    id: rootID,
    strategy: .sequence,
    choices: [
      makeGridSymbolDescriptor(
        id: firstID,
        allowedRotationRangeDegrees: 0...0,
      ),
      nestedChoice,
    ],
  )

  let placed = placeGrid(
    size: size,
    symbolDescriptors: [rootChoice],
    seed: 13,
    columnCount: 4,
    rowCount: 1,
  )

  #expect(placed.count == 4)
  #expect(placed.map(\.renderSymbolId) == [firstID, nestedFirstID, firstID, nestedSecondID])
}

@Test func `grid index sequence choice cycles across cells and repeats provided indices`() throws {
  let size = CGSize(width: 300, height: 100)
  let rootID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000045"))
  let firstID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000046"))
  let secondID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000047"))
  let thirdID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000048"))
  let rootChoice = makeChoiceSymbolDescriptor(
    id: rootID,
    strategy: .indexSequence([2, 0, 1]),
    choices: [
      makeGridSymbolDescriptor(id: firstID, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: secondID, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: thirdID, allowedRotationRangeDegrees: 0...0),
    ],
  )

  let placed = placeGrid(
    size: size,
    symbolDescriptors: [rootChoice],
    seed: 14,
    columnCount: 5,
    rowCount: 1,
  )

  #expect(placed.map(\.renderSymbolId) == [thirdID, firstID, secondID, thirdID, firstID])
}

@Test func `grid index sequence choice normalizes out of range and negative indices`() throws {
  let size = CGSize(width: 180, height: 100)
  let rootID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000049"))
  let firstID = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000004A"))
  let secondID = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000004B"))
  let thirdID = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000004C"))
  let rootChoice = makeChoiceSymbolDescriptor(
    id: rootID,
    strategy: .indexSequence([5, -1, 1]),
    choices: [
      makeGridSymbolDescriptor(id: firstID, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: secondID, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: thirdID, allowedRotationRangeDegrees: 0...0),
    ],
  )

  let placed = placeGrid(
    size: size,
    symbolDescriptors: [rootChoice],
    seed: 15,
    columnCount: 3,
    rowCount: 1,
  )

  #expect(placed.map(\.renderSymbolId) == [thirdID, thirdID, secondID])
}

@Test func `grid sequence choice does not advance when cell is rejected`() throws {
  let size = CGSize(width: 200, height: 100)
  let rootID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000050"))
  let firstID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000051"))
  let secondID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000052"))
  let rootChoice = makeChoiceSymbolDescriptor(
    id: rootID,
    strategy: .sequence,
    choices: [
      makeGridSymbolDescriptor(
        id: firstID,
        allowedRotationRangeDegrees: 0...0,
      ),
      makeGridSymbolDescriptor(
        id: secondID,
        allowedRotationRangeDegrees: 0...0,
      ),
    ],
  )
  let pinnedSymbol = try ShapePlacementEngine.PinnedSymbolDescriptor(
    id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000053")),
    position: CGPoint(x: 50, y: 50),
    rotationRadians: 0,
    scale: 1,
    collisionShape: .circle(center: .zero, radius: 30),
  )

  let placed = placeGrid(
    size: size,
    symbolDescriptors: [rootChoice],
    seed: 17,
    columnCount: 2,
    rowCount: 1,
    pinnedSymbolDescriptors: [pinnedSymbol],
  )

  #expect(placed.count == 1)
  #expect(placed[0].symbolId == rootID)
  #expect(placed[0].renderSymbolId == firstID)
}

@Test func `grid index sequence choice does not advance when cell is rejected`() throws {
  let size = CGSize(width: 200, height: 100)
  let rootID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000054"))
  let firstID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000055"))
  let secondID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000056"))
  let rootChoice = makeChoiceSymbolDescriptor(
    id: rootID,
    strategy: .indexSequence([1, 0]),
    choices: [
      makeGridSymbolDescriptor(id: firstID, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: secondID, allowedRotationRangeDegrees: 0...0),
    ],
  )
  let pinnedSymbol = try ShapePlacementEngine.PinnedSymbolDescriptor(
    id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000057")),
    position: CGPoint(x: 50, y: 50),
    rotationRadians: 0,
    scale: 1,
    collisionShape: .circle(center: .zero, radius: 30),
  )

  let placed = placeGrid(
    size: size,
    symbolDescriptors: [rootChoice],
    seed: 17,
    columnCount: 2,
    rowCount: 1,
    pinnedSymbolDescriptors: [pinnedSymbol],
  )

  #expect(placed.count == 1)
  #expect(placed[0].symbolId == rootID)
  #expect(placed[0].renderSymbolId == secondID)
}

@Test func `grid index sequence choice falls back to sequence when indices are empty`() throws {
  let size = CGSize(width: 240, height: 100)
  let rootID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000058"))
  let firstID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000059"))
  let secondID = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000005A"))
  let rootChoice = makeChoiceSymbolDescriptor(
    id: rootID,
    strategy: .indexSequence([]),
    choices: [
      makeGridSymbolDescriptor(id: firstID, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: secondID, allowedRotationRangeDegrees: 0...0),
    ],
  )

  let placed = placeGrid(
    size: size,
    symbolDescriptors: [rootChoice],
    seed: 18,
    columnCount: 4,
    rowCount: 1,
  )

  #expect(placed.map(\.renderSymbolId) == [firstID, secondID, firstID, secondID])
}

@Test func `grid symbol phases use resolved choice leaf ID`() throws {
  let size = CGSize(width: 200, height: 100)
  let rootID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000060"))
  let firstID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000061"))
  let secondID = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000062"))
  let rootChoice = makeChoiceSymbolDescriptor(
    id: rootID,
    strategy: .sequence,
    choices: [
      makeGridSymbolDescriptor(
        id: firstID,
        allowedRotationRangeDegrees: 0...0,
      ),
      makeGridSymbolDescriptor(
        id: secondID,
        allowedRotationRangeDegrees: 0...0,
      ),
    ],
  )
  let symbolPhases: [UUID: PlacementModel.Grid.SymbolPhase] = [
    secondID: .init(x: -0.25, y: 0),
  ]

  let placed = placeGrid(
    size: size,
    symbolDescriptors: [rootChoice],
    seed: 23,
    columnCount: 2,
    rowCount: 1,
    symbolPhases: symbolPhases,
  )

  #expect(placed.map(\.renderSymbolId) == [firstID, secondID])
  #expect(abs(placed[0].position.x - 50) < 0.0001)
  #expect(abs(placed[1].position.x - 125) < 0.0001)
}

@Test func `grid placement supports subgrids with dedicated symbols`() throws {
  let regular = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000071"))
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000072"))
  let placed = placeGrid(
    size: CGSize(width: 400, height: 400),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: regular, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 11,
    columnCount: 4,
    rowCount: 4,
    subgrids: [
      .init(
        origin: .init(row: 1, column: 1),
        span: .init(rows: 2, columns: 2),
        symbolIDs: [subgridSymbol],
      ),
    ],
  )

  #expect(placed.count == 16)
  #expect(placed.contains { $0.symbolId == subgridSymbol && $0.position == CGPoint(x: 150, y: 150) })
  #expect(placed.contains { $0.symbolId == subgridSymbol && $0.position == CGPoint(x: 250, y: 150) })
  #expect(placed.contains { $0.symbolId == subgridSymbol && $0.position == CGPoint(x: 150, y: 250) })
  #expect(placed.contains { $0.symbolId == subgridSymbol && $0.position == CGPoint(x: 250, y: 250) })
  #expect(placed.contains { $0.symbolId == subgridSymbol && $0.position == CGPoint(x: 50, y: 50) } == false)
}

@Test func `local subgrid count grid places independent dense lattice`() throws {
  let regular = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000093"))
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000094"))
  let placed = placeGrid(
    size: CGSize(width: 400, height: 400),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: regular, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 21,
    columnCount: 4,
    rowCount: 4,
    subgrids: [
      .init(
        origin: .init(row: 1, column: 1),
        span: .init(rows: 2, columns: 2),
        symbolIDs: [subgridSymbol],
        grid: .init(
          sizing: .count(columns: 10, rows: 10),
        ),
      ),
    ],
  )

  #expect(placed.count == 112)
  #expect(placed.count(where: { $0.symbolId == subgridSymbol }) == 100)
  #expect(placed.contains { $0.symbolId == subgridSymbol && $0.position == CGPoint(x: 110, y: 110) })
  #expect(placed.contains { $0.symbolId == subgridSymbol && $0.position == CGPoint(x: 290, y: 290) })
  #expect(placed.contains { $0.symbolId == regular && $0.position == CGPoint(x: 150, y: 150) } == false)
}

@Test func `local subgrid one by one produces single placement at subgrid center`() throws {
  let regular = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000095"))
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000096"))
  let placed = placeGrid(
    size: CGSize(width: 400, height: 400),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: regular, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 22,
    columnCount: 4,
    rowCount: 4,
    subgrids: [
      .init(
        origin: .init(row: 1, column: 1),
        span: .init(rows: 2, columns: 2),
        symbolIDs: [subgridSymbol],
        grid: .init(
          sizing: .count(columns: 1, rows: 1),
        ),
      ),
    ],
  )

  #expect(placed.count == 13)
  #expect(placed.count(where: { $0.symbolId == subgridSymbol }) == 1)
  #expect(placed.contains { $0.symbolId == subgridSymbol && $0.position == CGPoint(x: 200, y: 200) })
}

@Test func `local subgrid fixed grid supports negative origins and clip bounds`() throws {
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000097"))
  let placed = placeGrid(
    size: CGSize(width: 400, height: 400),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 23,
    columnCount: 4,
    rowCount: 4,
    subgrids: [
      .init(
        origin: .init(row: 1, column: 1),
        span: .init(rows: 2, columns: 2),
        symbolIDs: [subgridSymbol],
        grid: .init(
          sizing: .fixed(
            cellSize: CGSize(width: 100, height: 100),
            origin: CGPoint(x: -50, y: -50),
          ),
        ),
      ),
    ],
  )

  #expect(placed.count == 9)
  #expect(placed.contains { $0.position == CGPoint(x: 100, y: 100) })
  #expect(placed.contains { $0.position == CGPoint(x: 200, y: 200) })
  #expect(placed.contains { $0.position == CGPoint(x: 300, y: 300) })
}

@Test func `subgrid clips to bounds annotates legacy subgrid placements`() throws {
  let regular = try #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000D1"))
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000D2"))
  let placed = placeGrid(
    size: CGSize(width: 400, height: 400),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: regular, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 27,
    columnCount: 4,
    rowCount: 4,
    subgrids: [
      .init(
        origin: .init(row: 1, column: 1),
        span: .init(rows: 2, columns: 2),
        symbolIDs: [subgridSymbol],
        clipsToBounds: true,
      ),
    ],
  )

  let expectedClipRect = CGRect(x: 100, y: 100, width: 200, height: 200)
  #expect(placed.count(where: { $0.symbolId == subgridSymbol && $0.clipRect == expectedClipRect }) == 4)
  #expect(placed.count(where: { $0.symbolId == regular && $0.clipRect == nil }) == 12)
}

@Test func `local subgrid clips to bounds annotates local grid placements`() throws {
  let regular = try #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000D3"))
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000D4"))
  let placed = placeGrid(
    size: CGSize(width: 400, height: 400),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: regular, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 28,
    columnCount: 4,
    rowCount: 4,
    subgrids: [
      .init(
        origin: .init(row: 1, column: 1),
        span: .init(rows: 2, columns: 2),
        symbolIDs: [subgridSymbol],
        clipsToBounds: true,
        grid: .init(
          sizing: .count(columns: 2, rows: 2),
        ),
      ),
    ],
  )

  let expectedClipRect = CGRect(x: 100, y: 100, width: 200, height: 200)
  #expect(placed.count(where: { $0.symbolId == subgridSymbol && $0.clipRect == expectedClipRect }) == 4)
  #expect(placed.count(where: { $0.symbolId == regular && $0.clipRect == nil }) == 12)
}

@Test func `local subgrid offset uses local parity instead of parent parity`() throws {
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000098"))
  let placed = placeGrid(
    size: CGSize(width: 400, height: 400),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 24,
    columnCount: 4,
    rowCount: 4,
    subgrids: [
      .init(
        origin: .init(row: 1, column: 1),
        span: .init(rows: 2, columns: 2),
        symbolIDs: [subgridSymbol],
        grid: .init(
          sizing: .count(columns: 2, rows: 2),
          offsetStrategy: .rowShift(fraction: 0.5),
        ),
      ),
    ],
  )

  #expect(placed.contains { $0.position == CGPoint(x: 150, y: 150) })
  #expect(placed.contains { $0.position == CGPoint(x: 250, y: 150) })
  #expect(placed.contains { $0.position == CGPoint(x: 200, y: 250) })
  #expect(placed.contains { $0.position == CGPoint(x: 300, y: 250) })
  #expect(placed.contains { $0.position == CGPoint(x: 200, y: 150) } == false)
}

@Test func `local subgrid degenerate offsets become no ops`() throws {
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000099"))
  let rowShiftPlaced = placeGrid(
    size: CGSize(width: 400, height: 200),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 25,
    columnCount: 4,
    rowCount: 2,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 1),
        span: .init(rows: 1, columns: 2),
        symbolIDs: [subgridSymbol],
        grid: .init(
          sizing: .count(columns: 4, rows: 1),
          offsetStrategy: .rowShift(fraction: 0.5),
        ),
      ),
    ],
  )
  let checkerPlaced = placeGrid(
    size: CGSize(width: 400, height: 200),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 25,
    columnCount: 4,
    rowCount: 2,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 1),
        span: .init(rows: 1, columns: 2),
        symbolIDs: [subgridSymbol],
        grid: .init(
          sizing: .count(columns: 4, rows: 1),
          offsetStrategy: .checkerShift(fraction: 0.5),
        ),
      ),
    ],
  )

  let targetPositions = [CGPoint(x: 125, y: 50), CGPoint(x: 175, y: 50), CGPoint(x: 225, y: 50), CGPoint(x: 275, y: 50)]
  #expect(targetPositions.allSatisfy { target in rowShiftPlaced.contains { $0.position == target } })
  #expect(targetPositions.allSatisfy { target in checkerPlaced.contains { $0.position == target } })
}

@Test func `local subgrid count grid does not inflate counts for offsets in seamless mode`() throws {
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000009A"))
  let placed = placeGrid(
    size: CGSize(width: 300, height: 300),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 26,
    columnCount: 3,
    rowCount: 3,
    edgeBehavior: .seamlessWrapping,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 0),
        span: .init(rows: 3, columns: 3),
        symbolIDs: [subgridSymbol],
        grid: .init(
          sizing: .count(columns: 3, rows: 3),
          offsetStrategy: .checkerShift(fraction: 0.5),
        ),
      ),
    ],
  )

  #expect(placed.count == 9)
}

@Test func `grid placement skips overlapping subgrids after first valid subgrid`() throws {
  let firstSubgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000073"))
  let secondSubgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000074"))
  let regular = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000075"))
  let placed = placeGrid(
    size: CGSize(width: 300, height: 300),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: regular, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: firstSubgridSymbol, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: secondSubgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 12,
    columnCount: 3,
    rowCount: 3,
    subgrids: [
      .init(origin: .init(row: 0, column: 0), span: .init(rows: 2, columns: 2), symbolIDs: [firstSubgridSymbol]),
      .init(origin: .init(row: 1, column: 1), span: .init(rows: 2, columns: 2), symbolIDs: [secondSubgridSymbol]),
    ],
  )

  #expect(placed.count == 9)
  #expect(placed.contains { $0.symbolId == firstSubgridSymbol && $0.position == CGPoint(x: 50, y: 50) })
  #expect(placed.contains { $0.symbolId == secondSubgridSymbol } == false)
}

@Test func `overlapping subgrid symbols do not leak into regular cells`() throws {
  let firstSubgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000074"))
  let secondSubgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000075"))
  let placed = placeGrid(
    size: CGSize(width: 300, height: 300),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: firstSubgridSymbol, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: secondSubgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 12,
    columnCount: 3,
    rowCount: 3,
    subgrids: [
      .init(origin: .init(row: 0, column: 0), span: .init(rows: 2, columns: 2), symbolIDs: [firstSubgridSymbol]),
      .init(origin: .init(row: 1, column: 1), span: .init(rows: 2, columns: 2), symbolIDs: [secondSubgridSymbol]),
    ],
  )

  #expect(placed.count == 4)
  #expect(placed.allSatisfy { $0.symbolId == firstSubgridSymbol })
}

@Test func `grid placement skips invalid subgrids`() throws {
  let regular = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000076"))
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000077"))
  let placed = placeGrid(
    size: CGSize(width: 300, height: 300),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: regular, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 13,
    columnCount: 3,
    rowCount: 3,
    subgrids: [
      .init(origin: .init(row: -1, column: 0), span: .init(rows: 1, columns: 1), symbolIDs: [subgridSymbol]),
      .init(origin: .init(row: 2, column: 2), span: .init(rows: 2, columns: 2), symbolIDs: [subgridSymbol]),
      .init(origin: .init(row: 0, column: 0), span: .init(rows: 1, columns: 1), symbolIDs: []),
    ],
  )

  #expect(placed.count == 9)
  #expect(placed.contains { $0.symbolId == subgridSymbol } == false)
}

@Test func `accepted subgrid areas ignore unknown symbols when known I ds provided`() throws {
  let unknown = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000007A"))
  let known = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000007B"))
  let configuration = PlacementModel.Grid(
    sizing: .count(columns: 3, rows: 3),
    subgrids: [
      .init(
        origin: .init(row: 0, column: 0),
        span: .init(rows: 2, columns: 2),
        symbolIDs: [unknown],
      ),
      .init(
        origin: .init(row: 1, column: 1),
        span: .init(rows: 2, columns: 2),
        symbolIDs: [known],
      ),
    ],
  )
  let resolvedGrid = GridShapePlacementEngine.resolveGrid(
    for: CGSize(width: 300, height: 300),
    configuration: configuration,
    edgeBehavior: .finite,
  )

  let accepted = GridShapePlacementEngine.resolveAcceptedSubgridAreas(
    subgrids: configuration.subgrids,
    grid: resolvedGrid,
    knownSymbolIDs: Set([known]),
  )

  #expect(accepted.count == 1)
  #expect(accepted[0].originRowIndex == 1)
  #expect(accepted[0].originColumnIndex == 1)
  #expect(accepted[0].rowCount == 2)
  #expect(accepted[0].columnCount == 2)
}

@Test func `fixed grid accepted subgrid areas clip visible ranges but keep base coordinates`() throws {
  let known = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000092"))
  let configuration = PlacementModel.Grid(
    sizing: .fixed(
      cellSize: CGSize(width: 40, height: 40),
      origin: CGPoint(x: -15, y: -15),
    ),
    subgrids: [
      .init(
        origin: .init(row: 2, column: 2),
        span: .init(rows: 2, columns: 2),
        symbolIDs: [known],
      ),
    ],
  )
  let resolvedGrid = GridShapePlacementEngine.resolveGrid(
    for: CGSize(width: 70, height: 70),
    configuration: configuration,
    edgeBehavior: .finite,
  )

  let accepted = GridShapePlacementEngine.resolveAcceptedSubgridAreas(
    subgrids: configuration.subgrids,
    grid: resolvedGrid,
    knownSymbolIDs: Set([known]),
  )

  #expect(accepted.count == 1)
  #expect(accepted[0].originRowIndex == 2)
  #expect(accepted[0].originColumnIndex == 2)
  #expect(accepted[0].rowCount == 2)
  #expect(accepted[0].columnCount == 2)
  #expect(accepted[0].visibleRowRange == 2..<3)
  #expect(accepted[0].visibleColumnRange == 2..<3)
}

@Test func `grid placement leaves regular cells empty when only subgrid symbols are available`() throws {
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000007C"))
  let placed = placeGrid(
    size: CGSize(width: 200, height: 200),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 33,
    columnCount: 2,
    rowCount: 2,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 0),
        span: .init(rows: 1, columns: 1),
        symbolIDs: [subgridSymbol],
      ),
    ],
  )

  #expect(placed.count == 1)
  #expect(placed[0].symbolId == subgridSymbol)
  #expect(placed[0].position == CGPoint(x: 50, y: 50))
}

@Test func `grid row major order uses contiguous regular indices with subgrids`() throws {
  let regularA = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000078"))
  let regularB = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000079"))
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000080"))
  let placed = placeGrid(
    size: CGSize(width: 400, height: 100),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: regularA, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: regularB, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 14,
    columnCount: 4,
    rowCount: 1,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 1),
        span: .init(rows: 1, columns: 2),
        symbolIDs: [subgridSymbol],
      ),
    ],
  )

  #expect(placed.map(\.symbolId) == [regularA, subgridSymbol, subgridSymbol, regularB])
}

@Test func `grid column major order uses contiguous regular indices with subgrids`() throws {
  let regularA = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000081"))
  let regularB = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000082"))
  let subgridSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000083"))
  let placed = placeGrid(
    size: CGSize(width: 300, height: 200),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: regularA, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: regularB, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: subgridSymbol, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 15,
    columnCount: 3,
    rowCount: 2,
    symbolOrder: .columnMajor,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 1),
        span: .init(rows: 1, columns: 2),
        symbolIDs: [subgridSymbol],
      ),
    ],
  )

  #expect(placed.map(\.symbolId) == [regularA, subgridSymbol, subgridSymbol, regularB, regularA, regularB])
}

@Test func `subgrid order is local to subgrid bounds`() throws {
  let symbolA = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000084"))
  let symbolB = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000085"))
  let symbolC = try #require(UUID(uuidString: "00000000-0000-0000-0000-000000000086"))
  let placed = placeGrid(
    size: CGSize(width: 200, height: 200),
    symbolDescriptors: [
      makeGridSymbolDescriptor(id: symbolA, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: symbolB, allowedRotationRangeDegrees: 0...0),
      makeGridSymbolDescriptor(id: symbolC, allowedRotationRangeDegrees: 0...0),
    ],
    seed: 88,
    columnCount: 2,
    rowCount: 2,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 0),
        span: .init(rows: 2, columns: 2),
        symbolIDs: [symbolA, symbolB, symbolC],
        symbolOrder: .columnMajor,
      ),
    ],
  )

  #expect(placed.map(\.symbolId) == [symbolA, symbolC, symbolB, symbolA])
}

@Test func `subgrid shuffle and random weighted are deterministic`() throws {
  let symbolA = try ShapePlacementEngine.PlacementSymbolDescriptor(
    id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000087")),
    weight: 1,
    allowedRotationRangeDegrees: 0...0,
    resolvedScaleRange: 1...1,
    collisionShape: .circle(center: .zero, radius: 1),
  )
  let symbolB = try ShapePlacementEngine.PlacementSymbolDescriptor(
    id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000088")),
    weight: 1.5,
    allowedRotationRangeDegrees: 0...0,
    resolvedScaleRange: 1...1,
    collisionShape: .circle(center: .zero, radius: 1),
  )
  let symbolC = try ShapePlacementEngine.PlacementSymbolDescriptor(
    id: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000089")),
    weight: 2.2,
    allowedRotationRangeDegrees: 0...0,
    resolvedScaleRange: 1...1,
    collisionShape: .circle(center: .zero, radius: 1),
  )
  let symbols = [symbolA, symbolB, symbolC]

  let shuffledFirst = placeGrid(
    size: CGSize(width: 400, height: 200),
    symbolDescriptors: symbols,
    seed: 60,
    columnCount: 4,
    rowCount: 2,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 0),
        span: .init(rows: 2, columns: 4),
        symbolIDs: symbols.map(\.id),
        symbolOrder: .shuffle,
        seed: 902,
      ),
    ],
  )
  let shuffledSecond = placeGrid(
    size: CGSize(width: 400, height: 200),
    symbolDescriptors: symbols,
    seed: 60,
    columnCount: 4,
    rowCount: 2,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 0),
        span: .init(rows: 2, columns: 4),
        symbolIDs: symbols.map(\.id),
        symbolOrder: .shuffle,
        seed: 902,
      ),
    ],
  )
  let shuffledThird = placeGrid(
    size: CGSize(width: 400, height: 200),
    symbolDescriptors: symbols,
    seed: 60,
    columnCount: 4,
    rowCount: 2,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 0),
        span: .init(rows: 2, columns: 4),
        symbolIDs: symbols.map(\.id),
        symbolOrder: .shuffle,
        seed: 999,
      ),
    ],
  )
  #expect(shuffledFirst.map(\.symbolId) == shuffledSecond.map(\.symbolId))
  #expect(shuffledFirst.map(\.symbolId) != shuffledThird.map(\.symbolId))

  let weightedFirst = placeGrid(
    size: CGSize(width: 300, height: 300),
    symbolDescriptors: symbols,
    seed: 99,
    columnCount: 3,
    rowCount: 3,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 0),
        span: .init(rows: 3, columns: 3),
        symbolIDs: symbols.map(\.id),
        symbolOrder: .randomWeightedPerCell,
        seed: 1234,
      ),
    ],
  )
  let weightedSecond = placeGrid(
    size: CGSize(width: 300, height: 300),
    symbolDescriptors: symbols,
    seed: 99,
    columnCount: 3,
    rowCount: 3,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 0),
        span: .init(rows: 3, columns: 3),
        symbolIDs: symbols.map(\.id),
        symbolOrder: .randomWeightedPerCell,
        seed: 1234,
      ),
    ],
  )
  #expect(weightedFirst.map(\.symbolId) == weightedSecond.map(\.symbolId))
}

@Test func `subgrid derived seed depends on accepted subgrid index`() throws {
  let symbolA = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000008A"))
  let symbolB = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000008B"))
  let symbolC = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000008C"))
  let symbolD = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000008D"))
  let primerSymbol = try #require(UUID(uuidString: "00000000-0000-0000-0000-00000000008E"))
  let symbols = [symbolA, symbolB, symbolC, symbolD, primerSymbol].map { symbolID in
    makeGridSymbolDescriptor(id: symbolID, allowedRotationRangeDegrees: 0...0)
  }

  let baseSubgrid = PlacementModel.Grid.Subgrid(
    origin: .init(row: 0, column: 0),
    span: .init(rows: 3, columns: 4),
    symbolIDs: [symbolA, symbolB, symbolC, symbolD],
    symbolOrder: .shuffle,
    seed: nil,
  )
  let first = placeGrid(
    size: CGSize(width: 400, height: 400),
    symbolDescriptors: symbols,
    seed: 444,
    columnCount: 4,
    rowCount: 4,
    subgrids: [baseSubgrid],
  )
  let second = placeGrid(
    size: CGSize(width: 400, height: 400),
    symbolDescriptors: symbols,
    seed: 444,
    columnCount: 4,
    rowCount: 4,
    subgrids: [baseSubgrid],
  )
  #expect(first.map(\.symbolId) == second.map(\.symbolId))

  let shifted = placeGrid(
    size: CGSize(width: 400, height: 400),
    symbolDescriptors: symbols,
    seed: 444,
    columnCount: 4,
    rowCount: 4,
    subgrids: [
      .init(
        origin: .init(row: 3, column: 3),
        span: .init(rows: 1, columns: 1),
        symbolIDs: [primerSymbol],
      ),
      baseSubgrid,
    ],
  )

  var targetAreaPositions: [CGPoint] = []
  targetAreaPositions.reserveCapacity(12)
  for row in 0..<3 {
    for column in 0..<4 {
      targetAreaPositions.append(
        CGPoint(
          x: CGFloat(column * 100 + 50),
          y: CGFloat(row * 100 + 50),
        ),
      )
    }
  }
  let firstTargetIDs = first.filter { descriptor in
    targetAreaPositions.contains { $0 == descriptor.position }
  }.map(\.symbolId)
  let shiftedTargetIDs = shifted.filter { descriptor in
    targetAreaPositions.contains { $0 == descriptor.position }
  }.map(\.symbolId)
  #expect(firstTargetIDs != shiftedTargetIDs)
}

@Test func `local subgrid derived seed ignores legacy subgrid seed and order`() throws {
  let symbolA = try #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000BC"))
  let symbolB = try #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000BD"))
  let symbolC = try #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000BE"))
  let symbolD = try #require(UUID(uuidString: "00000000-0000-0000-0000-0000000000BF"))
  let symbols = [symbolA, symbolB, symbolC, symbolD].map { symbolID in
    makeGridSymbolDescriptor(id: symbolID, allowedRotationRangeDegrees: 0...0)
  }

  let first = placeGrid(
    size: CGSize(width: 400, height: 400),
    symbolDescriptors: symbols,
    seed: 777,
    columnCount: 4,
    rowCount: 4,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 0),
        span: .init(rows: 3, columns: 4),
        symbolIDs: [symbolA, symbolB, symbolC, symbolD],
        symbolOrder: .rowMajor,
        seed: 111,
        grid: .init(
          sizing: .count(columns: 3, rows: 4),
          symbolOrder: .shuffle,
        ),
      ),
    ],
  )
  let second = placeGrid(
    size: CGSize(width: 400, height: 400),
    symbolDescriptors: symbols,
    seed: 777,
    columnCount: 4,
    rowCount: 4,
    subgrids: [
      .init(
        origin: .init(row: 0, column: 0),
        span: .init(rows: 3, columns: 4),
        symbolIDs: [symbolA, symbolB, symbolC, symbolD],
        symbolOrder: .diagonal,
        seed: 999,
        grid: .init(
          sizing: .count(columns: 3, rows: 4),
          symbolOrder: .shuffle,
        ),
      ),
    ],
  )

  #expect(first.map(\.symbolId) == second.map(\.symbolId))
}

private func makeGridSymbolDescriptor(
  id: UUID,
  allowedRotationRangeDegrees: ClosedRange<Double>,
) -> ShapePlacementEngine.PlacementSymbolDescriptor {
  ShapePlacementEngine.PlacementSymbolDescriptor(
    id: id,
    weight: 1,
    allowedRotationRangeDegrees: allowedRotationRangeDegrees,
    resolvedScaleRange: 1...1,
    collisionShape: .circle(center: .zero, radius: 1),
  )
}

private func makeChoiceSymbolDescriptor(
  id: UUID,
  strategy: TesseraSymbolChoiceStrategy,
  choiceSeed: UInt64? = nil,
  choices: [ShapePlacementEngine.PlacementSymbolDescriptor],
) -> ShapePlacementEngine.PlacementSymbolDescriptor {
  ShapePlacementEngine.PlacementSymbolDescriptor(
    id: id,
    weight: 1,
    zIndex: 0,
    sourceOrder: 0,
    choiceStrategy: strategy,
    choiceSeed: choiceSeed,
    renderDescriptor: nil,
    choices: choices,
  )
}

private func placeGrid(
  size: CGSize,
  symbolDescriptors: [ShapePlacementEngine.PlacementSymbolDescriptor],
  seed: UInt64,
  columnCount: Int,
  rowCount: Int,
  edgeBehavior: TesseraEdgeBehavior = .finite,
  offsetStrategy: PlacementModel.GridOffsetStrategy = .none,
  symbolOrder: PlacementModel.GridSymbolOrder = .rowMajor,
  pinnedSymbolDescriptors: [ShapePlacementEngine.PinnedSymbolDescriptor] = [],
  symbolPhases: [UUID: PlacementModel.Grid.SymbolPhase] = [:],
  subgrids: [PlacementModel.Grid.Subgrid] = [],
) -> [ShapePlacementEngine.PlacedSymbolDescriptor] {
  GridShapePlacementEngine.placeSymbolDescriptors(
    in: size,
    symbolDescriptors: symbolDescriptors,
    pinnedSymbolDescriptors: pinnedSymbolDescriptors,
    edgeBehavior: edgeBehavior,
    configuration: PlacementModel.Grid(
      sizing: .count(columns: columnCount, rows: rowCount),
      offsetStrategy: offsetStrategy,
      symbolOrder: symbolOrder,
      seed: seed,
      symbolPhases: symbolPhases,
      subgrids: subgrids,
    ),
  )
}

private struct PlacementSnapshot: Equatable {
  var symbolId: UUID
  var renderSymbolId: UUID
  var position: CGPoint
  var rotationRadians: Double
}

private func placementSnapshots(
  in placed: [ShapePlacementEngine.PlacedSymbolDescriptor],
  xRange: Range<CGFloat>? = nil,
) -> [PlacementSnapshot] {
  placed
    .filter { descriptor in
      guard let xRange else { return true }

      return xRange.contains(descriptor.position.x)
    }
    .map { descriptor in
      PlacementSnapshot(
        symbolId: descriptor.symbolId,
        renderSymbolId: descriptor.renderSymbolId,
        position: descriptor.position,
        rotationRadians: descriptor.rotationRadians,
      )
    }
    .sorted { lhs, rhs in
      if lhs.position.y == rhs.position.y {
        return lhs.position.x < rhs.position.x
      }

      return lhs.position.y < rhs.position.y
    }
}
