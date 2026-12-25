// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
import struct Tessera.Pattern
@testable import TesseraCore
@testable import TesseraPlacementEngines
import Testing

struct VariedRepeatsTests {
  private static let size = CGSize(width: 256, height: 256)

  private static func symbol(_ width: CGFloat, _ height: CGFloat, _ color: Color, turns: Bool = true) -> TesseraSymbol {
    let outline = (0..<20).map { index in
      let angle = Double(index) * .pi / 10
      return CGPoint(x: cos(angle) * width / 2, y: sin(angle) * height / 2)
    }
    return TesseraSymbol(
      rotation: turns ? .degrees(0)...(.degrees(360)) : .zero ... .zero,
      collider: .shape(.centeredPolygon(points: outline)),
    ) { Ellipse().fill(color).frame(width: width, height: height) }
  }

  private static let mixed = [
    symbol(44, 44, .red), symbol(18, 52, .blue), symbol(24, 24, .orange), symbol(12, 12, .purple),
  ]
  private static let scatter = TesseraPlacement.organic(
    minimumSpacing: 6, density: 0.85, scale: 0.7...1.2, fillStrategy: .dense,
  )

  /// Everything that has to hold for any pattern.
  private static let patterns: [(name: String, pattern: Pattern)] = {
    func tiling(_ geometry: LatticeGeometry, order: LatticeSymbolOrder = .rowMajor) -> TesseraPlacement {
      .lattice(geometry, columns: 5, rows: 5, rotation: .fixed(.zero), symbolOrder: order, seed: 7)
    }
    let small = [symbol(26, 26, .red), symbol(12, 34, .blue)]
    var glass = Pattern(symbols: mixed, placement: scatter)
    glass.fit = PatternFit(look: .glass, gap: 4)
    var connected = Pattern(symbols: mixed, placement: scatter)
    connected.fit = PatternFit(look: .connect, amount: 0.7, gap: 3, link: .melt)
    return [
      ("scatter", Pattern(symbols: mixed, placement: scatter)),
      ("relaxed", Pattern(symbols: mixed, placement: .organic(
        minimumSpacing: 6, density: 0.8, relaxationIterations: 4,
      ))),
      (
        "mirrored",
        Pattern(symbols: mixed, placement: scatter, symmetry: .init(group: .kaleidoscope4, columns: 1, rows: 1)),
      ),
      ("mirrored twice", Pattern(symbols: small, placement: scatter, symmetry: .init(group: .kaleidoscope4))),
      ("random grid", Pattern(symbols: small, placement: .grid(
        columns: 6, rows: 6, symbolOrder: .randomWeightedPerCell, seed: 3,
      ))),
      ("star", Pattern(symbols: small, placement: tiling(.star(.five), order: .spots))),
      ("cells", Pattern(symbols: small, placement: tiling(.voronoi(cellCount: 30, relaxationIterations: 3, seed: 7)))),
      ("glass", glass),
      ("connected", connected),
      (
        "layers",
        Pattern(
          symbols: [symbol(60, 60, .red)],
          placement: .organic(minimumSpacing: 30, density: 0.4),
          additionalLayers: [
            .init(symbols: small, placement: scatter, interaction: .avoidPreviousLayers),
            .init(
              symbols: [symbol(8, 8, .black)],
              placement: .grid(columns: 10, rows: 10),
              interaction: .avoidPreviousLayers,
            ),
          ],
          offset: CGSize(width: 19, height: 8),
        ),
      ),
      ("mosaic", Pattern(symbols: small, placement: scatter, mosaics: [
        .init(
          mask: .init(symbol: symbol(140, 140, .black), position: .centered()),
          symbols: [symbol(14, 14, .green)], placement: .organic(minimumSpacing: 3, density: 0.9),
        ),
      ])),
    ]
  }()

  private static func snapshots(of pattern: Pattern, covering size: CGSize) async throws
    -> (tile: TesseraSnapshot, varied: TesseraSnapshot?) {
    let renderer = TesseraRenderer(pattern)
    let tile = try await renderer.makeSnapshot(mode: .tile(size: Self.size), seed: .fixed(5))
    return try await (tile, renderer.varyingRepeats(in: tile, covering: size))
  }

