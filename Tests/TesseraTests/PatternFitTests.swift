// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
@testable import TesseraCore
@testable import TesseraPlacementEngines
import Testing

struct PatternFitTests {
  private func measuredFit(in snapshot: TesseraSnapshot) throws -> SnapshotFit {
    try #require(snapshot.renderModel.fit)
  }

  @Test @MainActor
  func `Artwork preparation sees the resolved copies and pin before Fit and can be interrupted`() async throws {
    let id = UUID()
    var pending = true, draws: [Int] = [], recordings: [Int] = []
    func visit(_ index: Int) {
      if pending { draws.append(index) } else { recordings.append(index) }
    }
    let symbol = TesseraSymbol(id: id, collisionShape: .circle(center: .zero, radius: 8), variantCount: 3) { copy in
      let _ = visit(copy.variantIndex)
      Circle().fill(.blue).frame(width: 14, height: 14)
    }
    let pin = TesseraPinnedSymbol(id: id, position: .centered(), collisionShape: .circle(center: .zero, radius: 8)) {
      let _ = visit(-1)
      Rectangle().fill(.red).frame(width: 11, height: 11)
    }
    let pattern = Pattern(symbols: [symbol], placement: .grid(columns: 3, rows: 3, seed: 11), fit: .init(amount: 0.6))
    let renderer = TesseraRenderer(pattern)
    @MainActor func render(interrupt: Bool) async throws {
      _ = try await renderer.makeSnapshot(
        mode: .tile(size: CGSize(width: 128, height: 128)), seed: .fixed(11), pinnedSymbols: [pin],
        preparingArtwork: { snapshot in
          #expect(draws.isEmpty)
          for view in snapshot.symbolViews { _ = view() }
          pending = false
          if interrupt { withUnsafeCurrentTask { $0?.cancel() } }
        },
      )
    }
    let attempt = Task { @MainActor in try await render(interrupt: true) }
    do {
      try await attempt.value
      Issue.record("The cancelled snapshot should not have completed")
    } catch is CancellationError {}
    #expect(draws.sorted() == [-1, 0, 1, 2])
    #expect(recordings.isEmpty)
    pending = true
    draws = []
    try await render(interrupt: false)
    #expect(draws.sorted() == [-1, 0, 1, 2])
    #expect(recordings.sorted() == draws.sorted())
  }

