// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI

/// Stable request identity used for snapshot fingerprinting and compatibility checks.
struct SnapshotRequestKey: Hashable {
  /// Hashable representation of a pinned symbol used in request identity.
  struct PinnedSymbolKey: Hashable {
    /// Position encoding used in request keys.
    enum PositionKind: Hashable {
      case absolute
      case relative
    }

    var id: UUID
    var positionKind: PositionKind
    var absoluteX: Double
    var absoluteY: Double
    var unitPointX: Double
    var unitPointY: Double
    var offsetWidth: Double
    var offsetHeight: Double
    var zIndex: Double
    var rotationRadians: Double
    var scale: CGFloat
    var collisionShape: CollisionShape
  }

  var mode: Mode
  var resolvedSeed: UInt64
  var region: TesseraCanvasRegion
  var regionRendering: TesseraRegionRendering
  var pinnedSymbolKeys: [PinnedSymbolKey]
}

/// Render-ready placement entry used by snapshot views.
struct SnapshotPlacementDescriptor: Hashable {
  var symbolId: UUID
  var renderSymbolId: UUID
  var zIndex: Double
  var sourceOrder: Int
  var position: CGPoint
  var rotationRadians: Double
  var scale: CGFloat
  var scaleX: CGFloat = 1
  var scaleY: CGFloat = 1
  var opacity: Double = 1
  var clipRect: CGRect?
  var symmetryCopy: SymmetryCopy?
  var tint: Color.Resolved?
  /// Zero-based occurrence index among placements sharing `renderSymbolId` in this layer. A star layout uses the
  /// number of the spot instead, which stays with it while the layout moves.
  var occurrenceIndex: Int = 0
  /// Colors the tile behind the shape in place of `occurrenceIndex`.
  var tileNumber: Int?
  var isGridCell: Bool = false
  /// Deterministic per-placement seed derived from the layer seed and placement sequence.
  var instanceSeed: UInt64 = 0
  /// Evaluated morph progress (`0...1`) when a morph steering field is active, or `0.5` otherwise.
  var morphProgress: Double = 0.5
  /// Whether an explicit morph steering field produced `morphProgress`.
  var hasMorphField: Bool = false
  /// Evaluated color tide progress (`0...1`) when a `colorProgress` steering field is active.
  var colorProgress: Double = 0.5
  /// Whether an explicit color steering field produced `colorProgress`.
  var hasColorField: Bool = false
  /// Optional per-placement blend mode inherited from the resolved leaf symbol.
  var blendMode: TesseraBlendMode = .normal
  /// Normalized periodic animation phase (`0..<1`) when evaluated for a kinetic frame.
  var animationTime: Double = 0
  /// The shape next to this one in time, whose tile color blends into this one's while the spot changes its shape.
  var neighborInTime: NeighborInTime?

  struct NeighborInTime: Hashable {
    var symbolId: UUID
    var sourceOrder: Int
    var occurrenceIndex: Int
    var tint: Color.Resolved?
    var share: Double
  }
}

/// One resolved composable pattern layer rendered alongside the base layer.
struct SnapshotPatternLayer: Identifiable, @unchecked Sendable {
  var id: UUID
  var drawing: SnapshotLayerDrawing
  var symbols: [Symbol] { drawing.sourceSymbols }
  var placements: [SnapshotPlacementDescriptor] { drawing.placements }
  var offset: CGSize
  var opacity: Double
  var zIndex: Double
  var blendMode: TesseraBlendMode = .normal
  /// Optional combined silhouette clip path when `interaction == .clipToPreviousLayer`.
  var clipMaskPath: CGPath?
  /// Whether placements sit on shapes of earlier layers, as with `.attachToAnchors`.
  var isAttachedToShapes = false
}

/// One resolved mosaic render layer inside a snapshot.
struct SnapshotMosaicLayer: Identifiable, @unchecked Sendable {
  var id: UUID
  let drawing: SnapshotLayerDrawing
  var symbols: [Symbol] { drawing.sourceSymbols }
  var placements: [SnapshotPlacementDescriptor] { drawing.placements }
  var mask: MosaicShapeMask
  var maskDefinition: MosaicMask
  var rendering: MosaicRendering
  var offset: CGSize
}

