// By Dennis Müller

import CoreGraphics
import Foundation

/// A size-independent tessera pattern definition.
///
/// `Pattern` describes what can be placed (`symbols`) and how those symbols are placed (`placement`).
/// Concrete size is chosen later by `Tessera.mode(_:)`.
public struct Pattern: @unchecked Sendable {
  /// Symbols that may be placed by the engine.
  public var symbols: [Symbol]
  /// Placement strategy and options.
  public var placement: TesseraPlacement
  /// Mosaic definitions rendered natively as part of the pattern.
  public var mosaics: [Mosaic]
  /// Additional composable pattern layers rendered alongside the base layer.
  ///
  /// Layers can place independently (ideal for plaid, argyle, stripes + dots, Memphis) or pack
  /// around symbols placed by previous layers (`.avoidPreviousLayers`).
  public var additionalLayers: [PatternLayer]
  /// Offset applied to all generated symbols before wrapping.
  public var offset: CGSize

  /// Creates a pattern definition.
  ///
  /// Example:
  /// ```swift
  /// let pattern = Pattern(
  ///   symbols: [
  ///     Symbol(collider: .automatic(size: .init(width: 24, height: 24))) {
  ///       Image(systemName: "sparkle")
  ///     }
  ///   ],
  ///   placement: .organic(minimumSpacing: 8, density: 0.6)
  /// )
  /// ```
  public init(
    symbols: [Symbol],
    placement: TesseraPlacement = .organic(),
    mosaics: [Mosaic] = [],
    additionalLayers: [PatternLayer] = [],
    offset: CGSize = .zero,
  ) {
    self.symbols = symbols
    self.placement = placement
    self.mosaics = mosaics
    self.additionalLayers = additionalLayers
    self.offset = offset
  }

  /// Creates a multi-layer pattern from an ordered stack of `PatternLayer` values.
  ///
  /// Example:
  /// ```swift
  /// let pattern = Pattern(layers: [
  ///   PatternLayer(symbols: [hero], placement: .organic(density: 0.3)),
  ///   PatternLayer(symbols: [filler], placement: .organic(density: 0.85, fillStrategy: .dense), interaction:
  /// .avoidPreviousLayers),
  /// ])
  /// ```
  public init(
    layers: [PatternLayer],
    mosaics: [Mosaic] = [],
  ) {
    if let first = layers.first, first.opacity >= 1, first.zIndex == 0 {
      symbols = first.symbols
      placement = first.placement
      offset = first.offset
      additionalLayers = Array(layers.dropFirst())
    } else {
      symbols = []
      placement = .organic()
      offset = .zero
      additionalLayers = layers
    }
    self.mosaics = mosaics
  }

  /// Generates a random non-zero seed.
  public static func randomSeed() -> UInt64 {
    TesseraConfiguration.randomSeed()
  }

  var legacyConfiguration: TesseraConfiguration {
    let resolved = TesseraPlacementResolver.resolve(
      symbols: symbols,
      placement: placement,
    )
    return TesseraConfiguration(
      symbols: resolved.symbols,
      placement: resolved.placement,
      patternOffset: offset,
    )
  }

  var placementSeed: UInt64? {
    TesseraPlacementResolver.resolve(
      symbols: symbols,
      placement: placement,
    ).placementSeed
  }
}
