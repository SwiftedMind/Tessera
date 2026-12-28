// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
@testable import TesseraCore
@testable import TesseraPlacementEngines
import Testing

/// Reproducible micro-benchmarks for measuring placement performance and density.
@Suite("Placement Benchmarks")
struct PlacementBenchmarkTests {
  @Test func `benchmark organic workloads`() {
    let workloads: [(String, () -> (count: Int, areaFraction: Double))] = [
      ("Wallpaper + Pinned Logo (1080x1920, concave+rect+circle)", runWallpaperWithPinnedLogo),
      ("Dense Concave Polygons Tile (512x512, wrapping)", runDenseConcaveTile),
      ("Dense Circles+Rects Tile (512x512, wrapping)", runDenseMixedPrimitivesTile),
      ("Contained Heart Mosaic (600x600, concave mask)", runContainedHeartMosaic),
      ("Blue-Noise Relaxed Tile (512x512, wrapping)", runBlueNoiseTile),
      ("Hex Kaleidoscope p6m Lattice (10x10 = 2400 symbols)", runHexKaleidoscopeLattice),
      ("Steered Grid (40x40 = 1600 cells, radial steering)", runSteeredGrid),
    ]

    let clock = ContinuousClock()
    for (name, work) in workloads {
      let start = clock.now
      let result = work()
      let elapsed = start.duration(to: clock.now)
      let milliseconds = Double(elapsed.components.seconds) * 1000.0 +
        Double(elapsed.components.attoseconds) / 1e15
      let formattedTime = String(format: "%.2f", milliseconds)
      let formattedCoverage = String(format: "%.1f%%", result.areaFraction * 100)
      let placedCount = result.count
      print("[BENCH] \(name): \(formattedTime) ms | placed=\(placedCount) | coverage=\(formattedCoverage)")
      #expect(placedCount > 0)
    }
  }

  /// Run in isolation with TESSERA_COLLISION_BENCHMARK=1. Use the same build configuration and compare medians.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TESSERA_COLLISION_BENCHMARK"] == "1"))
  func `Benchmark Scatter with six convex cutouts`() {
    let profiles = [(6, 56.0, 62.0), (14, 71, 33), (13, 38, 19), (14, 17, 8), (9, 33, 30), (11, 31, 33)]
    let symbols = profiles.enumerated().map { index, profile in
      let (count, width, height) = profile
      let points = (0..<count).map { vertex in
        let angle = Double(vertex) * 2 * .pi / Double(count)
        return CGPoint(x: cos(angle) * width / 2, y: sin(angle) * height / 2)
      }
      return makeSymbol(idSeed: UInt8(index + 1), weight: index < 3 ? 2 : 1, shape: .centeredPolygon(points: points))
    }
    let config = PlacementModel.Organic(
      seed: 319, minimumSpacing: 5.2, density: 0.87, maximumSymbolCount: 2500, fillStrategy: .dense,
    )
    for run in 1...5 {
      var generator = SeededGenerator(seed: config.seed)
      let diagnostics = ShapePlacementCollision.Diagnostics()
      let start = ContinuousClock.now
      let placed = OrganicShapePlacementEngine.placeSymbolDescriptors(
        in: CGSize(width: 768, height: 768), symbolDescriptors: symbols, pinnedSymbolDescriptors: [],
        edgeBehavior: .seamlessWrapping, configuration: config, randomGenerator: &generator, diagnostics: diagnostics,
      )
      let elapsed = start.duration(to: .now)
      #expect(!placed.isEmpty)
      #expect(diagnostics.polygonChecks > 0)
      print("[BENCH] Scatter", run, elapsed, "placed", placed.count, "polygon checks", diagnostics.polygonChecks)
    }
  }

