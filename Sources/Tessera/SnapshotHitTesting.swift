// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore
import TesseraPlacementEngines

/// The symbol occurrence found by `TesseraSnapshot.symbolHit(at:)`.
public struct TesseraSymbolHit: Hashable, Sendable {
  /// The part of the snapshot's layer stack that drew the hit symbol.
  public enum Layer: Hashable, Sendable {
    /// The pattern's base layer (`Pattern.symbols`).
    case base
    /// An additional pattern layer, identified by `PatternLayer.id`.
    case patternLayer(UUID)
    /// A mosaic, identified by `Mosaic.id`.
    case mosaic(UUID)
    /// A pinned symbol passed to `makeSnapshot(pinnedSymbols:)`.
    case pinned
  }

  /// Identifier of the drawn symbol.
  ///
  /// This is the resolved leaf for choice symbols and `PinnedSymbol.id` for pinned symbols.
  public var symbolID: UUID
  /// Identifier of the top-level symbol the layer placed.
  ///
  /// For a choice symbol this is the choice symbol itself, while `symbolID` is the child that was drawn.
  /// Otherwise it equals `symbolID`.
  public var placedSymbolID: UUID
  /// The layer that drew the symbol.
  public var layer: Layer
  /// Index in the hit layer of this snapshot only. Pinned symbols have no generated placement.
  public var placementIndex: Int?

  /// Creates a symbol hit.
  public init(symbolID: UUID, placedSymbolID: UUID, layer: Layer) {
    self.symbolID = symbolID
    self.placedSymbolID = placedSymbolID
    self.layer = layer
  }
}

public extension TesseraSnapshot {
  /// The symbol drawn at `point`, or `nil` when the point hits empty space.
  ///
  /// Returns the drawn leaf symbol's identifier. See `symbolHit(at:)` for the coordinate space, the hit rules,
  /// and the placed choice symbol and layer of the hit.
  ///
  /// - Parameter point: A point in snapshot space, in points with a top-left origin.
  func hitTest(_ point: CGPoint) -> UUID? {
    symbolHit(at: point)?.symbolID
  }

  /// The topmost symbol occurrence drawn at `point`, or `nil` when the point hits empty space.
  ///
  /// `point` is in snapshot space: points with the origin at the top-left corner of the tile or canvas, the same
  /// space as `size` and the frame of `TesseraSnapshotView`. To convert a tap from a zoomed and panned view, undo
  /// that view's transform first.
  ///
  /// - In `.tile` and `.tiled` modes the tile repeats seamlessly, so `point` may lie anywhere in the repeated plane.
  ///   It is wrapped into the tile, and the wrapped copies of symbols that straddle a tile edge are hit as well.
  /// - In `.canvas` mode a point outside `CGRect(origin: .zero, size: size)` hits nothing.
  ///
  /// A symbol is hit when `point` lies inside its collision shape after the placement's position, rotation, scale,
  /// and mirroring are applied. Render clipping also applies: a clipped region, a clipping mosaic mask, and a grid
  /// subgrid clip each hide what they hide. When several symbols overlap, the one drawn on top wins. Fully
  /// transparent placements and layers are skipped.
  ///
  /// The lookup reads the placements the snapshot already holds for rendering, so it adds no memory. It scans the
  /// placements of each layer from the top down until it finds a hit.
  ///
  /// - Parameter point: A point in snapshot space, in points with a top-left origin.
  func symbolHit(at point: CGPoint) -> TesseraSymbolHit? {
    guard size.width > 0, size.height > 0, point.x.isFinite, point.y.isFinite else { return nil }

    let snapshotPoint: CGPoint
    switch mode {
    case .tile, .tiled:
      snapshotPoint = ShapePlacementWrapping.wrappedPosition(point, in: size)
    case .canvas:
      guard CGRect(origin: .zero, size: size).contains(point) else { return nil }

      snapshotPoint = point
    }

    guard renderModel.regionClipContains(snapshotPoint) else { return nil }

    let wrapOffsets = ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: renderModel.edgeBehavior)
    for layer in renderModel.hitTestLayersFromTop() {
      if let hit = layer.topmostHit(at: snapshotPoint, canvasSize: size, wrapOffsets: wrapOffsets) {
        return hit
      }
    }
    return nil
  }
}

