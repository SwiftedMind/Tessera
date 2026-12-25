// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore
import TesseraPlacementEngines

/// Spatial, overlap, and distribution metrics computed from a `TesseraSnapshot`.
///
/// Use `TesseraSnapshot.layoutMetrics(overlapTolerance:coverageGridResolution:)` or the async background
/// variant `TesseraSnapshot.computeLayoutMetrics(overlapTolerance:coverageGridResolution:)` to inspect the
/// resolved geometry of a pattern—for example, to rank generated candidates, detect unintended collisions in
/// grid or lattice layouts, or verify balanced visual coverage before rendering.
public struct TesseraLayoutMetrics: Hashable, Sendable {
  /// Total number of visible generated symbol placements across base, additional, and mosaic layers.
  public var placedCount: Int
  /// Placement count keyed by drawn leaf symbol identifier.
  public var countsBySymbolID: [UUID: Int]
  /// Placement count keyed by top-level placed symbol identifier.
  public var countsByPlacedSymbolID: [UUID: Int]
  /// Estimated fraction (`0...1`) of the canvas or tile area covered by placed symbol collision shapes.
  public var coverageFraction: Double
  /// Number of unique within-layer symbol pairs whose collision shapes intersect (wrap-aware in tile modes).
  public var overlappingPairCount: Int
  /// Fraction (`0...1`) of placed symbols that overlap at least one other symbol in the same layer.
  public var overlappingPlacementFraction: Double
  /// Maximum normalized overlap severity (`0...1`) across colliding pairs, where `0` means no overlap
  /// and `1` means concentric centers.
  public var maximumOverlapSeverity: Double
  /// Uniformity (`0...1`) of nearest-neighbor center spacing (`1` is perfectly regular; lower values indicate
  /// clumping or uneven holes). Returns `1` when fewer than two symbols are placed.
  public var spacingUniformity: Double
  /// Fraction (`0...1`) of base-layer placement attempts that succeeded.
  public var placementSuccessRate: Double
  /// Whether base-layer organic placement stopped early due to saturation.
  public var terminatedForSaturation: Bool
  /// Wall-clock duration in seconds spent computing this snapshot.
  public var computationDurationSeconds: Double

  /// Creates layout metrics with explicit values.
  public init(
    placedCount: Int,
    countsBySymbolID: [UUID: Int],
    countsByPlacedSymbolID: [UUID: Int],
    coverageFraction: Double,
    overlappingPairCount: Int,
    overlappingPlacementFraction: Double,
    maximumOverlapSeverity: Double,
    spacingUniformity: Double,
    placementSuccessRate: Double,
    terminatedForSaturation: Bool,
    computationDurationSeconds: Double,
  ) {
    self.placedCount = placedCount
    self.countsBySymbolID = countsBySymbolID
    self.countsByPlacedSymbolID = countsByPlacedSymbolID
    self.coverageFraction = coverageFraction
    self.overlappingPairCount = overlappingPairCount
    self.overlappingPlacementFraction = overlappingPlacementFraction
    self.maximumOverlapSeverity = maximumOverlapSeverity
    self.spacingUniformity = spacingUniformity
    self.placementSuccessRate = placementSuccessRate
    self.terminatedForSaturation = terminatedForSaturation
    self.computationDurationSeconds = computationDurationSeconds
  }
}

public extension TesseraSnapshot {
  /// Computes spatial, overlap, and distribution metrics on the shared background thread pool.
  ///
  /// Prefer this async variant from `@MainActor` contexts so polygon collision and raster coverage checks
  /// never block UI interaction.
  @concurrent
  func computeLayoutMetrics(
    overlapTolerance: CGFloat = 1.0,
    coverageGridResolution: Int = 32,
  ) async -> TesseraLayoutMetrics {
    layoutMetrics(
      overlapTolerance: overlapTolerance,
      coverageGridResolution: coverageGridResolution,
    )
  }

