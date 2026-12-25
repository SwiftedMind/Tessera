// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore

/// Spatial acceleration index used for point-in-mask checks against transformed polygons.
package struct ShapeMaskBroadPhaseIndex: Sendable {
  package var bounds: CGRect?
  package var columnCount: Int
  package var rowCount: Int
  package var cellWidth: CGFloat
  package var cellHeight: CGFloat
  package var polygonIndicesByCell: [[Int]]

  package init(polygonBounds: [CGRect]) {
    let resolvedBounds: CGRect? = polygonBounds.reduce(nil as CGRect?) { partialResult, polygonBounds in
      if let partialResult {
        return partialResult.union(polygonBounds)
      }
      return polygonBounds
    }
    guard let resolvedBounds,
          resolvedBounds.isNull == false,
          resolvedBounds.isEmpty == false
    else {
      bounds = nil
      columnCount = 0
      rowCount = 0
      cellWidth = 1
      cellHeight = 1
      polygonIndicesByCell = []
      return
    }

    bounds = resolvedBounds
    let polygonCount = max(polygonBounds.count, 1)
    let targetCellCount = min(max(polygonCount * 4, 16), 256)
    let aspectRatio = max(Double(resolvedBounds.width) / Double(max(resolvedBounds.height, 1)), 0.1)
    let resolvedColumns = max(
      1,
      Int(sqrt(Double(targetCellCount) * aspectRatio).rounded(.up)),
    )
    let resolvedRows = max(
      1,
      Int((Double(targetCellCount) / Double(resolvedColumns)).rounded(.up)),
    )

    columnCount = resolvedColumns
    rowCount = resolvedRows
    cellWidth = max(resolvedBounds.width / CGFloat(resolvedColumns), 0.000_1)
    cellHeight = max(resolvedBounds.height / CGFloat(resolvedRows), 0.000_1)
    polygonIndicesByCell = Array(repeating: [Int](), count: resolvedColumns * resolvedRows)

    for (polygonIndex, polygonBounds) in polygonBounds.enumerated() {
      let columnRange = cellColumnRange(for: polygonBounds)
      let rowRange = cellRowRange(for: polygonBounds)
      for row in rowRange {
        for column in columnRange {
          let index = row * resolvedColumns + column
          polygonIndicesByCell[index].append(polygonIndex)
        }
      }
    }
  }

  package func cellIndex(for point: CGPoint) -> Int? {
    guard let bounds,
          bounds.contains(point),
          columnCount > 0,
          rowCount > 0
    else {
      return nil
    }

    let rawColumn = Int(floor((point.x - bounds.minX) / cellWidth))
    let rawRow = Int(floor((point.y - bounds.minY) / cellHeight))
    let column = max(0, min(columnCount - 1, rawColumn))
    let row = max(0, min(rowCount - 1, rawRow))
    return row * columnCount + column
  }

  private func cellColumnRange(for polygonBounds: CGRect) -> ClosedRange<Int> {
    guard let bounds, columnCount > 0 else { return 0...0 }

    let minimum = Int(floor((polygonBounds.minX - bounds.minX) / cellWidth))
    let maximum = Int(floor((polygonBounds.maxX - bounds.minX) / cellWidth))
    let clampedMinimum = max(0, min(columnCount - 1, minimum))
    let clampedMaximum = max(0, min(columnCount - 1, maximum))
    return clampedMinimum...max(clampedMinimum, clampedMaximum)
  }

  private func cellRowRange(for polygonBounds: CGRect) -> ClosedRange<Int> {
    guard let bounds, rowCount > 0 else { return 0...0 }

    let minimum = Int(floor((polygonBounds.minY - bounds.minY) / cellHeight))
    let maximum = Int(floor((polygonBounds.maxY - bounds.minY) / cellHeight))
    let clampedMinimum = max(0, min(rowCount - 1, minimum))
    let clampedMaximum = max(0, min(rowCount - 1, maximum))
    return clampedMinimum...max(clampedMinimum, clampedMaximum)
  }
}