struct SnapshotPerformanceDiagnostics {
  struct Layer {
    var id: UUID?
    var maskPreparationDurationSeconds: Double?
    var placement: ShapePlacementCollision.Diagnostics.Summary
  }

  var baseLayer: Layer
  var mosaicLayers: [Layer]
  var computationDurationSeconds: Double = 0
}

/// Fully resolved render model backing `TesseraSnapshotView`.
struct SnapshotRenderModel {
  var edgeBehavior: TesseraEdgeBehavior
  var region: TesseraCanvasRegion
  var regionRendering: TesseraRegionRendering
  var baseDrawing: SnapshotLayerDrawing
  var originalBaseDrawing: SnapshotLayerDrawing?
  /// Retain the planner output only when the set of occurrences changes.
  var baseStructure: (generated: SnapshotLayerDrawing, copies: [Int: UUID])?
  var baseSymbols: [Symbol] { baseDrawing.sourceSymbols }
  var basePlacements: [SnapshotPlacementDescriptor] { baseDrawing.placements }
  var baseOffset: CGSize
  var baseBlendMode: TesseraBlendMode = .normal
  var additionalLayers: [SnapshotPatternLayer] = []
  var mosaics: [SnapshotMosaicLayer]
  var pinOverlay: SnapshotLayerDrawing?
  /// Tiles below all layers, when the pattern uses `PatternFit`.
  var fit: SnapshotFit?
  var resolvedRegion: TesseraResolvedPolygonRegion?
  var resolvedGlobalAlphaMask: TesseraAlphaMask?
  var performanceDiagnostics: SnapshotPerformanceDiagnostics
}

extension SnapshotRequestKey {
  /// Creates a stable request key from public render inputs.
  static func make(
    mode: Mode,
    resolvedSeed: UInt64,
    region: TesseraCanvasRegion,
    regionRendering: TesseraRegionRendering,
    pinnedSymbols: [PinnedSymbol],
  ) -> SnapshotRequestKey {
    SnapshotRequestKey(
      mode: mode,
      resolvedSeed: resolvedSeed,
      region: region,
      regionRendering: regionRendering,
      pinnedSymbolKeys: pinnedSymbols.map { pinnedSymbol in
        let positionKey = pinnedSymbol.position.snapshotPositionKey
        return SnapshotRequestKey.PinnedSymbolKey(
          id: pinnedSymbol.id,
          positionKind: positionKey.positionKind,
          absoluteX: positionKey.absoluteX,
          absoluteY: positionKey.absoluteY,
          unitPointX: positionKey.unitPointX,
          unitPointY: positionKey.unitPointY,
          offsetWidth: positionKey.offsetWidth,
          offsetHeight: positionKey.offsetHeight,
          zIndex: ShapePlacementOrdering.sanitizedZIndex(pinnedSymbol.zIndex),
          rotationRadians: pinnedSymbol.rotation.radians,
          scale: pinnedSymbol.scale,
          collisionShape: pinnedSymbol.collisionShape,
        )
      },
    )
  }
}

private extension TesseraPlacementPosition {
  var snapshotPositionKey: (
    positionKind: SnapshotRequestKey.PinnedSymbolKey.PositionKind,
    absoluteX: Double,
    absoluteY: Double,
    unitPointX: Double,
    unitPointY: Double,
    offsetWidth: Double,
    offsetHeight: Double,
  ) {
    switch self {
    case let .absolute(point):
      (
        positionKind: .absolute,
        absoluteX: Double(point.x),
        absoluteY: Double(point.y),
        unitPointX: 0,
        unitPointY: 0,
        offsetWidth: 0,
        offsetHeight: 0,
      )
    case let .relative(unitPoint, offset):
      (
        positionKind: .relative,
        absoluteX: 0,
        absoluteY: 0,
        unitPointX: Double(unitPoint.x),
        unitPointY: Double(unitPoint.y),
        offsetWidth: Double(offset.width),
        offsetHeight: Double(offset.height),
      )
    }
  }
}
