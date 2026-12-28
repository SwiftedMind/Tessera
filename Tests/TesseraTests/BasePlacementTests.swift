// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
@testable import TesseraCore
@testable import TesseraPlacementEngines
import Testing

struct BasePlacementTests {
  private let size = CGSize(width: 128, height: 128)
  private let circle = CollisionShape.circle(center: .zero, radius: 8)

  @Test(arguments: [TesseraEdgeBehavior.finite, .seamlessWrapping])
  func `neighbor visits preserve order and count a shape once across cell and tile edges`(
    edges: TesseraEdgeBehavior,
  ) {
    var grid = MultiCellSpatialGrid(
      tileSize: size, preferredCellSize: 32, edgeBehavior: edges, expectedColliderCapacity: 3,
    )
    grid.insert(colliderIndex: 0, position: CGPoint(x: 125, y: 126), paddedRadius: 0)
    grid.insert(colliderIndex: 1, position: CGPoint(x: 1, y: 1), paddedRadius: 0)
    grid.insert(colliderIndex: 2, position: .zero, paddedRadius: 36)

    func neighbors(_ radius: CGFloat) -> [Int] {
      var found: [Int] = []
      grid.forEachNeighbor(around: .zero, radius: radius) { found.append($0) }
      return found
    }

    #expect(neighbors(5) == (edges == .finite ? [2, 1] : [2, 0, 1]))
    #expect(neighbors(128) == [2, 1, 0])
    #expect(neighbors(0) == [2, 1])
  }

  private func scatter(steering: PlacementModel.OrganicSteering = .none) -> TesseraPlacement {
    .organic(minimumSpacing: 2, density: 1, scale: 1...1, maximumCount: 22, steering: steering)
  }

  private func planner() -> MosaicPlacementPlanner {
    let symbol = TesseraSymbol(collisionShape: circle) { Circle() }
    return MosaicPlacementPlanner(inputs: .init(
      pattern: Pattern(symbols: [symbol], placement: scatter()),
      mode: .tile(size: size), resolvedSize: size, resolvedSeed: 17,
      region: .rectangle, regionRendering: .clipped, pinnedSymbols: [],
    ))
  }

  private func base(
    _ planner: MosaicPlacementPlanner,
    edges: TesseraEdgeBehavior = .seamlessWrapping,
    region: TesseraResolvedPolygonRegion? = nil,
    mask: (any PlacementMask)? = nil,
  ) -> (placements: [SnapshotPlacementDescriptor], diagnostics: SnapshotPerformanceDiagnostics.Layer) {
    let result = planner.placeBaseLayer(edgeBehavior: edges, resolvedRegion: region, baseAllowedMask: mask)
    return (result.placements, result.diagnostics)
  }

  @Test func `reusing scatter keeps the diagnostics and binds the latest artwork without retaining its predecessor`() {
    final class Ink {
      let color = Color.indigo
    }

    var planner = planner()
    let id = UUID()
    weak var previousInk: Ink?
    do {
      let ink = Ink()
      previousInk = ink
      planner.inputs.pattern.symbols = [TesseraSymbol(id: id, collisionShape: circle) { ink.color }]
    }
    let first = base(planner)
    #expect(first.diagnostics.placementCache == .miss)
    #expect(first.diagnostics.placement.pairChecks > 0)
    #expect(previousInk != nil)

    let replacement = TesseraSymbol(id: id, collisionShape: circle, blendMode: .multiply) { Color.red }
    planner.inputs.pattern.symbols = [replacement.allowsMirroring(false)]
    let second = base(planner)
    #expect(previousInk == nil)
    // Pressure can evict a valid entry between requests. Either path must yield the complete layer.
    #expect(second.diagnostics.placementCache != .bypassed)
    #expect(second.diagnostics.placement == first.diagnostics.placement)
    #expect(second.placements.map(\.position) == first.placements.map(\.position))
    #expect(second.placements.allSatisfy { !$0.allowsMirroring && $0.blendMode == .multiply })
    #expect(base(planner).placements == second.placements)
  }