/// Collision-shape-derived mask used for mosaic placement acceptance and clipping.
package struct MosaicShapeMask: PlacementMask, Sendable {
  package enum ExactShape: Sendable {
    package struct Circle: Sendable {
      package var center: CGPoint
      package var radius: CGFloat
    }

    package struct Rectangle: Sendable {
      package var position: CGPoint
      package var cosineRotation: CGFloat
      package var sineRotation: CGFloat
      package var inverseScale: CGFloat
      package var localCenter: CGPoint
      package var halfWidth: CGFloat
      package var halfHeight: CGFloat
    }

    case circle(Circle)
    case rectangle(Rectangle)
  }

  package struct Polygon: Sendable {
    package var points: [CGPoint]
    package var bounds: CGRect
  }

  package var size: CGSize
  package var exactShape: ExactShape?
  package var polygons: [Polygon]
  package var bounds: CGRect?
  package var broadPhaseIndex: ShapeMaskBroadPhaseIndex
  package var filledFractionEstimate: Double

  package init(mosaicMask: MosaicMask, canvasSize: CGSize) {
    size = canvasSize
    let position = mosaicMask.position.resolvedPoint(in: canvasSize)
    let collisionTransform = CollisionTransform(
      position: position,
      rotation: CGFloat(mosaicMask.rotation.radians),
      scale: mosaicMask.scale,
    )

    if case let .circle(localCenter, localRadius) = mosaicMask.symbol.collisionShape {
      let transformedCenter = CollisionMath.applyTransform(localCenter, using: collisionTransform)
      let transformedRadius = abs(collisionTransform.scale) * abs(localRadius)
      exactShape = .circle(
        .init(
          center: transformedCenter,
          radius: transformedRadius,
        ),
      )
      polygons = []
      bounds = CGRect(
        x: transformedCenter.x - transformedRadius,
        y: transformedCenter.y - transformedRadius,
        width: transformedRadius * 2,
        height: transformedRadius * 2,
      )
      broadPhaseIndex = ShapeMaskBroadPhaseIndex(polygonBounds: [])
      filledFractionEstimate = Self.normalizedAreaFraction(
        area: Double.pi * Double(transformedRadius * transformedRadius),
        canvasSize: canvasSize,
      )
      return
    }

    if case let .rectangle(localCenter, localSize) = mosaicMask.symbol.collisionShape {
      let halfWidth = abs(localSize.width) / 2
      let halfHeight = abs(localSize.height) / 2
      let localCorners: [CGPoint] = [
        CGPoint(x: localCenter.x - halfWidth, y: localCenter.y - halfHeight),
        CGPoint(x: localCenter.x + halfWidth, y: localCenter.y - halfHeight),
        CGPoint(x: localCenter.x + halfWidth, y: localCenter.y + halfHeight),
        CGPoint(x: localCenter.x - halfWidth, y: localCenter.y + halfHeight),
      ]
      let transformedCorners = localCorners.map { corner in
        CollisionMath.applyTransform(corner, using: collisionTransform)
      }
      let resolvedBounds = Self.bounds(for: transformedCorners)
      let cosineRotation = cos(collisionTransform.rotation)
      let sineRotation = sin(collisionTransform.rotation)
      let inverseScale: CGFloat = if abs(collisionTransform.scale) > 0.000_001 {
        1 / collisionTransform.scale
      } else {
        0
      }

      exactShape = .rectangle(
        .init(
          position: collisionTransform.position,
          cosineRotation: cosineRotation,
          sineRotation: sineRotation,
          inverseScale: inverseScale,
          localCenter: localCenter,
          halfWidth: halfWidth,
          halfHeight: halfHeight,
        ),
      )
      polygons = []
      bounds = resolvedBounds
      broadPhaseIndex = ShapeMaskBroadPhaseIndex(polygonBounds: [])
      let scale = abs(collisionTransform.scale)
      let transformedArea = abs(localSize.width * localSize.height) * scale * scale
      filledFractionEstimate = Self.normalizedAreaFraction(
        area: Double(transformedArea),
        canvasSize: canvasSize,
      )
      return
    }

    exactShape = nil
    let transformedPolygons: [Polygon] = CollisionMath.polygons(for: mosaicMask.symbol.collisionShape).compactMap {
      polygon -> Polygon? in
      let transformedPoints = polygon.points.map { point in
        CollisionMath.applyTransform(point, using: collisionTransform)
      }
      guard let polygonBounds = Self.bounds(for: transformedPoints) else {
        return nil
      }

      return Polygon(
        points: transformedPoints,
        bounds: polygonBounds,
      )
    }

    polygons = transformedPolygons
    bounds = transformedPolygons.reduce(nil as CGRect?) { partialResult, polygon in
      if let partialResult {
        return partialResult.union(polygon.bounds)
      }
      return polygon.bounds
    }
    broadPhaseIndex = ShapeMaskBroadPhaseIndex(
      polygonBounds: transformedPolygons.map { polygon in polygon.bounds },
    )
    let polygonArea = transformedPolygons.reduce(0.0) { partialResult, polygon in
      partialResult + Self.area(of: polygon.points)
    }
    filledFractionEstimate = Self.normalizedAreaFraction(
      area: polygonArea,
      canvasSize: canvasSize,
    )
  }

  package func contains(_ point: CGPoint) -> Bool {
    guard let bounds, bounds.contains(point) else { return false }

    if let exactShape {
      switch exactShape {
      case let .circle(circle):
        let deltaX = point.x - circle.center.x
        let deltaY = point.y - circle.center.y
        return deltaX * deltaX + deltaY * deltaY <= circle.radius * circle.radius
      case let .rectangle(rectangle):
        guard rectangle.inverseScale != 0 else {
          return false
        }

        let deltaX = point.x - rectangle.position.x
        let deltaY = point.y - rectangle.position.y
        let localX = (deltaX * rectangle.cosineRotation + deltaY * rectangle.sineRotation) * rectangle.inverseScale
        let localY = (-deltaX * rectangle.sineRotation + deltaY * rectangle.cosineRotation) * rectangle.inverseScale
        let epsilon: CGFloat = 0.000_1
        return abs(localX - rectangle.localCenter.x) <= rectangle.halfWidth + epsilon &&
          abs(localY - rectangle.localCenter.y) <= rectangle.halfHeight + epsilon
      }
    }

    // Broad-phase index covers every polygon's full bounding box.
    // An empty cell guarantees no polygon's bounding box covers `point`.
    guard let cellIndex = broadPhaseIndex.cellIndex(for: point) else {
      return false
    }

    let candidatePolygonIndices = broadPhaseIndex.polygonIndicesByCell[cellIndex]
    guard candidatePolygonIndices.isEmpty == false else {
      return false
    }

    for polygonIndex in candidatePolygonIndices {
      let polygon = polygons[polygonIndex]
      guard polygon.bounds.contains(point) else { continue }

      if Self.contains(point, inConvexPolygon: polygon.points) {
        return true
      }
    }

    return false
  }

  package var filledFraction: Double {
    filledFractionEstimate
  }

  package func filledBounds() -> CGRect? {
    guard let bounds else { return nil }

    let canvasBounds = CGRect(origin: .zero, size: size)
    let clampedBounds = bounds.intersection(canvasBounds)
    return (clampedBounds.isNull || clampedBounds.isEmpty) ? nil : clampedBounds
  }

  /// Returns an exact vector path for debug rendering when available.
  package func debugCGPath() -> CGPath? {
    if let exactShape {
      switch exactShape {
      case let .circle(circle):
        return CGPath(
          ellipseIn: CGRect(
            x: circle.center.x - circle.radius,
            y: circle.center.y - circle.radius,
            width: circle.radius * 2,
            height: circle.radius * 2,
          ),
          transform: nil,
        )
      case let .rectangle(rectangle):
        guard rectangle.inverseScale != 0 else { return nil }

        let scale = 1 / rectangle.inverseScale
        let corners: [CGPoint] = [
          CGPoint(x: rectangle.localCenter.x - rectangle.halfWidth, y: rectangle.localCenter.y - rectangle.halfHeight),
          CGPoint(x: rectangle.localCenter.x + rectangle.halfWidth, y: rectangle.localCenter.y - rectangle.halfHeight),
          CGPoint(x: rectangle.localCenter.x + rectangle.halfWidth, y: rectangle.localCenter.y + rectangle.halfHeight),
          CGPoint(x: rectangle.localCenter.x - rectangle.halfWidth, y: rectangle.localCenter.y + rectangle.halfHeight),
        ]

        let path = CGMutablePath()
        guard let firstCorner = corners.first else { return nil }

        path.move(to: transformedRectanglePoint(firstCorner, rectangle: rectangle, scale: scale))
        for corner in corners.dropFirst() {
          path.addLine(to: transformedRectanglePoint(corner, rectangle: rectangle, scale: scale))
        }
        path.closeSubpath()
        return path.copy()
      }
    }

    guard polygons.isEmpty == false else { return nil }

    let path = CGMutablePath()
    var hasSubpath = false
    for polygon in polygons {
      guard let firstPoint = polygon.points.first else { continue }

      path.move(to: firstPoint)
      for point in polygon.points.dropFirst() {
        path.addLine(to: point)
      }
      path.closeSubpath()
      hasSubpath = true
    }
    return hasSubpath ? path.copy() : nil
  }

  private func transformedRectanglePoint(
    _ point: CGPoint,
    rectangle: ExactShape.Rectangle,
    scale: CGFloat,
  ) -> CGPoint {
    let scaledX = point.x * scale
    let scaledY = point.y * scale
    return CGPoint(
      x: scaledX * rectangle.cosineRotation - scaledY * rectangle.sineRotation + rectangle.position.x,
      y: scaledX * rectangle.sineRotation + scaledY * rectangle.cosineRotation + rectangle.position.y,
    )
  }

  /// Fast point-in-convex-polygon test using edge cross products (zero division, zero `hypot`).
  /// All `MosaicShapeMask` polygons come from `CollisionMath.polygons(for:)` and are guaranteed convex.
  private static func contains(_ point: CGPoint, inConvexPolygon polygon: [CGPoint]) -> Bool {
    let count = polygon.count
    guard count >= 3 else { return false }

    let epsilon: CGFloat = 0.000_1
    var hasPositive = false
    var hasNegative = false
    var previous = polygon[count - 1]

    for current in polygon {
      let edgeX = current.x - previous.x
      let edgeY = current.y - previous.y
      let cross = edgeX * (point.y - previous.y) - edgeY * (point.x - previous.x)
      // Scale tolerance by edge length magnitude approximation to remain consistent across polygon sizes.
      let edgeScale = max(abs(edgeX) + abs(edgeY), 1)
      let tolerance = epsilon * edgeScale
      if cross > tolerance {
        if hasNegative {
          return false
        }
        hasPositive = true
      } else if cross < -tolerance {
        if hasPositive {
          return false
        }
        hasNegative = true
      }
      previous = current
    }

    return true
  }

  private static func bounds(for points: [CGPoint]) -> CGRect? {
    guard let firstPoint = points.first else { return nil }

    var minimumX = firstPoint.x
    var minimumY = firstPoint.y
    var maximumX = firstPoint.x
    var maximumY = firstPoint.y

    for point in points.dropFirst() {
      minimumX = min(minimumX, point.x)
      minimumY = min(minimumY, point.y)
      maximumX = max(maximumX, point.x)
      maximumY = max(maximumY, point.y)
    }

    return CGRect(
      x: minimumX,
      y: minimumY,
      width: maximumX - minimumX,
      height: maximumY - minimumY,
    )
  }

  private static func area(of points: [CGPoint]) -> Double {
    guard points.count >= 3 else { return 0 }

    var sum: Double = 0
    for index in points.indices {
      let current = points[index]
      let next = points[(index + 1) % points.count]
      sum += Double(current.x * next.y - next.x * current.y)
    }
    return abs(sum) * 0.5
  }

  private static func normalizedAreaFraction(area: Double, canvasSize: CGSize) -> Double {
    let canvasArea = max(Double(canvasSize.width * canvasSize.height), 1)
    return max(0, min(1, area / canvasArea))
  }
}

