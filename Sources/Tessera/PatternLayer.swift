// By Dennis Müller

import CoreGraphics
import Foundation

/// Defines how a pattern layer interacts with symbols placed by earlier layers.
public enum PatternLayerInteraction: Hashable, Sendable {
  /// Renders and places independently of previous layers (ideal for stripes + dots, tartan, argyle, Memphis).
  case independent
  /// Treats symbols placed by earlier layers as fixed collision obstacles so this layer packs cleanly around them
  /// (ideal for hero illustrations on layer 1 + dense fillers on layer 2).
  case avoidPreviousLayers
}

/// One composable layer inside a multi-layer `Pattern`.
///
/// Each layer carries its own symbols, placement engine, z-order, opacity, and collision interaction mode,
/// making layered designs (plaid, argyle, hero-plus-filler, background grids + foreground scatter) effortless.
public struct PatternLayer: Identifiable, @unchecked Sendable {
  /// Stable identity for this layer.
  public var id: UUID
  /// Symbols placed by this layer.
  public var symbols: [Symbol]
  /// Placement strategy and options for this layer.
  public var placement: TesseraPlacement
  /// Offset applied to symbols in this layer before wrapping.
  public var offset: CGSize
  /// Layer-level opacity multiplier (`0...1`).
  public var opacity: Double
  /// Base z-index offset applied to symbols in this layer. Lower values draw behind higher values.
  public var zIndex: Double
  /// How this layer interacts with symbols placed by earlier layers.
  public var interaction: PatternLayerInteraction

  /// Creates a composable pattern layer.
  public init(
    id: UUID = UUID(),
    symbols: [Symbol],
    placement: TesseraPlacement = .organic(),
    offset: CGSize = .zero,
    opacity: Double = 1,
    zIndex: Double = 0,
    interaction: PatternLayerInteraction = .independent,
  ) {
    self.id = id
    self.symbols = symbols
    self.placement = placement
    self.offset = offset
    self.opacity = opacity.isFinite ? max(0, min(1, opacity)) : 1
    self.zIndex = zIndex.isFinite ? zIndex : 0
    self.interaction = interaction
  }
}