  @Test func `changes to collisions, pins, seed, steering and reserved Fit spacing replan scatter`() {
    let original = planner()
    let initial = base(original).placements
    #expect(!initial.isEmpty)
    var edited = original
    edited.inputs.pattern.symbols[0].collisionShape = .rectangle(center: .zero, size: CGSize(width: 28, height: 20))
    #expect(base(edited).placements != initial)

    edited = original
    edited.inputs.pinnedSymbols = [TesseraPinnedSymbol(position: CGPoint(x: 24, y: 30),
                                                       collisionShape: .circle(center: .zero, radius: 30)) { Circle() }]
    let pinned = base(edited).placements
    #expect(pinned != initial)
    edited.inputs.pinnedSymbols[0].position = .absolute(CGPoint(x: 78, y: 32))
    #expect(base(edited).placements != pinned)

    edited = original
    edited.inputs.resolvedSeed += 1
    #expect(base(edited).placements != initial)
    edited = original
    edited.inputs.pattern.symmetry = LayerSymmetry(group: .mirrorX)
    #expect(base(edited).placements != initial)
    edited = original
    edited.inputs.pattern.placement = scatter(steering: .init(scaleMultiplier: .wave(values: 0.3...0.6)))
    #expect(base(edited).placements != initial)
    edited = original
    edited.inputs.pattern.fit = PatternFit(look: .paper, gap: 16)
    #expect(base(edited).placements != initial)
    #expect(base(original).placements == initial)
  }

  @Test func `an identical accent solve preserves the base's collision counters`() async throws {
    var planner = planner()
    let placement = planner.apply(seed: planner.inputs.resolvedSeed, to: scatter())
    planner.inputs.pattern.additionalLayers = [.init(symbols: planner.inputs.pattern.symbols, placement: placement)]
    let layers = try await planner.placeAdditionalLayers(
      edgeBehavior: .seamlessWrapping, resolvedRegion: nil, baseAllowedMask: nil,
      baseSymbols: planner.inputs.pattern.symbols, basePlacedDescriptors: [],
    )
    let counted = base(planner)
    #expect(counted.placements == layers.first?.placements)
    #expect(counted.diagnostics.placement.pairChecks > 0)
    #expect(base(planner).diagnostics.placement == counted.diagnostics.placement)
  }