/// Shared pixel grid for sampling shape-derived masks and aligned mask coverage.
package struct ShapeMaskRasterGrid: Sendable {
  package var size: CGSize
  package var pixelsWide: Int
  package var pixelsHigh: Int
  package var sampleX: [CGFloat]
  package var sampleY: [CGFloat]

  package init(canvasSize: CGSize, pixelScale: CGFloat) {
    size = canvasSize
    let clampedScale = max(pixelScale, 0.1)
    let resolvedPixelsWide = max(Int((canvasSize.width * clampedScale).rounded(.up)), 1)
    let resolvedPixelsHigh = max(Int((canvasSize.height * clampedScale).rounded(.up)), 1)
    pixelsWide = resolvedPixelsWide
    pixelsHigh = resolvedPixelsHigh
    sampleX = (0..<resolvedPixelsWide).map { pixelX in
      (CGFloat(pixelX) + 0.5) / CGFloat(resolvedPixelsWide) * canvasSize.width
    }
    sampleY = (0..<resolvedPixelsHigh).map { pixelY in
      (CGFloat(pixelY) + 0.5) / CGFloat(resolvedPixelsHigh) * canvasSize.height
    }
  }

  package var pixelCount: Int {
    pixelsWide * pixelsHigh
  }

  package func point(pixelX: Int, pixelY: Int) -> CGPoint {
    CGPoint(x: sampleX[pixelX], y: sampleY[pixelY])
  }

  package func coverageIndex(for point: CGPoint) -> Int? {
    guard size.width > 0, size.height > 0, pixelsWide > 0, pixelsHigh > 0, point.x >= 0, point.x <= size.width,
          point.y >= 0, point.y <= size.height else {
      return nil
    }

    let pixelX = min(
      max(Int(round(point.x / size.width * CGFloat(pixelsWide - 1))), 0),
      pixelsWide - 1,
    )
    let pixelY = min(
      max(Int(round(point.y / size.height * CGFloat(pixelsHigh - 1))), 0),
      pixelsHigh - 1,
    )
    return pixelY * pixelsWide + pixelX
  }

  package func pixelRange(for maskBounds: CGRect?) -> (x: ClosedRange<Int>, y: ClosedRange<Int>)? {
    guard let maskBounds,
          maskBounds.isNull == false,
          maskBounds.isEmpty == false,
          size.width > 0,
          size.height > 0
    else {
      return nil
    }

    let minimumX = Int(floor(maskBounds.minX / size.width * CGFloat(pixelsWide)))
    let maximumX = Int(ceil(maskBounds.maxX / size.width * CGFloat(pixelsWide))) - 1
    let minimumY = Int(floor(maskBounds.minY / size.height * CGFloat(pixelsHigh)))
    let maximumY = Int(ceil(maskBounds.maxY / size.height * CGFloat(pixelsHigh))) - 1

    let clampedMinimumX = max(0, min(pixelsWide - 1, minimumX))
    let clampedMaximumX = max(0, min(pixelsWide - 1, maximumX))
    let clampedMinimumY = max(0, min(pixelsHigh - 1, minimumY))
    let clampedMaximumY = max(0, min(pixelsHigh - 1, maximumY))
    guard clampedMinimumX <= clampedMaximumX, clampedMinimumY <= clampedMaximumY else {
      return nil
    }

    return (
      x: clampedMinimumX...clampedMaximumX,
      y: clampedMinimumY...clampedMaximumY,
    )
  }

  package func makeMask(
    alphaBytes: [UInt8],
    thresholdByte: UInt8 = 128,
    sampling: TesseraAlphaMaskRegion.Sampling = .nearest,
    invert: Bool = false,
  ) -> TesseraAlphaMask {
    TesseraAlphaMask(
      size: size,
      pixelsWide: pixelsWide,
      pixelsHigh: pixelsHigh,
      alphaBytes: alphaBytes,
      thresholdByte: thresholdByte,
      sampling: sampling,
      invert: invert,
    )
  }

  package func alignedCoverage(for mask: TesseraAlphaMask) -> [UInt8] {
    if mask.sampling == .nearest,
       mask.size == size,
       mask.pixelsWide == pixelsWide,
       mask.pixelsHigh == pixelsHigh {
      let resolvedPixelCount = pixelCount
      guard mask.alphaBytes.count >= resolvedPixelCount else {
        return [UInt8](repeating: 0, count: resolvedPixelCount)
      }

      var coverage = [UInt8](repeating: 0, count: resolvedPixelCount)
      for index in 0..<resolvedPixelCount {
        let visible = mask.alphaBytes[index] >= mask.thresholdByte
        let included = mask.invert ? !visible : visible
        coverage[index] = included ? 255 : 0
      }
      return coverage
    }

    var coverage = [UInt8](repeating: 0, count: pixelCount)
    for pixelY in 0..<pixelsHigh {
      for pixelX in 0..<pixelsWide {
        let index = pixelY * pixelsWide + pixelX
        if mask.contains(point(pixelX: pixelX, pixelY: pixelY)) {
          coverage[index] = 255
        }
      }
    }
    return coverage
  }

  package func filledBounds(for coverage: [UInt8]) -> CGRect? {
    guard pixelsWide > 0, pixelsHigh > 0, coverage.count >= pixelCount else { return nil }

    var minPixelX = pixelsWide
    var minPixelY = pixelsHigh
    var maxPixelX = -1
    var maxPixelY = -1
    for pixelY in 0..<pixelsHigh {
      let rowStart = pixelY * pixelsWide
      for pixelX in 0..<pixelsWide {
        guard coverage[rowStart + pixelX] != 0 else { continue }

        minPixelX = min(minPixelX, pixelX)
        minPixelY = min(minPixelY, pixelY)
        maxPixelX = max(maxPixelX, pixelX)
        maxPixelY = max(maxPixelY, pixelY)
      }
    }

    guard maxPixelX >= minPixelX, maxPixelY >= minPixelY else { return nil }

    let pixelWidthInPoints = size.width / CGFloat(pixelsWide)
    let pixelHeightInPoints = size.height / CGFloat(pixelsHigh)
    let bounds = CGRect(
      x: CGFloat(minPixelX) * pixelWidthInPoints,
      y: CGFloat(minPixelY) * pixelHeightInPoints,
      width: CGFloat(maxPixelX - minPixelX + 1) * pixelWidthInPoints,
      height: CGFloat(maxPixelY - minPixelY + 1) * pixelHeightInPoints,
    )
    let canvasBounds = CGRect(origin: .zero, size: size)
    let clampedBounds = bounds.intersection(canvasBounds)
    return (clampedBounds.isNull || clampedBounds.isEmpty) ? nil : clampedBounds
  }
}