/// One render layer of `SnapshotStaticCanvasView`, reduced to what hit testing needs.
private struct SnapshotHitTestLayer {
  var layer: TesseraSymbolHit.Layer
  let drawing: SnapshotLayerDrawing
  var offset: CGSize = .zero
  var opacity: Double = 1
  var clipMask: MosaicShapeMask?

  func topmostHit(at point: CGPoint, canvasSize: CGSize, wrapOffsets: [CGPoint]) -> TesseraSymbolHit? {
    guard opacity > 0 else { return nil }

    if let clipMask, clipMask.contains(point) == false {
      return nil
    }

    let leafSymbolsByID = drawing.sourceSymbols.renderableLeafLookupByID
    // Same offset normalization as the renderer, so hits line up with what is drawn.
    let wrappedOffset = CGSize(
      width: offset.width.truncatingRemainder(dividingBy: canvasSize.width),
      height: offset.height.truncatingRemainder(dividingBy: canvasSize.height),
    )

    func hits(_ entry: SnapshotRenderEntry, center: CGPoint) -> Bool {
      guard case let .generated(placement, _) = entry, placement.opacity > 0,
            let leaf = leafSymbolsByID[placement.renderSymbolId] else { return false }

      let local = CGPoint(x: point.x - wrappedOffset.width - center.x + placement.position.x,
                          y: point.y - wrappedOffset.height - center.y + placement.position.y)
      if let clip = placement.clipRect, !clip.contains(local) { return false }
      return leaf.collisionShape.containsPlacedPoint(local, position: placement.position,
                                                     rotationRadians: placement.rotationRadians,
                                                     scaleX: placement.scale * placement.scaleX,
                                                     scaleY: placement.scale * placement.scaleY)
    }

    let copies = drawing.gridCopies(offsets: wrapOffsets, includes: hits)
    let wrappedGrid = !drawing.gridBands.isEmpty && wrapOffsets.count > 1
    for index in (0..<(wrappedGrid ? copies.count : drawing.entries.count)).reversed() {
      let entry = drawing.entries[wrappedGrid ? copies[index].index : index]
      switch entry {
      case let .generated(placement, sequence):
        if wrappedGrid || wrapOffsets.contains(where: { offset in
          hits(entry, center: CGPoint(x: placement.position.x + offset.x, y: placement.position.y + offset.y))
        }) {
          var hit = TesseraSymbolHit(
            symbolID: placement.renderSymbolId,
            placedSymbolID: placement.symbolId,
            layer: layer,
          )
          hit.placementIndex = sequence
          return hit
        }

      case let .pinned(pinnedSymbol, _):
        let position = pinnedSymbol.resolvedPosition(in: canvasSize)
        let isHit = wrapOffsets.contains { wrapOffset in
          pinnedSymbol.collisionShape.containsPlacedPoint(
            CGPoint(x: point.x - wrapOffset.x, y: point.y - wrapOffset.y),
            position: position,
            rotationRadians: pinnedSymbol.rotation.radians,
            scaleX: pinnedSymbol.scale,
            scaleY: pinnedSymbol.scale,
          )
        }
        if isHit {
          return TesseraSymbolHit(symbolID: pinnedSymbol.id, placedSymbolID: pinnedSymbol.id, layer: .pinned)
        }
      }
    }
    return nil
  }
}

private extension SnapshotRenderModel {
  /// Whether `point` survives the region clip that `SnapshotStaticCanvasView` applies to every layer.
  func regionClipContains(_ point: CGPoint) -> Bool {
    guard regionRendering == .clipped else { return true }

    if region.isPolygon {
      return resolvedRegion?.contains(point) ?? false
    }
    if region.isAlphaMask {
      return resolvedGlobalAlphaMask?.contains(point) ?? false
    }
    return true
  }

