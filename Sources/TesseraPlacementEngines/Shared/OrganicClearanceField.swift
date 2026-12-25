// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore

/// Coarse distance/clearance field over the canvas that guides organic placement directly into open gaps.
///
/// Each cell stores a conservative upper bound on the clearance available at that cell's center,
/// initialized from any polygon region, alpha mask (via an O(W*H) exact Euclidean Distance Transform),
/// and pinned symbols, and updated locally whenever a generated symbol is placed.
package struct OrganicClearanceField {
  package let width: Int
  package let height: Int
  package let tileSize: CGSize
  package let cellWidth: Float
  package let cellHeight: Float
  package let inverseCellWidth: Float
  package let inverseCellHeight: Float
  package let cellHalfDiagonal: Float
  package let edgeBehavior: TesseraEdgeBehavior

  /// Conservative available radius at each cell center (`<= 0` means blocked/outside).
  private var clearance: [Float]
  /// Precomputed distance to nearest mask/region boundary (only populated when constrained by mask/region).
  private var maskBoundaryDistance: [Float]?
  /// Active pool of candidate cells that may still fit the smallest possible symbol.
  private var openCells: [Int32]
  /// Minimum inradius below which a cell is considered completely saturated and retired from `openCells`.
  package let minimumLiveClearance: Float

  package var hasOpenCells: Bool {
    openCells.isEmpty == false
  }

  package init(
    tileSize: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
    region: TesseraResolvedPolygonRegion?,
    alphaMask: (any PlacementMask)?,
    maskContains: ((CGPoint) -> Bool)?,
    maskConstraintMode: ShapePlacementMaskConstraint.Mode,
    pinnedColliders: [ShapePlacementEngine.PlacedCollider],
    maximumClearance: ((CGPoint) -> CGFloat)? = nil,
    isWorthSampling: ((CGPoint) -> Bool)? = nil,
    minimumLiveClearance: CGFloat,
    maximumTrackableRadius: CGFloat,
  ) {
    self.tileSize = tileSize
    self.edgeBehavior = edgeBehavior
    self.minimumLiveClearance = Float(max(minimumLiveClearance, 0))

    let safeW = max(Double(tileSize.width), 1)
    let safeH = max(Double(tileSize.height), 1)
    // Choose a compact L1/L2-friendly resolution (~80-128 on the longest side, <= 12,288 cells).
    let targetLongSide = 96.0
    let aspect = safeW / safeH
    let resolvedW: Int
    let resolvedH: Int
    if aspect >= 1 {
      resolvedW = max(16, min(128, Int(targetLongSide.rounded())))
      resolvedH = max(16, min(128, Int((targetLongSide / aspect).rounded())))
    } else {
      resolvedH = max(16, min(128, Int(targetLongSide.rounded())))
      resolvedW = max(16, min(128, Int((targetLongSide * aspect).rounded())))
    }

    width = resolvedW
    height = resolvedH
    cellWidth = Float(safeW / Double(resolvedW))
    cellHeight = Float(safeH / Double(resolvedH))
    inverseCellWidth = 1 / cellWidth
    inverseCellHeight = 1 / cellHeight
    cellHalfDiagonal = 0.5 * hypot(cellWidth, cellHeight)

    let totalCells = resolvedW * resolvedH
    let initialClearance = Float(max(maximumTrackableRadius * 2, hypot(safeW, safeH)))
    var gridClearance = [Float](repeating: initialClearance, count: totalCells)
    var computedMaskDistance: [Float]?

    if region != nil || maskContains != nil {
      // Sample inside/outside occupancy once on the coarse grid.
      var inside = [Bool](repeating: false, count: totalCells)
      let samplingBounds: CGRect? = {
        let maskRect = alphaMask?.filledBounds()
        let regionRect = region?.samplingBounds
        switch (maskRect, regionRect) {
        case let (a?, b?):
          return a.intersection(b)
        case let (a?, nil):
          return a
        case let (nil, b?):
          return b
        case (nil, nil):
          return nil
        }
      }()

      let colStart: Int
      let colEnd: Int
      let rowStart: Int
      let rowEnd: Int
      if let bounds = samplingBounds, bounds.isNull == false, bounds.isEmpty == false {
        colStart = max(0, Int(floor(Double(bounds.minX) / Double(cellWidth))) - 1)
        colEnd = min(resolvedW - 1, Int(ceil(Double(bounds.maxX) / Double(cellWidth))) + 1)
        rowStart = max(0, Int(floor(Double(bounds.minY) / Double(cellHeight))) - 1)
        rowEnd = min(resolvedH - 1, Int(ceil(Double(bounds.maxY) / Double(cellHeight))) + 1)
      } else {
        colStart = 0
        colEnd = resolvedW - 1
        rowStart = 0
        rowEnd = resolvedH - 1
      }

      if colStart <= colEnd, rowStart <= rowEnd {
        for row in rowStart...rowEnd {
          let y = CGFloat((Float(row) + 0.5) * cellHeight)
          let rowOffset = row * resolvedW
          for col in colStart...colEnd {
            let x = CGFloat((Float(col) + 0.5) * cellWidth)
            let point = CGPoint(x: x, y: y)
            if let region, region.contains(point) == false {
              continue
            }
            if let maskContains, maskContains(point) == false {
              continue
            }
            inside[rowOffset + col] = true
          }
        }
      }

      if alphaMask != nil, maskConstraintMode == .sampledCollisionGeometry {
        // Compute exact O(W*H) Euclidean distance to the nearest outside cell via Felzenszwalb-Huttenlocher EDT.
        let distToOutside = Self.euclideanDistanceTransform(
          inside: inside,
          width: resolvedW,
          height: resolvedH,
          cellWidth: cellWidth,
          cellHeight: cellHeight,
        )
        computedMaskDistance = distToOutside
        for idx in 0..<totalCells {
          if inside[idx] {
            gridClearance[idx] = min(initialClearance, distToOutside[idx] + cellHalfDiagonal)
          } else {
            gridClearance[idx] = -1
          }
        }
      } else {
        for idx in 0..<totalCells where inside[idx] == false {
          gridClearance[idx] = -1
        }
      }
    }

    let (columnWidth, rowHeight) = (cellWidth, cellHeight)
    func center(of index: Int) -> CGPoint {
      CGPoint(
        x: CGFloat((Float(index % resolvedW) + 0.5) * columnWidth),
        y: CGFloat((Float(index / resolvedW) + 0.5) * rowHeight),
      )
    }
    if let maximumClearance {
      for index in 0..<totalCells where gridClearance[index] > 0 {
        gridClearance[index] = min(gridClearance[index], Float(maximumClearance(center(of: index))))
      }
    }

    clearance = gridClearance
    maskBoundaryDistance = computedMaskDistance
    openCells = []

    // Stamp pinned symbols into the clearance field up front so we never sample inside pinned logos/titles.
    for pinned in pinnedColliders {
      let inradius = Self.conservativeInradius(
        for: pinned.collisionShape,
        scale: pinned.collisionTransform.scale,
      )
      if inradius > 0 {
        stampDisk(
          center: pinned.collisionTransform.position,
          exclusionRadius: inradius,
          influenceRadius: inradius + max(maximumTrackableRadius, 1),
          repeats: pinned.repeats,
        )
      }
    }

    // Build initial active open-cell pool.
    var liveCells: [Int32] = []
    liveCells.reserveCapacity(totalCells)
    let threshold = Float(max(minimumLiveClearance, 0)) - cellHalfDiagonal
    for idx in 0..<totalCells {
      if clearance[idx] > threshold, isWorthSampling?(center(of: idx)) ?? true {
        liveCells.append(Int32(idx))
      }
    }
    openCells = liveCells
  }

  /// Stamps a newly placed symbol into the clearance field using its conservative inscribed radius.
  package mutating func recordPlacement(
    center: CGPoint,
    inradius: CGFloat,
    minimumSpacing: CGFloat,
    influenceMargin: CGFloat,
  ) {
    let exclusion = max(inradius, 0) + max(minimumSpacing, 0)
    guard exclusion > 0 else { return }

    stampDisk(
      center: center,
      exclusionRadius: exclusion,
      influenceRadius: exclusion + max(influenceMargin, 1),
    )
  }

  /// Makes a cell where a symbol didn’t fit less attractive.
  ///
  /// The field knows symbols by their inscribed circles, so it takes the middle of a hollow or scattered one for open
  /// space. Without this, a search for the largest gap would return there every time. The cell stays open to symbols
  /// smaller than the one that missed, whose inscribed radius is `inradius`.
  package mutating func recordMiss(at point: CGPoint, inradius: CGFloat) {
    let column = resolvedColumn(Int(floor(Float(point.x) * inverseCellWidth)))
    let row = resolvedRow(Int(floor(Float(point.y) * inverseCellHeight)))
    let index = row * width + column
    clearance[index] = min(clearance[index], max(clearance[index] * 0.8, Float(inradius) * 0.6))
  }

  /// Fast conservative check: returns `true` if `point` is provably well inside the mask boundary
  /// (so expensive per-vertex mask sampling can be skipped).
  @inline(__always)
  package func isGuaranteedInsideMask(at point: CGPoint, boundingRadius: CGFloat) -> Bool {
    guard let maskBoundaryDistance else { return false }

    let col = max(0, min(width - 1, Int(floor(Float(point.x) * inverseCellWidth))))
    let row = max(0, min(height - 1, Int(floor(Float(point.y) * inverseCellHeight))))
    let dist = maskBoundaryDistance[row * width + col]
    // Subtract full cell diagonal as safety margin for point offset within cell and rasterization quantization.
    return dist > Float(boundingRadius) + cellHalfDiagonal * 2.2
  }

  /// Returns the current conservative clearance at a point.
  @inline(__always)
  package func clearanceAt(_ point: CGPoint) -> Float {
    let col = resolvedColumn(Int(floor(Float(point.x) * inverseCellWidth)))
    let row = resolvedRow(Int(floor(Float(point.y) * inverseCellHeight)))
    return clearance[row * width + col]
  }

  /// Samples a random point from the active open-cell pool, retiring dead cells lazily in O(1).
  ///
  /// When `preferLargestGap` is `true`, runs a small tournament of `tournamentSize` active cells
  /// and chooses the cell with the highest remaining clearance.
  package mutating func sampleOpenPoint(
    requiredInradius: CGFloat,
    preferLargestGap: Bool,
    tournamentSize: Int = 4,
    using randomGenerator: inout some RandomNumberGenerator,
  ) -> (point: CGPoint, cellClearance: Float)? {
    let required = Float(max(requiredInradius, 0))
    let minThreshold = minimumLiveClearance - cellHalfDiagonal
    let candidateThreshold = required - cellHalfDiagonal

    var bestCellIndex = -1
    var bestClearance: Float = -Float.greatestFiniteMagnitude
    let draws = preferLargestGap ? max(1, tournamentSize) : 1
    var tries = 0
    let maxTries = draws * 4

    while tries < maxTries, openCells.isEmpty == false {
      tries += 1
      let poolIndex = Int.random(in: 0..<openCells.count, using: &randomGenerator)
      let cellIndex = Int(openCells[poolIndex])
      let value = clearance[cellIndex]

      if value <= minThreshold {
        // O(1) swap-remove retired saturated cell.
        let lastIndex = openCells.count - 1
        if poolIndex != lastIndex {
          openCells[poolIndex] = openCells[lastIndex]
        }
        openCells.removeLast()
        continue
      }

      if value >= candidateThreshold {
        if preferLargestGap == false {
          bestCellIndex = cellIndex
          bestClearance = value
          break
        }
        if value > bestClearance {
          bestClearance = value
          bestCellIndex = cellIndex
        }
        if tries >= draws {
          break
        }
      }
    }

    guard bestCellIndex >= 0 else { return nil }

    let row = bestCellIndex / width
    let col = bestCellIndex % width
    let minX = CGFloat(Float(col) * cellWidth)
    let minY = CGFloat(Float(row) * cellHeight)
    let maxX = min(tileSize.width, minX + CGFloat(cellWidth))
    let maxY = min(tileSize.height, minY + CGFloat(cellHeight))
    guard maxX > minX, maxY > minY else { return nil }

    let point = CGPoint(
      x: CGFloat.random(in: minX..<maxX, using: &randomGenerator),
      y: CGFloat.random(in: minY..<maxY, using: &randomGenerator),
    )
    return (point, bestClearance)
  }

  /// Conservative inscribed circle radius of a collision shape (guaranteed `<=` true shape interior).
  package static func conservativeInradius(for shape: CollisionShape, scale: CGFloat) -> CGFloat {
    let absScale = abs(scale)
    switch shape {
    case let .circle(center, radius):
      // Only centered portion is guaranteed around the placement origin.
      return max(0, abs(radius) - hypot(center.x, center.y)) * absScale
    case let .rectangle(center, size):
      let halfMin = min(abs(size.width), abs(size.height)) * 0.5
      return max(0, halfMin - hypot(center.x, center.y)) * absScale
    default:
      // For arbitrary/concave polygons, compute distance from origin to closest edge if origin is inside.
      let polygons = CollisionMath.polygons(for: shape)
      var minEdgeDist = CGFloat.greatestFiniteMagnitude
      var containsOrigin = false
      for poly in polygons where poly.points.count >= 3 {
        if isOriginInsideConvex(poly.points) {
          containsOrigin = true
          break
        }
      }
      guard containsOrigin else { return 0 }

      // Use distance from origin to the nearest vertex of the outer hull as a conservative lower bound
      // scaled by 0.5 (never overestimates the true inradius, so we never falsely prune valid gaps).
      for poly in polygons {
        for point in poly.points {
          let dist = hypot(point.x, point.y)
          if dist < minEdgeDist {
            minEdgeDist = dist
          }
        }
      }
      return minEdgeDist.isFinite ? minEdgeDist * 0.5 * absScale : 0
    }
  }

  private static func isOriginInsideConvex(_ points: [CGPoint]) -> Bool {
    let count = points.count
    var hasPos = false
    var hasNeg = false
    var prev = points[count - 1]
    for curr in points {
      let cross = (curr.x - prev.x) * (-prev.y) - (curr.y - prev.y) * (-prev.x)
      if cross > 1e-5 {
        hasPos = true
      } else if cross < -1e-5 {
        hasNeg = true
      }
      if hasPos, hasNeg {
        return false
      }
      prev = curr
    }
    return true
  }

  private mutating func stampDisk(
    center: CGPoint,
    exclusionRadius: CGFloat,
    influenceRadius: CGFloat,
    repeats: Bool = true,
  ) {
    let cx = Float(center.x)
    let cy = Float(center.y)
    let exclusion = Float(exclusionRadius)
    let influence = Float(influenceRadius)
    let influenceSq = influence * influence
    let tileW = Float(tileSize.width)
    let tileH = Float(tileSize.height)

    let minCol = Int(floor((cx - influence) * inverseCellWidth))
    let maxCol = Int(floor((cx + influence) * inverseCellWidth))
    let minRow = Int(floor((cy - influence) * inverseCellHeight))
    let maxRow = Int(floor((cy + influence) * inverseCellHeight))

    switch repeats ? edgeBehavior : .finite {
    case .finite:
      let rStart = max(0, minRow)
      let rEnd = min(height - 1, maxRow)
      let cStart = max(0, minCol)
      let cEnd = min(width - 1, maxCol)
      guard rStart <= rEnd, cStart <= cEnd else { return }

      for row in rStart...rEnd {
        let cellY = (Float(row) + 0.5) * cellHeight
        let dy = cellY - cy
        let dySq = dy * dy
        let rowOffset = row * width
        for col in cStart...cEnd {
          let cellX = (Float(col) + 0.5) * cellWidth
          let dx = cellX - cx
          let distSq = dx * dx + dySq
          if distSq <= influenceSq {
            let newClearance = distSq.squareRoot() - exclusion
            let idx = rowOffset + col
            if newClearance < clearance[idx] {
              clearance[idx] = newClearance
            }
          }
        }
      }

    case .seamlessWrapping:
      let rowSpan = min(maxRow - minRow + 1, height)
      let colSpan = min(maxCol - minCol + 1, width)
      for rowStep in 0..<rowSpan {
        let row = ShapePlacementWrapping.wrappedIndex(minRow + rowStep, modulus: height)
        let cellY = (Float(row) + 0.5) * cellHeight
        var dy = cellY - cy
        if tileH > 0 {
          dy -= (dy / tileH).rounded() * tileH
        }
        let dySq = dy * dy
        let rowOffset = row * width
        for colStep in 0..<colSpan {
          let col = ShapePlacementWrapping.wrappedIndex(minCol + colStep, modulus: width)
          let cellX = (Float(col) + 0.5) * cellWidth
          var dx = cellX - cx
          if tileW > 0 {
            dx -= (dx / tileW).rounded() * tileW
          }
          let distSq = dx * dx + dySq
          if distSq <= influenceSq {
            let newClearance = distSq.squareRoot() - exclusion
            let idx = rowOffset + col
            if newClearance < clearance[idx] {
              clearance[idx] = newClearance
            }
          }
        }
      }
    }
  }

  @inline(__always)
  private func resolvedColumn(_ raw: Int) -> Int {
    switch edgeBehavior {
    case .finite:
      max(0, min(width - 1, raw))
    case .seamlessWrapping:
      ShapePlacementWrapping.wrappedIndex(raw, modulus: width)
    }
  }

  @inline(__always)
  private func resolvedRow(_ raw: Int) -> Int {
    switch edgeBehavior {
    case .finite:
      max(0, min(height - 1, raw))
    case .seamlessWrapping:
      ShapePlacementWrapping.wrappedIndex(raw, modulus: height)
    }
  }

  /// Exact O(W * H) Felzenszwalb-Huttenlocher 2D Euclidean Distance Transform to nearest `inside == false` cell.
  private static func euclideanDistanceTransform(
    inside: [Bool],
    width: Int,
    height: Int,
    cellWidth: Float,
    cellHeight: Float,
  ) -> [Float] {
    let inf: Float = 1e18
    let total = width * height
    var f = [Float](repeating: 0, count: total)
    for i in 0..<total {
      f[i] = inside[i] ? inf : 0
    }

    let maxDim = max(width, height)
    var v = [Int](repeating: 0, count: maxDim)
    var z = [Float](repeating: 0, count: maxDim + 1)
    var lineIn = [Float](repeating: 0, count: maxDim)
    var lineOut = [Float](repeating: 0, count: maxDim)

    // Pass 1: horizontal 1D squared distance transform (scaled by cellWidth^2).
    let cwSq = cellWidth * cellWidth
    for row in 0..<height {
      let rowOffset = row * width
      for col in 0..<width {
        lineIn[col] = f[rowOffset + col]
      }
      dt1D(input: lineIn, count: width, stepSquared: cwSq, output: &lineOut, v: &v, z: &z)
      for col in 0..<width {
        f[rowOffset + col] = lineOut[col]
      }
    }

    // Pass 2: vertical 1D squared distance transform (scaled by cellHeight^2), then sqrt.
    let chSq = cellHeight * cellHeight
    var result = [Float](repeating: 0, count: total)
    for col in 0..<width {
      for row in 0..<height {
        lineIn[row] = f[row * width + col]
      }
      dt1D(input: lineIn, count: height, stepSquared: chSq, output: &lineOut, v: &v, z: &z)
      for row in 0..<height {
        let sq = lineOut[row]
        result[row * width + col] = sq < inf * 0.5 ? sq.squareRoot() : inf
      }
    }

    return result
  }

  /// 1D squared Euclidean distance transform in O(n) using lower envelope of parabolas.
  private static func dt1D(
    input: [Float],
    count: Int,
    stepSquared: Float,
    output: inout [Float],
    v: inout [Int],
    z: inout [Float],
  ) {
    guard count > 0 else { return }

    let inf: Float = 1e18
    var k = 0
    v[0] = 0
    z[0] = -Float.greatestFiniteMagnitude
    z[1] = Float.greatestFiniteMagnitude

    if count > 1 {
      for q in 1..<count {
        let fq = input[q]
        if fq >= inf * 0.5 {
          continue
        }

        while true {
          let r = v[k]
          let fr = input[r]
          if fr >= inf * 0.5 {
            v[k] = q
            z[k] = -Float.greatestFiniteMagnitude
            z[k + 1] = Float.greatestFiniteMagnitude
            break
          }
          let qf = Float(q)
          let rf = Float(r)
          let s = ((fq + qf * qf * stepSquared) - (fr + rf * rf * stepSquared)) /
            (2 * stepSquared * (qf - rf))
          if s <= z[k] {
            if k == 0 {
              v[0] = q
              z[0] = -Float.greatestFiniteMagnitude
              z[1] = Float.greatestFiniteMagnitude
              break
            }
            k -= 1
          } else {
            k += 1
            v[k] = q
            z[k] = s
            z[k + 1] = Float.greatestFiniteMagnitude
            break
          }
        }
      }
    }

    var envelopeIndex = 0
    for q in 0..<count {
      let qf = Float(q)
      while z[envelopeIndex + 1] < qf {
        envelopeIndex += 1
      }
      let r = v[envelopeIndex]
      let fr = input[r]
      if fr >= inf * 0.5 {
        output[q] = inf
      } else {
        let diff = qf - Float(r)
        output[q] = stepSquared * diff * diff + fr
      }
    }
  }
}
