// By Dennis Müller

import CoreGraphics
import SwiftUI

/// A polygon plus cached data to speed up collision checks.
package struct CollisionPolygon: Sendable {
  package struct ProjectionRange: Sendable {
    package var min: CGFloat
    package var max: CGFloat

    @inlinable
    package init(min: CGFloat, max: CGFloat) {
      self.min = min
      self.max = max
    }
  }

  package var points: [CGPoint]
  package var localUnitAxes: [CGVector]
  package var localAxisProjections: [ProjectionRange]
  package var localCenter: CGPoint
  package var localBoundingRadius: CGFloat
  package var localMaskSamplePoints: [CGPoint]

  package init(points: [CGPoint]) {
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

/// Helper functions for shape-aware collision checks.
package enum CollisionMath {
  /// Applies a transform to a point in local space to produce world-space coordinates.
  @inlinable
  package static func applyTransform(_ point: CGPoint, using transform: CollisionTransform) -> CGPoint {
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
  @inlinable
  @inline(__always)
  package static func applyTransform(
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

  package static func polygonPointSets(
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

  package static func polygons(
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

  package static func maskSamplePoints(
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

  @inlinable
  package static func projectionRange(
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

  @inlinable
  package static func dot(_ point: CGPoint, _ vector: CGVector) -> CGFloat {
    point.x * vector.dx + point.y * vector.dy
  }

  @inlinable
  package static func rotate(_ vector: CGVector, cosine: CGFloat, sine: CGFloat) -> CGVector {
    CGVector(
      dx: vector.dx * cosine - vector.dy * sine,
      dy: vector.dx * sine + vector.dy * cosine,
    )
  }

  package static let polygonEpsilon: CGFloat = 0.000_001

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

  package static func centeredPointsUsingBounds(_ points: [CGPoint]) -> [CGPoint] {
    guard let bounds = bounds(for: points) else { return [] }

    let offset = CGPoint(x: -bounds.midX, y: -bounds.midY)
    return points.map { point in
      CGPoint(x: point.x + offset.x, y: point.y + offset.y)
    }
  }

  package static func centeredPointSetsUsingBounds(_ pointSets: [[CGPoint]]) -> [[CGPoint]] {
    let allPoints = pointSets.flatMap(\.self)
    guard let bounds = bounds(for: allPoints) else { return pointSets }

    let offset = CGPoint(x: -bounds.midX, y: -bounds.midY)
    return pointSets.map { points in
      points.map { point in
        CGPoint(x: point.x + offset.x, y: point.y + offset.y)
      }
    }
  }

  package static func centeredPointSets(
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

  package static func centeredPoints(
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
    guard points.count >= 3, polygonSignedArea(points) > polygonEpsilon else { return false }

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

  package static func polygonSignedArea(_ points: [CGPoint]) -> CGFloat {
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
