// By Dennis Müller

import CoreGraphics
import Foundation

/// A size-independent tessera pattern definition.
///
/// `Pattern` describes what can be placed (`symbols` / `layers`) and how those symbols are placed (`placement`).
/// Concrete size is chosen later by `Tessera.mode(_:)`.
public struct Pattern: @unchecked Sendable {
  /// Symbols that may be placed by the base layer.
  public var symbols: [Symbol]
  /// Placement strategy and options for the base layer.
  public var placement: TesseraPlacement
  /// Mosaic definitions rendered natively as part of the pattern.
  public var mosaics: [Mosaic]
  /// Additional composable pattern layers rendered alongside the base layer.
  public var additionalLayers: [PatternLayer]
  /// Offset applied to all generated base-layer symbols before wrapping.
  public var offset: CGSize
  /// Blend mode applied to the base layer.
  public var blendMode: TesseraBlendMode
  /// Optional layer-level crystallographic wallpaper symmetry applied to the base layer.
  public var symmetry: LayerSymmetry
  /// Grows the space around the shapes of every layer into tiles.
  public var fit: PatternFit?

  /// Creates a pattern definition.
  public init(
    symbols: [Symbol],
    placement: TesseraPlacement = .organic(),
    mosaics: [Mosaic] = [],
    additionalLayers: [PatternLayer] = [],
    offset: CGSize = .zero,
    blendMode: TesseraBlendMode = .normal,
    symmetry: LayerSymmetry = .none,
    fit: PatternFit? = nil,
  ) {
    self.symbols = symbols
    self.placement = placement
    self.mosaics = mosaics
    self.additionalLayers = additionalLayers
    self.offset = offset
    self.blendMode = blendMode
    self.symmetry = symmetry
    self.fit = fit
  }

  /// Creates a multi-layer pattern from an ordered stack of `PatternLayer` values.
  public init(
    layers: [PatternLayer],
    mosaics: [Mosaic] = [],
    fit: PatternFit? = nil,
  ) {
    if let first = layers.first, first.opacity >= 1, first.zIndex == 0, first.interaction == .independent {
      symbols = first.symbols
      placement = first.placement
      offset = first.offset
      blendMode = first.blendMode
      symmetry = first.symmetry
      additionalLayers = Array(layers.dropFirst())
    } else {
      symbols = []
      placement = .organic()
      offset = .zero
      blendMode = .normal
      symmetry = .none
      additionalLayers = layers
    }
    self.mosaics = mosaics
    self.fit = fit
  }

  /// Generates a random non-zero seed.
  public static func randomSeed() -> UInt64 {
    UInt64.random(in: 1...UInt64.max)
  }

  var placementSeed: UInt64? {
    TesseraPlacementResolver.resolve(
      symbols: symbols,
      placement: placement,
    ).placementSeed
  }
}

/// Layer-level crystallographic wallpaper symmetry configuration.
///
/// Applies true fundamental-domain symmetry to any layer (organic, grid, lattice, or path)
/// with metric-accurate rotations and cross-copy collision checking.
public struct LayerSymmetry: Hashable, Sendable {
  /// The crystallographic symmetry group to apply.
  public var group: WallpaperSymmetry
  /// Number of repeating fundamental unit cells across the tile horizontally.
  public var columns: Int
  /// Number of repeating fundamental unit cells across the tile vertically.
  public var rows: Int

  /// Disables layer-level symmetry.
  public static let none = Self(group: .none, columns: 1, rows: 1)

  public init(group: WallpaperSymmetry, columns: Int = 2, rows: Int = 2) {
    self.group = group
    self.columns = max(1, columns)
    self.rows = max(1, rows)
  }

  /// Whether crystallographic symmetry replication is active.
  public var isEnabled: Bool {
    group != .none
  }
}
