// By Dennis Müller

import CoreGraphics
import Foundation

/// Defines how a pattern layer interacts with symbols placed by earlier layers.
public enum PatternLayerInteraction: Hashable, Sendable {
  /// Renders and places independently of previous layers (ideal for stripes + dots, tartan, argyle, Memphis).
  case independent
  /// Treats symbols placed by earlier layers as fixed collision obstacles so this layer packs cleanly around them.
  case avoidPreviousLayers
  /// Places symbols at matching local anchor/opening sites published by earlier layers, inheriting upstream transforms.
  case attachToAnchors(role: String? = nil)
  /// Clips this layer's rendered pattern inside the combined silhouettes of the immediately preceding layer (or
  /// specific layer).
  case clipToPreviousLayer(layerID: UUID? = nil)
}

/// One composable layer inside a multi-layer `Pattern`.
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
  /// Compositing blend mode applied when drawing this layer over earlier layers.
  public var blendMode: TesseraBlendMode
  /// How this layer interacts with symbols placed by earlier layers.
  public var interaction: PatternLayerInteraction
  /// Optional layer-level crystallographic wallpaper symmetry applied to this layer.
  public var symmetry: LayerSymmetry

  /// Creates a composable pattern layer.
  public init(
    id: UUID = UUID(),
    symbols: [Symbol],
    placement: TesseraPlacement = .organic(),
    offset: CGSize = .zero,
    opacity: Double = 1,
    zIndex: Double = 0,
    blendMode: TesseraBlendMode = .normal,
    interaction: PatternLayerInteraction = .independent,
    symmetry: LayerSymmetry = .none,
  ) {
    self.id = id
    self.symbols = symbols
    self.placement = placement
    self.offset = offset
    self.opacity = opacity.isFinite ? max(0, min(1, opacity)) : 1
    self.zIndex = zIndex.isFinite ? zIndex : 0
    self.blendMode = blendMode
    self.interaction = interaction
    self.symmetry = symmetry
  }
}
