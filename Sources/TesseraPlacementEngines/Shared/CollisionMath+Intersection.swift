// By Dennis Müller

import CoreGraphics
import SwiftUI
import TesseraCore

/// Precomputed trigonometric basis for a collision transform to avoid repeated `cos`/`sin` calls.
package struct CollisionTransformBasis: Sendable {
  package var position: CGPoint
  package var rotation: CGFloat
  package var scale: CGFloat
  package var cosine: CGFloat
  package var sine: CGFloat

  package init(transform: CollisionTransform) {
    position = transform.position
    rotation = transform.rotation
    scale = transform.scale
    cosine = cos(transform.rotation)
    sine = sin(transform.rotation)
  }

  @inline(__always)
  package func apply(to point: CGPoint) -> CGPoint {
    let scaledX = point.x * scale
    let scaledY = point.y * scale
    return CGPoint(
      x: scaledX * cosine - scaledY * sine + position.x,
      y: scaledX * sine + scaledY * cosine + position.y,
    )
  }
}

/// Pre-transformed world-space convex polygon piece cached on placed colliders.
package struct WorldCollisionPolygon: Sendable {
  package var worldPoints: [CGPoint]
  package var worldUnitAxes: [CGVector]
  package var worldAxisProjections: [CollisionPolygon.ProjectionRange]
  package var worldCenter: CGPoint
  package var worldBoundingRadius: CGFloat
  package var minX: CGFloat
  package var minY: CGFloat
  package var maxX: CGFloat
  package var maxY: CGFloat

  package init(
    worldPoints: [CGPoint],
    worldUnitAxes: [CGVector],
    worldAxisProjections: [CollisionPolygon.ProjectionRange],
    worldCenter: CGPoint,
    worldBoundingRadius: CGFloat,
    minX: CGFloat,
    minY: CGFloat,
    maxX: CGFloat,
    maxY: CGFloat,
  ) {
    self.worldPoints = worldPoints
    self.worldUnitAxes = worldUnitAxes
    self.worldAxisProjections = worldAxisProjections
    self.worldCenter = worldCenter
    self.worldBoundingRadius = worldBoundingRadius
    self.minX = minX
    self.minY = minY
    self.maxX = maxX
    self.maxY = maxY
  }
}

/// World-space cached collision representation for placed colliders and analytic fast paths.
package enum PreparedCollisionGeometry: Sendable {
  case circle(center: CGPoint, radius: CGFloat)
  case obb(
    center: CGPoint,
    axisX: CGVector,
    axisY: CGVector,
    halfWidth: CGFloat,
    halfHeight: CGFloat,
    minX: CGFloat,
    minY: CGFloat,
    maxX: CGFloat,
    maxY: CGFloat,
  )
  case polygons(
    minX: CGFloat,
    minY: CGFloat,
    maxX: CGFloat,
    maxY: CGFloat,
    pieces: [WorldCollisionPolygon],
  )
}

