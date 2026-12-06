// By Dennis Müller

import CoreGraphics
import SwiftUI
import Tessera

/// Pattern factories for the new lattice, wallpaper symmetry, blue-noise, procedural field, and multi-layer demos.
enum LatticeDemoPatterns {
  static func wallpaperSymmetry(
    _ symmetry: WallpaperSymmetry,
    symbol: Symbol,
    spread: Double,
  ) -> Pattern {
    Pattern(
      symbols: [symbol],
      placement: .lattice(
        .square,
        columns: 4,
        rows: 4,
        symmetry: symmetry,
        symmetrySpread: spread,
        symmetryScale: symmetry == .none ? 1.2 : 0.85,
        seed: 42,
      ),
    )
  }

  static func latticeGeometry(_ geometry: LatticeGeometry, symbol: Symbol) -> Pattern {
    Pattern(
      symbols: [symbol],
      placement: .lattice(
        geometry,
        columns: 5,
        rows: 5,
        seed: 77,
      ),
    )
  }

  static func multiScaleTruchet(probability: Double, maxDepth: Int, seed: UInt64) -> Pattern {
    Pattern(
      symbols: [LatticeDemoSymbols.truchetTile],
      placement: .lattice(
        .square,
        columns: 4,
        rows: 4,
        rotation: .quarterTurns,
        subdivision: .quadtree(probability: probability, maxDepth: maxDepth, scaleSymbols: true),
        seed: seed,
      ),
    )
  }

  static var chevronWeave: Pattern {
    Pattern(
      symbols: [LatticeDemoSymbols.diagonalSlashTeal, LatticeDemoSymbols.diagonalSlashAmber],
      placement: .lattice(
        .square,
        columns: 8,
        rows: 8,
        flip: .alternateColumns,
        symbolOrder: .matrix([
          [0, 0],
          [1, 1],
        ]),
        seed: 12,
      ),
    )
  }

  static var twillMatrix: Pattern {
    Pattern(
      symbols: [
        LatticeDemoSymbols.matrixBlockPrimary,
        LatticeDemoSymbols.matrixBlockSecondary,
        LatticeDemoSymbols.matrixBlockAccent,
      ],
      placement: .lattice(
        .square,
        columns: 8,
        rows: 8,
        symbolOrder: .matrix([
          [0, 0, 1, 2],
          [2, 0, 0, 1],
          [1, 2, 0, 0],
          [0, 1, 2, 0],
        ]),
        seed: 19,
      ),
    )
  }

  static var houndstoothMatrix: Pattern {
    Pattern(
      symbols: [LatticeDemoSymbols.matrixBlockPrimary, LatticeDemoSymbols.matrixBlockSecondary],
      placement: .lattice(
        .square,
        columns: 8,
        rows: 8,
        rotation: .checkerboard(even: .degrees(0), odd: .degrees(45)),
        symbolOrder: .matrix([
          [0, 0, 1, 0],
          [0, 1, 1, 1],
          [1, 1, 0, 1],
          [1, 0, 0, 0],
        ]),
        seed: 23,
      ),
    )
  }

  static var blueNoiseOrganic: Pattern {
    Pattern(
      symbols: DemoSymbols.denseOrnamental,
      placement: .organic(
        TesseraPlacement.Organic(
          seed: 404,
          minimumSpacing: 5,
          density: 0.9,
          baseScaleRange: 0.85...1.08,
          maximumSymbolCount: 280,
          fillStrategy: .blueNoise,
          relaxationIterations: 3,
        ),
      ),
    )
  }

  static var multiLayerHeroAndFiller: Pattern {
    Pattern(layers: [
      PatternLayer(
        symbols: [LatticeDemoSymbols.heroMedallion],
        placement: .lattice(.hexagonal, columns: 3, rows: 3, seed: 101),
      ),
      PatternLayer(
        symbols: [LatticeDemoSymbols.fillerDot, LatticeDemoSymbols.fillerRing],
        placement: .organic(
          minimumSpacing: 5,
          density: 0.9,
          scale: 0.85...1.2,
          maximumCount: 260,
          fillStrategy: .dense,
        ),
        interaction: .avoidPreviousLayers,
      ),
    ])
  }

  static var multiLayerArgylePlaid: Pattern {
    Pattern(layers: [
      PatternLayer(
        symbols: [LatticeDemoSymbols.plaidDiamond],
        placement: .lattice(.diamond, columns: 4, rows: 4, seed: 301),
        opacity: 0.9,
      ),
      PatternLayer(
        symbols: [LatticeDemoSymbols.diagonalSlashTeal],
        placement: .lattice(
          .square,
          columns: 8,
          rows: 8,
          flip: .alternateColumns,
          seed: 302,
        ),
        opacity: 0.45,
      ),
      PatternLayer(
        symbols: [LatticeDemoSymbols.plaidAccentCross],
        placement: .lattice(.square, columns: 4, rows: 4, seed: 303),
        opacity: 0.95,
      ),
    ])
  }

  static var seamlessWaveOpArt: Pattern {
    Pattern(
      symbols: [LatticeDemoSymbols.waveDot],
      placement: .lattice(
        .square,
        columns: 10,
        rows: 10,
        seed: 501,
        steering: .init(
          scaleMultiplier: .wave(values: 0.28...1.15, frequencyX: 2, frequencyY: 1),
          opacityMultiplier: .wave(values: 0.35...1.0, frequencyX: 1, frequencyY: 2),
        ),
      ),
    )
  }

  static var seamlessNoiseFlowField: Pattern {
    Pattern(
      symbols: [LatticeDemoSymbols.flowArrow],
      placement: .lattice(
        .hexagonal,
        columns: 8,
        rows: 8,
        rotation: .alignToField(),
        seed: 601,
        steering: .init(
          scaleMultiplier: .seamlessNoise(values: 0.65...1.35, frequency: 2.2, seed: 42, octaves: 2),
          opacityMultiplier: .seamlessNoise(values: 0.45...1.0, frequency: 1.8, seed: 99, octaves: 2),
        ),
      ),
    )
  }
}
