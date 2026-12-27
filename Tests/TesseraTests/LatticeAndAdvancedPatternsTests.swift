// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
@testable import TesseraCore
@testable import TesseraPlacementEngines
import Testing

@Suite("Lattice, Symmetry, Fields & Multi-Layer Patterns")
struct LatticeAndAdvancedPatternsTests {
  @Test func `all wallpaper symmetry groups generate expected orbit counts`() {
    let size = CGSize(width: 240, height: 240)
    let symbol = makeDescriptor(seed: 1)

    let expectedPerCell: [(WallpaperSymmetry, Int)] = [
      (.p1, 1),
      (.p2, 2),
      (.pm, 2),
      (.mirrorY, 2),
      (.pg, 2),
      (.glideY, 2),
      (.cm, 4),
      (.pmm, 4),
      (.pmg, 4),
      (.pgg, 4),
      (.cmm, 8),
      (.p4, 4),
      (.p4m, 8),
      (.p4g, 8),
      (.p3, 3),
      (.p3m1, 6),
      (.p31m, 6),
      (.p6, 6),
      (.p6m, 12),
    ]

    for (symmetry, orbitSize) in expectedPerCell {
      let placed = LatticeShapePlacementEngine.placeSymbolDescriptors(
        in: size,
        symbolDescriptors: [symbol],
        pinnedSymbolDescriptors: [],
        edgeBehavior: .seamlessWrapping,
        configuration: PlacementModel.Lattice(
          geometry: .square,
          sizing: .count(columns: 2, rows: 2),
          symmetry: symmetry,
          seed: 7,
        ),
      )
      #expect(placed.count == 4 * orbitSize, "Expected \(4 * orbitSize) for symmetry \(symmetry)")
    }
  }

  @Test func `lattice geometries produce deterministic non empty layouts`() {
    let size = CGSize(width: 300, height: 300)
    let symbols = [makeDescriptor(seed: 10), makeDescriptor(seed: 11)]

    let geometries: [LatticeGeometry] = [
      .square,
      .brick(shift: 0.5),
      .brick(shift: 1.0 / 3.0),
      .halfDrop(shift: 0.5),
      .diamond,
      .hexagonal,
      .triangular,
      .herringbone,
      .basketweave,
      .custom(basisU: CGVector(dx: 1, dy: 0), basisV: CGVector(dx: 0.5, dy: 0.866)),
    ]

    for geometry in geometries {
      let config = PlacementModel.Lattice(
        geometry: geometry,
        sizing: .count(columns: 4, rows: 4),
        seed: 99,
      )
      let first = LatticeShapePlacementEngine.placeSymbolDescriptors(
        in: size,
        symbolDescriptors: symbols,
        pinnedSymbolDescriptors: [],
        edgeBehavior: .seamlessWrapping,
        configuration: config,
      )
      let second = LatticeShapePlacementEngine.placeSymbolDescriptors(
        in: size,
        symbolDescriptors: symbols,
        pinnedSymbolDescriptors: [],
        edgeBehavior: .seamlessWrapping,
        configuration: config,
      )

      #expect(first.isEmpty == false)
      #expect(first.count == second.count)
      #expect(first.map(\.position) == second.map(\.position))
      #expect(first.map(\.rotationRadians) == second.map(\.rotationRadians))
    }
  }

  @Test func `reflected sites respect the reading direction of the current leaf`() async throws {
    let box = CollisionShape.rectangle(center: .zero, size: CGSize(width: 20, height: 20))
    let label = Symbol(collider: .shape(box)) { Text("UP") }.allowsMirroring(false)
    let mark = Symbol(collider: .shape(box)) { Image(systemName: "arrow.right") }
    let lattice = PlacementModel.Lattice(
      geometry: .square,
      sizing: .count(columns: 3, rows: 4),
      flip: .alternateColumns,
      symbolOrder: .rowMajor,
      seed: 11,
    )
    func render(_ glyph: Symbol) async throws -> TesseraSnapshot {
      try await TesseraRenderer(Pattern(symbols: [glyph, mark], placement: .lattice(lattice))).makeSnapshot(
        mode: .canvas(size: CGSize(width: 180, height: 240), edgeBehavior: .finite),
      )
    }

    let mirrored = try await render(label.allowsMirroring(true))
    let snapshot = try await render(label)
    let sites = mirrored.renderModel.basePlacements
    let final = snapshot.renderModel.basePlacements
    #expect(mirrored.fingerprint != snapshot.fingerprint)
    #expect(sites.map(\.position) == final.map(\.position))
    #expect(sites.map(\.rotationRadians) == final.map(\.rotationRadians))
    let word = try #require(sites.firstIndex { $0.renderSymbolId == label.id && $0.scaleX < 0 })
    let arrow = try #require(sites.firstIndex { $0.renderSymbolId == mark.id && $0.scaleX < 0 })
    #expect(final[word].scaleX == -sites[word].scaleX)
    #expect(final[arrow].scaleX == sites[arrow].scaleX)
    let changed = snapshot.arrangingBasePlacements(replacing: [word: mark.id, arrow: label.id], duplicating: [])
    #expect(changed.renderModel.basePlacements[word].scaleX == sites[word].scaleX)
    #expect(changed.renderModel.basePlacements[arrow].scaleX == -sites[arrow].scaleX)
  }