  private static func shapes(_ drawing: SnapshotLayerDrawing, in area: CGRect) -> Set<[Double]> {
    Set(drawing.placements.filter { area.contains($0.position) }.map {
      [$0.position.x - area.minX, $0.position.y - area.minY, $0.scale, $0.rotationRadians].map { ($0 * 100).rounded() }
    })
  }

  @Test(arguments: patterns.indices)
  func `Repeats differ, keep their distance and start with the original`(index: Int) async throws {
    let (name, pattern) = Self.patterns[index]
    let (tile, result) = try await Self.snapshots(of: pattern, covering: CGSize(width: 900, height: 500))
    let varied = try #require(result, "\(name)")
    #expect(varied.repeats == SIMD2(4, 2))
    #expect(varied.size == CGSize(width: 1024, height: 512))
    #expect(varied.tileSize == Self.size)

    let tiles = (0..<8).map { index in
      Self.shapes(varied.renderModel.baseDrawing, in: CGRect(
        x: CGFloat(index % 4) * 256, y: CGFloat(index / 4) * 256, width: 256, height: 256,
      ))
    }
    #expect(Set(tiles).count == 8, "\(name)")
    if name != "star", name != "cells" {
      #expect(tiles[0] == Self.shapes(tile.renderModel.baseDrawing, in: CGRect(origin: .zero, size: Self.size)))
    }
    // About as full as the original, everywhere.
    let count = Double(tile.renderModel.basePlacements.count)
    #expect(
      tiles.allSatisfy { Double($0.count) > count * 0.55 - 3 && Double($0.count) < count * 1.5 + 3 },
      "\(name) \(count) \(tiles.map(\.count))",
    )