  /// Computes spatial, overlap, and distribution metrics synchronously from the placements already stored in
  /// this snapshot.
  ///
  /// Overlap is measured **within each layer** (base layer, each additional pattern layer, and each mosaic layer)
  /// so intentional multi-layer overlays are not penalized as collisions. Edge-to-edge touching shapes (such as
  /// seamless Truchet tiles) are ignored within `overlapTolerance`.
  ///
  /// - Parameters:
  ///   - overlapTolerance: Surface penetration tolerance in points below which touching shapes are not counted
  ///     as overlapping. Defaults to `1.0`.
  ///   - coverageGridResolution: Side length of the coarse raster grid used to estimate `coverageFraction`.
  ///     Clamped to `16...128`. Defaults to `32`.
  /// - Returns: Resolved `TesseraLayoutMetrics` for this snapshot.
  func layoutMetrics(
    overlapTolerance: CGFloat = 1.0,
    coverageGridResolution: Int = 32,
  ) -> TesseraLayoutMetrics {
    let baseDiag = renderModel.performanceDiagnostics.baseLayer.placement
    let successRate: Double = baseDiag.placementOuterAttempts > 0
      ? Double(baseDiag.placementSuccesses) / Double(baseDiag.placementOuterAttempts)
      : 1
    let duration = renderModel.performanceDiagnostics.computationDurationSeconds

    guard size.width > 0, size.height > 0 else {
      return TesseraLayoutMetrics(
        placedCount: 0,
        countsBySymbolID: [:],
        countsByPlacedSymbolID: [:],
        coverageFraction: 0,
        overlappingPairCount: 0,
        overlappingPlacementFraction: 0,
        maximumOverlapSeverity: 0,
        spacingUniformity: 1,
        placementSuccessRate: successRate,
        terminatedForSaturation: baseDiag.terminatedForSaturation,
        computationDurationSeconds: duration,
      )
    }

    let safeTolerance = overlapTolerance.isFinite ? max(0, overlapTolerance) : 1.0
    let gridResolution = max(16, min(128, coverageGridResolution))
    let isWrapping = renderModel.edgeBehavior == .seamlessWrapping
    let wrapOffsets = ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: renderModel.edgeBehavior)

    let layers = collectMetricLayers(isWrapping: isWrapping)

    var placedCount = 0
    var countsBySymbolID: [UUID: Int] = [:]
    var countsByPlacedSymbolID: [UUID: Int] = [:]
    var overlappingPairCount = 0
    var overlappingPlacementCount = 0
    var maximumOverlapSeverity = 0.0
    var primaryLayerPositions: [CGPoint] = []

    var occupancy = [UInt8](repeating: 0, count: gridResolution * gridResolution)
    let cellW = size.width / CGFloat(gridResolution)
    let cellH = size.height / CGFloat(gridResolution)

    // Precompute local polygon point sets once per unique CollisionShape instead of per raster sample.
    var rasterGeometryCache: [CollisionShape: RasterLocalGeometry] = [:]
    var collisionPolygonCache: [CollisionShape: [CollisionPolygon]] = [:]

    for layer in layers {
      let count = layer.items.count
      guard count > 0 else { continue }

      placedCount += count
      if count > primaryLayerPositions.count {
        primaryLayerPositions = layer.items.map(\.position)
      }

      for item in layer.items {
        countsBySymbolID[item.renderSymbolID, default: 0] += 1
        countsByPlacedSymbolID[item.symbolID, default: 0] += 1

        let localGeometry: RasterLocalGeometry
        if let cached = rasterGeometryCache[item.collisionShape] {
          localGeometry = cached
        } else {
          let computed = RasterLocalGeometry.make(for: item.collisionShape)
          rasterGeometryCache[item.collisionShape] = computed
          localGeometry = computed
        }

        rasterize(
          item: item,
          localGeometry: localGeometry,
          into: &occupancy,
          gridResolution: gridResolution,
          cellWidth: cellW,
          cellHeight: cellH,
          isWrapping: isWrapping,
        )
      }

      let layerOverlap = analyzeOverlaps(
        items: layer.items,
        polygonCache: &collisionPolygonCache,
        canvasSize: size,
        edgeBehavior: renderModel.edgeBehavior,
        wrapOffsets: wrapOffsets,
        tolerance: safeTolerance,
      )
      overlappingPairCount += layerOverlap.pairCount
      overlappingPlacementCount += layerOverlap.overlappingItemCount
      maximumOverlapSeverity = max(maximumOverlapSeverity, layerOverlap.maximumSeverity)
    }

    let occupiedCells = occupancy.reduce(into: 0) { count, cell in
      if cell != 0 { count += 1 }
    }
    let coverageFraction = Double(occupiedCells) / Double(gridResolution * gridResolution)
    let overlappingPlacementFraction = placedCount > 0
      ? Double(overlappingPlacementCount) / Double(placedCount)
      : 0
    let spacingUniformity = computeSpacingUniformity(
      positions: primaryLayerPositions,
      canvasSize: size,
      isWrapping: isWrapping,
    )

    return TesseraLayoutMetrics(
      placedCount: placedCount,
      countsBySymbolID: countsBySymbolID,
      countsByPlacedSymbolID: countsByPlacedSymbolID,
      coverageFraction: coverageFraction,
      overlappingPairCount: overlappingPairCount,
      overlappingPlacementFraction: overlappingPlacementFraction,
      maximumOverlapSeverity: maximumOverlapSeverity,
      spacingUniformity: spacingUniformity,
      placementSuccessRate: successRate,
      terminatedForSaturation: baseDiag.terminatedForSaturation,
      computationDurationSeconds: duration,
    )
  }
}

