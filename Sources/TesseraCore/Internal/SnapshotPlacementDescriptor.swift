// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI

/// Render-ready placement entry used by snapshot views.
package struct SnapshotPlacementDescriptor: Hashable {
  package var symbolId: UUID
  package var renderSymbolId: UUID
  package var zIndex: Double
  package var sourceOrder: Int
  package var position: CGPoint
  package var rotationRadians: Double
  package var scale: CGFloat
  // Keep the site's signs. Replacing a label with ordinary artwork at
  // this site must restore the reflection without placing the pattern again.
  private let siteScaleX: CGFloat
  private let siteScaleY: CGFloat
  package var allowsMirroring: Bool
  package var scaleX: CGFloat { allowsMirroring ? siteScaleX : abs(siteScaleX) }
  package var scaleY: CGFloat { allowsMirroring ? siteScaleY : abs(siteScaleY) }
  package var opacity: Double
  package var clipRect: CGRect?
  package var symmetryCopy: SymmetryCopy?
  package var tint: Color.Resolved?
  /// Zero-based occurrence index among placements sharing `renderSymbolId` in this layer. A star layout uses the
  /// number of the spot instead, which stays with it while the layout moves.
  package var occurrenceIndex: Int
  /// Colors the tile behind the shape in place of `occurrenceIndex`.
  package var tileNumber: Int?
  package var isGridCell: Bool
  /// Deterministic per-placement seed derived from the layer seed and placement sequence.
  package var instanceSeed: UInt64
  /// Evaluated morph progress (`0...1`) when a morph steering field is active, or `0.5` otherwise.
  package var morphProgress: Double
  /// Whether an explicit morph steering field produced `morphProgress`.
  package var hasMorphField: Bool
  /// Evaluated color tide progress (`0...1`) when a `colorProgress` steering field is active.
  package var colorProgress: Double
  /// Whether an explicit color steering field produced `colorProgress`.
  package var hasColorField: Bool
  /// Optional per-placement blend mode inherited from the resolved leaf symbol.
  package var blendMode: TesseraBlendMode
  /// Normalized periodic animation phase (`0..<1`) when evaluated for a kinetic frame.
  package var animationTime: Double
  /// The shape next to this one in time, whose tile color blends into this one's while the spot changes its shape.
  package var neighborInTime: NeighborInTime?

  package struct NeighborInTime: Hashable {
    package var symbolId: UUID
    package var sourceOrder: Int
    package var occurrenceIndex: Int
    package var tint: Color.Resolved?
    package var share: Double

    package init(
      symbolId: UUID,
      sourceOrder: Int,
      occurrenceIndex: Int,
      tint: Color.Resolved?,
      share: Double,
    ) {
      self.symbolId = symbolId
      self.sourceOrder = sourceOrder
      self.occurrenceIndex = occurrenceIndex
      self.tint = tint
      self.share = share
    }
  }

  package init(
    symbolId: UUID,
    renderSymbolId: UUID,
    zIndex: Double,
    sourceOrder: Int,
    position: CGPoint,
    rotationRadians: Double,
    scale: CGFloat,
    scaleX: CGFloat = 1,
    scaleY: CGFloat = 1,
    allowsMirroring: Bool = true,
    opacity: Double = 1,
    clipRect: CGRect? = nil,
    symmetryCopy: SymmetryCopy? = nil,
    tint: Color.Resolved? = nil,
    occurrenceIndex: Int = 0,
    tileNumber: Int? = nil,
    isGridCell: Bool = false,
    instanceSeed: UInt64 = 0,
    morphProgress: Double = 0.5,
    hasMorphField: Bool = false,
    colorProgress: Double = 0.5,
    hasColorField: Bool = false,
    blendMode: TesseraBlendMode = .normal,
    animationTime: Double = 0,
    neighborInTime: NeighborInTime? = nil,
  ) {
    self.symbolId = symbolId
    self.renderSymbolId = renderSymbolId
    self.zIndex = zIndex
    self.sourceOrder = sourceOrder
    self.position = position
    self.rotationRadians = rotationRadians
    self.scale = scale
    siteScaleX = scaleX
    siteScaleY = scaleY
    self.allowsMirroring = allowsMirroring
    self.opacity = opacity
    self.clipRect = clipRect
    self.symmetryCopy = symmetryCopy
    self.tint = tint
    self.occurrenceIndex = occurrenceIndex
    self.tileNumber = tileNumber
    self.isGridCell = isGridCell
    self.instanceSeed = instanceSeed
    self.morphProgress = morphProgress
    self.hasMorphField = hasMorphField
    self.colorProgress = colorProgress
    self.hasColorField = hasColorField
    self.blendMode = blendMode
    self.animationTime = animationTime
    self.neighborInTime = neighborInTime
  }
}