  private func runWallpaperWithPinnedLogo() -> (count: Int, areaFraction: Double) {
    let size = CGSize(width: 1080, height: 1920)
    let symbols = [
      makeSymbol(idSeed: 1, weight: 1, shape: .centeredPolygon(points: starPoints(outerRadius: 16, innerRadius: 7))),
      makeSymbol(idSeed: 2, weight: 1.5, shape: .rectangle(center: .zero, size: CGSize(width: 24, height: 14))),
      makeSymbol(idSeed: 3, weight: 2, shape: .circle(center: .zero, radius: 10)),
    ]
    let pinned = [
      ShapePlacementEngine.PinnedSymbolDescriptor(
        id: deterministicUUID(100),
        position: CGPoint(x: 540, y: 960),
        rotationRadians: 0,
        scale: 1,
        collisionShape: .rectangle(center: .zero, size: CGSize(width: 420, height: 180)),
      ),
    ]
    let config = PlacementModel.Organic(
      seed: 42,
      minimumSpacing: 8,
      density: 0.75,
      baseScaleRange: 0.8...1.2,
      maximumSymbolCount: 900,
      fillStrategy: .rejection,
    )
    var generator = SeededGenerator(seed: config.seed)
    let placed = OrganicShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: symbols,
      pinnedSymbolDescriptors: pinned,
      edgeBehavior: .seamlessWrapping,
      configuration: config,
      randomGenerator: &generator,
    )
    return (placed.count, coverage(of: placed, in: size))
  }

  private func runDenseConcaveTile() -> (count: Int, areaFraction: Double) {
    let size = CGSize(width: 512, height: 512)
    let symbols = [
      makeSymbol(idSeed: 10, weight: 1, shape: .centeredPolygon(points: starPoints(outerRadius: 28, innerRadius: 12))),
      makeSymbol(idSeed: 11, weight: 1.5, shape: .centeredPolygon(points: heartPoints(scale: 22))),
      makeSymbol(idSeed: 12, weight: 2, shape: .centeredPolygon(points: starPoints(outerRadius: 14, innerRadius: 6))),
      makeSymbol(idSeed: 13, weight: 2.5, shape: .circle(center: .zero, radius: 8)),
    ]
    let config = PlacementModel.Organic(
      seed: 101,
      minimumSpacing: 4,
      density: 0.85,
      baseScaleRange: 0.7...1.25,
      maximumSymbolCount: 450,
      fillStrategy: .dense,
    )
    var generator = SeededGenerator(seed: config.seed)
    let placed = OrganicShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: symbols,
      pinnedSymbolDescriptors: [],
      edgeBehavior: .seamlessWrapping,
      configuration: config,
      randomGenerator: &generator,
    )
    return (placed.count, coverage(of: placed, in: size))
  }

  private func runDenseMixedPrimitivesTile() -> (count: Int, areaFraction: Double) {
    let size = CGSize(width: 512, height: 512)
    let symbols = [
      makeSymbol(idSeed: 20, weight: 1, shape: .rectangle(center: .zero, size: CGSize(width: 34, height: 18))),
      makeSymbol(idSeed: 21, weight: 1.5, shape: .circle(center: .zero, radius: 14)),
      makeSymbol(idSeed: 22, weight: 2, shape: .rectangle(center: .zero, size: CGSize(width: 14, height: 14))),
      makeSymbol(idSeed: 23, weight: 2.5, shape: .circle(center: .zero, radius: 6)),
    ]
    let config = PlacementModel.Organic(
      seed: 202,
      minimumSpacing: 3,
      density: 0.9,
      baseScaleRange: 0.75...1.2,
      maximumSymbolCount: 600,
      fillStrategy: .dense,
    )
    var generator = SeededGenerator(seed: config.seed)
    let placed = OrganicShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: symbols,
      pinnedSymbolDescriptors: [],
      edgeBehavior: .seamlessWrapping,
      configuration: config,
      randomGenerator: &generator,
    )
    return (placed.count, coverage(of: placed, in: size))
  }

  private func runContainedHeartMosaic() -> (count: Int, areaFraction: Double) {
    let size = CGSize(width: 600, height: 600)
    let maskSymbol = Symbol(collider: .shape(.centeredPolygon(points: heartPoints(scale: 200)))) {
      EmptyView()
    }
    let mask = MosaicShapeMask(
      mosaicMask: MosaicMask(symbol: maskSymbol, position: .centered()),
      canvasSize: size,
    )
    let symbols = [
      makeSymbol(idSeed: 30, weight: 1, shape: .rectangle(center: .zero, size: CGSize(width: 14, height: 10))),
      makeSymbol(idSeed: 31, weight: 1.5, shape: .circle(center: .zero, radius: 6)),
    ]
    let config = PlacementModel.Organic(
      seed: 303,
      minimumSpacing: 3,
      density: 0.85,
      baseScaleRange: 0.8...1.2,
      maximumSymbolCount: 1200,
      fillStrategy: .rejection,
    )
    var generator = SeededGenerator(seed: config.seed)
    let placed = OrganicShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: symbols,
      pinnedSymbolDescriptors: [],
      edgeBehavior: .finite,
      configuration: config,
      alphaMask: mask,
      maskConstraintMode: .sampledCollisionGeometry,
      randomGenerator: &generator,
    )
    return (placed.count, coverage(of: placed, in: size) / max(mask.filledFraction, 0.001))
  }

  private func runBlueNoiseTile() -> (count: Int, areaFraction: Double) {
    let size = CGSize(width: 512, height: 512)
    let symbols = [
      makeSymbol(idSeed: 50, weight: 1, shape: .circle(center: .zero, radius: 12)),
      makeSymbol(idSeed: 51, weight: 1.5, shape: .rectangle(center: .zero, size: CGSize(width: 18, height: 12))),
    ]
    let config = PlacementModel.Organic(
      seed: 505,
      minimumSpacing: 6,
      density: 0.85,
      baseScaleRange: 0.85...1.15,
      maximumSymbolCount: 400,
      fillStrategy: .blueNoise,
    )
    var generator = SeededGenerator(seed: config.seed)
    let placed = OrganicShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: symbols,
      pinnedSymbolDescriptors: [],
      edgeBehavior: .seamlessWrapping,
      configuration: config,
      randomGenerator: &generator,
    )
    return (placed.count, coverage(of: placed, in: size))
  }

  private func runHexKaleidoscopeLattice() -> (count: Int, areaFraction: Double) {
    let size = CGSize(width: 1000, height: 1000)
    let symbols = [
      makeSymbol(idSeed: 60, weight: 1, shape: .centeredPolygon(points: starPoints(outerRadius: 10, innerRadius: 5))),
    ]
    let config = PlacementModel.Lattice(
      geometry: .hexagonal,
      sizing: .count(columns: 10, rows: 10),
      symmetry: .hexKaleidoscope6,
      rotation: .alignToField(),
      seed: 606,
      steering: PlacementModel.LatticeSteering(
        scaleMultiplier: .seamlessNoise(values: 0.6...1.3, frequency: 2, seed: 9),
        opacityMultiplier: .wave(values: 0.4...1.0, frequencyX: 2, frequencyY: 2),
      ),
    )
    let placed = LatticeShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: symbols,
      pinnedSymbolDescriptors: [],
      edgeBehavior: .seamlessWrapping,
      configuration: config,
    )
    return (placed.count, coverage(of: placed, in: size))
  }

  private func runSteeredGrid() -> (count: Int, areaFraction: Double) {
    let size = CGSize(width: 1000, height: 1000)
    let symbols = [
      makeSymbol(idSeed: 40, weight: 1, shape: .centeredPolygon(points: starPoints(outerRadius: 10, innerRadius: 5))),
      makeSymbol(idSeed: 41, weight: 1, shape: .rectangle(center: .zero, size: CGSize(width: 16, height: 10))),
    ]
    let config = PlacementModel.Grid(
      sizing: .count(columns: 40, rows: 40),
      offsetStrategy: .rowShift(fraction: 0.5),
      symbolOrder: .diagonal,
      seed: 404,
      steering: PlacementModel.GridSteering(
        scaleMultiplier: .radial(values: 0.5...1.4, center: .center),
        rotationMultiplier: .radial(values: 0.5...1.5, center: .center),
        rotationOffsetDegrees: .radial(values: -90...90, center: .center),
      ),
    )
    let placed = GridShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: symbols,
      pinnedSymbolDescriptors: [],
      edgeBehavior: .seamlessWrapping,
      configuration: config,
    )
    return (placed.count, coverage(of: placed, in: size))
  }

  private func makeSymbol(
    idSeed: UInt8,
    weight: Double,
    shape: CollisionShape,
  ) -> ShapePlacementEngine.PlacementSymbolDescriptor {
    ShapePlacementEngine.PlacementSymbolDescriptor(
      id: deterministicUUID(idSeed),
      weight: weight,
      allowedRotationRangeDegrees: 0...360,
      resolvedScaleRange: 0.75...1.25,
      collisionShape: shape,
    )
  }

  private func deterministicUUID(_ value: UInt8) -> UUID {
    UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, value))
  }

  private func starPoints(outerRadius: CGFloat, innerRadius: CGFloat, points: Int = 5) -> [CGPoint] {
    (0..<(points * 2)).map { index in
      let radius = index.isMultiple(of: 2) ? outerRadius : innerRadius
      let angle = CGFloat(index) * .pi / CGFloat(points) - .pi / 2
      return CGPoint(x: cos(angle) * radius, y: sin(angle) * radius)
    }
  }

  private func heartPoints(scale: CGFloat) -> [CGPoint] {
    [
      CGPoint(x: 0, y: -0.48 * scale),
      CGPoint(x: 0.42 * scale, y: -0.9 * scale),
      CGPoint(x: 0.95 * scale, y: -0.58 * scale),
      CGPoint(x: 0.98 * scale, y: 0.02 * scale),
      CGPoint(x: 0.58 * scale, y: 0.48 * scale),
      CGPoint(x: 0, y: 1.0 * scale),
      CGPoint(x: -0.58 * scale, y: 0.48 * scale),
      CGPoint(x: -0.98 * scale, y: 0.02 * scale),
      CGPoint(x: -0.95 * scale, y: -0.58 * scale),
      CGPoint(x: -0.42 * scale, y: -0.9 * scale),
    ]
  }

  private func coverage(of placed: [ShapePlacementEngine.PlacedSymbolDescriptor], in size: CGSize) -> Double {
    let totalArea = Double(size.width * size.height)
    guard totalArea > 0 else { return 0 }

    var covered = 0.0
    for item in placed {
      let scaleSq = Double(item.scale * item.scale)
      switch item.collisionShape {
      case let .circle(_, r):
        covered += Double.pi * Double(r * r) * scaleSq
      case let .rectangle(_, s):
        covered += Double(abs(s.width * s.height)) * scaleSq
      default:
        let polygons = CollisionMath.polygons(for: item.collisionShape)
        let polyArea = polygons.reduce(0.0) { acc, poly in
          var sum = 0.0
          for i in poly.points.indices {
            let a = poly.points[i]
            let b = poly.points[(i + 1) % poly.points.count]
            sum += Double(a.x * b.y - b.x * a.y)
          }
          return acc + abs(sum) * 0.5
        }
        covered += polyArea * scaleSq
      }
    }
    return covered / totalArea
  }
}