// MARK: - Private Analysis Helpers

private extension TesseraSnapshot {
  /// Precomputed local-space geometry for zero-allocation point-in-shape rasterization.
  enum RasterLocalGeometry {
    case circle(center: CGPoint, radiusSquared: CGFloat)
    case rectangle(minX: CGFloat, maxX: CGFloat, minY: CGFloat, maxY: CGFloat)
    case polygons([[CGPoint]])

    static func make(for shape: CollisionShape) -> Self {
      switch shape {
      case let .circle(center, radius):
        .circle(center: center, radiusSquared: radius * radius)
      case let .rectangle(center, size):
        .rectangle(
          minX: center.x - size.width * 0.5,
          maxX: center.x + size.width * 0.5,
          minY: center.y - size.height * 0.5,
          maxY: center.y + size.height * 0.5,
        )
      case .polygon, .polygons, .anchoredPolygon, .anchoredPolygons, .centeredPolygon, .centeredPolygons:
        .polygons(CollisionMath.polygonPointSets(for: shape))
      }
    }

    @inline(__always)
    func containsLocalPoint(_ point: CGPoint) -> Bool {
      switch self {
      case let .circle(center, radiusSquared):
        let dx = point.x - center.x
        let dy = point.y - center.y
        return dx * dx + dy * dy <= radiusSquared
      case let .rectangle(minX, maxX, minY, maxY):
        return point.x >= minX && point.x <= maxX && point.y >= minY && point.y <= maxY
      case let .polygons(polygons):
        for polygon in polygons where Self.polygon(polygon, contains: point) {
          return true
        }
        return false
      }
    }