  @Test func `discrete quarter turns and alternate column flips work deterministically`() {
    let size = CGSize(width: 200, height: 200)
    let symbol = makeDescriptor(seed: 20)
    let config = PlacementModel.Lattice(
      geometry: .square,
      sizing: .count(columns: 4, rows: 4),
      rotation: .quarterTurns,
      flip: .alternateColumns,
      seed: 123,
    )

    let placed = LatticeShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: [symbol],
      pinnedSymbolDescriptors: [],
      edgeBehavior: .seamlessWrapping,
      configuration: config,
    )

    #expect(placed.count == 16)
    let allowedRadians = [0.0, .pi / 2, .pi, 3 * .pi / 2]
    for item in placed {
      let matchesQuarterTurn = allowedRadians.contains { abs($0 - item.rotationRadians) < 1e-6 }
      #expect(matchesQuarterTurn)
    }
    let flippedCount = placed.filter { $0.scaleX == -1 }.count
    #expect(flippedCount == 8)
  }

  @Test func `quadtree subdivision produces multi scale symbols`() {
    let size = CGSize(width: 256, height: 256)
    let symbol = makeDescriptor(seed: 30)
    let config = PlacementModel.Lattice(
      geometry: .square,
      sizing: .count(columns: 4, rows: 4),
      rotation: .quarterTurns,
      subdivision: .quadtree(probability: 0.5, maxDepth: 2, scaleSymbols: true),
      seed: 42,
    )

    let placed = LatticeShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: [symbol],
      pinnedSymbolDescriptors: [],
      edgeBehavior: .seamlessWrapping,
      configuration: config,
    )

    // With 50% split probability across 16 base cells, count strictly exceeds 16 and includes subdivided scales.
    #expect(placed.count > 16)
    let distinctScales = Set(placed.map { Double(($0.scale * 100).rounded()) / 100 })
    #expect(distinctScales.count >= 2)
  }

  @Test func `periodic matrix symbol order assigns exact 2 D pattern`() {
    let size = CGSize(width: 200, height: 200)
    let symA = makeDescriptor(seed: 40)
    let symB = makeDescriptor(seed: 41)
    let config = PlacementModel.Lattice(
      geometry: .square,
      sizing: .count(columns: 4, rows: 4),
      symbolOrder: .matrix([
        [0, 1],
        [1, 0],
      ]),
      seed: 1,
    )

    let placed = LatticeShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: [symA, symB],
      pinnedSymbolDescriptors: [],
      edgeBehavior: .finite,
      configuration: config,
    )

    #expect(placed.count == 16)
    let countA = placed.filter { $0.symbolId == symA.id }.count
    let countB = placed.filter { $0.symbolId == symB.id }.count
    #expect(countA == 8)
    #expect(countB == 8)
  }

  @Test func `seamless wave and noise fields wrap exactly across tile borders`() throws {
    let size = CGSize(width: 256, height: 256)
    let waveField = PlacementModel.SteeringField.wave(values: 0.2...1.8, frequencyX: 3, frequencyY: 2)
    let noiseField = PlacementModel.SteeringField.seamlessNoise(values: 0.3...1.5, frequency: 2.5, seed: 77, octaves: 3)

    let waveEval = try #require(ShapePlacementSteering.evaluator(for: waveField, canvasSize: size))
    let noiseEval = try #require(ShapePlacementSteering.evaluator(for: noiseField, canvasSize: size))

    for step in stride(from: CGFloat(0), through: 256, by: 32) {
      // Horizontal seam: x = 0 must equal x = width
      #expect(abs(waveEval.value(at: CGPoint(x: 0, y: step)) - waveEval.value(at: CGPoint(x: size.width, y: step))) <
        1e-6)
      #expect(abs(noiseEval.value(at: CGPoint(x: 0, y: step)) - noiseEval.value(at: CGPoint(x: size.width, y: step))) <
        1e-6)

      // Vertical seam: y = 0 must equal y = height
      #expect(abs(waveEval.value(at: CGPoint(x: step, y: 0)) - waveEval.value(at: CGPoint(x: step, y: size.height))) <
        1e-6)
      #expect(abs(noiseEval.value(at: CGPoint(x: step, y: 0)) - noiseEval.value(at: CGPoint(x: step, y: size.height))) <
        1e-6)
    }
  }

  @Test func `blue noise organic placement is deterministic and overlap free`() {
    let size = CGSize(width: 300, height: 300)
    let symbol = makeDescriptor(seed: 50, shape: .circle(center: .zero, radius: 10))
    let config = PlacementModel.Organic(
      seed: 808,
      minimumSpacing: 6,
      density: 0.75,
      baseScaleRange: 0.9...1.1,
      maximumSymbolCount: 200,
      fillStrategy: .blueNoise,
    )

    var genA = SeededGenerator(seed: config.seed)
    let placedA = OrganicShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: [symbol],
      pinnedSymbolDescriptors: [],
      edgeBehavior: .seamlessWrapping,
      configuration: config,
      randomGenerator: &genA,
    )
    var genB = SeededGenerator(seed: config.seed)
    let placedB = OrganicShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: [symbol],
      pinnedSymbolDescriptors: [],
      edgeBehavior: .seamlessWrapping,
      configuration: config,
      randomGenerator: &genB,
    )

    #expect(placedA.count > 20)
    #expect(placedA.map(\.position) == placedB.map(\.position))

    // Verify strict toroidal non-overlap after relaxation.
    let minCenterDist = CGFloat(20 * 0.9 + 6) - 0.5
    for i in 0..<placedA.count {
      for j in (i + 1)..<placedA.count {
        var dx = placedA[i].position.x - placedA[j].position.x
        var dy = placedA[i].position.y - placedA[j].position.y
        dx -= (dx / size.width).rounded() * size.width
        dy -= (dy / size.height).rounded() * size.height
        let required = (10 * placedA[i].scale + 10 * placedA[j].scale + 6) - 0.05
        #expect(hypot(dx, dy) >= min(required, minCenterDist))
      }
    }
  }

  @Test func `multi layer pattern avoids previous layer collisions and updates fingerprint`() async throws {
    let heroSymbol = Symbol(collider: .shape(.circle(center: .zero, radius: 24))) {
      Circle().fill(.blue).frame(width: 48, height: 48)
    }
    let fillerSymbol = Symbol(collider: .shape(.circle(center: .zero, radius: 8))) {
      Circle().fill(.orange).frame(width: 16, height: 16)
    }

    let patternAvoid = Pattern(layers: [
      PatternLayer(
        symbols: [heroSymbol],
        placement: .lattice(.hexagonal, columns: 3, rows: 3, seed: 10),
      ),
      PatternLayer(
        symbols: [fillerSymbol],
        placement: .organic(minimumSpacing: 4, density: 0.8, maximumCount: 150, fillStrategy: .dense),
        interaction: .avoidPreviousLayers,
      ),
    ])

    let patternIndependent = Pattern(layers: [
      PatternLayer(
        symbols: [heroSymbol],
        placement: .lattice(.hexagonal, columns: 3, rows: 3, seed: 10),
      ),
      PatternLayer(
        symbols: [fillerSymbol],
        placement: .organic(minimumSpacing: 4, density: 0.8, maximumCount: 150, fillStrategy: .dense),
        interaction: .independent,
      ),
    ])

    let size = CGSize(width: 300, height: 300)
    let snapAvoid = try await TesseraRenderer(patternAvoid).makeSnapshot(
      mode: .tile(size: size),
      seed: .fixed(55),
    )
    let snapIndependent = try await TesseraRenderer(patternIndependent).makeSnapshot(
      mode: .tile(size: size),
      seed: .fixed(55),
    )

    #expect(snapAvoid.fingerprint != snapIndependent.fingerprint)
    #expect(snapAvoid.renderModel.basePlacements.count == 18) // 3x3 hexagonal = 18 hero symbols
    #expect(snapAvoid.renderModel.additionalLayers.count == 1)

    let fillers = snapAvoid.renderModel.additionalLayers[0].placements
    #expect(fillers.isEmpty == false)

    // Verify no Layer 2 filler overlaps any Layer 1 hero symbol across toroidal tile borders.
    for hero in snapAvoid.renderModel.basePlacements {
      for filler in fillers {
        var dx = hero.position.x - filler.position.x
        var dy = hero.position.y - filler.position.y
        dx -= (dx / size.width).rounded() * size.width
        dy -= (dy / size.height).rounded() * size.height
        let minAllowed = 24 * hero.scale + 8 * filler.scale + 4 - 0.05
        #expect(hypot(dx, dy) >= minAllowed)
      }
    }
  }

  private func makeDescriptor(
    seed: UInt8,
    shape: CollisionShape = .rectangle(center: .zero, size: CGSize(width: 12, height: 12)),
  ) -> ShapePlacementEngine.PlacementSymbolDescriptor {
    ShapePlacementEngine.PlacementSymbolDescriptor(
      id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, seed)),
      weight: 1,
      allowedRotationRangeDegrees: 0...0,
      resolvedScaleRange: 1...1,
      collisionShape: shape,
    )
  }
}
