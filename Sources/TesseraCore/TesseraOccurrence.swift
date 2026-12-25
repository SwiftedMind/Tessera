// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI

/// One whole copy of a resolved symbol, before the output is cropped.
/// Coordinates and distances are in output points, independent of raster scale.
public struct TesseraOccurrence: Identifiable, Sendable {
  /// Stable within the source snapshot, including when the origin moves by a whole period.
  public struct ID: Hashable, Codable, Sendable {
    /// Back-to-front draw index in the source tile, including pins.
    public let placement: Int
    public let column: Int
    public let row: Int

    package init(placement: Int, column: Int, row: Int) {
      self.placement = placement
      self.column = column
      self.row = row
    }
  }

  public let id: ID
  public let symbolID: UUID
  /// Original position in tile points before framing or effects, including the layer offset.
  public let tilePosition: CGPoint
  public let isMirroredX: Bool
  public let isMirroredY: Bool
  public let opacity: Double
  public let center: CGPoint
  /// Measured view size after source and framing scale, before rotation.
  public let size: CGSize
  public let rotation: Angle
  /// Pinned symbols participate in spacing but ignore adjustments.
  public let isPinned: Bool
  /// Optional layer identifier (`nil` for the base layer) enabling multi-layer lifting & editing.
  public let layerID: UUID?
  /// Optional directional convex-hull footprint for tight SDF Make Room clearance.
  public let footprint: MotifFootprint?
  /// What a symbol that changes across placements was drawn with here, or `nil` when every copy looks the same.
  public let variant: SymbolPlacementContext?
  /// Fraction of a complete repeat occupied by axis-aligned symbol bounds, including overlaps.
  package let alignedCoverage: CGFloat

  package init(
    id: ID,
    symbolID: UUID,
    tilePosition: CGPoint,
    isMirroredX: Bool,
    isMirroredY: Bool,
    opacity: Double,
    center: CGPoint,
    size: CGSize,
    rotation: Angle,
    isPinned: Bool,
    layerID: UUID?,
    footprint: MotifFootprint?,
    variant: SymbolPlacementContext?,
    alignedCoverage: CGFloat,
  ) {
    self.id = id
    self.symbolID = symbolID
    self.tilePosition = tilePosition
    self.isMirroredX = isMirroredX
    self.isMirroredY = isMirroredY
    self.opacity = opacity
    self.center = center
    self.size = size
    self.rotation = rotation
    self.isPinned = isPinned
    self.layerID = layerID
    self.footprint = footprint
    self.variant = variant
    self.alignedCoverage = alignedCoverage
  }

  /// A transform about the motif's center, followed by translation in output space.
  public struct Adjustment: Sendable {
    public var translation: CGSize
    public var rotation: Angle
    /// Uniform multiplier in 0...1. Zero hides this copy.
    public var scale: CGFloat

    /// Multiplies the source opacity. Fade a copy without breaking a continuous grid.
    public var opacity: Double

    public init(translation: CGSize = .zero, rotation: Angle = .zero, scale: CGFloat = 1, opacity: Double = 1) {
      self.translation = translation
      self.rotation = rotation
      self.scale = scale
      self.opacity = opacity
    }
  }
}
