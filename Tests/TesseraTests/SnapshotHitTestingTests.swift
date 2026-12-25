// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
@testable import TesseraCore
import Testing

private let snapshotSize = CGSize(width: 100, height: 100)

private func squareSymbol(id: UUID = UUID(), side: CGFloat = 20) -> Symbol {
  Symbol(
    id: id,
    scale: 1...1,
    collider: .shape(.rectangle(center: .zero, size: CGSize(width: side, height: side))),
  ) {
    Rectangle().frame(width: side, height: side)
  }
}

/// Renders one square centered in each 100 x 100 cell, shifted by `offset`.
private func centeredSquareRenderer(id: UUID, offset: CGSize = .zero) -> TesseraRenderer {
  TesseraRenderer(Pattern(
    symbols: [squareSymbol(id: id)],
    placement: .grid(columns: 1, rows: 1, seed: 1),
    offset: offset,
  ))
}

@Test func `hit test finds the symbol under a point and nothing in empty space`() async throws {
  let symbolID = UUID()
  let snapshot = try await centeredSquareRenderer(id: symbolID).makeSnapshot(
    mode: .canvas(size: snapshotSize, edgeBehavior: .finite),
  )

  #expect(snapshot.hitTest(CGPoint(x: 50, y: 50)) == symbolID)
  #expect(snapshot.hitTest(CGPoint(x: 59, y: 41)) == symbolID)
  #expect(snapshot.hitTest(CGPoint(x: 65, y: 50)) == nil)
  #expect(snapshot.hitTest(CGPoint(x: 150, y: 50)) == nil)
}

@Test func `hit test wraps points and symbols across tile edges`() async throws {
  let symbolID = UUID()
  // The offset moves the square's center onto the tile corner, so each quarter shows in a different corner.
  let snapshot = try await centeredSquareRenderer(id: symbolID, offset: CGSize(width: 50, height: 50))
    .makeSnapshot(mode: .tile(size: snapshotSize))

  #expect(snapshot.hitTest(CGPoint(x: 2, y: 2)) == symbolID)
  #expect(snapshot.hitTest(CGPoint(x: 98, y: 98)) == symbolID)
  #expect(snapshot.hitTest(CGPoint(x: 98, y: 2)) == symbolID)
  #expect(snapshot.hitTest(CGPoint(x: -3, y: 103)) == symbolID)
  #expect(snapshot.hitTest(CGPoint(x: 205, y: -395)) == symbolID)
  #expect(snapshot.hitTest(CGPoint(x: 50, y: 50)) == nil)
  #expect(snapshot.hitTest(CGPoint(x: 150, y: 150)) == nil)
}

@Test func `hit test applies placement rotation and scale`() async throws {
  let pinnedID = UUID()
  // A 40 x 10 bar, rotated upright and doubled: it covers x 40...60 and y 10...90.
  let bar = PinnedSymbol(
    id: pinnedID,
    position: .absolute(CGPoint(x: 50, y: 50)),
    rotation: .degrees(90),
    scale: 2,
    collider: .shape(.rectangle(center: .zero, size: CGSize(width: 40, height: 10))),
  ) {
    Rectangle().frame(width: 40, height: 10)
  }
  let pattern = Pattern(symbols: [], placement: .grid(columns: 1, rows: 1, seed: 1))
  let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
    mode: .canvas(size: snapshotSize, edgeBehavior: .finite),
    pinnedSymbols: [bar],
  )

  #expect(snapshot.hitTest(CGPoint(x: 50, y: 85)) == pinnedID)
  #expect(snapshot.hitTest(CGPoint(x: 58, y: 15)) == pinnedID)
  #expect(snapshot.hitTest(CGPoint(x: 75, y: 50)) == nil)
  #expect(snapshot.hitTest(CGPoint(x: 50, y: 95)) == nil)
}

@Test func `hit test returns the topmost of overlapping symbols`() async throws {
  let backID = UUID()
  let frontID = UUID()
  let back = PinnedSymbol(
    id: backID,
    position: .absolute(CGPoint(x: 50, y: 50)),
    zIndex: 0,
    collider: .shape(.circle(center: .zero, radius: 30)),
  ) {
    Circle().frame(width: 60, height: 60)
  }
  let front = PinnedSymbol(
    id: frontID,
    position: .absolute(CGPoint(x: 50, y: 50)),
    zIndex: 1,
    collider: .shape(.circle(center: .zero, radius: 10)),
  ) {
    Circle().frame(width: 20, height: 20)
  }
  let pattern = Pattern(symbols: [], placement: .grid(columns: 1, rows: 1, seed: 1))
  // Pass the front symbol first so draw order, not array order, decides the hit.
  let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
    mode: .canvas(size: snapshotSize, edgeBehavior: .finite),
    pinnedSymbols: [front, back],
  )

  #expect(snapshot.hitTest(CGPoint(x: 50, y: 50)) == frontID)
  #expect(snapshot.hitTest(CGPoint(x: 75, y: 50)) == backID)
}

@Test func `hit test prefers the higher pattern layer`() async throws {
  let baseID = UUID()
  let upperLayerID = UUID()
  let upperSymbolID = UUID()
  let pattern = Pattern(layers: [
    PatternLayer(symbols: [squareSymbol(id: baseID, side: 40)], placement: .grid(columns: 1, rows: 1, seed: 1)),
    PatternLayer(
      id: upperLayerID,
      symbols: [squareSymbol(id: upperSymbolID)],
      placement: .grid(columns: 1, rows: 1, seed: 1),
    ),
  ])
  let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
    mode: .canvas(size: snapshotSize, edgeBehavior: .finite),
  )

  let upperHit = try #require(snapshot.symbolHit(at: CGPoint(x: 50, y: 50)))
  #expect(upperHit.symbolID == upperSymbolID)
  #expect(upperHit.placedSymbolID == upperSymbolID)
  #expect(upperHit.layer == .patternLayer(upperLayerID))
  #expect(upperHit.placementIndex == 0)
  let baseHit = try #require(snapshot.symbolHit(at: CGPoint(x: 65, y: 50)))
  #expect(baseHit.symbolID == baseID)
  #expect(baseHit.placedSymbolID == baseID)
  #expect(baseHit.layer == .base)
  #expect(baseHit.placementIndex == 0)
}

@Test func `symbol hit reports the placed choice symbol and the drawn leaf`() async throws {
  let leafID = UUID()
  let choiceID = UUID()
  let choice = Symbol(id: choiceID, choiceStrategy: .sequence, choices: [squareSymbol(id: leafID)])
  let pattern = Pattern(symbols: [choice], placement: .grid(columns: 1, rows: 1, seed: 1))
  let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
    mode: .canvas(size: snapshotSize, edgeBehavior: .finite),
  )

  let choiceHit = try #require(snapshot.symbolHit(at: CGPoint(x: 50, y: 50)))
  #expect(choiceHit.symbolID == leafID)
  #expect(choiceHit.placedSymbolID == choiceID)
  #expect(choiceHit.layer == .base)
  #expect(choiceHit.placementIndex == 0)
  #expect(snapshot.hitTest(CGPoint(x: 50, y: 50)) == leafID)
}
