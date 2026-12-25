// By Dennis Müller

import CoreGraphics
import SwiftUI
import Tessera
@testable import TesseraCore
import Testing

struct SnapshotMetricsTests {
  @Test func `organic placement reports zero overlaps and positive coverage`() async throws {
    let symbolA = Symbol(collider: .shape(.circle(center: .zero, radius: 14))) {
      Circle().frame(width: 28, height: 28)
    }
    let symbolB = Symbol(collider: .shape(.circle(center: .zero, radius: 10))) {
      Circle().frame(width: 20, height: 20)
    }
    let pattern = Pattern(
      symbols: [symbolA, symbolB],
      placement: .organic(minimumSpacing: 10, density: 0.7, fillStrategy: .blueNoise, relaxationIterations: 2),
    )

    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 256, height: 256)),
      seed: .fixed(42),
    )
    let metrics = snapshot.layoutMetrics()

    #expect(metrics.placedCount > 10)
    #expect(metrics.overlappingPairCount == 0)
    #expect(metrics.overlappingPlacementFraction == 0)
    #expect(metrics.coverageFraction > 0.1)
    #expect(metrics.coverageFraction < 0.9)
    #expect(metrics.spacingUniformity > 0.5)
    #expect(metrics.countsBySymbolID[symbolA.id, default: 0] > 0)
    #expect(metrics.countsBySymbolID[symbolB.id, default: 0] > 0)
  }

  @Test func `edge-to-edge seamless grid tiles report zero overlap within default tolerance`() async throws {
    let tile = Symbol(collider: .shape(.rectangle(center: .zero, size: CGSize(width: 64, height: 64)))) {
      Rectangle().frame(width: 64, height: 64)
    }
    let pattern = Pattern(
      symbols: [tile],
      placement: .grid(columns: 4, rows: 4),
    )

    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 256, height: 256)),
      seed: .fixed(1),
    )
    let metrics = snapshot.layoutMetrics()

    #expect(metrics.placedCount == 16)
    #expect(metrics.overlappingPairCount == 0)
    #expect(metrics.coverageFraction > 0.9)
    #expect(metrics.spacingUniformity > 0.99)
  }

  @Test func `oversized lattice symbols report overlap pairs and severity`() async throws {
    let bigCircle = Symbol(collider: .shape(.circle(center: .zero, radius: 50))) {
      Circle().frame(width: 100, height: 100)
    }
    let pattern = Pattern(
      symbols: [bigCircle],
      placement: .lattice(.square, columns: 4, rows: 4),
    )

    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 256, height: 256)),
      seed: .fixed(1),
    )
    let metrics = snapshot.layoutMetrics()

    #expect(metrics.placedCount == 16)
    #expect(metrics.overlappingPairCount > 0)
    #expect(metrics.overlappingPlacementFraction == 1)
    #expect(metrics.maximumOverlapSeverity > 0.25)
  }

  @Test(arguments: WallpaperSymmetry.allCases)
  func `suggestedScale keeps symmetry copies non-overlapping`(symmetry: WallpaperSymmetry) async throws {
    let radius: CGFloat = 32
    let cellSize = CGSize(width: 128, height: 128)
    let spread = 0.28
    let scale = symmetry.suggestedScale(
      cellSize: cellSize,
      symbolBoundingRadius: radius,
      spread: spread,
      clearanceRatio: 0.15,
    )

    let circle = Symbol(collider: .shape(.circle(center: .zero, radius: radius))) {
      Circle().frame(width: radius * 2, height: radius * 2)
    }
    let pattern = Pattern(
      symbols: [circle],
      placement: .lattice(
        .square,
        columns: 2,
        rows: 2,
        symmetry: symmetry,
        symmetrySpread: spread,
        symmetryScale: scale,
      ),
    )

    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 256, height: 256)),
      seed: .fixed(7),
    )
    let metrics = snapshot.layoutMetrics()

    #expect(metrics.placedCount == 4 * symmetry.copyCount)
    #expect(metrics.overlappingPairCount == 0)
  }

  @Test func `suggestedScale returns minimum clamp when symmetry copies coincide`() {
    let scale = WallpaperSymmetry.mirrorX.suggestedScale(
      cellSize: CGSize(width: 128, height: 128),
      symbolBoundingRadius: 32,
      spread: 0,
    )
    #expect(scale == 0.1)
  }

  @Test func `mirrored off-center collider detects overlap on flipped side`() async throws {
    // Circle offset toward +x by 20 pt, radius 15 pt; mirrorX at spread 0.1 in a 100 pt cell places copies
    // at x = -10 (center +10) and x = +10 (mirrored center -10), overlapping across the mirror line.
    let offCenter = Symbol(collider: .shape(.circle(center: CGPoint(x: 20, y: 0), radius: 15))) {
      Circle().frame(width: 30, height: 30).offset(x: 20)
    }
    let pattern = Pattern(
      symbols: [offCenter],
      placement: .lattice(
        .square,
        columns: 1,
        rows: 1,
        symmetry: .mirrorX,
        symmetrySpread: 0.1,
        symmetryScale: 1,
      ),
    )

    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 100, height: 100)),
      seed: .fixed(1),
    )
    let metrics = snapshot.layoutMetrics()

    #expect(metrics.placedCount == 2)
    #expect(metrics.overlappingPairCount == 1)
  }

  @Test func `overlap tolerance compares exact penetration for tiny symbols`() async throws {
    // Two radius-1 circles separated by 1.5 pt penetrate by 0.5 pt: overlaps at tolerance 0.25, not at 1.0.
    let tiny = Symbol(collider: .shape(.circle(center: .zero, radius: 1))) {
      Circle().frame(width: 2, height: 2)
    }
    let pattern = Pattern(
      symbols: [tiny],
      placement: .lattice(
        .square,
        columns: 1,
        rows: 1,
        symmetry: .mirrorX,
        symmetrySpread: 0.0075,
        symmetryScale: 1,
      ),
    )

    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 100, height: 100)),
      seed: .fixed(1),
    )
    #expect(snapshot.layoutMetrics(overlapTolerance: 1.0).overlappingPairCount == 0)
    #expect(snapshot.layoutMetrics(overlapTolerance: 0.25).overlappingPairCount == 1)
  }

  @Test func `coincident placements do not report perfect spacing uniformity`() async throws {
    let dot = Symbol(collider: .shape(.circle(center: .zero, radius: 4))) {
      Circle().frame(width: 8, height: 8)
    }
    let pattern = Pattern(
      symbols: [dot],
      placement: .lattice(
        .square,
        columns: 2,
        rows: 2,
        symmetry: .mirrorX,
        symmetrySpread: 0,
        symmetryScale: 1,
      ),
    )

    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 200, height: 200)),
      seed: .fixed(1),
    )
    let metrics = snapshot.layoutMetrics()

    #expect(metrics.placedCount == 8)
    #expect(metrics.spacingUniformity == 0)
  }

  @Test func `subgrid clip bounds exclude clipped overflow from overlaps and coverage`() async throws {
    // Oversized 80x80 symbols placed inside two adjacent clipped 40x40 subgrids should neither overlap
    // nor cover more than the clipped 80x40 band (12.5%) of a 160x160 tile.
    let bigTile = Symbol(
      collider: .shape(.rectangle(center: .zero, size: CGSize(width: 80, height: 80))),
    ) {
      Rectangle().frame(width: 80, height: 80)
    }
    let pattern = Pattern(
      symbols: [],
      placement: .grid(
        columns: 4,
        rows: 4,
        subgrids: [
          .init(
            at: .init(row: 0, column: 0),
            spanning: .init(rows: 1, columns: 1),
            symbols: [bigTile],
            clipsToBounds: true,
          ),
          .init(
            at: .init(row: 0, column: 1),
            spanning: .init(rows: 1, columns: 1),
            symbols: [bigTile],
            clipsToBounds: true,
          ),
        ],
      ),
    )

    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 160, height: 160)),
      seed: .fixed(1),
    )
    let metrics = snapshot.layoutMetrics(coverageGridResolution: 32)

    #expect(metrics.placedCount == 2)
    #expect(metrics.overlappingPairCount == 0)
    #expect(metrics.coverageFraction > 0.10)
    #expect(metrics.coverageFraction < 0.15)
  }
}
