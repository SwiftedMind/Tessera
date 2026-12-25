// By Dennis Müller

import CoreGraphics
import Foundation

/// Per-instance context passed to instance-aware and parametric vector symbols when rendering.
public struct SymbolPlacementContext: Hashable, Sendable {
  /// Zero-based variant index (`0..<variantCount`) for cached SwiftUI symbol variants,
  /// or the exact occurrence index for continuous vector symbols.
  public var variantIndex: Int
  /// Deterministic seed derived for this placement/variant.
  public var seed: UInt64
  /// Evaluated morph progress (`0...1`) from the active `morphProgress` steering field, or `nil`.
  public var morphProgress: Double?
  /// Evaluated color tide progress (`0...1`) from the active `colorProgress` steering field, or `nil`.
  /// Decoupled from `morphProgress` so geometry morphs and palette sweeps can run simultaneously.
  public var colorProgress: Double?
  /// Normalized periodic animation phase (`0..<1`) when rendering a kinetic loop.
  public var time: Double
  /// Normalized tile position (`0...1` along each axis) for continuous spatial variation.
  public var normalizedPosition: CGPoint

  /// Creates a symbol placement context.
  public init(
    variantIndex: Int = 0,
    seed: UInt64 = 0,
    morphProgress: Double? = nil,
    colorProgress: Double? = nil,
    time: Double = 0,
    normalizedPosition: CGPoint = CGPoint(x: 0.5, y: 0.5),
  ) {
    self.variantIndex = variantIndex
    self.seed = seed
    self.morphProgress = morphProgress
    self.colorProgress = colorProgress
    self.time = time
    self.normalizedPosition = normalizedPosition
  }
}