package extension CollisionMath {
  /// Builds cached world-space geometry for a placed collider so subsequent checks do zero trig or allocations.
  static func prepareWorldGeometry(
    for shape: CollisionShape,
    transform: CollisionTransform,
    polygons: [CollisionPolygon],
  ) -> PreparedCollisionGeometry {
    let basis = CollisionTransformBasis(transform: transform)
    return prepareWorldGeometry(for: shape, basis: basis, polygons: polygons)
  }

  /// Builds cached world-space geometry from a precomputed transform basis.
  static func prepareWorldGeometry(
    for shape: CollisionShape,
    basis: CollisionTransformBasis,
    polygons: [CollisionPolygon],
  ) -> PreparedCollisionGeometry {
    let absScale = abs(basis.scale)
    switch shape {
    case let .circle(center, radius):
      let worldCenter = basis.apply(to: center)
      return .circle(center: worldCenter, radius: abs(radius) * absScale)

    case let .rectangle(center, size):
      let worldCenter = basis.apply(to: center)
      let axisX = CGVector(dx: basis.cosine, dy: basis.sine)
      let axisY = CGVector(dx: -basis.sine, dy: basis.cosine)
      let halfWidth = abs(size.width) * 0.5 * absScale
      let halfHeight = abs(size.height) * 0.5 * absScale
      let extentX = abs(axisX.dx) * halfWidth + abs(axisY.dx) * halfHeight
      let extentY = abs(axisX.dy) * halfWidth + abs(axisY.dy) * halfHeight
      return .obb(
        center: worldCenter,
        axisX: axisX,
        axisY: axisY,
        halfWidth: halfWidth,
        halfHeight: halfHeight,
        minX: worldCenter.x - extentX,
        minY: worldCenter.y - extentY,
        maxX: worldCenter.x + extentX,
        maxY: worldCenter.y + extentY,
      )

    default:
      var overallMinX = CGFloat.greatestFiniteMagnitude
      var overallMinY = CGFloat.greatestFiniteMagnitude
      var overallMaxX = -CGFloat.greatestFiniteMagnitude
      var overallMaxY = -CGFloat.greatestFiniteMagnitude

      var pieces: [WorldCollisionPolygon] = []
      pieces.reserveCapacity(polygons.count)

      for polygon in polygons where polygon.points.isEmpty == false {
        var pieceMinX = CGFloat.greatestFiniteMagnitude
        var pieceMinY = CGFloat.greatestFiniteMagnitude
        var pieceMaxX = -CGFloat.greatestFiniteMagnitude
        var pieceMaxY = -CGFloat.greatestFiniteMagnitude

        var worldPoints: [CGPoint] = []
        worldPoints.reserveCapacity(polygon.points.count)
        for point in polygon.points {
          let worldPoint = basis.apply(to: point)
          worldPoints.append(worldPoint)
          pieceMinX = min(pieceMinX, worldPoint.x)
          pieceMinY = min(pieceMinY, worldPoint.y)
          pieceMaxX = max(pieceMaxX, worldPoint.x)
          pieceMaxY = max(pieceMaxY, worldPoint.y)
        }

        var worldAxes: [CGVector] = []
        var worldProjections: [CollisionPolygon.ProjectionRange] = []
        worldAxes.reserveCapacity(polygon.localUnitAxes.count)
        worldProjections.reserveCapacity(polygon.localUnitAxes.count)

        for index in polygon.localUnitAxes.indices {
          let localAxis = polygon.localUnitAxes[index]
          let worldAxis = rotate(localAxis, cosine: basis.cosine, sine: basis.sine)
          let positionProjection = dot(basis.position, worldAxis)
          let localRange = polygon.localAxisProjections[index]
          let scaledMin: CGFloat
          let scaledMax: CGFloat
          if basis.scale >= 0 {
            scaledMin = localRange.min * basis.scale + positionProjection
            scaledMax = localRange.max * basis.scale + positionProjection
          } else {
            scaledMin = localRange.max * basis.scale + positionProjection
            scaledMax = localRange.min * basis.scale + positionProjection
          }
          worldAxes.append(worldAxis)
          worldProjections.append(.init(min: scaledMin, max: scaledMax))
        }

        overallMinX = min(overallMinX, pieceMinX)
        overallMinY = min(overallMinY, pieceMinY)
        overallMaxX = max(overallMaxX, pieceMaxX)
        overallMaxY = max(overallMaxY, pieceMaxY)

        pieces.append(
          WorldCollisionPolygon(
            worldPoints: worldPoints,
            worldUnitAxes: worldAxes,
            worldAxisProjections: worldProjections,
            worldCenter: basis.apply(to: polygon.localCenter),
            worldBoundingRadius: polygon.localBoundingRadius * absScale,
            minX: pieceMinX,
            minY: pieceMinY,
            maxX: pieceMaxX,
            maxY: pieceMaxY,
          ),
        )
      }

      if pieces.isEmpty {
        overallMinX = basis.position.x
        overallMinY = basis.position.y
        overallMaxX = basis.position.x
        overallMaxY = basis.position.y
      }

      return .polygons(
        minX: overallMinX,
        minY: overallMinY,
        maxX: overallMaxX,
        maxY: overallMaxY,
        pieces: pieces,
      )
    }
  }

  /// Exact analytic intersection test between a circle and an oriented bounding box (OBB).
  @inline(__always)
  static func circleIntersectsOBB(
    circleCenter: CGPoint,
    circleRadius: CGFloat,
    obbCenter: CGPoint,
    axisX: CGVector,
    axisY: CGVector,
    halfWidth: CGFloat,
    halfHeight: CGFloat,
    buffer: CGFloat = 0,
  ) -> Bool {
    let deltaX = circleCenter.x - obbCenter.x
    let deltaY = circleCenter.y - obbCenter.y
    let localX = deltaX * axisX.dx + deltaY * axisX.dy
    let localY = deltaX * axisY.dx + deltaY * axisY.dy

    let clampedX = max(-halfWidth, min(halfWidth, localX))
    let clampedY = max(-halfHeight, min(halfHeight, localY))
    let diffX = localX - clampedX
    let diffY = localY - clampedY
    let totalRadius = max(circleRadius, 0) + max(buffer, 0)
    return diffX * diffX + diffY * diffY <= totalRadius * totalRadius
  }

  /// Closed-form 4-axis SAT intersection test between two oriented bounding boxes (OBBs).
  @inline(__always)
  static func obbIntersectsOBB(
    centerA: CGPoint,
    axisXA: CGVector,
    axisYA: CGVector,
    halfWidthA: CGFloat,
    halfHeightA: CGFloat,
    centerB: CGPoint,
    axisXB: CGVector,
    axisYB: CGVector,
    halfWidthB: CGFloat,
    halfHeightB: CGFloat,
    buffer: CGFloat = 0,
  ) -> Bool {
    let resolvedBuffer = max(buffer, 0)
    let deltaX = centerB.x - centerA.x
    let deltaY = centerB.y - centerA.y

    // Since (axisXA, axisYA) and (axisXB, axisYB) are orthonormal bases,
    // |dot(axisXA, axisXB)| == |dot(axisYA, axisYB)| and |dot(axisXA, axisYB)| == |dot(axisYA, axisXB)|.
    let absR00 = abs(axisXA.dx * axisXB.dx + axisXA.dy * axisXB.dy)
    let absR01 = abs(axisXA.dx * axisYB.dx + axisXA.dy * axisYB.dy)

    // Axis 1: A.x
    let tXA = abs(deltaX * axisXA.dx + deltaY * axisXA.dy)
    if tXA > halfWidthA + halfWidthB * absR00 + halfHeightB * absR01 + resolvedBuffer {
      return false
    }

    // Axis 2: A.y
    let tYA = abs(deltaX * axisYA.dx + deltaY * axisYA.dy)
    if tYA > halfHeightA + halfWidthB * absR01 + halfHeightB * absR00 + resolvedBuffer {
      return false
    }

    // Axis 3: B.x
    let tXB = abs(deltaX * axisXB.dx + deltaY * axisXB.dy)
    if tXB > halfWidthB + halfWidthA * absR00 + halfHeightA * absR01 + resolvedBuffer {
      return false
    }

    // Axis 4: B.y
    let tYB = abs(deltaX * axisYB.dx + deltaY * axisYB.dy)
    if tYB > halfHeightB + halfWidthA * absR01 + halfHeightA * absR00 + resolvedBuffer {
      return false
    }

    return true
  }

  /// Exact intersection test between a circle and a world-space convex polygon (with optional wrap offset on the
  /// polygon).
  static func circleIntersectsWorldPolygon(
    circleCenter: CGPoint,
    circleRadius: CGFloat,
    polygon: WorldCollisionPolygon,
    polygonOffset: CGPoint = .zero,
    buffer: CGFloat = 0,
  ) -> Bool {
    let points = polygon.worldPoints
    let count = points.count
    guard count >= 3 else { return false }

    let totalRadius = max(circleRadius, 0) + max(buffer, 0)
    let totalRadiusSquared = totalRadius * totalRadius

    // Quick piece-level bounding circle rejection.
    let pieceCenterX = polygon.worldCenter.x + polygonOffset.x
    let pieceCenterY = polygon.worldCenter.y + polygonOffset.y
    let centerDeltaX = circleCenter.x - pieceCenterX
    let centerDeltaY = circleCenter.y - pieceCenterY
    let combinedPieceRadius = polygon.worldBoundingRadius + totalRadius
    guard centerDeltaX * centerDeltaX + centerDeltaY * centerDeltaY <= combinedPieceRadius * combinedPieceRadius else {
      return false
    }

    // Shift circle into un-offset world space of the polygon.
    let queryX = circleCenter.x - polygonOffset.x
    let queryY = circleCenter.y - polygonOffset.y

    return pointWithinDistanceOfConvexPolygon(
      queryX: queryX,
      queryY: queryY,
      points: points,
      radiusSquared: totalRadiusSquared,
    )
  }

  /// Exact intersection test between a circle and a local-space convex polygon under a transform basis.
  static func circleIntersectsLocalPolygon(
    circleCenter: CGPoint,
    circleRadius: CGFloat,
    polygon: CollisionPolygon,
    polygonBasis: CollisionTransformBasis,
    buffer: CGFloat = 0,
  ) -> Bool {
    let points = polygon.points
    let count = points.count
    guard count >= 3 else { return false }

    let absScale = abs(polygonBasis.scale)
    guard absScale > polygonEpsilon else {
      let deltaX = circleCenter.x - polygonBasis.position.x
      let deltaY = circleCenter.y - polygonBasis.position.y
      let totalRadius = max(circleRadius, 0) + max(buffer, 0)
      return deltaX * deltaX + deltaY * deltaY <= totalRadius * totalRadius
    }

    // Transform the circle center into polygon's local space so we test against un-transformed vertices (zero allocs).
    let deltaX = circleCenter.x - polygonBasis.position.x
    let deltaY = circleCenter.y - polygonBasis.position.y
    let invScale = 1 / polygonBasis.scale
    let localQueryX = (deltaX * polygonBasis.cosine + deltaY * polygonBasis.sine) * invScale
    let localQueryY = (-deltaX * polygonBasis.sine + deltaY * polygonBasis.cosine) * invScale
    let localRadius = (max(circleRadius, 0) + max(buffer, 0)) / absScale

    let centerDeltaX = localQueryX - polygon.localCenter.x
    let centerDeltaY = localQueryY - polygon.localCenter.y
    let combinedLocalRadius = polygon.localBoundingRadius + localRadius
    guard centerDeltaX * centerDeltaX + centerDeltaY * centerDeltaY <= combinedLocalRadius * combinedLocalRadius else {
      return false
    }

    return pointWithinDistanceOfConvexPolygon(
      queryX: localQueryX,
      queryY: localQueryY,
      points: points,
      radiusSquared: localRadius * localRadius,
    )
  }

  /// Fast zero-trig, zero-allocation SAT test between a candidate's local convex polygons and a placed collider's
  /// cached world polygons.
  static func localPolygonsIntersectWorldPolygons(
    localPolygonsA: [CollisionPolygon],
    basisA: CollisionTransformBasis,
    worldPolygonsB: [WorldCollisionPolygon],
    offsetB: CGPoint = .zero,
    buffer: CGFloat = 0,
  ) -> Bool {
    guard localPolygonsA.isEmpty == false, worldPolygonsB.isEmpty == false else { return false }

    let resolvedBuffer = max(buffer, 0)
    let absScaleA = abs(basisA.scale)

    // Traverse pieces, axes and points by index. Iterators dominate dense placement in Debug.
    var indexA = 0
    while indexA < localPolygonsA.count {
      let polygonA = localPolygonsA[indexA]
      indexA += 1
      guard !polygonA.points.isEmpty else { continue }

      let centerA = basisA.apply(to: polygonA.localCenter)
      let radiusA = polygonA.localBoundingRadius * absScaleA + resolvedBuffer

      var indexB = 0
      while indexB < worldPolygonsB.count {
        let polygonB = worldPolygonsB[indexB]
        indexB += 1
        guard !polygonB.worldPoints.isEmpty else { continue }

        let centerBX = polygonB.worldCenter.x + offsetB.x
        let centerBY = polygonB.worldCenter.y + offsetB.y
        let deltaX = centerA.x - centerBX
        let deltaY = centerA.y - centerBY
        let combinedRadius = radiusA + polygonB.worldBoundingRadius
        guard deltaX * deltaX + deltaY * deltaY <= combinedRadius * combinedRadius else { continue }

        if localPolygonIntersectsWorldPolygon(
          polygonA,
          basisA: basisA,
          worldPolygonB: polygonB,
          offsetB: offsetB,
          buffer: resolvedBuffer,
        ) {
          return true
        }
      }
    }

    return false
  }

  /// A polygon's projection can only grow as we include more vertices. Two vertices spaced apart in
  /// the list often prove overlap on this axis. If they miss, only the full range can prove separation.
  ///
  /// Callers must exclude empty pieces.
  private static func projectionOverlaps(
    _ points: [CGPoint],
    axis: CGVector,
    scale: CGFloat = 1,
    translation: CGFloat,
    lower: CGFloat,
    upper: CGFloat,
    buffer: CGFloat,
  ) -> Bool {
    let firstProjection = dot(points[0], axis)

    // For triangles this shortcut would save at most one projection.
    if points.count > 3 {
      let acrossProjection = dot(points[points.count / 2], axis)
      let start = firstProjection * scale + translation, end = acrossProjection * scale + translation
      if min(start, end) <= upper + buffer, max(start, end) + buffer >= lower { return true }
    }

    // Match a full scan even if the first projection is non-finite.
    let limit = CGFloat.greatestFiniteMagnitude
    var minimum = firstProjection < limit ? firstProjection : limit
    var maximum = firstProjection > -limit ? firstProjection : -limit

    var index = 1
    while index < points.count {
      let value = dot(points[index], axis)
      if value < minimum { minimum = value }
      if value > maximum { maximum = value }
      index += 1
    }
    let low = (scale >= 0 ? minimum : maximum) * scale + translation
    let high = (scale >= 0 ? maximum : minimum) * scale + translation
    return !(upper + buffer < low || high + buffer < lower)
  }

  /// Fast zero-trig, zero-allocation SAT test between one local convex polygon and one cached world polygon.
  static func localPolygonIntersectsWorldPolygon(
    _ polygonA: CollisionPolygon,
    basisA: CollisionTransformBasis,
    worldPolygonB: WorldCollisionPolygon,
    offsetB: CGPoint = .zero,
    buffer: CGFloat = 0,
  ) -> Bool {
    let pointsA = polygonA.points
    let pointsB = worldPolygonB.worldPoints
    guard pointsA.isEmpty == false, pointsB.isEmpty == false else { return false }

    // 1. Test A's axes (A's projection is O(1) from localAxisProjections).
    var axisIndex = 0
    while axisIndex < polygonA.localUnitAxes.count {
      let localAxisA = polygonA.localUnitAxes[axisIndex]
      let worldAxis = rotate(localAxisA, cosine: basisA.cosine, sine: basisA.sine)
      let posProjA = dot(basisA.position, worldAxis)
      let localRangeA = polygonA.localAxisProjections[axisIndex]
      axisIndex += 1

      let minA: CGFloat
      let maxA: CGFloat
      if basisA.scale >= 0 {
        minA = localRangeA.min * basisA.scale + posProjA
        maxA = localRangeA.max * basisA.scale + posProjA
      } else {
        minA = localRangeA.max * basisA.scale + posProjA
        maxA = localRangeA.min * basisA.scale + posProjA
      }

      guard projectionOverlaps(
        pointsB, axis: worldAxis, translation: dot(offsetB, worldAxis), lower: minA, upper: maxA, buffer: buffer,
      ) else { return false }
    }

    // 2. Test B's axes (B's projection is O(1) from worldAxisProjections).
    axisIndex = 0
    while axisIndex < worldPolygonB.worldUnitAxes.count {
      let worldAxisB = worldPolygonB.worldUnitAxes[axisIndex]
      let offsetProjB = dot(offsetB, worldAxisB)
      let rangeB = worldPolygonB.worldAxisProjections[axisIndex]
      axisIndex += 1
      let minB = rangeB.min + offsetProjB
      let maxB = rangeB.max + offsetProjB

      // Inverse-rotate worldAxisB into A's local space.
      let axisInLocalA = rotate(worldAxisB, cosine: basisA.cosine, sine: -basisA.sine)
      guard projectionOverlaps(
        pointsA, axis: axisInLocalA, scale: basisA.scale, translation: dot(basisA.position, worldAxisB),
        lower: minB, upper: maxB, buffer: buffer,
      ) else { return false }
    }

    return true
  }

  /// Fast SAT test between an OBB and cached world-space polygons (zero trig, zero allocations).
  static func obbIntersectsWorldPolygons(
    obbCenter: CGPoint,
    axisX: CGVector,
    axisY: CGVector,
    halfWidth: CGFloat,
    halfHeight: CGFloat,
    worldPolygons: [WorldCollisionPolygon],
    offsetB: CGPoint = .zero,
    buffer: CGFloat = 0,
  ) -> Bool {
    guard worldPolygons.isEmpty == false else { return false }

    let resolvedBuffer = max(buffer, 0)
    let obbRadius = hypot(halfWidth, halfHeight) + resolvedBuffer

    for polygon in worldPolygons where polygon.worldPoints.isEmpty == false {
      let centerBX = polygon.worldCenter.x + offsetB.x
      let centerBY = polygon.worldCenter.y + offsetB.y
      let deltaX = obbCenter.x - centerBX
      let deltaY = obbCenter.y - centerBY
      let combinedRadius = obbRadius + polygon.worldBoundingRadius
      guard deltaX * deltaX + deltaY * deltaY <= combinedRadius * combinedRadius else { continue }

      if obbIntersectsWorldPolygon(
        obbCenter: obbCenter,
        axisX: axisX,
        axisY: axisY,
        halfWidth: halfWidth,
        halfHeight: halfHeight,
        worldPolygon: polygon,
        offsetB: offsetB,
        buffer: resolvedBuffer,
      ) {
        return true
      }
    }

    return false
  }

  /// Single-piece OBB vs cached world polygon SAT test.
  static func obbIntersectsWorldPolygon(
    obbCenter: CGPoint,
    axisX: CGVector,
    axisY: CGVector,
    halfWidth: CGFloat,
    halfHeight: CGFloat,
    worldPolygon: WorldCollisionPolygon,
    offsetB: CGPoint = .zero,
    buffer: CGFloat = 0,
  ) -> Bool {
    let pointsB = worldPolygon.worldPoints
    guard pointsB.isEmpty == false else { return false }

    let x = dot(obbCenter, axisX)
    guard projectionOverlaps(
      pointsB, axis: axisX, translation: dot(offsetB, axisX), lower: x - halfWidth, upper: x + halfWidth,
      buffer: buffer,
    ) else { return false }

    let y = dot(obbCenter, axisY)
    guard projectionOverlaps(
      pointsB, axis: axisY, translation: dot(offsetB, axisY), lower: y - halfHeight, upper: y + halfHeight,
      buffer: buffer,
    ) else { return false }

    // Polygon axes (O(1) for both OBB and cached world polygon!)
    var axisIndex = 0
    while axisIndex < worldPolygon.worldUnitAxes.count {
      let axis = worldPolygon.worldUnitAxes[axisIndex]
      let offsetProjB = dot(offsetB, axis)
      let rangeB = worldPolygon.worldAxisProjections[axisIndex]
      axisIndex += 1
      let minB = rangeB.min + offsetProjB
      let maxB = rangeB.max + offsetProjB

      let centerProjA = dot(obbCenter, axis)
      let radiusA = abs(axis.dx * axisX.dx + axis.dy * axisX.dy) * halfWidth +
        abs(axis.dx * axisY.dx + axis.dy * axisY.dy) * halfHeight
      let minA = centerProjA - radiusA
      let maxA = centerProjA + radiusA

      if maxA + buffer < minB || maxB + buffer < minA {
        return false
      }
    }

    return true
  }

  /// Fast SAT test between candidate's local convex polygons and a placed OBB.
  static func localPolygonsIntersectOBB(
    localPolygonsA: [CollisionPolygon],
    basisA: CollisionTransformBasis,
    obbCenter: CGPoint,
    axisX: CGVector,
    axisY: CGVector,
    halfWidth: CGFloat,
    halfHeight: CGFloat,
    buffer: CGFloat = 0,
  ) -> Bool {
    guard localPolygonsA.isEmpty == false else { return false }

    let resolvedBuffer = max(buffer, 0)
    let absScaleA = abs(basisA.scale)
    let obbRadius = hypot(halfWidth, halfHeight) + resolvedBuffer

    for polygonA in localPolygonsA where polygonA.points.isEmpty == false {
      let centerA = basisA.apply(to: polygonA.localCenter)
      let deltaX = centerA.x - obbCenter.x
      let deltaY = centerA.y - obbCenter.y
      let combinedRadius = polygonA.localBoundingRadius * absScaleA + obbRadius
      guard deltaX * deltaX + deltaY * deltaY <= combinedRadius * combinedRadius else { continue }

      if localPolygonIntersectsOBB(
        polygonA,
        basisA: basisA,
        obbCenter: obbCenter,
        axisX: axisX,
        axisY: axisY,
        halfWidth: halfWidth,
        halfHeight: halfHeight,
        buffer: resolvedBuffer,
      ) {
        return true
      }
    }

    return false
  }

  private static func localPolygonIntersectsOBB(
    _ polygonA: CollisionPolygon,
    basisA: CollisionTransformBasis,
    obbCenter: CGPoint,
    axisX: CGVector,
    axisY: CGVector,
    halfWidth: CGFloat,
    halfHeight: CGFloat,
    buffer: CGFloat,
  ) -> Bool {
    let pointsA = polygonA.points

    // 1. Test A's axes (O(1) for both A and OBB!).
    var axisIndex = 0
    while axisIndex < polygonA.localUnitAxes.count {
      let localAxisA = polygonA.localUnitAxes[axisIndex]
      let worldAxis = rotate(localAxisA, cosine: basisA.cosine, sine: basisA.sine)
      let posProjA = dot(basisA.position, worldAxis)
      let localRangeA = polygonA.localAxisProjections[axisIndex]
      axisIndex += 1

      let minA: CGFloat
      let maxA: CGFloat
      if basisA.scale >= 0 {
        minA = localRangeA.min * basisA.scale + posProjA
        maxA = localRangeA.max * basisA.scale + posProjA
      } else {
        minA = localRangeA.max * basisA.scale + posProjA
        maxA = localRangeA.min * basisA.scale + posProjA
      }

      let centerProjB = dot(obbCenter, worldAxis)
      let radiusB = abs(worldAxis.dx * axisX.dx + worldAxis.dy * axisX.dy) * halfWidth +
        abs(worldAxis.dx * axisY.dx + worldAxis.dy * axisY.dy) * halfHeight
      if maxA + buffer < centerProjB - radiusB || centerProjB + radiusB + buffer < minA {
        return false
      }
    }

    // 2. Test OBB X and Y axes.
    func crosses(_ axis: CGVector, _ halfExtent: CGFloat) -> Bool {
      let axisInLocalA = rotate(axis, cosine: basisA.cosine, sine: -basisA.sine)
      let center = dot(obbCenter, axis)
      return projectionOverlaps(
        pointsA, axis: axisInLocalA, scale: basisA.scale, translation: dot(basisA.position, axis),
        lower: center - halfExtent, upper: center + halfExtent, buffer: buffer,
      )
    }
    return crosses(axisX, halfWidth) && crosses(axisY, halfHeight)
  }

  /// Checks whether `(queryX, queryY)` is inside a convex polygon or within `sqrt(radiusSquared)` of any edge.
  private static func pointWithinDistanceOfConvexPolygon(
    queryX: CGFloat,
    queryY: CGFloat,
    points: [CGPoint],
    radiusSquared: CGFloat,
  ) -> Bool {
    let count = points.count
    var hasPositiveCross = false
    var hasNegativeCross = false
    var minimumDistanceSquared = CGFloat.greatestFiniteMagnitude

    var previous = points[count - 1]
    for current in points {
      let edgeX = current.x - previous.x
      let edgeY = current.y - previous.y
      let toQueryX = queryX - previous.x
      let toQueryY = queryY - previous.y

      let cross = edgeX * toQueryY - edgeY * toQueryX
      if cross > polygonEpsilon {
        hasPositiveCross = true
      } else if cross < -polygonEpsilon {
        hasNegativeCross = true
      }

      let edgeLengthSquared = edgeX * edgeX + edgeY * edgeY
      let distSq: CGFloat
      if edgeLengthSquared <= polygonEpsilon {
        distSq = toQueryX * toQueryX + toQueryY * toQueryY
      } else {
        let t = max(0, min(1, (toQueryX * edgeX + toQueryY * edgeY) / edgeLengthSquared))
        let diffX = toQueryX - t * edgeX
        let diffY = toQueryY - t * edgeY
        distSq = diffX * diffX + diffY * diffY
      }

      if distSq <= radiusSquared {
        return true
      }
      if distSq < minimumDistanceSquared {
        minimumDistanceSquared = distSq
      }

      previous = current
    }

    // If all cross products had the same sign (none mixed), the point is inside the convex polygon.
    if (hasPositiveCross && hasNegativeCross) == false {
      return true
    }

    return minimumDistanceSquared <= radiusSquared
  }

  /// Fast broad-phase check using bounding circles.
  static func boundingCirclesIntersect(
    shapeA: CollisionShape,
    transformA: CollisionTransform,
    shapeB: CollisionShape,
    transformB: CollisionTransform,
  ) -> Bool {
    let radiusA = shapeA.boundingRadius(atScale: transformA.scale)
    let radiusB = shapeB.boundingRadius(atScale: transformB.scale)
    let combinedRadius = radiusA + radiusB

    let deltaX = transformA.position.x - transformB.position.x
    let deltaY = transformA.position.y - transformB.position.y
    let distanceSquared = deltaX * deltaX + deltaY * deltaY

    return distanceSquared < combinedRadius * combinedRadius
  }

  /// Separating Axis Theorem intersection with optional buffer padding.
  static func polygonsIntersect(
    _ polygonA: [CGPoint],
    transformA: CollisionTransform,
    _ polygonB: [CGPoint],
    transformB: CollisionTransform,
    buffer: CGFloat = 0,
  ) -> Bool {
    polygonsIntersect(
      CollisionPolygon(points: polygonA),
      transformA: transformA,
      CollisionPolygon(points: polygonB),
      transformB: transformB,
      buffer: buffer,
    )
  }

  /// Separating Axis Theorem intersection with optional buffer padding.
  ///
  /// This overload accepts cached polygon data to avoid repeated allocations and recomputation.
  static func polygonsIntersect(
    _ polygonA: CollisionPolygon,
    transformA: CollisionTransform,
    _ polygonB: CollisionPolygon,
    transformB: CollisionTransform,
    buffer: CGFloat = 0,
  ) -> Bool {
    guard !polygonA.points.isEmpty, !polygonB.points.isEmpty else { return false }

    let halfBuffer = max(buffer, 0) / 2

    let cosineRotationA = cos(transformA.rotation)
    let sineRotationA = sin(transformA.rotation)
    let cosineRotationB = cos(transformB.rotation)
    let sineRotationB = sin(transformB.rotation)

    let rotationDifference = transformA.rotation - transformB.rotation
    let cosineRotationDifference = cos(rotationDifference)
    let sineRotationDifference = sin(rotationDifference)

    let positionA = transformA.position
    let positionB = transformB.position

    // Axes derived from polygon A edges (in A-local space).
    for axisInLocalSpaceA in polygonA.localUnitAxes {
      let axisInWorldSpace = rotate(axisInLocalSpaceA, cosine: cosineRotationA, sine: sineRotationA)
      let axisInLocalSpaceB = rotate(
        axisInLocalSpaceA,
        cosine: cosineRotationDifference,
        sine: sineRotationDifference,
      )

      let positionProjectionA = dot(positionA, axisInWorldSpace)
      let positionProjectionB = dot(positionB, axisInWorldSpace)

      let projectionA = projectionRange(
        of: polygonA.points,
        onto: axisInLocalSpaceA,
        scale: transformA.scale,
        positionProjection: positionProjectionA,
        halfBuffer: halfBuffer,
      )
      let projectionB = projectionRange(
        of: polygonB.points,
        onto: axisInLocalSpaceB,
        scale: transformB.scale,
        positionProjection: positionProjectionB,
        halfBuffer: halfBuffer,
      )

      if projectionA.max < projectionB.min || projectionB.max < projectionA.min {
        return false
      }
    }

    // Axes derived from polygon B edges (in B-local space).
    for axisInLocalSpaceB in polygonB.localUnitAxes {
      let axisInWorldSpace = rotate(axisInLocalSpaceB, cosine: cosineRotationB, sine: sineRotationB)
      let axisInLocalSpaceA = rotate(
        axisInLocalSpaceB,
        cosine: cosineRotationDifference,
        sine: -sineRotationDifference,
      )

      let positionProjectionA = dot(positionA, axisInWorldSpace)
      let positionProjectionB = dot(positionB, axisInWorldSpace)

      let projectionA = projectionRange(
        of: polygonA.points,
        onto: axisInLocalSpaceA,
        scale: transformA.scale,
        positionProjection: positionProjectionA,
        halfBuffer: halfBuffer,
      )
      let projectionB = projectionRange(
        of: polygonB.points,
        onto: axisInLocalSpaceB,
        scale: transformB.scale,
        positionProjection: positionProjectionB,
        halfBuffer: halfBuffer,
      )

      if projectionA.max < projectionB.min || projectionB.max < projectionA.min {
        return false
      }
    }

    return true
  }

  static func polygonsIntersect(
    _ polygonsA: [CollisionPolygon],
    transformA: CollisionTransform,
    _ polygonsB: [CollisionPolygon],
    transformB: CollisionTransform,
    buffer: CGFloat = 0,
  ) -> Bool {
    guard !polygonsA.isEmpty, !polygonsB.isEmpty else { return false }

    let halfBuffer = max(buffer, 0) / 2
    let basisA = CollisionTransformBasis(transform: transformA)
    let basisB = CollisionTransformBasis(transform: transformB)
    let absScaleA = abs(basisA.scale)
    let absScaleB = abs(basisB.scale)

    for polygonA in polygonsA {
      let centerA = basisA.apply(to: polygonA.localCenter)
      let radiusA = polygonA.localBoundingRadius * absScaleA + halfBuffer

      for polygonB in polygonsB {
        let centerB = basisB.apply(to: polygonB.localCenter)
        let radiusB = polygonB.localBoundingRadius * absScaleB + halfBuffer
        let deltaX = centerA.x - centerB.x
        let deltaY = centerA.y - centerB.y
        let distanceSquared = deltaX * deltaX + deltaY * deltaY
        let combinedRadius = radiusA + radiusB

        guard distanceSquared <= combinedRadius * combinedRadius else { continue }

        if polygonsIntersect(
          polygonA,
          basisA: basisA,
          polygonB,
          basisB: basisB,
          buffer: buffer,
        ) {
          return true
        }
      }
    }

    return false
  }

  /// Separating Axis Theorem intersection using precomputed transform bases and cached local projections.
  private static func polygonsIntersect(
    _ polygonA: CollisionPolygon,
    basisA: CollisionTransformBasis,
    _ polygonB: CollisionPolygon,
    basisB: CollisionTransformBasis,
    buffer: CGFloat,
  ) -> Bool {
    guard !polygonA.points.isEmpty, !polygonB.points.isEmpty else { return false }

    let resolvedBuffer = max(buffer, 0)
    // cos(A - B) and sin(A - B) from precomputed bases (zero trig calls!).
    let cosDiff = basisA.cosine * basisB.cosine + basisA.sine * basisB.sine
    let sinDiff = basisA.sine * basisB.cosine - basisA.cosine * basisB.sine

    for axisIndex in polygonA.localUnitAxes.indices {
      let axisInLocalA = polygonA.localUnitAxes[axisIndex]
      let axisInWorld = rotate(axisInLocalA, cosine: basisA.cosine, sine: basisA.sine)
      let axisInLocalB = rotate(axisInLocalA, cosine: cosDiff, sine: sinDiff)

      let posProjA = dot(basisA.position, axisInWorld)
      let posProjB = dot(basisB.position, axisInWorld)

      let localRangeA = polygonA.localAxisProjections[axisIndex]
      let minA = (basisA.scale >= 0 ? localRangeA.min : localRangeA.max) * basisA.scale + posProjA
      let maxA = (basisA.scale >= 0 ? localRangeA.max : localRangeA.min) * basisA.scale + posProjA
      let projectionB = projectionRange(
        of: polygonB.points,
        onto: axisInLocalB,
        scale: basisB.scale,
        positionProjection: posProjB,
        halfBuffer: 0,
      )

      if maxA + resolvedBuffer < projectionB.min || projectionB.max + resolvedBuffer < minA {
        return false
      }
    }

    for axisIndex in polygonB.localUnitAxes.indices {
      let axisInLocalB = polygonB.localUnitAxes[axisIndex]
      let axisInWorld = rotate(axisInLocalB, cosine: basisB.cosine, sine: basisB.sine)
      let axisInLocalA = rotate(axisInLocalB, cosine: cosDiff, sine: -sinDiff)

      let posProjA = dot(basisA.position, axisInWorld)
      let posProjB = dot(basisB.position, axisInWorld)

      let localRangeB = polygonB.localAxisProjections[axisIndex]
      let minB = (basisB.scale >= 0 ? localRangeB.min : localRangeB.max) * basisB.scale + posProjB
      let maxB = (basisB.scale >= 0 ? localRangeB.max : localRangeB.min) * basisB.scale + posProjB
      let projectionA = projectionRange(
        of: polygonA.points,
        onto: axisInLocalA,
        scale: basisA.scale,
        positionProjection: posProjA,
        halfBuffer: 0,
      )

      if projectionA.max + resolvedBuffer < minB || maxB + resolvedBuffer < projectionA.min {
        return false
      }
    }

    return true
  }
}