    #expect(varied.layoutMetrics(overlapTolerance: 0.5).overlappingPairCount
      <= tile.layoutMetrics(overlapTolerance: 0.5).overlappingPairCount * 8, "\(name)")

    let again = try #require(try await Self.snapshots(of: pattern, covering: CGSize(width: 900, height: 500)).varied)
    #expect(again.renderModel.basePlacements == varied.renderModel.basePlacements)
    if tile.renderModel.fit != nil {
      #expect(varied.renderModel.fit?.tiles[.base]?.count == varied.renderModel.basePlacements.count)
      #expect(varied.renderModel.fit?.growth == tile.renderModel.fit?.growth)
    }
  }

  @Test func `Layers stay clear of the layers below in every repeat`() async throws {
    let pattern = try #require(Self.patterns.first { $0.name == "layers" }).pattern
    let varied = try #require(try await Self.snapshots(of: pattern, covering: CGSize(width: 1000, height: 1000)).varied)
    let model = varied.renderModel
    for (index, layer) in model.additionalLayers.enumerated() {
      let below = [(model.baseDrawing, model.baseOffset)] + model.additionalLayers.prefix(index)
        .map { ($0.drawing, $0.offset) }
      let bottom = below.flatMap { drawing, offset in
        MosaicPlacementPlanner.placedDescriptors(of: drawing.placements, symbols: drawing.sourceSymbols).map { (
          $0,
          offset,
        ) }
      }
      for shape in MosaicPlacementPlanner.placedDescriptors(of: layer.placements, symbols: layer.symbols) {
        for (other, offset) in bottom {
          let x = Double(shape.position.x - other.position.x - offset.width).remainder(dividingBy: varied.size.width)
          let y = Double(shape.position.y - other.position.y - offset.height).remainder(dividingBy: varied.size.height)
          // The largest circle inside each shape.
          let radius = [shape, other].map { shape -> Double in
            let corners = CollisionMath.polygons(for: shape.collisionShape).flatMap(\.points).map { hypot(
              Double($0.x),
              Double($0.y),
            ) }
            return (corners.min() ?? 0) * Double(shape.scale)
          }.reduce(0, +)
          #expect(hypot(x, y) > radius - 1)
        }
      }
    }
  }

  @Test func `Edits by hand stay in the first repeat, and in all of them when nothing varies`() async throws {
    let round = [Self.symbol(24, 24, .orange, turns: false), Self.symbol(12, 12, .purple, turns: false)]
    for (placement, varies) in [(Self.scatter, true), (TesseraPlacement.grid(columns: 5, rows: 5), false)] {
      let renderer = TesseraRenderer(Pattern(symbols: round, placement: placement))
      let tile = try await renderer.makeSnapshot(mode: .tile(size: Self.size), seed: .fixed(5))
        .editingBasePlacements([2: .init(center: CGPoint(x: 100, y: 77), tint: .init(red: 1, green: 0, blue: 0))])
      let varied = try await renderer.varyingRepeats(in: tile, covering: CGSize(width: 600, height: 600))
      #expect((varied != nil) == varies)
      if let varied {
        let moved = varied.renderModel.basePlacements.filter { $0.tint != nil }
        #expect(moved.map(\.position) == [CGPoint(x: 100, y: 77)])
      }
    }
  }

  @Test func `Orderly layouts and finite canvases have nothing to vary`() async throws {
    let small = [Self.symbol(26, 26, .red, turns: false), Self.symbol(12, 34, .blue, turns: false)]
    for placement in [TesseraPlacement.grid(columns: 4, rows: 4), .lattice(.hexagonal, columns: 4, rows: 4)] {
      let result = try await Self.snapshots(
        of: Pattern(symbols: small, placement: placement),
        covering: CGSize(width: 900, height: 900),
      )
      #expect(result.varied == nil)
    }
    let renderer = TesseraRenderer(Pattern(symbols: small, placement: Self.scatter))
    let canvas = try await renderer.makeSnapshot(mode: .canvas(size: Self.size, edgeBehavior: .finite), seed: .fixed(5))
    #expect(try await renderer.varyingRepeats(in: canvas, covering: CGSize(width: 900, height: 900)) == nil)
  }

  @Test func `Drifting closes after every repeat was on screen`() async throws {
    let varied = try #require(try await Self.snapshots(
      of: Self.patterns[0].pattern,
      covering: CGSize(width: 1000, height: 500),
    ).varied)
    #expect(varied.loops(of: .drift(cyclesX: 0, cyclesY: 1)) == 2)
    #expect(varied.loops(of: .breathe()) == 1)
    let motion = PatternMotion.composite([.drift(cyclesX: 1, cyclesY: 1), .breathe()])
    #expect(varied.loops(of: motion) == 4)
    let start = varied.at(time: 0, motion: motion).renderModel.basePlacements
    let end = varied.at(time: 0.999_999, motion: motion).renderModel.basePlacements
    let quarter = varied.at(time: 0.25, motion: motion).renderModel.basePlacements
    for index in start.indices {
      let still = varied.renderModel.basePlacements[index].position
      func way(_ position: CGPoint, _ dx: Double = 0) -> Double {
        hypot(
          Double(position.x - still.x - dx).remainder(dividingBy: 1024),
          Double(position.y - still.y - (dx > 0 ? 256 : 0)).remainder(dividingBy: 512),
        )
      }
      #expect(way(start[index].position) < 0.01)
      #expect(way(end[index].position) < 0.01)
      #expect(way(quarter[index].position, 256) < 0.01)
      #expect(abs(start[index].scale - end[index].scale) < 0.001)
    }
  }

  @Test func `Stars shift in every repeat of their own`() async throws {
    let pattern = Pattern(symbols: [Self.symbol(26, 26, .red), Self.symbol(12, 34, .blue)], placement: .lattice(
      .star(.five), columns: 5, rows: 5, rotation: .fixed(.zero), symbolOrder: .spots, seed: 7,
    ))
    let mode = Mode.tile(size: Self.size), area = CGSize(width: 500, height: 500)
    let still = try await TesseraRenderer(pattern).makeSnapshot(mode: mode, seed: .fixed(5))
    let varied = try #require(try await TesseraRenderer(pattern).varyingRepeats(in: still, covering: area))
    let loop = try #require(try await TesseraShiftLoop(
      pattern: pattern, mode: mode, seed: .fixed(5), varyingRepeats: area,
    ))
    #expect(loop.size == varied.size)

    // The shapes trade places in waves, so a few are always on their way.
    let spots = varied.renderModel.basePlacements
    let first = loop.snapshot(at: 0)
    #expect(first.repeats == varied.repeats)
    let resting = first.renderModel.basePlacements.count { shape in
      spots.contains { hypot($0.position.x - shape.position.x, $0.position.y - shape.position.y) < 3 }
    }
    #expect(resting > spots.count / 2)
    #expect(loop.snapshot(at: 1).renderModel.basePlacements.map(\.position)
      == first.renderModel.basePlacements.map(\.position))
  }
}