  /// Render layers ordered from the topmost to the bottommost, matching `SnapshotStaticCanvasView`.
  ///
  /// The view stacks, from bottom to top: the base layer, additional layers by `zIndex` (ties in declaration
  /// order), mosaics in declaration order, and pinned symbols. Pinned symbols share the base layer's ordering when
  /// there are no other layers.
  func hitTestLayersFromTop() -> [SnapshotHitTestLayer] {
    var layers: [SnapshotHitTestLayer] = []

    if let pinOverlay {
      layers.append(SnapshotHitTestLayer(layer: .pinned, drawing: pinOverlay))
    }

    for mosaic in mosaics.reversed() {
      layers.append(SnapshotHitTestLayer(
        layer: .mosaic(mosaic.id),
        drawing: mosaic.drawing,
        offset: mosaic.offset,
        clipMask: mosaic.rendering.clipsToMask ? mosaic.mask : nil,
      ))
    }

    let additionalLayersFromTop = additionalLayers.enumerated()
      .sorted { lhs, rhs in
        if lhs.element.zIndex != rhs.element.zIndex {
          return lhs.element.zIndex > rhs.element.zIndex
        }
        return lhs.offset > rhs.offset
      }
      .map(\.element)
    for patternLayer in additionalLayersFromTop {
      layers.append(SnapshotHitTestLayer(
        layer: .patternLayer(patternLayer.id),
        drawing: patternLayer.drawing,
        offset: patternLayer.offset,
        opacity: patternLayer.opacity,
      ))
    }

    layers.append(SnapshotHitTestLayer(
      layer: .base,
      drawing: baseDrawing,
      offset: baseOffset,
    ))
    return layers
  }
}

private extension CollisionShape {
  /// Whether `point` lies inside this shape once it is placed with the given transform.
  ///
  /// Mirrors the renderer's transform order: translate to `position`, rotate, then scale each axis.
  func containsPlacedPoint(
    _ point: CGPoint,
    position: CGPoint,
    rotationRadians: Double,
    scaleX: CGFloat,
    scaleY: CGFloat,
  ) -> Bool {
    guard scaleX != 0, scaleY != 0 else { return false }

    let deltaX = point.x - position.x
    let deltaY = point.y - position.y
    // Cheap reject before inverting the transform.
    let reach = boundingRadius(atScale: max(abs(scaleX), abs(scaleY)))
    guard deltaX * deltaX + deltaY * deltaY <= reach * reach else { return false }

    let cosine = CGFloat(cos(rotationRadians))
    let sine = CGFloat(sin(rotationRadians))
    let localPoint = CGPoint(
      x: (deltaX * cosine + deltaY * sine) / scaleX,
      y: (-deltaX * sine + deltaY * cosine) / scaleY,
    )
    return containsLocalPoint(localPoint)
  }

  /// Whether `point`, in the shape's centered local space, lies inside the shape.
  func containsLocalPoint(_ point: CGPoint) -> Bool {
    switch self {
    case let .circle(center, radius):
      let deltaX = point.x - center.x
      let deltaY = point.y - center.y
      return deltaX * deltaX + deltaY * deltaY <= radius * radius
    case .rectangle, .polygon, .polygons, .anchoredPolygon, .anchoredPolygons, .centeredPolygon, .centeredPolygons:
      return CollisionMath.polygonPointSets(for: self).contains { polygon in
        Self.polygon(polygon, contains: point)
      }
    }
  }

  /// Even-odd point-in-polygon test.
  static func polygon(_ polygon: [CGPoint], contains point: CGPoint) -> Bool {
    guard polygon.count >= 3 else { return false }

    var isInside = false
    var previous = polygon[polygon.count - 1]
    for current in polygon {
      let crossesScanline = (current.y > point.y) != (previous.y > point.y)
      if crossesScanline {
        let crossingX = (previous.x - current.x) * (point.y - current.y) / (previous.y - current.y) + current.x
        if point.x < crossingX {
          isInside.toggle()
        }
      }
      previous = current
    }
    return isInside
  }
}
