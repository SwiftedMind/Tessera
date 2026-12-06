// By Dennis Müller

import CoreGraphics
import SwiftUI

/// A polygon plus cached data to speed up collision checks.
struct CollisionPolygon: Sendable {
  struct ProjectionRange: Sendable {
    var min: CGFloat
    var max: CGFloat
  }

  var points: [CGPoint]
  var localUnitAxes: [CGVector]
  var localAxisProjections: [ProjectionRange]
  var localCenter: CGPoint
  var localBoundingRadius: CGFloat
  var localMaskSamplePoints: [CGPoint]

  init(points: [CGPoint]) {
    self.points = points
    let axes = CollisionMath.separatingAxes(for: points)
    localUnitAxes = axes
    localAxisProjections = CollisionMath.localProjections(of: points, onto: axes)
    localCenter = CollisionMath.polygonCenter(for: points)
    localBoundingRadius = CollisionMath.maximumDistance(from: localCenter, in: points)
    localMaskSamplePoints = CollisionMath.maskSamplePoints(
      for: points,
      localCenter: localCenter,
    )
  }
}

/// Precomputed trigonometric basis for a collision transform to avoid repeated `cos`/`sin` calls.
struct CollisionTransformBasis: Sendable {
  var position: CGPoint
  var rotation: CGFloat
  var scale: CGFloat
  var cosine: CGFloat
  var sine: CGFloat

  init(transform: CollisionTransform) {
    position = transform.position
    rotation = transform.rotation
    scale = transform.scale
    cosine = cos(transform.rotation)
    sine = sin(transform.rotation)
  }

  @inline(__always)
  func apply(to point: CGPoint) -> CGPoint {
    let scaledX = point.x * scale
    let scaledY = point.y * scale
    return CGPoint(
      x: scaledX * cosine - scaledY * sine + position.x,
      y: scaledX * sine + scaledY * cosine + position.y,
    )
  }
}

/// Pre-transformed world-space convex polygon piece cached on placed colliders.
struct WorldCollisionPolygon: Sendable {
  var worldPoints: [CGPoint]
  var worldUnitAxes: [CGVector]
  var worldAxisProjections: [CollisionPolygon.ProjectionRange]
  var worldCenter: CGPoint
  var worldBoundingRadius: CGFloat
  var minX: CGFloat
  var minY: CGFloat
  var maxX: CGFloat
  var maxY: CGFloat
}

/// World-space cached collision representation for placed colliders and analytic fast paths.
enum PreparedCollisionGeometry: Sendable {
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

/// Helper functions for shape-aware collision checks.
enum CollisionMath {
  /// Applies a transform to a point in local space to produce world-space coordinates.
  static func applyTransform(_ point: CGPoint, using transform: CollisionTransform) -> CGPoint {
    let scaledX = point.x * transform.scale
    let scaledY = point.y * transform.scale

    let cosineRotation = cos(transform.rotation)
    let sineRotation = sin(transform.rotation)

    let rotatedX = scaledX * cosineRotation - scaledY * sineRotation
    let rotatedY = scaledX * sineRotation + scaledY * cosineRotation

    return CGPoint(
      x: rotatedX + transform.position.x,
      y: rotatedY + transform.position.y,
    )
  }

  /// Applies a transform using precomputed `cos`/`sin` values.
  @inline(__always)
  static func applyTransform(
    _ point: CGPoint,
    position: CGPoint,
    scale: CGFloat,
    cosine: CGFloat,
    sine: CGFloat,
  ) -> CGPoint {
    let scaledX = point.x * scale
    let scaledY = point.y * scale
    return CGPoint(
      x: scaledX * cosine - scaledY * sine + position.x,
      y: scaledX * sine + scaledY * cosine + position.y,
    )
  }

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

