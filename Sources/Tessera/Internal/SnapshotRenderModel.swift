// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
import TesseraCore
import TesseraPlacementEngines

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
  enum PlacementCache: Sendable { case bypassed, miss, hit }

  struct Layer {
    var id: UUID?
    var maskPreparationDurationSeconds: Double?
    var placement: ShapePlacementCollision.Diagnostics.Summary
    /// A hit carries the original solver's work counts, even though this snapshot skipped that work.
    var placementCache: PlacementCache = .bypassed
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
