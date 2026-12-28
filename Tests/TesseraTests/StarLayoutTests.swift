// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
@testable import TesseraCore
@testable import TesseraPlacementEngines
import Testing

struct StarLayoutTests {
  private static let sizes = [
    CGSize(width: 512, height: 512),
    .init(width: 400, height: 640),
    .init(width: 900, height: 330),
  ]

  @Test(arguments: LatticeStar.allCases)
  func `rhombs cover a seamless tile exactly once`(star: LatticeStar) throws {
    for size in Self.sizes {
      for edges in [6.0, 9, 14] {
        for seed in UInt64(1)...6 {
          let edge = min(size.width, size.height) / edges
          let layout = try #require(StarLayout(
            star,
            in: size,
            edge: edge,
            shift: Double(seed) * 0.13,
            seed: seed,
            wraps: true,
          ))
          let area = layout.sites.filter { $0.kind > 0 }.reduce(0) { $0 + sin(star.acuteAngles[$1.kind - 1]) }
          let tile = size.width * size.height / (layout.edge.width * layout.edge.height)
          #expect(abs(area - tile) < 1e-6 * tile, "\(star) \(size) \(edges) \(seed)")
          #expect(abs(layout.edge.width / layout.edge.height - 1) < 0.12, "\(star) \(size) \(edges): \(layout.edge)")
          #expect(layout.sites.contains { $0.kind == 0 }, "\(star) \(size) \(edges) has a star")
          #expect(layout.sites
            .allSatisfy { CGRect(origin: .zero, size: size).insetBy(dx: -0.01, dy: -0.01).contains($0.position) })
        }
      }
    }
  }

  @Test(arguments: LatticeStar.allCases)
  func `rhombs choose the same center across the seam and keep the first in a tie`(star: LatticeStar) throws {
    let size = CGSize(width: 746.25, height: 482.5)
    let layout = try #require(StarLayout(star, in: size, edge: 24, shift: 0.317, seed: 5, wraps: true))
    let centers = layout.sites.filter { $0.kind == 0 }
    #expect(!centers.isEmpty)
    for rhomb in layout.sites where rhomb.kind > 0 {
      var nearest = CGFloat.infinity, winner = 0
      for (index, center) in centers.enumerated() {
        let x = (rhomb.position.x - center.position.x).remainder(dividingBy: size.width) / layout.edge.width
        let y = (rhomb.position.y - center.position.y).remainder(dividingBy: size.height) / layout.edge.height
        let distance = x * x + y * y
        if distance < nearest - 1e-9 {
          nearest = distance
          winner = index
        }
      }
      #expect(rhomb.star == winner)
      #expect(abs(rhomb.distance - nearest.squareRoot()) < 1e-8)
    }
  }

  @Test(arguments: LatticeStar.allCases, [true, false])
  func `a full shift returns to the start`(star: LatticeStar, wraps: Bool) throws {
    let size = CGSize(width: 512, height: 512)
    func spots(_ shift: Double) throws -> [CGPoint] {
      try #require(StarLayout(star, in: size, edge: 50, shift: shift, seed: 5, wraps: wraps)).sites.map(\.position)
    }
    let start = try spots(0), end = try spots(0.9999999), middle = try spots(0.5)
    func missing(_ points: [CGPoint], in others: [CGPoint]) -> Int {
      points.count { point in
        !others.contains { other in
          var x = abs(point.x - other.x), y = abs(point.y - other.y)
          if wraps { (x, y) = (min(x, size.width - x), min(y, size.height - y)) }
          return hypot(x, y) < 0.1
        }
      }
    }
    #expect(missing(start, in: end) == 0)
    #expect(missing(middle, in: start) > start.count / 10)
  }

  @Test
  func `a finite canvas is covered and never repeats`() throws {
    let size = CGSize(width: 900, height: 600)
    for star in LatticeStar.allCases {
      let sites = try #require(StarLayout(star, in: size, edge: 40, shift: 0, seed: 2, wraps: false)).sites
      // Every part of the canvas has shapes.
      for x in stride(from: 50.0, to: 900, by: 100) {
        for y in stride(from: 50.0, to: 600, by: 100) {
          #expect(sites.contains { hypot($0.position.x - x, $0.position.y - y) < 40 })
        }
      }
      // No sideways step maps all shapes in the middle onto others.
      let middle = sites.filter { abs($0.position.x - 450) < 180 && abs($0.position.y - 300) < 180 }
      let first = try #require(middle.first)
      for other in sites where other.spot != first.spot && other.kind == first.kind {
        let step = CGSize(width: other.position.x - first.position.x, height: other.position.y - first.position.y)
        guard abs(step.width) < 250, abs(step.height) < 100 else { continue }

        #expect(!middle.allSatisfy { site in
          sites.contains { hypot(
            $0.position.x - site.position.x - step.width,
            $0.position.y - site.position.y - step.height,
          ) < 1 }
        })
      }
    }
  }

  @Test
  func `shapes go where they fit and never overlap`() async throws {
    func symbol(_ size: CGSize) -> TesseraSymbol {
      let outline = (0..<24).map { index in
        let angle = Double(index) * .pi / 12
        return CGPoint(x: cos(angle) * size.width / 2, y: sin(angle) * size.height / 2)
      }
      return TesseraSymbol(collider: .shape(.centeredPolygon(points: outline))) { Ellipse().frame(
        width: size.width,
        height: size.height,
      ) }
    }
    let round = symbol(.init(width: 40, height: 40)), slim = symbol(.init(width: 14, height: 40))
    let wide = symbol(.init(width: 40, height: 22))
    for star in LatticeStar.allCases {
      for symbols in [[round], [slim], [slim, round], [wide, slim, round]] {
        let snapshot = try await TesseraRenderer(Pattern(symbols: symbols, placement: .lattice(
          .star(star), columns: 10, rows: 10, rotation: .fixed(.zero), symbolOrder: .spots, seed: 4,
        ))).makeSnapshot(mode: .tile(size: .init(width: 512, height: 512)), seed: .fixed(4))
        let placements = snapshot.renderModel.basePlacements
        #expect(Set(placements.map(\.renderSymbolId)).count == symbols.count, "\(star) shows every shape")
        let metrics = snapshot.layoutMetrics()
        #expect(metrics.overlappingPairCount == 0, "\(star) with \(String(symbols.count)) shapes")
      }
    }
  }

  @Test(arguments: LatticeStar.allCases)
  func `a shift loop closes and moves without jumps`(star: LatticeStar) async throws {
    let symbols = [CGSize(width: 40, height: 40), .init(width: 14, height: 40), .init(width: 40, height: 22)]
      .map { size in
        TesseraSymbol(approximateSize: size) { Ellipse().frame(width: size.width, height: size.height) }
      }
    var pattern = Pattern(symbols: symbols, placement: .lattice(
      .star(star), columns: 9, rows: 9, rotation: .fixed(.zero), symbolOrder: .spots, seed: 4,
    ))
    pattern.fit = PatternFit(look: .glass)
    let size = CGSize(width: 512, height: 512)
    let loop = try #require(try await TesseraShiftLoop(pattern: pattern, mode: .tile(size: size), seed: .fixed(4)))

    func shapes(_ time: Double) -> [SnapshotPlacementDescriptor] { loop.snapshot(at: time).renderModel.basePlacements }
    func way(_ a: SnapshotPlacementDescriptor, _ b: SnapshotPlacementDescriptor) -> Double {
      hypot(
        Double(a.position.x - b.position.x).remainder(dividingBy: 512),
        Double(a.position.y - b.position.y).remainder(dividingBy: 512),
      )
    }
    #expect(shapes(0) == shapes(1))
    // A visible shape has the same one close by a sixtieth of a second later, also over the end of the loop.
    for start in [0.1, 0.37, 0.6, 0.9999] {
      let before = shapes(start), after = shapes(start + 1 / (60 * loop.duration))
      for shape in before where shape.scale > 0.3 {
        #expect(
          after.contains { $0.renderSymbolId == shape.renderSymbolId && way($0, shape) < 9 },
          "\(star) at \(start)",
        )
      }
    }
    #expect(zip(shapes(0), shapes(0.5)).contains { way($0, $1) > 20 })
  }

  @Test(arguments: LatticeStar.allCases, [true, false])
  func `a scrubbed loop settles on the layout of the pattern`(star: LatticeStar, wraps: Bool) async throws {
    let symbols = [CGSize(width: 40, height: 40), .init(width: 14, height: 40), .init(width: 40, height: 22)]
      .map { size in
        TesseraSymbol(approximateSize: size) { Ellipse().frame(width: size.width, height: size.height) }
      }
    var pattern = Pattern(symbols: symbols, placement: .lattice(
      .star(star, shift: 0.3), columns: 9, rows: 9, rotation: .fixed(.zero), symbolOrder: .spots, seed: 4,
    ))
    let size = CGSize(width: 512.5, height: 387.25)
    let mode: Mode = wraps ? .tile(size: size) : .canvas(size: size)
    let loop = try #require(try await TesseraShiftLoop(
      pattern: pattern, mode: mode, seed: .fixed(4), scrubbing: .base,
    ))
    // A client can land between the stops, including either side of the loop seam.
    for time in [0.0025, 0.9975] {
      let frame = loop.snapshot(at: time, settled: 1).renderModel.basePlacements
      #expect(!frame.isEmpty)
      #expect(frame.allSatisfy {
        $0.scale.isFinite && $0.rotationRadians.isFinite && $0.opacity.isFinite
          && $0.morphProgress.isFinite && $0.colorProgress.isFinite
      })
    }
    for shift in [0, 0.01, 0.3, 0.47, 0.99, 1] {
      let settled = loop.snapshot(at: shift, settled: 1).renderModel.basePlacements
      pattern.placement.shift = shift
      let placed = try await TesseraRenderer(pattern).makeSnapshot(mode: mode, seed: .fixed(4))
        .renderModel.basePlacements
      #expect(settled.count == placed.count)
      for shape in placed {
        let match = settled.contains { other in
          let dx = other.position.x - shape.position.x, dy = other.position.y - shape.position.y
          let x = wraps ? dx.remainder(dividingBy: size.width) : dx
          let y = wraps ? dy.remainder(dividingBy: size.height) : dy
          let turn = (other.rotationRadians - shape.rotationRadians).remainder(dividingBy: 2 * .pi)
          return other.renderSymbolId == shape.renderSymbolId && other.occurrenceIndex == shape
            .occurrenceIndex && hypot(
              x,
              y,
            ) < 0.01 && abs(turn) < 0.001
            && abs(other.scale - shape.scale) < 0.001
        }
        #expect(match, "\(star) at \(shift)")
      }
    }
  }

  @Test
  func `moving layouts respect the same masks, pins and attachments as a new snapshot`() async throws {
    let host = TesseraSymbol(approximateSize: .init(width: 24, height: 24)) { Circle().frame(width: 24, height: 24) }
      .withAnchors([SymbolAnchor(role: "center", position: .zero, maxRadius: 6)])
    let accent = TesseraSymbol(approximateSize: .init(width: 6, height: 6)) { Circle().frame(width: 6, height: 6) }
    let mask = TesseraSymbol(approximateSize: .init(width: 92, height: 92)) { Circle().frame(width: 92, height: 92) }
    let pin = TesseraPinnedSymbol(position: .absolute(CGPoint(x: 86, y: 113)),
                                  collisionShape: .circle(center: .zero, radius: 25)) {
      Circle().frame(width: 50, height: 50)
    }
    let pattern = Pattern(
      symbols: [host], placement: .lattice(.star(.eight), columns: 12, rows: 10, seed: 3),
      mosaics: [Mosaic(mask: MosaicMask(symbol: mask), symbols: [accent], placement: .grid(columns: 3, rows: 3))],
      additionalLayers: [
        PatternLayer(symbols: [accent], placement: .organic(), interaction: .attachToAnchors(role: "center")),
      ],
    )
    func snapshot(_ pattern: TesseraCore.Pattern) async throws -> TesseraSnapshot {
      try await TesseraRenderer(pattern).makeSnapshot(
        mode: .canvas(size: CGSize(width: 416, height: 333)), seed: .fixed(6), pinnedSymbols: [pin],
      )
    }
    let start = try await snapshot(pattern)
    let region = MosaicPlacementPlanner.FixedRegion(start, pattern: pattern, pins: [pin])
    let moved = pattern.shifting(.base, to: 0.73)
    let layout = try await region.layout(for: moved)
    let expected = try await snapshot(moved).renderModel
    #expect(!layout.base.isEmpty)
    #expect(layout.base != start.renderModel.basePlacements)
    #expect(layout.base == expected.basePlacements)
    #expect(layout.layers.first?.placements.isEmpty == false)
    #expect(layout.layers.map(\.placements) == expected.additionalLayers.map(\.placements))
  }

  @Test
  func `scrubbing a layer leaves the shapes underneath in place`() async throws {
    let symbol = TesseraSymbol(approximateSize: .init(width: 30, height: 30)) { Circle() }
    let layer = PatternLayer(
      symbols: [symbol], placement: .lattice(.star(.eight, shift: 0.2), columns: 7, rows: 7, seed: 4),
    )
    var pattern = Pattern(symbols: [symbol], placement: .organic(density: 0.7))
    pattern.additionalLayers = [layer]
    let mode = Mode.tile(size: CGSize(width: 512, height: 512))
    let loop = try #require(try await TesseraShiftLoop(
      pattern: pattern, mode: mode, seed: .fixed(4), scrubbing: .layer(layer.id),
    ))
    func positions(_ snapshot: TesseraSnapshot, isLayer: Bool) -> [CGPoint] {
      let shapes = isLayer
        ? snapshot.renderModel.additionalLayers.flatMap(\.placements)
        : snapshot.renderModel.basePlacements
      return shapes.map(\.position)
    }
    let still = try await TesseraRenderer(pattern).makeSnapshot(mode: mode, seed: .fixed(4))
    let start = loop.snapshot(at: 0.2, settled: 1)
    #expect(positions(start, isLayer: true).count == positions(still, isLayer: true).count)
    for position in positions(still, isLayer: true) {
      #expect(positions(start, isLayer: true).contains { hypot($0.x - position.x, $0.y - position.y) < 0.01 })
    }
    let shifted = loop.snapshot(at: 0.6, settled: 1)
    #expect(positions(start, isLayer: false) == positions(shifted, isLayer: false))
    #expect(!positions(start, isLayer: true).isEmpty)
    #expect(positions(start, isLayer: true) != positions(shifted, isLayer: true))
  }

  @Test
  func `only star layouts have a shift loop`() async throws {
    let symbol = TesseraSymbol(approximateSize: .init(width: 30, height: 30)) { Circle() }
    let plain = Pattern(symbols: [symbol], placement: .grid(columns: 4, rows: 4))
    #expect(!plain.canShift)
    #expect(try await TesseraShiftLoop(pattern: plain, mode: .tile(size: .init(width: 200, height: 200))) == nil)
  }
}
