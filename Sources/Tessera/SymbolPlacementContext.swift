// By Dennis Müller

import Foundation

/// Per-variant context passed to instance-aware symbols when rendering.
///
/// Use `SymbolPlacementContext` with `Symbol.init(..., variantCount:content:)` to vary a symbol's visual
/// appearance across cached variants—for example cycling palette colors, drawing a unique procedural seed per variant,
/// or morphing geometry along a steering field's `morphProgress` channel.
///
/// Tessera caches up to `variantCount` rendered variants per symbol: when a `morphProgress` steering field is active,
/// placements are quantized into evenly spaced morph buckets; otherwise placements cycle across `0..<variantCount`.
public struct SymbolPlacementContext: Hashable, Sendable {
  /// Zero-based variant index (`0..<variantCount`) for this cached symbol variant.
  public var variantIndex: Int
  /// Deterministic seed derived for this variant.
  public var seed: UInt64
  /// Quantized morph progress (`0...1`) evaluated from the active steering `morphProgress` field,
  /// or `nil` when no morph steering field is configured.
  public var morphProgress: Double?

  /// Creates a symbol placement context.
  public init(
    variantIndex: Int = 0,
    seed: UInt64 = 0,
    morphProgress: Double? = nil,
  ) {
    self.variantIndex = variantIndex
    self.seed = seed
    self.morphProgress = morphProgress
  }
}
