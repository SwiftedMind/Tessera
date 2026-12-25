// By Dennis Müller

import CoreGraphics
import Foundation

/// One exact convex cell produced by toroidal Centroidal Voronoi tessellation.
public struct TesseraVoronoiCell: Hashable, Sendable {
  /// Cell center inside `[0, tileSize)`.
  public var center: CGPoint
  /// Exact convex polygon vertices around `center` (seamless across tile wrap boundaries).
  public var vertices: [CGPoint]
  /// Approximate inscribed radius inside the cell.
  public var inscribedRadius: CGFloat

  public init(center: CGPoint, vertices: [CGPoint], inscribedRadius: CGFloat) {
    self.center = center
    self.vertices = vertices
    self.inscribedRadius = inscribedRadius
  }
}

public extension LatticeGeometry {
  /// Computes an exact seamless toroidal Centroidal Voronoi tessellation inside `tileSize`
  /// using 3×3 periodic half-plane clipping and Lloyd relaxation.
  ///
  /// An area of several `tiles` starts with `cellCount` cells in each of them.
  static func voronoiCells(
    in tileSize: CGSize,
    cellCount: Int,
    relaxationIterations: Int = 3,
    seed: UInt64 = 1,
    tiles: SIMD2<Int> = SIMD2(1, 1),
  ) -> [TesseraVoronoiCell] {
    let w = max(1, tileSize.width), h = max(1, tileSize.height)
    let count = max(2, min(256, cellCount))
    let iters = max(0, min(12, relaxationIterations))
    var rng = SeededGenerator(seed: seed == 0 ? 1 : seed)

    // Stratified jittered initial seeds so Voronoi cells start evenly distributed.
    let gridSide = max(1, Int(ceil(sqrt(Double(count)))))
    var sites: [CGPoint] = []
    sites.reserveCapacity(count * tiles.x * tiles.y)
    for index in 0..<(count * tiles.x * tiles.y) {
      let i = index % count, tile = index / count
      let gx = Double(i % gridSide)
      let gy = Double(i / gridSide)
      let jx = (gx + Double.random(in: 0.12...0.88, using: &rng)) / Double(gridSide)
      let jy = (gy + Double.random(in: 0.12...0.88, using: &rng)) / Double(max(
        1,
        Int(ceil(Double(count) / Double(gridSide))),
      ))
      sites.append(CGPoint(
        x: CGFloat((jx + Double(tile % tiles.x)) / Double(tiles.x)) * w,
        y: CGFloat((jy + Double(tile / tiles.x)) / Double(tiles.y)) * h,
      ))
    }

    func computePolygons(for pts: [CGPoint]) -> [[CGPoint]] {
      var periodic: [(x: CGFloat, y: CGFloat, idx: Int, isCenter: Bool)] = []
      periodic.reserveCapacity(pts.count * 9)
      for oy in -1...1 {
        for ox in -1...1 {
          let isCenter = (ox == 0 && oy == 0)
          let dx = CGFloat(ox) * w, dy = CGFloat(oy) * h
          for (idx, pt) in pts.enumerated() {
            periodic.append((pt.x + dx, pt.y + dy, idx, isCenter))
          }
        }
      }

      return pts.enumerated().map { idx, p in
        var poly = [
          CGPoint(x: p.x - w, y: p.y - h),
          CGPoint(x: p.x + w, y: p.y - h),
          CGPoint(x: p.x + w, y: p.y + h),
          CGPoint(x: p.x - w, y: p.y + h),
        ]
        var reach = CGFloat.infinity
        for q in periodic {
          if q.isCenter, q.idx == idx { continue }
          let nx = q.x - p.x
          let ny = q.y - p.y
          // The border to a point this far away lies outside of the cell.
          if nx * nx + ny * ny > reach { continue }
          let mx = (p.x + q.x) * 0.5
          let my = (p.y + q.y) * 0.5
          poly = clipPolygon(poly, anchorX: mx, anchorY: my, normalX: nx, normalY: ny)
          if poly.count < 3 { break }
          reach = 4.001 * poly.reduce(0) { max($0, ($1.x - p.x) * ($1.x - p.x) + ($1.y - p.y) * ($1.y - p.y)) }
        }
        return poly
      }
    }

    var polygons = computePolygons(for: sites)
    for _ in 0..<iters {
      for i in sites.indices {
        let poly = polygons[i]
        guard poly.count >= 3 else { continue }

        let centroid = polygonCentroid(poly)
        sites[i] = ShapePlacementWrapping.wrappedPosition(centroid, in: tileSize)
      }
      polygons = computePolygons(for: sites)
    }

    return sites.indices.map { i in
      let center = sites[i]
      let poly = polygons[i]
      var minEdgeDist = min(w, h) * 0.5
      if poly.count >= 3 {
        for j in poly.indices {
          let a = poly[j]
          let b = poly[(j + 1) % poly.count]
          let d = pointToSegmentDistance(center, a: a, b: b)
          if d < minEdgeDist { minEdgeDist = d }
        }
      }
      return TesseraVoronoiCell(center: center, vertices: poly, inscribedRadius: max(1, minEdgeDist))
    }
  }