  @Test @MainActor
  func `Artwork preparation includes a pin above a separate layer even when it shares a symbol ID`() async throws {
    let id = UUID()
    var pending = true, prepared: [String] = [], measured: [String] = []
    func visit(_ part: String) {
      if pending { prepared.append(part) } else { measured.append(part) }
    }
    let shape = TesseraSymbol(id: id, collisionShape: .circle(center: .zero, radius: 5)) {
      let _ = visit("layer")
      Circle().frame(width: 10, height: 10)
    }
    let pin = TesseraPinnedSymbol(id: id, position: .centered(), collisionShape: .circle(center: .zero, radius: 6)) {
      let _ = visit("pin")
      Rectangle().frame(width: 12, height: 12)
    }
    let pattern = Pattern(
      symbols: [], placement: .grid(columns: 1, rows: 1),
      additionalLayers: [.init(symbols: [shape], placement: .grid(columns: 3, rows: 3), interaction: .independent)],
      fit: .init(amount: 0.6),
    )
    _ = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 128, height: 128)), seed: .fixed(11), pinnedSymbols: [pin],
      preparingArtwork: { snapshot in
        for view in snapshot.symbolViews { _ = view() }
        pending = false
      },
    )
    #expect(prepared.sorted() == ["layer", "pin"])
    #expect(measured.sorted() == prepared.sorted())
  }

  @Test(arguments: [MosaicRendering.clipped, .contained, .unclipped]) @MainActor
  func `Artwork preparation visits the mosaic variants and only a mask used for clipping`(
    rendering: MosaicRendering,
  ) async throws {
    var copies: [Int] = [], masks = 0
    let mask = TesseraSymbol(collisionShape: .circle(center: .zero, radius: 58)) {
      let _ = masks += 1
      Circle().frame(width: 116, height: 116)
    }
    let fill = TesseraSymbol(collisionShape: .circle(center: .zero, radius: 4), variantCount: 3) { copy in
      let _ = copies.append(copy.variantIndex)
      Rectangle().frame(width: 8, height: 8)
    }
    let mosaic = Mosaic(
      mask: MosaicMask(symbol: mask), symbols: [fill],
      placement: .grid(columns: 8, rows: 8, seed: 33), rendering: rendering,
    )
    let pattern = Pattern(symbols: [], placement: .grid(columns: 1, rows: 1), mosaics: [mosaic])
    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .canvas(size: CGSize(width: 128, height: 128), edgeBehavior: .finite), seed: .fixed(11),
      preparingArtwork: { snapshot in
        for view in snapshot.symbolViews { _ = view() }
      },
    )
    let layer = try #require(snapshot.renderModel.mosaics.first)
    #expect(layer.drawing.placements.count > 3)
    #expect(copies.sorted() == [0, 1, 2])
    #expect(masks == (rendering == .unclipped ? 0 : 1))
  }

  @Test @MainActor
  func `Fixed Fit frames follow each copy and pin only when a canvas needs new artwork`() async throws {
    let id = UUID(), store = TesseraRenderer.FitMeasurements()
    var copies: [Int] = [], pins = 0
    func size(_ context: SymbolPlacementContext) -> CGSize {
      CGSize(width: 19.25 + 4 * CGFloat(context.variantIndex), height: 23.625)
    }
    let shape = TesseraSymbol(id: id, collisionShape: .circle(center: .zero, radius: 11), variantCount: 3) { context in
      let frame = size(context)
      Rectangle().fill(.blue).frame(width: frame.width, height: frame.height)
    }.cachingArtwork(naturalSize: { context in
      copies.append(context.variantIndex)
      return context.variantIndex == 1 ? nil : size(context)
    }) { $0.variantIndex }
    let pin = TesseraPinnedSymbol(id: id, position: .centered(), collisionShape: .circle(center: .zero, radius: 8)) {
      Circle().fill(.red).frame(width: 21.75, height: 25.875)
    }.cachingArtwork(naturalSize: {
      pins += 1
      return CGSize(width: 21.75, height: 25.875)
    }) { 17 }
    let pattern = Pattern(symbols: [shape], placement: .grid(columns: 3, rows: 3, seed: 11), fit: .init(amount: 0.6))
    func render(_ use: TesseraRenderer.FitMeasurements.Use?) async throws -> SnapshotFit {
      let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
        mode: .tile(size: CGSize(width: 128, height: 128)), seed: .fixed(11), pinnedSymbols: [pin],
        fitMeasurements: use,
      )
      return try measuredFit(in: snapshot)
    }

    let automatic = try await render(nil)
    _ = try await render(.reuse(store))
    #expect(copies.isEmpty && pins == 0)
    let canvas = try await render(.canvas(store))
    defer { withExtendedLifetime(canvas) {} }
    #expect(canvas.shapes.count == 4)
    for (key, shape) in canvas.shapes {
      let reference = try #require(automatic.shapes[key])
      #expect(shape.area == reference.area)
      #expect(shape.radius == reference.radius)
      #expect(shape.colors.first?.color == reference.colors.first?.color)
    }
    _ = try await render(.canvas(store))
    #expect(copies.sorted() == [0, 1, 2])
    #expect(pins == 1)
  }

  @Test @MainActor
  func `Fit keeps the concrete key type across previews and live drawings`() async throws {
    let id = UUID()
    let store = TesseraRenderer.FitMeasurements()
    func render(_ key: some Hashable & Sendable, side: CGFloat,
                use: TesseraRenderer.FitMeasurements.Use) async throws -> FitShape {
      let symbol = TesseraSymbol(id: id, collisionShape: .circle(center: .zero, radius: 11)) {
        Rectangle().fill(.blue).frame(width: side, height: side)
      }.cachingArtwork { _ in key }
      let pattern = Pattern(symbols: [symbol], placement: .grid(columns: 2, rows: 2, seed: 11), fit: .init(amount: 0.6))
      let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
        mode: .tile(size: CGSize(width: 128, height: 128)), seed: .fixed(11), fitMeasurements: use,
      )
      return try #require(snapshot.renderModel.fit?.shapes[.generated(id)])
    }

    let small = try await render(Int(1), side: 12, use: .canvas(store))
    defer { withExtendedLifetime(small) {} }
    let large = try await render(UInt(1), side: 40, use: .reuse(store))
    #expect(large.area > small.area)
    let medium = try await render(Int16(1), side: 24, use: .canvas(store))
    #expect(medium.area > small.area && medium.area < large.area)
  }

  @Test @MainActor
  func `two layers sharing a shape measure a single view`() async throws {
    var draws = 0
    let symbol = TesseraSymbol(id: UUID(), collisionShape: .circle(center: .zero, radius: 11)) {
      let _ = draws += 1
      Circle().fill(.green).frame(width: 22, height: 22)
    }
    var pattern = Pattern(symbols: [symbol], placement: .grid(columns: 2, rows: 2, seed: 11), fit: .init(amount: 0.6))
    let mode = Mode.tile(size: CGSize(width: 128, height: 128))
    _ = try await TesseraRenderer(pattern).makeSnapshot(mode: mode, seed: .fixed(11))
    let single = draws
    try #require(single > 0)
    draws = 0
    pattern.additionalLayers = [
      .init(id: UUID(), symbols: [symbol], placement: .grid(columns: 3, rows: 3, seed: 2), interaction: .independent),
    ]
    let both = try await TesseraRenderer(pattern).makeSnapshot(mode: mode, seed: .fixed(11))
    #expect(both.renderModel.fitLayers.count == 2)
    #expect(draws == single)
  }

  @Test @MainActor
  func `SwiftUI Fit measurements follow the drawing, even when keys collide and pins share IDs`() async throws {
    struct Input: Hashable {
      let side: Int
      func hash(into hasher: inout Hasher) { hasher.combine(0) }
    }

    let id = UUID()
    var draws = 0, pins = 0, turns = 0
    let measurements = TesseraRenderer.FitMeasurements { turns += 1 }
    func render(_ side: Int, pin: Int, caching: Bool = true, preview: Bool = true,
                refresh: Bool = false) async throws -> SnapshotFit {
      let shape = TesseraSymbol(id: id, collisionShape: .circle(center: .zero, radius: 11)) {
        let _ = draws += 1
        Rectangle().fill(.red).frame(width: CGFloat(side), height: CGFloat(side))
      }
      let fixed = TesseraPinnedSymbol(id: id, position: .centered(), collisionShape: .circle(
        center: .zero,
        radius: 8,
      )) {
        let _ = pins += 1
        Circle().fill(.blue).frame(width: CGFloat(pin), height: CGFloat(pin))
      }.cachingArtwork { Input(side: pin) }
      var pattern = Pattern(
        symbols: [caching ? shape.cachingArtwork { _ in Input(side: side) } : shape],
        placement: .grid(columns: 2, rows: 2, seed: 11),
      )
      pattern.fit = .init(amount: 0.6)
      let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
        mode: .tile(size: CGSize(width: 128, height: 128)), seed: .fixed(11), pinnedSymbols: [fixed],
        fitMeasurements: refresh ? .canvas(measurements) : preview ? .reuse(measurements) : nil,
      )
      return try measuredFit(in: snapshot)
    }

    let first = try await render(12, pin: 12)
    let square = try #require(first.shapes[.generated(id)])
    let circle = try #require(first.shapes[.pinned(id)])
    #expect(square.area > circle.area)
    let prior = (draws, pins)
    let firstTurns = turns
    #expect(firstTurns > 0)
    _ = try await render(12, pin: 12)
    #expect(draws == prior.0)
    #expect(pins == prior.1)
    _ = try await render(12, pin: 12, preview: false)
    #expect(draws > prior.0)
    #expect(pins > prior.1)
    // The card can keep the grid without keeping a discarded canvas's mask alive.
    weak var canvasMeasurement: FitShape.CanvasMeasurement?
    func refreshCanvas() async throws {
      let fit = try await render(12, pin: 17, refresh: true)
      canvasMeasurement = fit.shapes[.generated(id)]?.canvasMeasurement
      #expect(canvasMeasurement != nil)
    }

    let beforeRefresh = (draws, pins)
    try await refreshCanvas()
    #expect(turns == firstTurns)
    #expect(draws > beforeRefresh.0)
    #expect(pins > beforeRefresh.1)
    let afterRefresh = (draws, pins)
    _ = try await render(12, pin: 17)
    #expect(draws == afterRefresh.0)
    #expect(pins == afterRefresh.1)
    #expect(canvasMeasurement == nil)
    let newer = try await render(24, pin: 12)
    #expect(try #require(newer.shapes[.generated(id)]).area > square.area * 3)
    #expect(try #require(newer.shapes[.pinned(id)]).area == circle.area)
    let uncached = try await render(6, pin: 24, caching: false)
    #expect(try #require(uncached.shapes[.generated(id)]).area < square.area)
    #expect(try #require(uncached.shapes[.pinned(id)]).area > circle.area * 3)
  }

  @Test @MainActor
  func `Interrupting a preview waiting for its drawing turn leaves the next request fresh`() async throws {
    var draws = 0, turns = 0
    let measurements = TesseraRenderer.FitMeasurements {
      turns += 1
      if turns == 1 { withUnsafeCurrentTask { $0?.cancel() } }
    }
    let symbol = TesseraSymbol(collisionShape: .circle(center: .zero, radius: 11)) {
      let _ = draws += 1
      Circle().fill(.blue).frame(width: 14, height: 14)
    }.cachingArtwork { _ in 14 }
    var pattern = Pattern(symbols: [symbol], placement: .grid(columns: 2, rows: 2, seed: 11))
    pattern.fit = .init(amount: 0.6)
    let renderer = TesseraRenderer(pattern)
    @MainActor func render() async throws {
      _ = try await renderer.makeSnapshot(
        mode: .tile(size: CGSize(width: 128, height: 128)), seed: .fixed(11), fitMeasurements: .reuse(measurements),
      )
    }
    let interrupted = Task { @MainActor in try await render() }
    do {
      try await interrupted.value
      Issue.record("A cancelled recording should not publish its measurements")
    } catch is CancellationError {}
    #expect(draws == 0)
    try await render()
    #expect(draws > 0)
    #expect(turns == 2)
    let finished = draws
    try await render()
    #expect(turns == 2)
    #expect(draws == finished)
  }

  @Test @MainActor
  func `A preview borrows the exact live artwork when the drawing set exceeds its budget`() async throws {
    struct Pigment: Hashable {
      let blue: Bool
      func hash(into hasher: inout Hasher) { hasher.combine(0) }
    }

    let id = UUID()
    let store = TesseraRenderer.FitMeasurements()
    var draws = 0

    func render(blue: Bool, use: TesseraRenderer.FitMeasurements.Use) async throws -> SnapshotFit {
      let symbol = TesseraSymbol(id: id, collisionShape: .circle(center: .zero, radius: 24), variantCount: 64) { _ in
        let _ = draws += 1
        Rectangle()
          .fill(Color(.sRGB, red: blue ? 0 : 1, green: 0, blue: blue ? 1 : 0))
          .frame(width: 48, height: 48)
      }.cachingArtwork { _ in Pigment(blue: blue) }
      let pattern = Pattern(
        symbols: [symbol], placement: .grid(columns: 8, rows: 8, seed: 39),
        fit: .init(look: .paper, amount: 0.6),
      )
      let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
        mode: .tile(size: CGSize(width: 512, height: 512)), seed: .fixed(39), fitMeasurements: use,
      )
      let fit = try measuredFit(in: snapshot)
      #expect(fit.shapes.count == 64)
      return fit
    }

    // 64 full square grids exceed the card cache. Keep the current canvas alive.
    let red = try await render(blue: false, use: .canvas(store))
    defer { withExtendedLifetime(red) {} }
    let originalDraws = draws
    let preview = try await render(blue: false, use: .reuse(store))
    #expect(draws == originalDraws)
    #expect(preview.shapes.allSatisfy { $0.value.samples === red.shapes[$0.key]?.samples })
    #expect(preview.shapes.values.allSatisfy { $0.canvasMeasurement == nil })

    // Same symbol, variant, mask and key hash, but different ink.
    let changed = try await render(blue: true, use: .reuse(store))
    #expect(draws > originalDraws)
    #expect(changed.shapes.values.allSatisfy { $0.colors.first?.color == .init(red: 0, green: 0, blue: 1) })
    let afterPreview = draws
    let continued = try await render(blue: false, use: .canvas(store))
    #expect(draws == afterPreview)
    #expect(continued.shapes.values.allSatisfy { $0.colors.first?.color == .init(red: 1, green: 0, blue: 0) })
    let blue = try await render(blue: true, use: .canvas(store))
    #expect(draws > afterPreview)
    defer { withExtendedLifetime(blue) {} }
    let refreshedDraws = draws
    let updated = try await render(blue: true, use: .reuse(store))
    #expect(draws == refreshedDraws)
    #expect(updated.shapes.values.allSatisfy { $0.colors.first?.color == .init(red: 0, green: 0, blue: 1) })

    // Both windows still have their original snapshots. Neither should have to
    // record its views again when the other brings its canvas up to date.
    let earlier = try await render(blue: false, use: .canvas(store))
    #expect(earlier.shapes.allSatisfy { $0.value.samples === red.shapes[$0.key]?.samples })
    #expect(draws == refreshedDraws)
    _ = try await render(blue: true, use: .canvas(store))
    #expect(draws == refreshedDraws)
  }

  @Test(arguments: [PatternFit.Look.grow, .dots])
  func `A varied block keeps the first tile's reach even when its own layout was already drawn`(
    look: PatternFit.Look,
  ) async throws {
    let symbol = Symbol.vector(
      id: UUID(), collider: .shape(.circle(center: .zero, radius: 11)),
      graphic: Self.dot(radius: 11, ink: .init(red: 1, green: 0, blue: 0)),
    )
    func render(_ count: Int) async throws -> TesseraSnapshot {
      var pattern = Pattern(symbols: [symbol], placement: .grid(columns: count, rows: count, seed: 33))
      pattern.fit = .init(look: look, amount: 0.6, gap: 3)
      return try await TesseraRenderer(pattern).makeSnapshot(
        mode: .tile(size: CGSize(width: 149, height: 173)), seed: .fixed(33),
      )
    }

    let original = try await render(2)
    var block = try await render(4)
    let first = try #require(original.renderModel.fit)
    let independent = try #require(block.renderModel.fit)
    try #require(first.growth != independent.growth)

    // Spreading starts with the first tile's fit and the full block's placements.
    block.renderModel.fit = first
    try await block.spreadFit()
    #expect(block.renderModel.fit?.growth == first.growth)
    let fresh = try await render(4)
    #expect(fresh.renderModel.fit?.growth == independent.growth)
  }

  @Test func `Fresh snapshots follow the current artwork and inks even when the symbol ID stays the same`(
  ) async throws {
    let id = UUID()
    let red = VectorGraphic.RGBA(red: 1, green: 0, blue: 0)
    let blue = VectorGraphic.RGBA(red: 0, green: 0, blue: 1)
    func render(_ graphic: VectorGraphic, _ fit: PatternFit) async throws -> TesseraSnapshot {
      var pattern = Pattern(
        symbols: [.vector(id: id, collider: .shape(.circle(center: .zero, radius: 11)), graphic: graphic)],
        placement: .grid(columns: 3, rows: 4, seed: 8),
      )
      pattern.fit = fit
      return try await TesseraRenderer(pattern).makeSnapshot(
        mode: .tile(size: CGSize(width: 149, height: 173)), seed: .fixed(8),
      )
    }

    let fit = PatternFit(look: .glass, amount: 0.6, gap: 3, ink: .shapes)
    let first = try await render(Self.dot(radius: 11, ink: red), fit)
    let second = try await render(Self.dot(radius: 11, ink: blue), fit)
    let old = try #require(first.renderModel.fit?.tiles[.base]?[0])
    let new = try #require(second.renderModel.fit?.tiles[.base]?[0])
    #expect(old.pieces.map(\.path) == new.pieces.map(\.path))
    #expect(old.ink != new.ink)
    #expect(new.pieces.last?.color == new.ink)

    let changed = try await render(Self.star(points: 6, radius: 11, notch: 3), fit)
    let star = try #require(changed.renderModel.fit?.tiles[.base]?[0])
    #expect(star.pieces.map(\.path) != new.pieces.map(\.path))

    // A refit constructs a private field. Shared panes must gain leads on entering Glass
    // and lose them on leaving, with each look painting its own colors.
    for next in [PatternFit(look: .paper, amount: 0.85, gap: 5, inks: [red]),
                 PatternFit(look: .grow, amount: 0.85, gap: 5, inks: [blue]),
                 PatternFit(look: .glass, amount: 0.85, gap: 5, inks: [red]),
                 PatternFit(look: .paper, amount: 0.85, gap: 5, inks: [blue]),
                 PatternFit(look: .dots, amount: 0.58, gap: 3, inks: [blue])] {
      let fresh = try await render(Self.dot(radius: 11, ink: blue), next)
      let tiles = try #require(fresh.renderModel.fit?.tiles[.base])
      let refitted = try #require(second.refitted(next)?.renderModel.fit?.tiles[.base])
      #expect(tiles.count == refitted.count)
      for (index, tile) in tiles {
        #expect(tile.pieces.map(\.path) == refitted[index]?.pieces.map(\.path))
        #expect(tile.pieces.map(\.color) == refitted[index]?.pieces.map(\.color))
      }
    }
  }

  @Test func `Synchronous refits still finish inside a cancelled task`() async throws {
    let snapshot = try await Self.snapshot(fit: .init(amount: 0.6))
    let glass = PatternFit(look: .glass, amount: 0.85, gap: 4)
    let expected = try #require(snapshot.refitted(glass)?.renderModel.fit?.tiles[.base])
    let refitted = await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return snapshot.refitted(glass)
    }.value
    let tiles = try #require(refitted?.renderModel.fit?.tiles[.base])
    #expect(!expected.isEmpty)
    #expect(tiles.count == expected.count)
    for (index, tile) in expected {
      #expect(tile.pieces.map(\.path) == tiles[index]?.pieces.map(\.path))
    }
  }

  @Test func `Planning around an edited base matches rebuilding the layers and includes pins in Fit`() async throws {
    let replacement = UUID(), copy = UUID(), accent = UUID()
    var pattern = Pattern(
      symbols: [
        .vector(collider: .shape(.circle(center: .zero, radius: 10)), graphic: Self.dot(radius: 10)),
        .vector(id: replacement, collider: .shape(.circle(center: .zero, radius: 8)),
                graphic: Self.star(points: 5, radius: 8, notch: 3)),
      ],
      placement: .grid(columns: 3, rows: 3, seed: 11),
      additionalLayers: [.init(
        id: accent, symbols: [.vector(
          collider: .shape(.circle(center: .zero, radius: 6)),
          graphic: Self.dot(radius: 6),
        )],
        placement: .grid(columns: 5, rows: 5, seed: 12), interaction: .avoidPreviousLayers,
      )],
    )
    pattern.fit = .init(amount: 0.75, gap: 2)
    let renderer = TesseraRenderer(pattern)
    let mode = Mode.tile(size: CGSize(width: 240, height: 240))
    let pins = [PinnedSymbol(position: .centered(), collider: .shape(.circle(center: .zero, radius: 6))) {
      Circle().fill(.blue).frame(width: 12, height: 12)
    }]
    let move: @Sendable (TesseraSnapshot) -> TesseraSnapshot = { snapshot in
      snapshot.arrangingBasePlacements(replacing: [0: replacement],
                                       duplicating: [(source: 1, id: copy, center: CGPoint(x: 24, y: 24))])
        .editingBasePlacements([0: .init(center: CGPoint(x: 12, y: 3), rotation: .degrees(22))])
    }
    let plain = try await renderer.makeSnapshot(mode: mode, seed: .fixed(11), pinnedSymbols: pins)
    let first = move(plain)
    let replayed = first.replayingBasePlacements { generated in
      #expect(generated.renderModel.fit == nil)
      #expect(generated.originalBasePlacements.count == plain.originalBasePlacements.count)
      return move(generated)
    }
    #expect(first.originalBasePlacements.map(\.displayedCenter) == replayed.originalBasePlacements
      .map(\.displayedCenter))
    let final = try #require(replayed.renderModel.fit)
    for (layer, tiles) in try #require(first.renderModel.fit).tiles {
      #expect(tiles.count == final.tiles[layer]?.count)
      for (index, tile) in tiles {
        #expect(tile.pieces.map(\.path) == final.tiles[layer]?[index]?.pieces.map(\.path))
      }
    }

    let planned = try await renderer.makeSnapshot(
      mode: mode, seed: .fixed(11), pinnedSymbols: pins, adjustingPlacements: .base(move),
    )
    let rebuilt = try await renderer.rebuildAdditionalLayers(
      in: move(plain), mode: mode, seed: .fixed(11), pinnedSymbols: pins,
    )
    #expect(planned.originalBasePlacements.count == plain.originalBasePlacements.count + 1)
    #expect(planned.renderModel.basePlacements.map(\.position) == rebuilt.renderModel.basePlacements.map(\.position))
    #expect(planned.originalPlacements(inLayer: accent).map(\.center)
      == rebuilt.originalPlacements(inLayer: accent).map(\.center))
    let fit = try #require(planned.renderModel.fit)
    let old = try #require(rebuilt.renderModel.fit)
    #expect(fit.tiles[.pins]?.count == 1)
    #expect(fit.tiles[.additional(accent)]?.isEmpty == false)
    for (layer, tiles) in old.tiles {
      #expect(tiles.count == fit.tiles[layer]?.count)
      for (index, tile) in tiles {
        #expect(tile.pieces.map(\.path) == fit.tiles[layer]?[index]?.pieces.map(\.path))
      }
    }

    let adjusted = try await renderer.makeSnapshot(
      mode: mode, seed: .fixed(11), pinnedSymbols: pins, adjustingPlacements: .all(move),
    )
    #expect(adjusted.originalPlacements(inLayer: accent).map(\.center)
      == plain.originalPlacements(inLayer: accent).map(\.center))
    #expect(adjusted.renderModel.basePlacements.map(\.position) == planned.renderModel.basePlacements.map(\.position))
  }

  @Test func `Replacing a lone placement measures the incoming variant before growing its tile`() async throws {
    let symbols = [Color.red, .blue].map { color in
      TesseraSymbol(collider: .shape(.circle(center: .zero, radius: 8)), variantCount: 4) { context in
        let side = CGFloat(8 + context.variantIndex)
        Circle().fill(color).frame(width: side, height: side)
      }
    }
    var pattern = Pattern(symbols: symbols, placement: .grid(columns: 1, rows: 1, seed: 11))
    pattern.fit = .init(amount: 0.8, gap: 2)
    let renderer = TesseraRenderer(pattern)
    let mode = Mode.tile(size: CGSize(width: 96, height: 96))
    let initial = try await renderer.makeSnapshot(mode: mode, seed: .fixed(11))
    let first = try #require(initial.renderModel.basePlacements.first)
    let other = try #require(symbols.first { $0.id != first.renderSymbolId }).id
    let events = renderer.makeSnapshotEvents(mode: mode, seed: .fixed(11), adjustingPlacements: .all {
      $0.arrangingBasePlacements(replacing: [0: other], duplicating: [])
    })
    var result: TesseraSnapshot?
    for try await event in events {
      if case let .completed(snapshot) = event { result = snapshot }
    }
    let edited = try #require(result)
    let variant = try #require(edited.renderModel.baseDrawing.variants.first)
    #expect(variant.symbol.id == other)
    #expect(initial.renderModel.fit?.shapes[variant.id] == nil)
    #expect(edited.renderModel.fit?.shapes[variant.id] != nil)
    #expect(edited.renderModel.fit?.tiles[.base]?[0] != nil)
  }

  @Test
  func `Moving the whole pattern across a corner preserves growth and each local outline`() throws {
    let size = CGSize(width: 192, height: 160)
    let shape = try #require(FitShape(Self.star(points: 7, radius: 14, notch: 6)))
    let centers = [CGPoint(x: 2.5, y: 1.5), CGPoint(x: 114.5, y: 28.5), CGPoint(x: 171.5, y: 82.5),
                   CGPoint(x: 72.5, y: 109.5), CGPoint(x: 3.5, y: 149.5)]

    func field(shift: CGFloat) throws -> FitField {
      func moved(_ value: CGFloat, _ length: CGFloat) -> CGFloat {
        (value + shift).truncatingRemainder(dividingBy: length)
      }

      var placements = centers.map { center in
        let position = CGPoint(x: moved(center.x, size.width), y: moved(center.y, size.height))
        return FitField.Placement(shape: shape, center: position, rotation: 0.3, scaleX: -0.75, scaleY: 1)
      }
      // A coincident duplicate has no territory of its own.
      placements.append(placements[0])
      return try #require(FitField(
        placements: placements, size: size, wraps: true, margin: 0, samples: size.width * size.height,
      ))
    }

    let original = try field(shift: 0), shifted = try field(shift: 64)
    let growth = original.growth(filling: 0.86)
    #expect(shifted.growth(filling: 0.86) == growth)
    let bounds = [FitField.Bounds(inset: 2.75, growth: growth, rounding: 3), .init(inset: -0.5, growth: .infinity)]
    let outlines = original.outlines(bounds)
    #expect(outlines[0].compactMap { $0 }.count == centers.count)
    #expect(outlines[0][centers.count] == nil)
    #expect(shifted.outlines(bounds) == outlines)
  }

  /// Two dots share a straight border halfway between them, so their tiles must end exactly half a gap before it.
  @Test(arguments: [0, 0.05, 0.28, 0.8, 1.29, 1.52, 1.5708, 1.85, 2.2] as [Double])
  func `Tiles keep half the gap from their border at any angle`(angle: Double) throws {
    let shape = try #require(FitShape(Self.dot(radius: 10)))
    let across = CGVector(dx: cos(angle), dy: sin(angle))
    let centers = [-1.0, 1].map { CGPoint(x: 200 + across.dx * 40 * $0, y: 200 + across.dy * 40 * $0) }
    let field = try #require(FitField(
      placements: centers.map { .init(shape: shape, center: $0, rotation: 0.4, scaleX: 1, scaleY: 1) },
      size: CGSize(width: 400, height: 400), wraps: false, margin: 4,
    ))
    let outlines = field.outlines([.init(inset: 4, growth: .infinity)])[0]

    for (center, outline) in zip(centers, outlines) {
      let outline = try #require(outline)
      let sign = center == centers[0] ? 1.0 : -1
      for along in stride(from: -280.0, through: 280, by: 2) {
        // From just outside the tile to just inside it, everywhere on the canvas.
        for (toBorder, isInside) in [(3.85, false), (4.15, true)] {
          let point = CGPoint(
            x: across.dx * sign * (40 - toBorder) - across.dy * along,
            y: across.dy * sign * (40 - toBorder) + across.dx * along,
          )
          guard CGRect(x: 0, y: 0, width: 400, height: 400)
            .contains(CGPoint(x: center.x + point.x, y: center.y + point.y)) else { continue }

          #expect(outline.contains(point) == isInside)
        }
      }
    }
  }

  /// Artwork that can't be recorded is measured from a picture, often with the soft end of a shadow in it.
  @MainActor
  @Test(arguments: [36, 48, 57] as [CGFloat])
  func `Pictures measure the ink where it is drawn`(side: CGFloat) throws {
    let artwork = Circle().frame(width: side, height: side)
      .background { Circle().fill(.black.opacity(0.2)).blur(radius: 1).offset(x: side * 0.1) }
    let picture = try #require(ArtworkRecorder.picture(of: artwork, longestSide: FitShape.resolution * 1.3))
    let shape = try #require(FitShape(picture.image, size: picture.size))
    let placement = FitField.Placement(shape: shape, center: .zero, rotation: 0, scaleX: 1, scaleY: 1)

    for angle in stride(from: 0, to: 2 * Double.pi, by: 0.3) {
      for reach in [side * 0.5, side * 0.7] {
        let gap = placement.gap(at: CGPoint(x: cos(angle) * reach, y: sin(angle) * reach))
        #expect(abs(gap - (reach - side / 2)) < 0.55)
      }
    }
  }

  /// Breathing never leaves a gap between a shape and its links, in a video frame or in a file that only moves shapes.
  @MainActor
  @Test func `Links hold on to shapes that breathe`() async throws {
    let snapshot = try await Self.snapshot(fit: .init(look: .connect, amount: 1, gap: 3, link: .melt))
    let still = snapshot.renderModel.baseDrawing.placements

    for time in [0.0, 0.3, 0.7] {
      let frame = snapshot.at(time: time, motion: .breathe(amplitude: 0.3)), model = frame.renderModel
      let fit = try #require(model.fit)
      fit.forEachTile(in: model, size: snapshot.size) { tile, entry, _ in
        guard case let .generated(placement, _) = entry else { return }

        // Right outside the edge of the dot, wherever it is in its breath.
        let rim = stride(from: 0, to: 2 * Double.pi, by: 0.05).map { angle in
          CGPoint(x: cos(angle) * 10.3 * placement.scale, y: sin(angle) * 10.3 * placement.scale)
        }
        #expect(tile.pieces.allSatisfy { piece in rim.contains { piece.path.contains($0) } })
      }
    }
    let svg = try #require(TesseraKineticExporter.exportAnimatedSVG(
      snapshot: snapshot,
      motion: .breathe(amplitude: 0.3),
    ))
    // From the still size, 1.15 times 0.87, up to 1.3.
    #expect(svg.contains("scale(0.87)") || svg.contains("scale(.87)"))
    #expect(still.map(\.scale) == snapshot.renderModel.baseDrawing.placements.map(\.scale))
  }

  @Test(arguments: PatternFit.Look.allCases)
  func `Mirrored copies share their color`(look: PatternFit.Look) async throws {
    let snapshot = try await Self.snapshot(
      fit: .init(look: look, inks: [0.3, 0.5, 0.7, 0.9].map { .init(red: $0, green: 0.8, blue: 1 - $0) }),
      symmetry: .init(group: .kaleidoscope4, columns: 1, rows: 1),
    )
    let model = snapshot.renderModel
    let tiles = try #require(model.fit?.tiles[.base])
    var colors: [Int: Set<VectorGraphic.RGBA>] = [:]
    for (index, entry) in model.baseDrawing.entries.enumerated() {
      guard case let .generated(placement, _) = entry, let tile = tiles[index] else { continue }

      colors[placement.occurrenceIndex / model.baseDrawing.copiesPerSet, default: []]
        .formUnion(tile.pieces.map(\.color))
    }
    #expect(model.baseDrawing.copiesPerSet == 8)
    #expect(colors.count > 1)
    // Rings can find no room around a shape.
    #expect(colors.values.allSatisfy { $0.count == (look == .glass ? 2 : 1) || $0.isEmpty && look == .echo })
  }

  @Test
  func `Scatter keeps shapes a gap apart so tiles never pinch them`() async throws {
    let snapshot = try await Self.snapshot(fit: .init(gap: 24))
    let centers = snapshot.renderModel.baseDrawing.entries.compactMap { entry in
      if case let .generated(placement, _) = entry { placement.position } else { nil }
    }
    #expect(centers.count > 5)
    for (index, first) in centers.enumerated() {
      for second in centers[(index + 1)...] {
        #expect(hypot(first.x - second.x, first.y - second.y) >= 20 + 24 - 0.01)
      }
    }
  }

  /// Dots, lines and links are printed between the shapes, so they repeat every reflection and leave the artwork alone.
  @Test(arguments: [(PatternFit.Look.dots, PatternFit.Link.thread), (.lines, .thread)]
    + PatternFit.Link.allCases.map { (.connect, $0) })
  func `Prints between shapes mirror exactly and stay off the ink`(
    look: PatternFit.Look, link: PatternFit.Link,
  ) async throws {
    let snapshot = try await Self.snapshot(
      fit: .init(look: look, gap: look == .dots ? 9 : look == .connect ? 4 : 2, link: link),
      symmetry: .init(group: .kaleidoscope4, columns: 1, rows: 1),
    )
    let model = snapshot.renderModel
    let tiles = try #require(model.fit?.tiles[.base])
    var prints: [(path: Path, center: CGPoint)] = []
    var centers: [CGPoint] = []
    for (index, entry) in model.baseDrawing.entries.enumerated() {
      guard case let .generated(placement, _) = entry else { continue }

      for x in -1...1 {
        for y in -1...1 {
          let center = CGPoint(x: placement.position.x + CGFloat(x) * 240, y: placement.position.y + CGFloat(y) * 240)
          centers.append(center)
          for piece in tiles[index]?.pieces ?? [] { prints.append((piece.path, center)) }
        }
      }
    }
    func isPrinted(_ x: CGFloat, _ y: CGFloat) -> Bool {
      prints.contains { $0.path.contains(CGPoint(x: x - $0.center.x, y: y - $0.center.y)) }
    }

    var printed = 0, total = 0, unlike = 0, onInk = 0
    for x in stride(from: CGFloat(1.5), to: 120, by: 3) {
      for y in stride(from: CGFloat(1.5), to: 120, by: 3) {
        let isInked = isPrinted(x, y)
        total += 1
        printed += isInked ? 1 : 0
        unlike += isPrinted(240 - x, y) == isInked && isPrinted(y, x) == isInked ? 0 : 1
        // Links tuck their ends under the shapes they join.
        onInk += isInked && centers.contains { hypot($0.x - x, $0.y - y) < (look == .connect ? 6 : 10) } ? 1 : 0
      }
    }
    #expect(printed > total / 50)
    #expect(onInk == 0)
    // Points right on an edge may fall on either side of it.
    #expect(unlike <= total / 100)
  }

  @Test(arguments: [PatternFit.Look.echo, .dots, .lines, .connect])
  func `Prints between shapes leave Scatter as it was`(look: PatternFit.Look) async throws {
    let plain = try await Self.snapshot(fit: .init(amount: 0))
    let printed = try await Self.snapshot(fit: .init(look: look, gap: 24))
    #expect(printed.renderModel.fit != nil)
    #expect(printed.renderModel.basePlacements.map(\.position) == plain.renderModel.basePlacements.map(\.position))
  }

  @Test
  func `A line is even and runs halfway between its neighbors`() throws {
    let shape = try #require(FitShape(Self.dot(radius: 10)))
    let size = CGSize(width: 400, height: 400)
    let field = try #require(FitField(
      placements: [160.0, 240].map {
        .init(shape: shape, center: CGPoint(x: $0, y: 200), rotation: 0, scaleX: 1, scaleY: 1)
      },
      size: size, wraps: false, margin: 3,
    ))
    let lines = field.outlines([.init(inset: -0.5, growth: .infinity, line: 6)])[0]
    for y in stride(from: -60.0, through: 60, by: 5) {
      for (toBorder, isInside) in [(1.0, true), (2.7, true), (3.3, false), (8, false)] {
        // Each neighbor brings its own half.
        #expect(lines[0]?.contains(CGPoint(x: 40 - toBorder, y: y)) == isInside)
        #expect(lines[1]?.contains(CGPoint(x: toBorder - 40, y: y)) == isInside)
      }
    }
  }

  @Test
  func `Overlapping shapes leave their open neighbor connected without a second link at the far border`() throws {
    let shape = try #require(FitShape(Self.dot(radius: 30)))
    let field = try #require(FitField(
      placements: [35.0, 67, 151].map { x in
        .init(shape: shape, center: CGPoint(x: x, y: 33), rotation: 0, scaleX: 1, scaleY: 1)
      },
      size: CGSize(width: 190, height: 110), wraps: false, margin: 3, samples: 190 * 110,
    ))
    let halves = FitLinks(field, amount: 1).halves(.init(
      link: .thread, amount: 1, width: 3, bend: 0, softness: 0.5, hangs: false,
    ))
    #expect(halves.count == 2)
    #expect(Set(halves.map(\.shape)) == [1, 2])
    for half in halves {
      #expect(abs(half.middle.y) < 1)
      #expect(abs(half.end.y) < 1)
    }
  }

  @Test
  func `Links run from edge to edge of neighbors, also across the end of the tile`() throws {
    let shape = try #require(FitShape(Self.dot(radius: 10)))
    let size = CGSize(width: 200, height: 200)
    // The second dot is closer around the left edge of the tile than through its middle.
    let centers = [CGPoint(x: 30, y: 100), CGPoint(x: 160, y: 100)]
    let field = try #require(FitField(
      placements: centers.map { .init(shape: shape, center: $0, rotation: 0, scaleX: 1, scaleY: 1) },
      size: size, wraps: true, margin: 3,
    ))
    let paths = FitLinks(field, amount: 0)
      .paths(.init(link: .thread, amount: 0, width: 4, bend: 0, softness: 0.5, hangs: false))
    let left = try #require(paths[0]), right = try #require(paths[1])
    // 50 points of open space on that side, half of it for each dot.
    for step in 1...24 {
      #expect(left.contains(CGPoint(x: -10 - step, y: 0)))
      #expect(right.contains(CGPoint(x: 10 + step, y: 0)))
    }
    #expect(!left.contains(CGPoint(x: -20, y: 2.5)))
    #expect(!left.contains(CGPoint(x: -37, y: 0)))
    // More links join the far sides too.
    let all = FitLinks(field, amount: 1).paths(.init(
      link: .thread, amount: 1, width: 4, bend: 0, softness: 0.5, hangs: false,
    ))
    #expect(all[0]?.contains(CGPoint(x: 30, y: 0)) == true)
  }

  @Test(arguments: PatternFit.Link.allCases)
  func `Links that meet on a shape leave no holes`(link: PatternFit.Link) throws {
    let shape = try #require(FitShape(Self.dot(radius: 3)))
    func paths(_ centers: [Double]) throws -> [CGPath?] {
      let field = try #require(FitField(
        placements: centers.map {
          .init(shape: shape, center: CGPoint(x: $0, y: 50), rotation: 0, scaleX: 1, scaleY: 1)
        },
        size: CGSize(width: 200, height: 100), wraps: false, margin: 3,
      ))
      return FitLinks(field, amount: 1).paths(.init(
        link: link, amount: 1, width: 12, bend: 0, softness: 0.5, hangs: false,
      ))
    }
    let left = try #require(paths([40, 100])[1]), right = try #require(paths([100, 160])[0])
    let both = try #require(paths([40, 100, 160])[1])
    for x in stride(from: -25.25, through: 25, by: 1) {
      for y in stride(from: -15.25, through: 15, by: 1) {
        let point = CGPoint(x: x, y: y)
        #expect(both.contains(point) == (left.contains(point) || right.contains(point)))
      }
    }
  }

  /// However each star in a row is turned, the links between them stay on one line.
  @Test(arguments: [0, 0.1, 0.2, 0.3] as [Double])
  func `Links between turned stars in a row line up`(turn: Double) throws {
    let shape = try #require(FitShape(Self.star(points: 9, radius: 14, notch: 7)))
    let field = try #require(FitField(
      placements: [50.0, 110].enumerated().map { index, x in
        .init(shape: shape, center: CGPoint(x: x, y: 50), rotation: turn * Double(index + 1), scaleX: 1, scaleY: 1)
      },
      size: CGSize(width: 160, height: 100), wraps: false, margin: 3,
    ))
    let halves = FitLinks(field, amount: 0).halves(.init(
      link: .thread, amount: 0, width: 3, bend: 0.4, softness: 0.5, hangs: false,
    ))
    #expect(halves.count == 2)
    for half in halves {
      #expect(abs(half.middle.y) < 0.6)
      #expect(abs(half.end.y) < 0.6)
    }
  }

  /// A joint is round and free of steps, so it narrows steadily from the shape to the middle.
  @Test(arguments: [0, 0.25, 0.5, 0.75, 1] as [Double])
  func `Melting links narrow steadily and widen with softness`(softness: Double) throws {
    let shape = try #require(FitShape(Self.dot(radius: 20)))
    let field = try #require(FitField(
      placements: [50.0, 130]
        .map { .init(shape: shape, center: CGPoint(x: $0, y: 50), rotation: 0, scaleX: 1, scaleY: 1) },
      size: CGSize(width: 180, height: 100), wraps: false, margin: 3,
    ))
    func widths(_ softness: Double) throws -> [Int] {
      let path = try #require(FitLinks(field, amount: 1).paths(.init(
        link: .melt, amount: 1, width: 5, bend: 0, softness: softness, hangs: false,
      ))[0])
      return (20..<40).map { x in
        (0..<400).count { path.contains(CGPoint(x: Double(x) + 0.5, y: Double($0) * 0.1 - 19.95)) }
      }
    }
    let sharp = try widths(0), widths = try widths(softness)
    #expect(widths.allSatisfy { $0 > 10 })
    for (wide, narrow) in zip(widths, widths.dropFirst()) { #expect(wide >= narrow - 1) }
    if softness > 0 { #expect(widths[2] > sharp[2]) }
  }

  @Test
  func `Links blend the colors of both shapes, and ink plates keep them apart`() async throws {
    let inks = [VectorGraphic.RGBA(red: 0.9, green: 0.3, blue: 0.1), .init(red: 0.1, green: 0.4, blue: 0.9)]
    var pattern = Pattern(
      symbols: inks.map { ink in
        .vector(collider: .shape(.circle(center: .zero, radius: 10)), graphic: Self.dot(radius: 10, ink: ink))
      },
      placement: .organic(minimumSpacing: 12, density: 1, scale: 1...1),
    )
    pattern.fit = .init(look: .connect, gap: 4, ink: .shapes, link: .melt)
    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 240, height: 240)), seed: .fixed(5),
    )
    let pieces = try #require(snapshot.renderModel.fit?.tiles[.base]).values.flatMap(\.pieces)
    var middles: [VectorGraphic.RGBA] = []
    for piece in pieces {
      guard case let .linearGradient(stops, _, _) = piece.blend else { continue }

      middles.append(stops[0].color)
      #expect(stops.last?.color.difference(to: piece.color) ?? 1 < 0.01)
    }
    #expect(middles.count > 3)
    // Both halves of a link meet in the same color.
    #expect(middles.allSatisfy { $0.difference(to: middles[0]) < 0.01 })
    #expect(await MainActor.run { VectorScene(snapshot, colorScheme: .light, isBlended: false)?.inks.count } == 2)
  }

  @Test
  func `Tiles follow a moved shape and disappear at zero`() async throws {
    let snapshot = try await Self.snapshot(fit: .init(gap: 4))
    let tiles = try #require(snapshot.renderModel.fit?.tiles[.base])
    let moved = snapshot.editingBasePlacements([0: .init(center: CGPoint(x: 9, y: 5), rotation: .zero)])
    #expect(moved.renderModel.fit?.tiles[.base]?[0]?.pieces.first?.path != tiles[0]?.pieces.first?.path)

    let none = try await Self.snapshot(fit: .init(amount: 0))
    #expect(none.renderModel.fit == nil)
  }

  @Test
  func `Refitting keeps every shape in place`() async throws {
    let snapshot = try await Self.snapshot(fit: .init(amount: 0.4, gap: 4))
    let wider = PatternFit(amount: 1, gap: 24)
    let refitted = try #require(snapshot.refitted(wider))
    #expect(refitted.renderModel.basePlacements.map(\.position) == snapshot.renderModel.basePlacements.map(\.position))
    #expect(refitted.renderModel.fit?.fit == wider)
    #expect(refitted.renderModel.fit?.tiles[.base]?[0]?.pieces.first?.path
      != snapshot.renderModel.fit?.tiles[.base]?[0]?.pieces.first?.path)

    let plain = try await Self.snapshot(fit: .init(amount: 0))
    #expect(plain.refitted(wider) == nil)
  }

  /// Tiles grow into the space that shapes leave, up to the cleared area and never into it.
  @Test
  @MainActor
  func `Tiles close around an area that was cleared`() async throws {
    let ink = VectorGraphic.RGBA(red: 1, green: 0, blue: 0)
    let snapshot = try await Self.snapshot(fit: .init(gap: 4, inks: [ink]))
    let area = CGRect(x: 80, y: 80, width: 80, height: 80)
    let composition = try TesseraComposition(
      snapshot: snapshot, size: CGSize(width: 240, height: 240),
      effect: .makeRoom(around: .roundedRect(area, cornerRadius: 0), reach: 40),
    )
    let image = try #require(ImageRenderer(content: TesseraCompositionView(composition)).cgImage)
    func share(of rect: CGRect) throws -> Double {
      let bitmap = try #require(CGContext(
        data: nil, width: 240, height: 240, bitsPerComponent: 8, bytesPerRow: 960,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
      ))
      bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 240, height: 240))
      let data = try #require(bitmap.data?.assumingMemoryBound(to: UInt8.self))
      var covered = 0, total = 0
      for y in Int(rect.minY)..<Int(rect.maxY) {
        for x in Int(rect.minX)..<Int(rect.maxX) {
          covered += data[y * 960 + x * 4 + 3] > 127 ? 1 : 0
          total += 1
        }
      }
      return Double(covered) / Double(total)
    }

    #expect(try share(of: area) == 0)
    // Just past the margin of 12 % of the reach and half the gap, only the gaps between tiles stay open.
    let rim = area.insetBy(dx: -9, dy: -9)
    #expect(try share(of: CGRect(x: rim.minX, y: rim.minY, width: 1, height: rim.height)) > 0.7)
    #expect(try share(of: CGRect(x: rim.minX, y: rim.minY, width: rim.width, height: 1)) > 0.7)
  }

  /// Only the part of a canvas that changed is measured again, so its tiles must match the ones of a whole canvas.
  @Test
  func `Tiles in a part of the canvas are the same as in all of it`() throws {
    let shape = try #require(FitShape(Self.dot(radius: 8)))
    let size = CGSize(width: 400, height: 300)
    let placements = (0..<120).map { index in
      let angle = Double(index) * 2.4, reach = Double(index).squareRoot() * 20
      return FitField.Placement(
        shape: shape, center: CGPoint(x: 200 + cos(angle) * reach, y: 150 + sin(angle) * reach), rotation: angle,
        scaleX: 0.8, scaleY: 0.8,
      )
    }
    let hole = CGRect(x: 120, y: 100, width: 60, height: 50)
    let opening = FitField.Opening(bounds: [hole]) { point in
      let x = abs(point.x - hole.midX) - hole.width / 2, y = abs(point.y - hole.midY) - hole.height / 2
      return hypot(max(0, x), max(0, y)) + min(0, max(x, y))
    }
    var area = FitArea(CGRect(origin: .zero, size: size))
    area.insert(hole.insetBy(dx: -50, dy: -50))
    func outlines(in area: FitArea?) throws -> [CGPath?] {
      let field = try #require(FitField(
        placements: placements, size: size, wraps: false, margin: 2, samples: 40000, opening: opening, in: area,
      ))
      return field.outlines([.init(inset: 2, growth: .infinity)])[0]
    }
    let whole = try outlines(in: nil), part = try outlines(in: area)
    var compared = 0
    for (index, placement) in placements.enumerated()
      where hole.insetBy(dx: -28, dy: -28).contains(placement.center) && !hole.contains(placement.center) {
      #expect(whole[index] == part[index])
      compared += 1
    }
    #expect(compared > 5)
    // Tiles stop half a gap before the opening.
    for (index, placement) in placements.enumerated() {
      guard let outline = whole[index] else { continue }

      for x in stride(from: hole.minX - 1.2, through: hole.maxX + 1.2, by: 3) {
        for y in stride(from: hole.minY - 1.2, through: hole.maxY + 1.2, by: 3) {
          #expect(!outline.contains(CGPoint(x: x - placement.center.x, y: y - placement.center.y)))
        }
      }
    }
  }

  private static func snapshot(fit: PatternFit, symmetry: LayerSymmetry = .none) async throws -> TesseraSnapshot {
    var pattern = Pattern(
      symbols: [.vector(collider: .shape(.circle(center: .zero, radius: 10)), graphic: dot(radius: 10))],
      placement: .organic(minimumSpacing: 4, density: 1, scale: 1...1),
    )
    pattern.symmetry = symmetry
    pattern.fit = fit
    return try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 240, height: 240)), seed: .fixed(5),
    )
  }

  private static func star(points: Int, radius: CGFloat, notch: CGFloat) -> VectorGraphic {
    let path = CGMutablePath()
    path.addLines(between: (0..<points * 2).map { index in
      let angle = Double(index) * .pi / Double(points), reach = index.isMultiple(of: 2) ? radius : notch
      return CGPoint(x: cos(angle) * reach, y: sin(angle) * reach)
    })
    path.closeSubpath()
    return VectorGraphic(size: CGSize(width: radius * 2, height: radius * 2), elements: [
      .shape(path: .init(cgPath: path), fill: .solid(.init(red: 0, green: 0, blue: 0))),
    ])
  }

  private static func dot(
    radius: CGFloat, ink: VectorGraphic.RGBA = .init(red: 0, green: 0, blue: 0),
  ) -> VectorGraphic {
    let area = CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
    return VectorGraphic(size: area.size, elements: [
      .shape(path: .ellipse(in: area), fill: .solid(ink)),
    ])
  }
}

private extension FitLinks {
  /// Each shape's halves together.
  func paths(_ style: Style) -> [CGPath?] {
    let halves = halves(style)
    return (0...(halves.map(\.shape).max() ?? 0)).map { shape in
      let path = CGMutablePath()
      for half in halves where half.shape == shape { path.addPath(half.path) }
      return path.isEmpty ? nil : path
    }
  }
}