    private static func polygon(_ polygon: [CGPoint], contains point: CGPoint) -> Bool {
      let count = polygon.count
      guard count >= 3 else { return false }

      var isInside = false
      var previous = polygon[count - 1]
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

  struct MetricPlacementItem {
    var symbolID: UUID
    var renderSymbolID: UUID
    var position: CGPoint
    var rotationRadians: Double
    var scale: CGFloat
    var scaleX: CGFloat
    var scaleY: CGFloat
    var collisionShape: CollisionShape
    var boundingRadius: CGFloat
    var clipRect: CGRect?
  }

  struct MetricLayer {
    var items: [MetricPlacementItem]
  }

  func collectMetricLayers(isWrapping: Bool) -> [MetricLayer] {
    var layers: [MetricLayer] = []
    layers.reserveCapacity(1 + renderModel.additionalLayers.count + renderModel.mosaics.count)

    layers.append(
      makeMetricLayer(
        symbols: renderModel.baseSymbols,
        placements: renderModel.basePlacements,
        offset: renderModel.baseOffset,
        layerOpacity: 1,
        isWrapping: isWrapping,
      ),
    )

    for additional in renderModel.additionalLayers where additional.opacity > 0 {
      layers.append(
        makeMetricLayer(
          symbols: additional.symbols,
          placements: additional.placements,
          offset: additional.offset,
          layerOpacity: additional.opacity,
          isWrapping: isWrapping,
        ),
      )
    }

    for mosaic in renderModel.mosaics {
      layers.append(
        makeMetricLayer(
          symbols: mosaic.symbols,
          placements: mosaic.placements,
          offset: mosaic.offset,
          layerOpacity: 1,
          isWrapping: isWrapping,
        ),
      )
    }

    return layers
  }

  func makeMetricLayer(
    symbols: [Symbol],
    placements: [SnapshotPlacementDescriptor],
    offset: CGSize,
    layerOpacity: Double,
    isWrapping: Bool,
  ) -> MetricLayer {
    guard layerOpacity > 0, placements.isEmpty == false else {
      return MetricLayer(items: [])
    }

    let leavesByID = symbols.renderableLeafLookupByID
    let wrappedOffset = CGSize(
      width: offset.width.truncatingRemainder(dividingBy: size.width),
      height: offset.height.truncatingRemainder(dividingBy: size.height),
    )

    var items: [MetricPlacementItem] = []
    items.reserveCapacity(placements.count)

    for placement in placements where placement.opacity > 0 {
      guard let leaf = leavesByID[placement.renderSymbolId] else { continue }

      let effectiveScale = abs(placement.scale)
      guard effectiveScale > 0 else { continue }

      let rawPosition = CGPoint(
        x: placement.position.x + wrappedOffset.width,
        y: placement.position.y + wrappedOffset.height,
      )
      let position = isWrapping
        ? ShapePlacementWrapping.wrappedPosition(rawPosition, in: size)
        : rawPosition
      let wrapDeltaX = position.x - rawPosition.x
      let wrapDeltaY = position.y - rawPosition.y
      let clipRect = placement.clipRect?.offsetBy(
        dx: wrappedOffset.width + wrapDeltaX,
        dy: wrappedOffset.height + wrapDeltaY,
      )

      let radius = leaf.collisionShape.boundingRadius(
        atScale: effectiveScale * max(abs(placement.scaleX), abs(placement.scaleY)),
      )
      items.append(
        MetricPlacementItem(
          symbolID: placement.symbolId,
          renderSymbolID: placement.renderSymbolId,
          position: position,
          rotationRadians: placement.rotationRadians,
          scale: effectiveScale,
          scaleX: placement.scaleX,
          scaleY: placement.scaleY,
          collisionShape: leaf.collisionShape,
          boundingRadius: radius,
          clipRect: clipRect,
        ),
      )
    }

    return MetricLayer(items: items)
  }

  func rasterize(
    item: MetricPlacementItem,
    localGeometry: RasterLocalGeometry,
    into occupancy: inout [UInt8],
    gridResolution: Int,
    cellWidth: CGFloat,
    cellHeight: CGFloat,
    isWrapping: Bool,
  ) {
    let r = item.boundingRadius
    guard r > 0 else { return }

    let signedScaleX = item.scale * item.scaleX
    let signedScaleY = item.scale * item.scaleY
    guard signedScaleX != 0, signedScaleY != 0 else { return }

    var minX = item.position.x - r
    var maxX = item.position.x + r
    var minY = item.position.y - r
    var maxY = item.position.y + r
    if let clipRect = item.clipRect {
      guard clipRect.isNull == false, clipRect.width > 0, clipRect.height > 0 else { return }

      minX = max(minX, clipRect.minX)
      maxX = min(maxX, clipRect.maxX)
      minY = max(minY, clipRect.minY)
      maxY = min(maxY, clipRect.maxY)
      guard minX < maxX, minY < maxY else { return }
    }

    let minCol = Int(floor(minX / cellWidth))
    let maxCol = Int(floor(maxX / cellWidth))
    let minRow = Int(floor(minY / cellHeight))
    let maxRow = Int(floor(maxY / cellHeight))

    let clampedMinCol = isWrapping ? max(minCol, -gridResolution) : max(minCol, 0)
    let clampedMaxCol = isWrapping ? min(maxCol, gridResolution * 2 - 1) : min(maxCol, gridResolution - 1)
    let clampedMinRow = isWrapping ? max(minRow, -gridResolution) : max(minRow, 0)
    let clampedMaxRow = isWrapping ? min(maxRow, gridResolution * 2 - 1) : min(maxRow, gridResolution - 1)

    guard clampedMinCol <= clampedMaxCol, clampedMinRow <= clampedMaxRow else { return }

    let cosine = CGFloat(cos(item.rotationRadians))
    let sine = CGFloat(sin(item.rotationRadians))
    let invScaleX = 1 / signedScaleX
    let invScaleY = 1 / signedScaleY
    let reachSquared = r * r

    for row in clampedMinRow...clampedMaxRow {
      let wrappedRow = isWrapping ? positiveModulo(row, modulus: gridResolution) : row
      let sampleY = (CGFloat(row) + 0.5) * cellHeight
      if let clipRect = item.clipRect, sampleY < clipRect.minY || sampleY > clipRect.maxY {
        continue
      }
      let deltaY = sampleY - item.position.y
      let rowOffset = wrappedRow * gridResolution

      for col in clampedMinCol...clampedMaxCol {
        let wrappedCol = isWrapping ? positiveModulo(col, modulus: gridResolution) : col
        let cellIndex = rowOffset + wrappedCol
        if occupancy[cellIndex] != 0 { continue }

        let sampleX = (CGFloat(col) + 0.5) * cellWidth
        if let clipRect = item.clipRect, sampleX < clipRect.minX || sampleX > clipRect.maxX {
          continue
        }
        let deltaX = sampleX - item.position.x
        if deltaX * deltaX + deltaY * deltaY > reachSquared { continue }

        let localPoint = CGPoint(
          x: (deltaX * cosine + deltaY * sine) * invScaleX,
          y: (-deltaX * sine + deltaY * cosine) * invScaleY,
        )
        if localGeometry.containsLocalPoint(localPoint) {
          occupancy[cellIndex] = 1
        }
      }
    }
  }

  struct LayerOverlapSummary {
    var pairCount: Int
    var overlappingItemCount: Int
    var maximumSeverity: Double
  }

  /// World-space collider representation honoring mirroring, anisotropic scaling, and optional subgrid clips.
  struct MetricWorldCollider {
    enum Geometry {
      case circle(center: CGPoint, radius: CGFloat)
      case polygons([WorldCollisionPolygon])
    }

    var geometry: Geometry
    var boundingCenter: CGPoint
    var boundingRadius: CGFloat
  }

  func analyzeOverlaps(
    items: [MetricPlacementItem],
    polygonCache: inout [CollisionShape: [CollisionPolygon]],
    canvasSize: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
    wrapOffsets: [CGPoint],
    tolerance: CGFloat,
  ) -> LayerOverlapSummary {
    let count = items.count
    guard count >= 2 else {
      return LayerOverlapSummary(pairCount: 0, overlappingItemCount: 0, maximumSeverity: 0)
    }

    var colliders: [MetricWorldCollider] = []
    colliders.reserveCapacity(count)

    for item in items {
      colliders.append(makeWorldCollider(for: item, polygonCache: &polygonCache))
    }

    // Spatial grid keeps overlap checks fast even for dense 500+ symbol patterns.
    let radii = colliders.map(\.boundingRadius).sorted()
    let medianRadius = radii[radii.count / 2]
    let gridCellSize = max(medianRadius * 2, 16)
    var spatialGrid = MultiCellSpatialGrid(
      tileSize: canvasSize,
      preferredCellSize: gridCellSize,
      edgeBehavior: edgeBehavior,
      expectedColliderCapacity: count,
    )
    for (index, collider) in colliders.enumerated() where collider.boundingRadius > 0 {
      spatialGrid.insert(
        colliderIndex: index,
        position: collider.boundingCenter,
        paddedRadius: collider.boundingRadius,
      )
    }

    var pairCount = 0
    var itemHasOverlap = [Bool](repeating: false, count: count)
    var maximumSeverity = 0.0
    let isWrapping = edgeBehavior == .seamlessWrapping

    for i in 0..<count {
      let colliderA = colliders[i]
      guard colliderA.boundingRadius > 0 else { continue }

      spatialGrid.forEachNeighbor(
        around: colliderA.boundingCenter,
        radius: colliderA.boundingRadius,
      ) { j in
        guard j > i else { return }

        let colliderB = colliders[j]
        guard colliderB.boundingRadius > 0 else { return }

        if collidersOverlap(
          colliderA,
          itemA: items[i],
          colliderB,
          itemB: items[j],
          wrapOffsets: wrapOffsets,
          tolerance: tolerance,
          polygonCache: &polygonCache,
        ) {
          pairCount += 1
          itemHasOverlap[i] = true
          itemHasOverlap[j] = true

          let dist = periodicDistance(
            from: colliderA.boundingCenter,
            to: colliderB.boundingCenter,
            canvasSize: canvasSize,
            isWrapping: isWrapping,
          )
          let combinedRadius = max(colliderA.boundingRadius + colliderB.boundingRadius, 1)
          let severity = max(0, min(1, 1 - Double(dist / combinedRadius)))
          if severity > maximumSeverity {
            maximumSeverity = severity
          }
        }
      }
    }

    let overlappingItemCount = itemHasOverlap.reduce(into: 0) { total, flag in
      if flag { total += 1 }
    }
    return LayerOverlapSummary(
      pairCount: pairCount,
      overlappingItemCount: overlappingItemCount,
      maximumSeverity: maximumSeverity,
    )
  }

  func makeWorldCollider(
    for item: MetricPlacementItem,
    polygonCache: inout [CollisionShape: [CollisionPolygon]],
  ) -> MetricWorldCollider {
    let signedScaleX = item.scale * item.scaleX
    let signedScaleY = item.scale * item.scaleY
    let cosine = CGFloat(cos(item.rotationRadians))
    let sine = CGFloat(sin(item.rotationRadians))

    if case let .circle(center, radius) = item.collisionShape,
       item.clipRect == nil,
       abs(abs(signedScaleX) - abs(signedScaleY)) <= 1e-6 {
      let scaledCenterX = center.x * signedScaleX
      let scaledCenterY = center.y * signedScaleY
      let worldCenter = CGPoint(
        x: scaledCenterX * cosine - scaledCenterY * sine + item.position.x,
        y: scaledCenterX * sine + scaledCenterY * cosine + item.position.y,
      )
      let worldRadius = abs(radius * signedScaleX)
      return MetricWorldCollider(
        geometry: .circle(center: worldCenter, radius: worldRadius),
        boundingCenter: worldCenter,
        boundingRadius: worldRadius,
      )
    }

    let worldPolygons = buildWorldPolygons(for: item, polygonCache: &polygonCache)
    guard worldPolygons.isEmpty == false else {
      return MetricWorldCollider(
        geometry: .polygons([]),
        boundingCenter: item.position,
        boundingRadius: 0,
      )
    }

    var minX = CGFloat.greatestFiniteMagnitude
    var minY = CGFloat.greatestFiniteMagnitude
    var maxX = -CGFloat.greatestFiniteMagnitude
    var maxY = -CGFloat.greatestFiniteMagnitude
    for polygon in worldPolygons {
      minX = min(minX, polygon.minX)
      minY = min(minY, polygon.minY)
      maxX = max(maxX, polygon.maxX)
      maxY = max(maxY, polygon.maxY)
    }
    let center = CGPoint(x: (minX + maxX) * 0.5, y: (minY + maxY) * 0.5)
    let radius = hypot(maxX - minX, maxY - minY) * 0.5
    return MetricWorldCollider(
      geometry: .polygons(worldPolygons),
      boundingCenter: center,
      boundingRadius: radius,
    )
  }

  func buildWorldPolygons(
    for item: MetricPlacementItem,
    polygonCache: inout [CollisionShape: [CollisionPolygon]],
  ) -> [WorldCollisionPolygon] {
    let localPolygons: [CollisionPolygon]
    if let cached = polygonCache[item.collisionShape] {
      localPolygons = cached
    } else {
      let computed = CollisionMath.polygons(for: item.collisionShape)
      polygonCache[item.collisionShape] = computed
      localPolygons = computed
    }

    let signedScaleX = item.scale * item.scaleX
    let signedScaleY = item.scale * item.scaleY
    let cosine = CGFloat(cos(item.rotationRadians))
    let sine = CGFloat(sin(item.rotationRadians))
    let reversesWinding = (signedScaleX * signedScaleY) < 0

    var worldPolygons: [WorldCollisionPolygon] = []
    worldPolygons.reserveCapacity(localPolygons.count)

    for local in localPolygons where local.points.count >= 3 {
      var transformed = local.points.map { point in
        let sx = point.x * signedScaleX
        let sy = point.y * signedScaleY
        return CGPoint(
          x: sx * cosine - sy * sine + item.position.x,
          y: sx * sine + sy * cosine + item.position.y,
        )
      }
      if reversesWinding {
        transformed.reverse()
      }
      if let clipRect = item.clipRect {
        transformed = clipConvexPolygon(transformed, to: clipRect)
      }
      guard transformed.count >= 3 else { continue }

      if let worldPolygon = makeWorldCollisionPolygon(points: transformed) {
        worldPolygons.append(worldPolygon)
      }
    }

    return worldPolygons
  }

  func makeWorldCollisionPolygon(points: [CGPoint]) -> WorldCollisionPolygon? {
    guard points.count >= 3 else { return nil }

    var minX = CGFloat.greatestFiniteMagnitude
    var minY = CGFloat.greatestFiniteMagnitude
    var maxX = -CGFloat.greatestFiniteMagnitude
    var maxY = -CGFloat.greatestFiniteMagnitude
    for point in points {
      minX = min(minX, point.x)
      minY = min(minY, point.y)
      maxX = max(maxX, point.x)
      maxY = max(maxY, point.y)
    }

    let poly = CollisionPolygon(points: points)
    guard poly.localUnitAxes.isEmpty == false else { return nil }

    return WorldCollisionPolygon(
      worldPoints: points,
      worldUnitAxes: poly.localUnitAxes,
      worldAxisProjections: poly.localAxisProjections,
      worldCenter: poly.localCenter,
      worldBoundingRadius: poly.localBoundingRadius,
      minX: minX,
      minY: minY,
      maxX: maxX,
      maxY: maxY,
    )
  }

  func collidersOverlap(
    _ colliderA: MetricWorldCollider,
    itemA: MetricPlacementItem,
    _ colliderB: MetricWorldCollider,
    itemB: MetricPlacementItem,
    wrapOffsets: [CGPoint],
    tolerance: CGFloat,
    polygonCache: inout [CollisionShape: [CollisionPolygon]],
  ) -> Bool {
    let minAllowedGap = colliderA.boundingRadius + colliderB.boundingRadius - tolerance
    guard minAllowedGap > 0 else { return false }

    let minAllowedGapSquared = minAllowedGap * minAllowedGap
    var cachedPolygonsA: [WorldCollisionPolygon]?
    var cachedPolygonsB: [WorldCollisionPolygon]?

    for wrapOffset in wrapOffsets {
      let dx = colliderA.boundingCenter.x - (colliderB.boundingCenter.x + wrapOffset.x)
      let dy = colliderA.boundingCenter.y - (colliderB.boundingCenter.y + wrapOffset.y)
      guard dx * dx + dy * dy < minAllowedGapSquared else { continue }

      switch (colliderA.geometry, colliderB.geometry) {
      case let (.circle(_, radiusA), .circle(_, radiusB)):
        // Circle boundingCenter/boundingRadius already match the exact circle center and radius.
        let requiredDistance = radiusA + radiusB - tolerance
        if requiredDistance > 0, dx * dx + dy * dy < requiredDistance * requiredDistance {
          return true
        }

      default:
        let polygonsA: [WorldCollisionPolygon]
        if let existing = cachedPolygonsA {
          polygonsA = existing
        } else {
          switch colliderA.geometry {
          case let .polygons(polygons):
            polygonsA = polygons
          case .circle:
            polygonsA = buildWorldPolygons(for: itemA, polygonCache: &polygonCache)
          }
          cachedPolygonsA = polygonsA
        }

        let polygonsB: [WorldCollisionPolygon]
        if let existing = cachedPolygonsB {
          polygonsB = existing
        } else {
          switch colliderB.geometry {
          case let .polygons(polygons):
            polygonsB = polygons
          case .circle:
            polygonsB = buildWorldPolygons(for: itemB, polygonCache: &polygonCache)
          }
          cachedPolygonsB = polygonsB
        }

        if worldPolygonsOverlap(polygonsA, polygonsB, offsetB: wrapOffset, tolerance: tolerance) {
          return true
        }
      }
    }

    return false
  }

  func worldPolygonsOverlap(
    _ polygonsA: [WorldCollisionPolygon],
    _ polygonsB: [WorldCollisionPolygon],
    offsetB: CGPoint,
    tolerance: CGFloat,
  ) -> Bool {
    for polygonA in polygonsA {
      for polygonB in polygonsB {
        if polygonA.maxX - tolerance <= polygonB.minX + offsetB.x ||
          polygonB.maxX + offsetB.x - tolerance <= polygonA.minX ||
          polygonA.maxY - tolerance <= polygonB.minY + offsetB.y ||
          polygonB.maxY + offsetB.y - tolerance <= polygonA.minY {
          continue
        }

        if convexWorldPolygonsPenetrate(polygonA, polygonB, offsetB: offsetB, tolerance: tolerance) {
          return true
        }
      }
    }
    return false
  }

  /// Exact SAT penetration test: returns `true` iff two convex world polygons overlap by more than `tolerance`
  /// along every separating axis.
  func convexWorldPolygonsPenetrate(
    _ polygonA: WorldCollisionPolygon,
    _ polygonB: WorldCollisionPolygon,
    offsetB: CGPoint,
    tolerance: CGFloat,
  ) -> Bool {
    for axisIndex in polygonA.worldUnitAxes.indices {
      let axis = polygonA.worldUnitAxes[axisIndex]
      let rangeA = polygonA.worldAxisProjections[axisIndex]
      let rangeB = project(points: polygonB.worldPoints, onto: axis, offset: offsetB)
      let overlap = min(rangeA.max, rangeB.max) - max(rangeA.min, rangeB.min)
      if overlap <= tolerance {
        return false
      }
    }

    for axisIndex in polygonB.worldUnitAxes.indices {
      let axis = polygonB.worldUnitAxes[axisIndex]
      let offsetProjection = offsetB.x * axis.dx + offsetB.y * axis.dy
      let rawB = polygonB.worldAxisProjections[axisIndex]
      let rangeB = CollisionPolygon.ProjectionRange(
        min: rawB.min + offsetProjection,
        max: rawB.max + offsetProjection,
      )
      let rangeA = project(points: polygonA.worldPoints, onto: axis, offset: .zero)
      let overlap = min(rangeA.max, rangeB.max) - max(rangeA.min, rangeB.min)
      if overlap <= tolerance {
        return false
      }
    }

    return true
  }

  func project(
    points: [CGPoint],
    onto axis: CGVector,
    offset: CGPoint,
  ) -> CollisionPolygon.ProjectionRange {
    var minProjection = CGFloat.greatestFiniteMagnitude
    var maxProjection = -CGFloat.greatestFiniteMagnitude
    for point in points {
      let projection = (point.x + offset.x) * axis.dx + (point.y + offset.y) * axis.dy
      if projection < minProjection { minProjection = projection }
      if projection > maxProjection { maxProjection = projection }
    }
    return CollisionPolygon.ProjectionRange(min: minProjection, max: maxProjection)
  }

  /// Sutherland–Hodgman convex polygon clipping against an axis-aligned rectangle.
  func clipConvexPolygon(_ polygon: [CGPoint], to rect: CGRect) -> [CGPoint] {
    guard rect.isNull == false, rect.width > 0, rect.height > 0 else { return [] }

    var output = polygon
    output = clipPolygon(output, isInside: { $0.x >= rect.minX }) { a, b in
      let t = (rect.minX - a.x) / (b.x - a.x)
      return CGPoint(x: rect.minX, y: a.y + t * (b.y - a.y))
    }
    output = clipPolygon(output, isInside: { $0.x <= rect.maxX }) { a, b in
      let t = (rect.maxX - a.x) / (b.x - a.x)
      return CGPoint(x: rect.maxX, y: a.y + t * (b.y - a.y))
    }
    output = clipPolygon(output, isInside: { $0.y >= rect.minY }) { a, b in
      let t = (rect.minY - a.y) / (b.y - a.y)
      return CGPoint(x: a.x + t * (b.x - a.x), y: rect.minY)
    }
    output = clipPolygon(output, isInside: { $0.y <= rect.maxY }) { a, b in
      let t = (rect.maxY - a.y) / (b.y - a.y)
      return CGPoint(x: a.x + t * (b.x - a.x), y: rect.maxY)
    }
    return output
  }

  func clipPolygon(
    _ polygon: [CGPoint],
    isInside: (CGPoint) -> Bool,
    intersect: (CGPoint, CGPoint) -> CGPoint,
  ) -> [CGPoint] {
    guard polygon.count >= 3 else { return [] }

    var result: [CGPoint] = []
    result.reserveCapacity(polygon.count + 1)
    var previous = polygon[polygon.count - 1]
    var previousInside = isInside(previous)

    for current in polygon {
      let currentInside = isInside(current)
      if currentInside {
        if previousInside == false {
          result.append(intersect(previous, current))
        }
        result.append(current)
      } else if previousInside {
        result.append(intersect(previous, current))
      }
      previous = current
      previousInside = currentInside
    }
    return result
  }

  func computeSpacingUniformity(
    positions: [CGPoint],
    canvasSize: CGSize,
    isWrapping: Bool,
  ) -> Double {
    let count = positions.count
    guard count >= 2 else { return 1 }

    // Subsample evenly if huge so uniformity always runs in < 0.2 ms.
    let sampleLimit = 120
    let stride = max(1, count / sampleLimit)
    var nearestDistances: [Double] = []
    nearestDistances.reserveCapacity(min(count, sampleLimit))

    var i = 0
    while i < count {
      let p = positions[i]
      var nearestSq = Double.greatestFiniteMagnitude
      for j in 0..<count where i != j {
        let dSq = periodicDistanceSquared(from: p, to: positions[j], canvasSize: canvasSize, isWrapping: isWrapping)
        if dSq < nearestSq {
          nearestSq = dSq
        }
      }
      if nearestSq.isFinite {
        nearestDistances.append(nearestSq.squareRoot())
      }
      i += stride
    }

    guard nearestDistances.count >= 2 else { return 1 }

    let mean = nearestDistances.reduce(0, +) / Double(nearestDistances.count)
    guard mean > 1e-4 else { return 0 }

    let variance = nearestDistances.reduce(0.0) { acc, value in
      let diff = value - mean
      return acc + diff * diff
    } / Double(nearestDistances.count)
    let cv = variance.squareRoot() / mean
    return max(0, min(1, 1 - cv))
  }

  func periodicDistance(
    from a: CGPoint,
    to b: CGPoint,
    canvasSize: CGSize,
    isWrapping: Bool,
  ) -> CGFloat {
    CGFloat(periodicDistanceSquared(from: a, to: b, canvasSize: canvasSize, isWrapping: isWrapping).squareRoot())
  }

  func periodicDistanceSquared(
    from a: CGPoint,
    to b: CGPoint,
    canvasSize: CGSize,
    isWrapping: Bool,
  ) -> Double {
    var dx = abs(Double(a.x - b.x))
    var dy = abs(Double(a.y - b.y))
    if isWrapping {
      let w = Double(canvasSize.width)
      let h = Double(canvasSize.height)
      if dx > w * 0.5 { dx = w - dx }
      if dy > h * 0.5 { dy = h - dy }
    }
    return dx * dx + dy * dy
  }

  func positiveModulo(_ value: Int, modulus: Int) -> Int {
    let remainder = value % modulus
    return remainder >= 0 ? remainder : remainder + modulus
  }
}