  @Test func `editing a subgrid moves the clipping ink owned by its own shape`() async throws {
    let child = TesseraSymbol(collisionShape: circle) { Circle().frame(width: 16, height: 16) }
    let base = TesseraSymbol(collisionShape: circle) { Rectangle().frame(width: 16, height: 16) }
    let pattern = Pattern(
      symbols: [base],
      placement: .grid(columns: 2, rows: 2, subgrids: [
        .init(at: .init(row: 0, column: 0), spanning: .init(rows: 1, columns: 1), symbols: [child]),
      ]),
      additionalLayers: [
        .init(symbols: [base], placement: .grid(columns: 4, rows: 4), interaction: .clipToPreviousLayer()),
      ],
    )
    let center = CGPoint(x: 64, y: 64)
    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: size), seed: .fixed(17),
      adjustingPlacements: .base { snapshot in
        let placements = snapshot.renderModel.baseDrawing.placements
        guard let index = placements.firstIndex(where: { $0.renderSymbolId == child.id }) else { return snapshot }

        return snapshot.editingBasePlacements([index: .init(center: center, rotation: .zero)])
      },
    )
    let moved = snapshot.renderModel.baseDrawing.placements.first { $0.renderSymbolId == child.id }
    try #require(moved?.position == center)
    let mask = try #require(snapshot.renderModel.additionalLayers.first?.clipMaskPath)
    #expect(mask.contains(center))
  }

  @Test func `edited base shapes move scatter obstacles and clipping masks independently`() async throws {
    let shape = TesseraSymbol(collisionShape: circle) { Circle().frame(width: 16, height: 16) }
    let accent = PatternLayer(symbols: [TesseraSymbol(collisionShape: circle) { Circle() }], placement: scatter())
    func layer(_ interaction: PatternLayerInteraction, at center: CGPoint) async throws -> SnapshotPatternLayer {
      var pattern = Pattern(symbols: [shape], placement: .grid(columns: 1, rows: 1), additionalLayers: [accent])
      pattern.additionalLayers[0].interaction = interaction
      let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
        mode: .tile(size: size), seed: .fixed(17),
        adjustingPlacements: .base { $0.editingBasePlacements([0: .init(center: center, rotation: .zero)]) },
      )
      return try #require(snapshot.renderModel.additionalLayers.first)
    }

    let left = CGPoint(x: 32, y: 64), right = CGPoint(x: 96, y: 64)
    let first = try await layer(.avoidPreviousLayers, at: left)
    // Cover a known accepted accent. A stale solve would put it underneath the moved base.
    let covered = try #require(first.placements.first?.position)
    let moved = try await layer(.avoidPreviousLayers, at: covered)
    #expect(!moved.placements.isEmpty)
    #expect(!moved.placements.contains { $0.position == covered })
    let restored = try await layer(.avoidPreviousLayers, at: left)
    #expect(restored.placements == first.placements)

    let independent = try await layer(.independent, at: left)
    let original = try await layer(.clipToPreviousLayer(), at: left)
    let edited = try await layer(.clipToPreviousLayer(), at: right)
    #expect(original.placements == independent.placements)
    #expect(edited.placements == independent.placements)
    let before = try #require(original.clipMaskPath)
    let after = try #require(edited.clipMaskPath)
    #expect(before.contains(left) && !before.contains(right))
    #expect(after.contains(right) && !after.contains(left))
  }

  @Test func `changing a choice's collision points with the same radius updates obstacles for later layers`() {
    var planner = planner()
    let a = CGPoint(x: -12, y: -8), b = CGPoint(x: 12, y: -8)
    let left = CollisionShape.centeredPolygon(points: [a, b, CGPoint(x: -12, y: 8)])
    let right = CollisionShape.centeredPolygon(points: [a, b, CGPoint(x: 12, y: 8)])
    let child = TesseraSymbol(collisionShape: left) { EmptyView() }
    planner.inputs.pattern.symbols = [TesseraSymbol(choices: [child])]
    #expect(!base(planner).placements.isEmpty)

    planner.inputs.pattern.symbols[0].choices[0].collisionShape = right
    let changed = planner.placeBaseLayer(edgeBehavior: .seamlessWrapping, resolvedRegion: nil, baseAllowedMask: nil)
    #expect(changed.diagnostics.placementCache == .miss)
    #expect(!changed.rawPlacements.isEmpty)
    #expect(changed.rawPlacements.allSatisfy { $0.collisionShape == right })
  }

  @Test func `masks never read or replace a reusable unmasked layout`() {
    struct EmptyMask: PlacementMask {
      let filledFraction = 0.0
      func contains(_ point: CGPoint) -> Bool { false }
      func filledBounds() -> CGRect? { nil }
    }
    let planner = planner()
    let initial = base(planner).placements
    #expect(!initial.isEmpty)
    let masked = base(planner, mask: EmptyMask())
    #expect(masked.diagnostics.placementCache == .bypassed)
    #expect(masked.placements.isEmpty)
    #expect(base(planner).placements == initial)
  }

  @Test func `the canvas, wrap behavior and resolved polygon constrain each layout independently`() throws {
    var planner = planner()
    let wrapped = base(planner).placements
    let finite = base(planner, edges: .finite).placements
    #expect(finite != wrapped)

    let left = [CGPoint(x: 0, y: 0), CGPoint(x: 60, y: 0), CGPoint(x: 60, y: 128), CGPoint(x: 0, y: 128)]
    let right = left.map { CGPoint(x: $0.x + 68, y: $0.y) }
    for points in [left, right] {
      let polygon = TesseraCanvasRegion.polygon(points, mapping: .canvasCoordinates)
      let region = try #require(polygon.resolvedPolygon(in: size))
      let clipped = base(planner, edges: .finite, region: region).placements
      #expect(!clipped.isEmpty)
      #expect(clipped.allSatisfy { region.contains($0.position) })
    }

    planner.inputs.resolvedSize.width *= 2
    #expect(base(planner).placements != wrapped)
  }

  @Test func `nested luminance fields with matching sampled IDs use their actual pixels`() {
    // At 16 × 16 the field's ID samples every other pixel. Only the unsampled columns change.
    let dark = LuminanceField(width: 16, height: 16, normalizedSamples: Array(repeating: 0, count: 256))
    let stripes = LuminanceField(width: 16, height: 16,
                                 normalizedSamples: (0..<256).map { $0.isMultiple(of: 2) ? 0 : 255 })
    #expect(dark == stripes)
    var planner = planner()
    func opacity(_ image: LuminanceField) -> [Double] {
      let field = PlacementModel.SteeringField(values: 0.2...1, shape: .combined(
        .wave(frequencyX: 1, frequencyY: 1), .imageLuminance(image), .mix(0.75),
      ))
      planner.inputs.pattern.placement = scatter(steering: .init(opacityMultiplier: field))
      let output = base(planner)
      #expect(output.diagnostics.placementCache == .bypassed)
      return output.placements.map(\.opacity)
    }

    let first = opacity(dark)
    #expect(opacity(stripes) != first)
    #expect(opacity(dark) == first)

    let id = planner.inputs.pattern.symbols[0].id
    planner.inputs.pattern.placement = scatter(steering: .init(speciesWeightBias: [id: .imageLuminance(stripes)]))
    #expect(base(planner).diagnostics.placementCache == .bypassed)
  }

  @Test func `a cancelled solver never publishes a partial layer for the next request`() async {
    let planner = planner()
    let stopped = await Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return base(planner).placements.count
    }.value
    let finished = base(planner)
    #expect(finished.diagnostics.placementCache == .miss)
    #expect(finished.placements.count > stopped)
    #expect(base(planner).placements == finished.placements)
  }
}