    for polygonA in localPolygonsA where polygonA.points.isEmpty == false {
      let centerA = basisA.apply(to: polygonA.localCenter)
      let radiusA = polygonA.localBoundingRadius * absScaleA + resolvedBuffer

      for polygonB in worldPolygonsB where polygonB.worldPoints.isEmpty == false {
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
    for axisIndex in polygonA.localUnitAxes.indices {
      let localAxisA = polygonA.localUnitAxes[axisIndex]
      let worldAxis = rotate(localAxisA, cosine: basisA.cosine, sine: basisA.sine)
      let posProjA = dot(basisA.position, worldAxis)
      let localRangeA = polygonA.localAxisProjections[axisIndex]

      let minA: CGFloat
      let maxA: CGFloat
      if basisA.scale >= 0 {
        minA = localRangeA.min * basisA.scale + posProjA
        maxA = localRangeA.max * basisA.scale + posProjA
      } else {
        minA = localRangeA.max * basisA.scale + posProjA
        maxA = localRangeA.min * basisA.scale + posProjA
      }

      let offsetProjB = dot(offsetB, worldAxis)
      var minB = CGFloat.greatestFiniteMagnitude
      var maxB = -CGFloat.greatestFiniteMagnitude
      for point in pointsB {
        let proj = point.x * worldAxis.dx + point.y * worldAxis.dy
        if proj < minB {
          minB = proj
        }
        if proj > maxB {
          maxB = proj
        }
      }
      minB += offsetProjB
      maxB += offsetProjB

      if maxA + buffer < minB || maxB + buffer < minA {
        return false
      }
    }

    // 2. Test B's axes (B's projection is O(1) from worldAxisProjections).
    for axisIndex in worldPolygonB.worldUnitAxes.indices {
      let worldAxisB = worldPolygonB.worldUnitAxes[axisIndex]
      let offsetProjB = dot(offsetB, worldAxisB)
      let rangeB = worldPolygonB.worldAxisProjections[axisIndex]
      let minB = rangeB.min + offsetProjB
      let maxB = rangeB.max + offsetProjB

      // Inverse-rotate worldAxisB into A's local space.
      let axisInLocalA = rotate(worldAxisB, cosine: basisA.cosine, sine: -basisA.sine)
      let posProjA = dot(basisA.position, worldAxisB)

      var localMinA = CGFloat.greatestFiniteMagnitude
      var localMaxA = -CGFloat.greatestFiniteMagnitude
      for point in pointsA {
        let proj = point.x * axisInLocalA.dx + point.y * axisInLocalA.dy
        if proj < localMinA {
          localMinA = proj
        }
        if proj > localMaxA {
          localMaxA = proj
        }
      }

      let minA: CGFloat
      let maxA: CGFloat
      if basisA.scale >= 0 {
        minA = localMinA * basisA.scale + posProjA
        maxA = localMaxA * basisA.scale + posProjA
      } else {
        minA = localMaxA * basisA.scale + posProjA
        maxA = localMinA * basisA.scale + posProjA
      }

      if maxA + buffer < minB || maxB + buffer < minA {
        return false
      }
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

    // Axis 1: OBB X axis
    do {
      let centerProj = dot(obbCenter, axisX)
      let minA = centerProj - halfWidth
      let maxA = centerProj + halfWidth
      let offsetProjB = dot(offsetB, axisX)
      var minB = CGFloat.greatestFiniteMagnitude
      var maxB = -CGFloat.greatestFiniteMagnitude
      for point in pointsB {
        let proj = point.x * axisX.dx + point.y * axisX.dy
        if proj < minB {
          minB = proj
        }
        if proj > maxB {
          maxB = proj
        }
      }
      if maxA + buffer < minB + offsetProjB || maxB + offsetProjB + buffer < minA {
        return false
      }
    }

    // Axis 2: OBB Y axis
    do {
      let centerProj = dot(obbCenter, axisY)
      let minA = centerProj - halfHeight
      let maxA = centerProj + halfHeight
      let offsetProjB = dot(offsetB, axisY)
      var minB = CGFloat.greatestFiniteMagnitude
      var maxB = -CGFloat.greatestFiniteMagnitude
      for point in pointsB {
        let proj = point.x * axisY.dx + point.y * axisY.dy
        if proj < minB {
          minB = proj
        }
        if proj > maxB {
          maxB = proj
        }
      }
      if maxA + buffer < minB + offsetProjB || maxB + offsetProjB + buffer < minA {
        return false
      }
    }

    // Polygon axes (O(1) for both OBB and cached world polygon!)
    for axisIndex in worldPolygon.worldUnitAxes.indices {
      let axis = worldPolygon.worldUnitAxes[axisIndex]
      let offsetProjB = dot(offsetB, axis)
      let rangeB = worldPolygon.worldAxisProjections[axisIndex]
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
    for axisIndex in polygonA.localUnitAxes.indices {
      let localAxisA = polygonA.localUnitAxes[axisIndex]
      let worldAxis = rotate(localAxisA, cosine: basisA.cosine, sine: basisA.sine)
      let posProjA = dot(basisA.position, worldAxis)
      let localRangeA = polygonA.localAxisProjections[axisIndex]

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
    for (obbAxis, obbHalfExtent) in [(axisX, halfWidth), (axisY, halfHeight)] {
      let axisInLocalA = rotate(obbAxis, cosine: basisA.cosine, sine: -basisA.sine)
      let posProjA = dot(basisA.position, obbAxis)
      var localMinA = CGFloat.greatestFiniteMagnitude
      var localMaxA = -CGFloat.greatestFiniteMagnitude
      for point in pointsA {
        let proj = point.x * axisInLocalA.dx + point.y * axisInLocalA.dy
        if proj < localMinA {
          localMinA = proj
        }
        if proj > localMaxA {
          localMaxA = proj
        }
      }
      let minA: CGFloat
      let maxA: CGFloat
      if basisA.scale >= 0 {
        minA = localMinA * basisA.scale + posProjA
        maxA = localMaxA * basisA.scale + posProjA
      } else {
        minA = localMaxA * basisA.scale + posProjA
        maxA = localMinA * basisA.scale + posProjA
      }
      let centerProjB = dot(obbCenter, obbAxis)
      if maxA + buffer < centerProjB - obbHalfExtent || centerProjB + obbHalfExtent + buffer < minA {
        return false
      }
    }

    return true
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

  static func polygonPointSets(
    for shape: CollisionShape,
    circleSubdivisionCount: Int = 12,
  ) -> [[CGPoint]] {
    switch shape {
    case let .circle(center, radius):
      let steps = max(circleSubdivisionCount, 6)
      return [
        stride(from: 0, to: steps, by: 1).map { step in
          let angle = (Double(step) / Double(steps)) * (2 * Double.pi)
          let cosine = cos(angle)
          let sine = sin(angle)
          return CGPoint(
            x: center.x + radius * CGFloat(cosine),
            y: center.y + radius * CGFloat(sine),
          )
        },
      ]
    case let .rectangle(center, size):
      let halfWidth = size.width / 2
      let halfHeight = size.height / 2
      return [[
        CGPoint(x: center.x - halfWidth, y: center.y - halfHeight),
        CGPoint(x: center.x + halfWidth, y: center.y - halfHeight),
        CGPoint(x: center.x + halfWidth, y: center.y + halfHeight),
        CGPoint(x: center.x - halfWidth, y: center.y + halfHeight),
      ]]
    case let .polygon(points: points):
      return [centeredPointsUsingBounds(points)]
    case let .polygons(pointSets: pointSets):
      return centeredPointSetsUsingBounds(pointSets)
    case let .centeredPolygon(points):
      return [points]
    case let .anchoredPolygon(points: points, anchor: anchor, size: size):
      return [centeredPoints(points, anchor: anchor, size: size)]
    case let .centeredPolygons(points):
      return points
    case let .anchoredPolygons(pointSets: pointSets, anchor: anchor, size: size):
      return centeredPointSets(pointSets, anchor: anchor, size: size)
    }
  }

  static func polygons(
    for shape: CollisionShape,
    circleSubdivisionCount: Int = 12,
  ) -> [CollisionPolygon] {
    let pointSets = polygonPointSets(
      for: shape,
      circleSubdivisionCount: circleSubdivisionCount,
    )

    return pointSets.flatMap { points in
      convexPolygonPointSets(from: points)
        .map { CollisionPolygon(points: $0) }
    }
  }

  static func maskSamplePoints(
    for points: [CGPoint],
    localCenter: CGPoint,
  ) -> [CGPoint] {
    guard points.isEmpty == false else { return [localCenter] }

    var sampledPoints: [CGPoint] = [localCenter]
    sampledPoints.reserveCapacity(1 + points.count * 2)

    for index in points.indices {
      let pointA = points[index]
      let pointB = points[(index + 1) % points.count]
      sampledPoints.append(pointA)
      sampledPoints.append(
        CGPoint(
          x: (pointA.x + pointB.x) / 2,
          y: (pointA.y + pointB.y) / 2,
        ),
      )
    }

    return sampledPoints
  }

  fileprivate static func separatingAxes(for polygon: [CGPoint]) -> [CGVector] {
    guard polygon.count >= 2 else { return [] }

    var axes: [CGVector] = []
    axes.reserveCapacity(polygon.count)
    let parallelThreshold: CGFloat = 0.999_9

    for index in polygon.indices {
      let start = polygon[index]
      let end = polygon[(index + 1) % polygon.count]
      let deltaX = end.x - start.x
      let deltaY = end.y - start.y

      guard deltaX != 0 || deltaY != 0 else { continue }

      let normal = CGVector(dx: -deltaY, dy: deltaX)
      let length = hypot(normal.dx, normal.dy)
      let normalizedAxis = CGVector(dx: normal.dx / length, dy: normal.dy / length)

      // Deduplicate parallel and antiparallel axes (e.g. opposite edges of rectangles/hexagons/circles)
      // because SAT projection along `-axis` is identical to `axis`.
      var isDuplicate = false
      for existing in axes {
        if abs(existing.dx * normalizedAxis.dx + existing.dy * normalizedAxis.dy) >= parallelThreshold {
          isDuplicate = true
          break
        }
      }
      if isDuplicate == false {
        axes.append(normalizedAxis)
      }
    }

    return axes
  }

  fileprivate static func localProjections(
    of points: [CGPoint],
    onto axes: [CGVector],
  ) -> [CollisionPolygon.ProjectionRange] {
    guard points.isEmpty == false else { return [] }

    var ranges: [CollisionPolygon.ProjectionRange] = []
    ranges.reserveCapacity(axes.count)
    for axis in axes {
      var minValue = CGFloat.greatestFiniteMagnitude
      var maxValue = -CGFloat.greatestFiniteMagnitude
      for point in points {
        let value = point.x * axis.dx + point.y * axis.dy
        if value < minValue {
          minValue = value
        }
        if value > maxValue {
          maxValue = value
        }
      }
      ranges.append(.init(min: minValue, max: maxValue))
    }
    return ranges
  }

  private static func projectionRange(
    of polygon: [CGPoint],
    onto axis: CGVector,
    scale: CGFloat,
    positionProjection: CGFloat,
    halfBuffer: CGFloat,
  ) -> (min: CGFloat, max: CGFloat) {
    var minimum = CGFloat.greatestFiniteMagnitude
    var maximum = -CGFloat.greatestFiniteMagnitude

    for point in polygon {
      let localProjection = point.x * axis.dx + point.y * axis.dy
      let projection = localProjection * scale + positionProjection
      minimum = min(minimum, projection)
      maximum = max(maximum, projection)
    }

    return (minimum - halfBuffer, maximum + halfBuffer)
  }

  private static func dot(_ point: CGPoint, _ vector: CGVector) -> CGFloat {
    point.x * vector.dx + point.y * vector.dy
  }

  private static func rotate(_ vector: CGVector, cosine: CGFloat, sine: CGFloat) -> CGVector {
    CGVector(
      dx: vector.dx * cosine - vector.dy * sine,
      dy: vector.dx * sine + vector.dy * cosine,
    )
  }

  private static let polygonEpsilon: CGFloat = 0.000_001

  fileprivate static func polygonCenter(for points: [CGPoint]) -> CGPoint {
    guard points.isEmpty == false else { return .zero }

    var sumX: CGFloat = 0
    var sumY: CGFloat = 0

    for point in points {
      sumX += point.x
      sumY += point.y
    }

    let count = CGFloat(points.count)
    return CGPoint(x: sumX / count, y: sumY / count)
  }

  fileprivate static func maximumDistance(from center: CGPoint, in points: [CGPoint]) -> CGFloat {
    guard points.isEmpty == false else { return 0 }

    return points.map { hypot($0.x - center.x, $0.y - center.y) }.max() ?? 0
  }

  static func centeredPointsUsingBounds(_ points: [CGPoint]) -> [CGPoint] {
    guard let bounds = bounds(for: points) else { return [] }

    let offset = CGPoint(x: -bounds.midX, y: -bounds.midY)
    return points.map { point in
      CGPoint(x: point.x + offset.x, y: point.y + offset.y)
    }
  }

  static func centeredPointSetsUsingBounds(_ pointSets: [[CGPoint]]) -> [[CGPoint]] {
    let allPoints = pointSets.flatMap(\.self)
    guard let bounds = bounds(for: allPoints) else { return pointSets }

    let offset = CGPoint(x: -bounds.midX, y: -bounds.midY)
    return pointSets.map { points in
      points.map { point in
        CGPoint(x: point.x + offset.x, y: point.y + offset.y)
      }
    }
  }

  static func centeredPointSets(
    _ pointSets: [[CGPoint]],
    anchor: UnitPoint,
    size: CGSize,
  ) -> [[CGPoint]] {
    guard pointSets.isEmpty == false else { return [] }

    let anchorPoint = CGPoint(x: size.width * anchor.x, y: size.height * anchor.y)
    let centerPoint = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
    let offset = CGPoint(x: anchorPoint.x - centerPoint.x, y: anchorPoint.y - centerPoint.y)

    return pointSets.map { points in
      points.map { point in
        CGPoint(x: point.x + offset.x, y: point.y + offset.y)
      }
    }
  }

  static func centeredPoints(
    _ points: [CGPoint],
    anchor: UnitPoint,
    size: CGSize,
  ) -> [CGPoint] {
    guard points.isEmpty == false else { return [] }

    let anchorPoint = CGPoint(x: size.width * anchor.x, y: size.height * anchor.y)
    let centerPoint = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
    let offset = CGPoint(x: anchorPoint.x - centerPoint.x, y: anchorPoint.y - centerPoint.y)

    return points.map { point in
      CGPoint(x: point.x + offset.x, y: point.y + offset.y)
    }
  }

  private static func convexPolygonPointSets(from points: [CGPoint]) -> [[CGPoint]] {
    let sanitizedPoints = sanitizePolygonPoints(points)
    guard sanitizedPoints.count >= 3 else { return [] }

    if isConvexPolygon(sanitizedPoints) {
      return [sanitizedPoints]
    }

    if let triangles = triangulatePolygon(sanitizedPoints) {
      return mergeConvexPolygons(triangles)
    }

    let hull = convexHull(from: sanitizedPoints)
    return hull.count >= 3 ? [hull] : []
  }

  /// Hertel-Mehlhorn convex merging: greedily merges adjacent convex polygons sharing an internal diagonal
  /// whenever their union remains convex, typically reducing concave silhouette piece counts by 2x-4x.
  private static func mergeConvexPolygons(_ triangles: [[CGPoint]]) -> [[CGPoint]] {
    guard triangles.count > 1 else { return triangles }

    // Normalize all pieces to counter-clockwise winding so shared internal diagonals have opposite directions.
    var pieces: [[CGPoint]] = triangles.map { piece in
      polygonSignedArea(piece) < 0 ? Array(piece.reversed()) : piece
    }

    var didMerge = true
    while didMerge {
      didMerge = false
      outerLoop: for i in 0..<pieces.count {
        let polyA = pieces[i]
        let countA = polyA.count
        for j in (i + 1)..<pieces.count {
          let polyB = pieces[j]
          let countB = polyB.count

          for edgeA in 0..<countA {
            let aStart = polyA[edgeA]
            let aEnd = polyA[(edgeA + 1) % countA]

            for edgeB in 0..<countB {
              let bStart = polyB[edgeB]
              let bEnd = polyB[(edgeB + 1) % countB]

              // Opposite directed edge: aStart == bEnd && aEnd == bStart
              guard distanceSquaredBetween(aStart, bEnd) <= polygonEpsilon * polygonEpsilon,
                    distanceSquaredBetween(aEnd, bStart) <= polygonEpsilon * polygonEpsilon
              else { continue }

              // Splice polyA and polyB along the shared diagonal.
              var merged: [CGPoint] = []
              merged.reserveCapacity(countA + countB - 2)
              for offset in 0..<countA {
                let idx = (edgeA + 1 + offset) % countA
                merged.append(polyA[idx])
              }
              for offset in 2..<countB {
                let idx = (edgeB + offset) % countB
                merged.append(polyB[idx])
              }

              let cleaned = removeColinearPoints(from: merged)
              if cleaned.count >= 3, isStrictlyConsistentConvex(cleaned) {
                pieces[i] = cleaned
                pieces.remove(at: j)
                didMerge = true
                break outerLoop
              }
            }
          }
        }
      }
    }

    return pieces
  }

  private static func isStrictlyConsistentConvex(_ points: [CGPoint]) -> Bool {
    guard points.count >= 3 else { return false }
    guard polygonSignedArea(points) > polygonEpsilon else { return false }

    let count = points.count
    for index in 0..<count {
      let previousPoint = points[(index - 1 + count) % count]
      let currentPoint = points[index]
      let nextPoint = points[(index + 1) % count]
      if cornerCross(previous: previousPoint, current: currentPoint, next: nextPoint) < -polygonEpsilon {
        return false
      }
    }
    return true
  }

  private static func distanceSquaredBetween(_ pointA: CGPoint, _ pointB: CGPoint) -> CGFloat {
    let dx = pointA.x - pointB.x
    let dy = pointA.y - pointB.y
    return dx * dx + dy * dy
  }

  private static func sanitizePolygonPoints(_ points: [CGPoint]) -> [CGPoint] {
    guard points.count > 1 else { return points }

    var uniquePoints: [CGPoint] = []
    uniquePoints.reserveCapacity(points.count)

    for point in points {
      if let lastPoint = uniquePoints.last,
         distanceBetween(lastPoint, point) <= polygonEpsilon {
        continue
      }
      uniquePoints.append(point)
    }

    if uniquePoints.count > 1,
       let firstPoint = uniquePoints.first,
       let lastPoint = uniquePoints.last,
       distanceBetween(firstPoint, lastPoint) <= polygonEpsilon {
      uniquePoints.removeLast()
    }

    return removeColinearPoints(from: uniquePoints)
  }

  private static func removeColinearPoints(from points: [CGPoint]) -> [CGPoint] {
    guard points.count > 2 else { return points }

    var cleanedPoints = points
    var didRemovePoint = true
    var iteration = 0
    let maximumIterations = points.count

    while didRemovePoint, cleanedPoints.count > 2, iteration < maximumIterations {
      didRemovePoint = false
      iteration += 1
      let count = cleanedPoints.count

      var filteredPoints: [CGPoint] = []
      filteredPoints.reserveCapacity(count)

      for index in 0..<count {
        let previousPoint = cleanedPoints[(index - 1 + count) % count]
        let currentPoint = cleanedPoints[index]
        let nextPoint = cleanedPoints[(index + 1) % count]

        let cross = cornerCross(
          previous: previousPoint,
          current: currentPoint,
          next: nextPoint,
        )

        if abs(cross) <= polygonEpsilon {
          didRemovePoint = true
          continue
        }

        filteredPoints.append(currentPoint)
      }

      cleanedPoints = filteredPoints
    }

    return cleanedPoints
  }

  private static func isConvexPolygon(_ points: [CGPoint]) -> Bool {
    guard points.count >= 4 else { return true }

    let signedArea = polygonSignedArea(points)
    guard abs(signedArea) > polygonEpsilon else { return true }

    var previousCross: CGFloat?
    let count = points.count

    for index in 0..<count {
      let previousPoint = points[(index - 1 + count) % count]
      let currentPoint = points[index]
      let nextPoint = points[(index + 1) % count]

      let cross = cornerCross(
        previous: previousPoint,
        current: currentPoint,
        next: nextPoint,
      )

      if abs(cross) <= polygonEpsilon {
        continue
      }

      if let previousCross {
        if cross.sign != previousCross.sign {
          return false
        }
      } else {
        previousCross = cross
      }
    }

    return true
  }

  private static func triangulatePolygon(_ points: [CGPoint]) -> [[CGPoint]]? {
    guard points.count >= 3 else { return nil }

    var remainingPoints = points
    var triangles: [[CGPoint]] = []
    let isCounterClockwise = polygonSignedArea(remainingPoints) > 0
    let maximumIterations = remainingPoints.count * remainingPoints.count
    var iteration = 0

    while remainingPoints.count > 3, iteration < maximumIterations {
      iteration += 1
      var didFindEar = false
      let count = remainingPoints.count

      for index in 0..<count {
        let previousIndex = (index - 1 + count) % count
        let nextIndex = (index + 1) % count

        let previousPoint = remainingPoints[previousIndex]
        let currentPoint = remainingPoints[index]
        let nextPoint = remainingPoints[nextIndex]

        if !isConvexVertex(
          previousPoint,
          currentPoint,
          nextPoint,
          isCounterClockwise: isCounterClockwise,
        ) {
          continue
        }

        let triangle = [previousPoint, currentPoint, nextPoint]
        if triangleContainsAnyPoint(
          triangle,
          in: remainingPoints,
          excludingIndices: [previousIndex, index, nextIndex],
          isCounterClockwise: isCounterClockwise,
        ) {
          continue
        }

        triangles.append(triangle)
        remainingPoints.remove(at: index)
        didFindEar = true
        break
      }

      if !didFindEar {
        return nil
      }
    }

    if remainingPoints.count == 3 {
      triangles.append(remainingPoints)
    }

    return triangles
  }

  private static func isConvexVertex(
    _ previousPoint: CGPoint,
    _ currentPoint: CGPoint,
    _ nextPoint: CGPoint,
    isCounterClockwise: Bool,
  ) -> Bool {
    let cross = cornerCross(previous: previousPoint, current: currentPoint, next: nextPoint)
    guard abs(cross) > polygonEpsilon else { return false }

    return isCounterClockwise ? cross > 0 : cross < 0
  }

  private static func triangleContainsAnyPoint(
    _ triangle: [CGPoint],
    in points: [CGPoint],
    excludingIndices: [Int],
    isCounterClockwise: Bool,
  ) -> Bool {
    let excludedSet = Set(excludingIndices)

    for (index, point) in points.enumerated() where excludedSet.contains(index) == false {
      if pointIsInsideTriangle(
        point,
        triangle: triangle,
        isCounterClockwise: isCounterClockwise,
      ) {
        return true
      }
    }

    return false
  }

  private static func pointIsInsideTriangle(
    _ point: CGPoint,
    triangle: [CGPoint],
    isCounterClockwise: Bool,
  ) -> Bool {
    guard triangle.count == 3 else { return false }

    let pointA = triangle[0]
    let pointB = triangle[1]
    let pointC = triangle[2]

    let cross1 = crossProduct(pointA, pointB, point)
    let cross2 = crossProduct(pointB, pointC, point)
    let cross3 = crossProduct(pointC, pointA, point)

    if isCounterClockwise {
      return cross1 >= -polygonEpsilon && cross2 >= -polygonEpsilon && cross3 >= -polygonEpsilon
    }

    return cross1 <= polygonEpsilon && cross2 <= polygonEpsilon && cross3 <= polygonEpsilon
  }

  private static func convexHull(from points: [CGPoint]) -> [CGPoint] {
    guard points.count > 1 else { return points }

    let sortedPoints = points.sorted {
      if $0.x == $1.x {
        return $0.y < $1.y
      }
      return $0.x < $1.x
    }

    var uniquePoints: [CGPoint] = []
    uniquePoints.reserveCapacity(sortedPoints.count)

    for point in sortedPoints {
      if let lastPoint = uniquePoints.last,
         distanceBetween(lastPoint, point) <= polygonEpsilon {
        continue
      }
      uniquePoints.append(point)
    }

    guard uniquePoints.count >= 3 else { return uniquePoints }

    var lowerHull: [CGPoint] = []
    for point in uniquePoints {
      while lowerHull.count >= 2 {
        let lastPoint = lowerHull[lowerHull.count - 1]
        let secondToLastPoint = lowerHull[lowerHull.count - 2]
        let cross = crossProduct(secondToLastPoint, lastPoint, point)
        if cross > polygonEpsilon {
          break
        }
        lowerHull.removeLast()
      }
      lowerHull.append(point)
    }

    var upperHull: [CGPoint] = []
    for point in uniquePoints.reversed() {
      while upperHull.count >= 2 {
        let lastPoint = upperHull[upperHull.count - 1]
        let secondToLastPoint = upperHull[upperHull.count - 2]
        let cross = crossProduct(secondToLastPoint, lastPoint, point)
        if cross > polygonEpsilon {
          break
        }
        upperHull.removeLast()
      }
      upperHull.append(point)
    }

    lowerHull.removeLast()
    upperHull.removeLast()

    return lowerHull + upperHull
  }

  private static func bounds(for points: [CGPoint]) -> CGRect? {
    guard let firstPoint = points.first else { return nil }

    var minimumX = firstPoint.x
    var maximumX = firstPoint.x
    var minimumY = firstPoint.y
    var maximumY = firstPoint.y

    for point in points.dropFirst() {
      minimumX = min(minimumX, point.x)
      maximumX = max(maximumX, point.x)
      minimumY = min(minimumY, point.y)
      maximumY = max(maximumY, point.y)
    }

    return CGRect(
      x: minimumX,
      y: minimumY,
      width: maximumX - minimumX,
      height: maximumY - minimumY,
    )
  }

  private static func polygonSignedArea(_ points: [CGPoint]) -> CGFloat {
    guard points.count >= 3 else { return 0 }

    var area: CGFloat = 0
    for index in points.indices {
      let pointA = points[index]
      let pointB = points[(index + 1) % points.count]
      area += pointA.x * pointB.y - pointB.x * pointA.y
    }

    return area / 2
  }

  private static func cornerCross(
    previous: CGPoint,
    current: CGPoint,
    next: CGPoint,
  ) -> CGFloat {
    let vectorA = CGPoint(x: current.x - previous.x, y: current.y - previous.y)
    let vectorB = CGPoint(x: next.x - current.x, y: next.y - current.y)
    return vectorA.x * vectorB.y - vectorA.y * vectorB.x
  }

  private static func crossProduct(
    _ pointA: CGPoint,
    _ pointB: CGPoint,
    _ pointC: CGPoint,
  ) -> CGFloat {
    let vectorA = CGPoint(x: pointB.x - pointA.x, y: pointB.y - pointA.y)
    let vectorB = CGPoint(x: pointC.x - pointA.x, y: pointC.y - pointA.y)
    return vectorA.x * vectorB.y - vectorA.y * vectorB.x
  }

  private static func distanceBetween(_ pointA: CGPoint, _ pointB: CGPoint) -> CGFloat {
    hypot(pointA.x - pointB.x, pointA.y - pointB.y)
  }
}