  /// Generates deterministic irregular Mondrian / Tatami rectangles partitioning `bounds`.
  static func bspRects(
    in bounds: CGRect,
    minCellFraction: Double = 0.16,
    splitProbability: Double = 0.72,
    seed: UInt64 = 1,
  ) -> [CGRect] {
    guard bounds.width > 0, bounds.height > 0 else { return [] }

    let minFrac = max(0.06, min(0.45, minCellFraction))
    let minW = bounds.width * CGFloat(minFrac)
    let minH = bounds.height * CGFloat(minFrac)
    let prob = max(0.1, min(1.0, splitProbability))
    var rng = SeededGenerator(seed: seed == 0 ? 1 : seed)
    var out: [CGRect] = []

    func split(_ rect: CGRect, depth: Int) {
      let canSplitH = rect.width >= minW * 2
      let canSplitV = rect.height >= minH * 2
      guard depth < 6, canSplitH || canSplitV else {
        out.append(rect)
        return
      }

      if depth >= 2, Double.random(in: 0..<1, using: &rng) > prob {
        out.append(rect)
        return
      }
      let splitHorizontal: Bool = if canSplitH, canSplitV {
        rect.width > rect.height * 1.15
          ? true
          : (rect.height > rect.width * 1.15 ? false : Bool.random(using: &rng))
      } else {
        canSplitH
      }
      let ratio = CGFloat(Double.random(in: 0.34...0.66, using: &rng))
      if splitHorizontal {
        let cut = max(minW, min(rect.width - minW, rect.width * ratio))
        split(CGRect(x: rect.minX, y: rect.minY, width: cut, height: rect.height), depth: depth + 1)
        split(CGRect(x: rect.minX + cut, y: rect.minY, width: rect.width - cut, height: rect.height), depth: depth + 1)
      } else {
        let cut = max(minH, min(rect.height - minH, rect.height * ratio))
        split(CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: cut), depth: depth + 1)
        split(CGRect(x: rect.minX, y: rect.minY + cut, width: rect.width, height: rect.height - cut), depth: depth + 1)
      }
    }

    split(bounds, depth: 0)
    return out
  }

  private static func clipPolygon(
    _ poly: [CGPoint],
    anchorX: CGFloat,
    anchorY: CGFloat,
    normalX: CGFloat,
    normalY: CGFloat,
  ) -> [CGPoint] {
    var out: [CGPoint] = []
    out.reserveCapacity(poly.count + 1)
    let count = poly.count
    for i in 0..<count {
      let a = poly[i]
      let b = poly[(i + 1) % count]
      let da = (a.x - anchorX) * normalX + (a.y - anchorY) * normalY
      let db = (b.x - anchorX) * normalX + (b.y - anchorY) * normalY
      if da <= 0 { out.append(a) }
      if (da <= 0) != (db <= 0) {
        let denom = da - db
        let t = abs(denom) > 1e-8 ? da / denom : 0.5
        out.append(CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
      }
    }
    return out
  }

  private static func polygonCentroid(_ poly: [CGPoint]) -> CGPoint {
    var area2: CGFloat = 0
    var cx: CGFloat = 0
    var cy: CGFloat = 0
    let n = poly.count
    for i in 0..<n {
      let a = poly[i], b = poly[(i + 1) % n]
      let cross = a.x * b.y - b.x * a.y
      area2 += cross
      cx += (a.x + b.x) * cross
      cy += (a.y + b.y) * cross
    }
    guard abs(area2) > 1e-6 else {
      let avgX = poly.reduce(0) { $0 + $1.x } / CGFloat(max(1, n))
      let avgY = poly.reduce(0) { $0 + $1.y } / CGFloat(max(1, n))
      return CGPoint(x: avgX, y: avgY)
    }

    return CGPoint(x: cx / (3 * area2), y: cy / (3 * area2))
  }

  private static func pointToSegmentDistance(_ p: CGPoint, a: CGPoint, b: CGPoint) -> CGFloat {
    let pax = p.x - a.x, pay = p.y - a.y
    let bax = b.x - a.x, bay = b.y - a.y
    let denom = bax * bax + bay * bay
    let h = denom > 1e-8 ? max(0, min(1, (pax * bax + pay * bay) / denom)) : 0
    return hypot(pax - bax * h, pay - bay * h)
  }
}
