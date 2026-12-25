// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI

/// Composable, value-identifiable 2D Signed Distance Field in logical output points.
///
/// Negative values are inside the protected/filled region; positive values are outside.
/// Powers arbitrary-silhouette Make Room (`Flow`, `Shrink`, `Garland Frame`, `Veil`, `AdaptiveRoute`),
/// distance-to-boundary placement steering, and alpha/typography contour tracing.
public indirect enum BoundarySDF: Hashable, Sendable {
  /// Infinite open space (always positive distance).
  case empty
  /// Circle centered at `center` with `radius`.
  case circle(center: CGPoint, radius: CGFloat)
  /// Rounded rectangle with uniform corner radius.
  case roundedRect(CGRect, cornerRadius: CGFloat)
  /// Superellipse (squircle-like 4th-power box) matching iPhone Lock Screen breathing room.
  case superellipse(CGRect, power: CGFloat = 4)
  /// Capsule segment between `from` and `to` with half-width `radius`.
  case capsule(from: CGPoint, to: CGPoint, radius: CGFloat)
  /// Smooth or sharp polyline / drawn stroke (Quiet Brush!) with constant `radius` and optional smooth-join `blend`.
  case polyline(points: [CGPoint], radius: CGFloat, smoothJoin: CGFloat = 0)
  /// Regular star centered at `center`.
  case star(center: CGPoint, points: Int, outerRadius: CGFloat, innerRadius: CGFloat, rotation: CGFloat = 0)
  /// Archway silhouette (semicircular top joined to rectangular base).
  case arch(CGRect)
  /// Ticket silhouette with semicircular side bites.
  case ticket(CGRect, cornerRadius: CGFloat, biteRadius: CGFloat)
  /// Closed polygon (exact winding-number signed distance to edges).
  case polygon([CGPoint])
  /// Half-plane defined by a point on the edge and outward unit normal (useful for screen edges / menu bar / dock).
  case halfPlane(origin: CGPoint, normal: CGPoint)
  /// Rasterized Euclidean Distance Transform field (typography, logos, Vision foreground cutouts, arbitrary SwiftUI
  /// views).
  case distanceField(AlphaDistanceField)

  // MARK: - CSG & Domain Operations

  /// Exact hard union (`min`).
  case union([BoundarySDF])
  /// Polynomial smooth-minimum union (metaball merging with radius `k`).
  case smoothUnion([BoundarySDF], smoothness: CGFloat)
  /// Exact subtraction (`a \ b`).
  case subtract(BoundarySDF, BoundarySDF)
  /// Smooth subtraction with radius `k`.
  case smoothSubtract(BoundarySDF, BoundarySDF, smoothness: CGFloat)
  /// Exact intersection (`max`).
  case intersect(BoundarySDF, BoundarySDF)
  /// Outset (`> 0`) or inset (`< 0`) by `margin` points.
  case offset(BoundarySDF, by: CGFloat)
  /// Annular rim / frame band of half-thickness `halfWidth` around the zero contour.
  case onion(BoundarySDF, halfWidth: CGFloat)
  /// Affine transform applied to the shape (translation + rotation + uniform scale).
  case transformed(BoundarySDF, translation: CGPoint, rotationRadians: CGFloat, scale: CGFloat)
  /// Continuous linear morph between two SDFs (`progress` in `0...1`).
  case morph(from: BoundarySDF, to: BoundarySDF, progress: CGFloat)

  // MARK: - Evaluation

  /// Evaluates the signed distance at `point` in logical output points (negative inside, positive outside).
  public func distance(at point: CGPoint) -> CGFloat {
    switch self {
    case .empty:
      return .greatestFiniteMagnitude

    case let .circle(center, radius):
      return hypot(point.x - center.x, point.y - center.y) - radius

    case let .roundedRect(rect, cornerRadius):
      let r = max(0, min(cornerRadius, min(rect.width, rect.height) * 0.5))
      let qx = abs(point.x - rect.midX) - rect.width * 0.5 + r
      let qy = abs(point.y - rect.midY) - rect.height * 0.5 + r
      return hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0) - r

    case let .superellipse(rect, power):
      let hw = max(rect.width * 0.5, 0.001)
      let hh = max(rect.height * 0.5, 0.001)
      let x = abs(point.x - rect.midX) / hw
      let y = abs(point.y - rect.midY) / hh
      let d: CGFloat
      if abs(power - 4) < 0.001 {
        let x2 = x * x, y2 = y * y
        d = sqrt(sqrt(x2 * x2 + y2 * y2))
      } else {
        let p = max(2, power)
        d = pow(pow(x, p) + pow(y, p), 1 / p)
      }
      return (d - 1) * min(hw, hh)

    case let .capsule(from, to, radius):
      return Self.segmentDistance(point, a: from, b: to) - radius

    case let .polyline(points, radius, smoothJoin):
      guard !points.isEmpty else { return .greatestFiniteMagnitude }

      if points.count == 1 {
        return hypot(point.x - points[0].x, point.y - points[0].y) - radius
      }
      var best = CGFloat.greatestFiniteMagnitude
      for i in 0..<(points.count - 1) {
        let seg = Self.segmentDistance(point, a: points[i], b: points[i + 1]) - radius
        best = smoothJoin > 0 ? Self.smin(best, seg, k: smoothJoin) : min(best, seg)
      }
      return best

    case let .star(center, count, outerRadius, innerRadius, rotation):
      let k = max(3, count)
      let x = point.x - center.x
      let y = point.y - center.y
      let dist = hypot(x, y)
      let angle = atan2(y, x) - rotation
      let sector = (2 * .pi) / CGFloat(k)
      var a = angle.truncatingRemainder(dividingBy: sector)
      if a < 0 { a += sector }
      a -= sector * 0.5
      let r = innerRadius + (outerRadius - innerRadius) * pow(0.5 + 0.5 * cos(a * CGFloat(k)), 1.55)
      return dist - r

    case let .arch(rect):
      let hw = rect.width * 0.5
      let topCenterY = rect.minY + hw
      if point.y <= topCenterY {
        return hypot(point.x - rect.midX, point.y - topCenterY) - hw
      }
      let qx = abs(point.x - rect.midX) - hw
      let qy = point.y - rect.maxY
      return hypot(max(qx, 0), max(qy, 0)) + min(max(qx, qy), 0)

    case let .ticket(rect, cornerRadius, biteRadius):
      let base = BoundarySDF.roundedRect(rect, cornerRadius: cornerRadius).distance(at: point)
      guard biteRadius > 0 else { return base }

      let leftBite = hypot(point.x - rect.minX, point.y - rect.midY) - biteRadius
      let rightBite = hypot(point.x - rect.maxX, point.y - rect.midY) - biteRadius
      return max(base, -min(leftBite, rightBite))

    case let .polygon(points):
      return Self.polygonDistance(point, points: points)

    case let .halfPlane(origin, normal):
      let len = hypot(normal.x, normal.y)
      guard len > 1e-6 else { return .greatestFiniteMagnitude }

      return ((point.x - origin.x) * normal.x + (point.y - origin.y) * normal.y) / len

    case let .distanceField(field):
      return field.distance(at: point)

    case let .union(children):
      var best = CGFloat.greatestFiniteMagnitude
      for child in children {
        best = min(best, child.distance(at: point))
      }
      return best

    case let .smoothUnion(children, smoothness):
      var best = CGFloat.greatestFiniteMagnitude
      for child in children {
        let d = child.distance(at: point)
        best = best == .greatestFiniteMagnitude ? d : Self.smin(best, d, k: smoothness)
      }
      return best

    case let .subtract(lhs, rhs):
      return max(lhs.distance(at: point), -rhs.distance(at: point))

    case let .smoothSubtract(lhs, rhs, smoothness):
      let a = lhs.distance(at: point)
      let b = -rhs.distance(at: point)
      return -Self.smin(-a, -b, k: smoothness)

    case let .intersect(lhs, rhs):
      return max(lhs.distance(at: point), rhs.distance(at: point))

    case let .offset(inner, margin):
      return inner.distance(at: point) - margin

    case let .onion(inner, halfWidth):
      return abs(inner.distance(at: point)) - abs(halfWidth)

    case let .transformed(inner, translation, rotationRadians, scale):
      let safeScale = abs(scale) > 1e-5 ? abs(scale) : 1
      let dx = point.x - translation.x
      let dy = point.y - translation.y
      let c = cos(-rotationRadians), s = sin(-rotationRadians)
      let local = CGPoint(
        x: (dx * c - dy * s) / safeScale,
        y: (dx * s + dy * c) / safeScale,
      )
      return inner.distance(at: local) * safeScale

    case let .morph(from, to, progress):
      let t = max(0, min(1, progress))
      return from.distance(at: point) * (1 - t) + to.distance(at: point) * t
    }
  }

  /// Normalized outward normal at `point` (analytic for common primitives, central differences otherwise).
  public func gradient(at point: CGPoint, epsilon: CGFloat = 1.5) -> CGPoint {
    switch self {
    case let .circle(center, _):
      let dx = point.x - center.x, dy = point.y - center.y
      let len = hypot(dx, dy)
      return len > 1e-5 ? CGPoint(x: dx / len, y: dy / len) : CGPoint(x: 0, y: -1)

    case let .superellipse(rect, power) where abs(power - 4) < 0.001:
      let hw = max(rect.width * 0.5, 0.001)
      let hh = max(rect.height * 0.5, 0.001)
      let x = (point.x - rect.midX) / hw
      let y = (point.y - rect.midY) / hh
      let gx = (x * x * x) / hw
      let gy = (y * y * y) / hh
      let len = hypot(gx, gy)
      return len > 1e-5 ? CGPoint(x: gx / len, y: gy / len) : CGPoint(x: 0, y: -1)

    case let .offset(inner, _):
      return inner.gradient(at: point, epsilon: epsilon)

    default:
      let e = max(0.25, epsilon)
      let gx = distance(at: CGPoint(x: point.x + e, y: point.y)) - distance(at: CGPoint(x: point.x - e, y: point.y))
      let gy = distance(at: CGPoint(x: point.x, y: point.y + e)) - distance(at: CGPoint(x: point.x, y: point.y - e))
      let len = hypot(gx, gy)
      guard len > 1e-5 else { return CGPoint(x: 0, y: -1) }

      return CGPoint(x: gx / len, y: gy / len)
    }
  }

  /// Conservative axis-aligned bounding box of the zero contour (`nil` if unbounded like `.halfPlane`).
  public var boundingBox: CGRect? {
    switch self {
    case .empty, .halfPlane:
      return nil
    case let .circle(c, r):
      return CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
    case let .roundedRect(rect, _), let .superellipse(rect, _), let .arch(rect), let .ticket(rect, _, _):
      return rect
    case let .capsule(a, b, r):
      return CGRect(
        x: min(a.x, b.x) - r,
        y: min(a.y, b.y) - r,
        width: abs(b.x - a.x) + 2 * r,
        height: abs(b.y - a.y) + 2 * r,
      )
    case let .polyline(pts, r, _):
      guard let first = pts.first else { return nil }

      var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
      for p in pts.dropFirst() {
        minX = min(minX, p.x); maxX = max(maxX, p.x)
        minY = min(minY, p.y); maxY = max(maxY, p.y)
      }
      return CGRect(x: minX - r, y: minY - r, width: maxX - minX + 2 * r, height: maxY - minY + 2 * r)
    case let .star(c, _, outerR, _, _):
      return CGRect(x: c.x - outerR, y: c.y - outerR, width: outerR * 2, height: outerR * 2)
    case let .polygon(pts):
      guard let first = pts.first else { return nil }

      var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
      for p in pts.dropFirst() {
        minX = min(minX, p.x); maxX = max(maxX, p.x)
        minY = min(minY, p.y); maxY = max(maxY, p.y)
      }
      return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    case let .distanceField(field):
      return field.frame
    case let .union(children), let .smoothUnion(children, _):
      var acc: CGRect?
      for c in children {
        guard let box = c.boundingBox else { return nil }

        acc = acc.map { $0.union(box) } ?? box
      }
      return acc
    case let .subtract(lhs, _), let .smoothSubtract(lhs, _, _):
      return lhs.boundingBox
    case let .intersect(lhs, rhs):
      guard let a = lhs.boundingBox, let b = rhs.boundingBox else { return lhs.boundingBox ?? rhs.boundingBox }

      return a.intersection(b)
    case let .offset(inner, margin):
      return inner.boundingBox?.insetBy(dx: -margin, dy: -margin)
    case let .onion(inner, halfWidth):
      return inner.boundingBox?.insetBy(dx: -abs(halfWidth), dy: -abs(halfWidth))
    case let .transformed(inner, translation, rotationRadians, scale):
      guard let box = inner.boundingBox else { return nil }

      let t = CGAffineTransform(translationX: translation.x, y: translation.y)
        .rotated(by: rotationRadians)
        .scaledBy(x: scale, y: scale)
      return box.applying(t)
    case let .morph(from, to, _):
      guard let a = from.boundingBox, let b = to.boundingBox else { return nil }

      return a.union(b)
    }
  }

  /// Wraps this `BoundarySDF` as a `TesseraBoundary` compatible with `TesseraComposition` and `TesseraTile`.
  public func asTesseraBoundary(
    frameProgress: CGFloat = 0,
    outline: TesseraBoundary.Outline? = nil,
  ) -> TesseraBoundary {
    TesseraBoundary(frameProgress: frameProgress, outline: outline) { point in
      distance(at: point)
    }
  }

  /// Polynomial smooth-minimum blending (`k > 0` blends seams smoothly like mercury).
  @inline(__always)
  public static func smin(_ a: CGFloat, _ b: CGFloat, k: CGFloat) -> CGFloat {
    guard k > 1e-5 else { return min(a, b) }

    let h = max(k - abs(a - b), 0) / k
    return min(a, b) - h * h * k * 0.25
  }

  @inline(__always)
  private static func segmentDistance(_ p: CGPoint, a: CGPoint, b: CGPoint) -> CGFloat {
    let pax = p.x - a.x, pay = p.y - a.y
    let bax = b.x - a.x, bay = b.y - a.y
    let denom = bax * bax + bay * bay
    let h = denom > 1e-8 ? max(0, min(1, (pax * bax + pay * bay) / denom)) : 0
    return hypot(pax - bax * h, pay - bay * h)
  }

  private static func polygonDistance(_ p: CGPoint, points: [CGPoint]) -> CGFloat {
    let n = points.count
    guard n >= 3 else { return .greatestFiniteMagnitude }

    var minDistSq = CGFloat.greatestFiniteMagnitude
    var inside = false
    var j = n - 1
    for i in 0..<n {
      let a = points[i], b = points[j]
      let d = segmentDistance(p, a: a, b: b)
      if d * d < minDistSq { minDistSq = d * d }
      if (a.y > p.y) != (b.y > p.y),
         p.x < (b.x - a.x) * (p.y - a.y) / (b.y - a.y) + a.x {
        inside.toggle()
      }
      j = i
    }
    let dist = sqrt(minDistSq)
    return inside ? -dist : dist
  }
}

/// Exact 2D Euclidean Distance Transform signed distance field built from an alpha bitmap,
/// `CGImage`, or SwiftUI view (typography, logos, Vision subject cutouts).
///
/// Uses the O(W·H) Felzenszwalb-Huttenlocher exact squared Euclidean distance transform,
/// with optional exterior flood-fill so enclosed letter counters (like `O`, `A`, `e`) stay protected.
public final class AlphaDistanceField: Hashable, @unchecked Sendable {
  /// Stable cache identity for `GeometryCache` and async Make Room reuse.
  public let cacheKey: UInt64
  /// Logical output frame this distance field maps onto.
  public let frame: CGRect
  private let width: Int
  private let height: Int
  private let distances: [Float] // signed distance in pixel units, negative inside
  private let unitsPerPixelX: CGFloat
  private let unitsPerPixelY: CGFloat

  /// Creates a signed distance field from an alpha bitmap (`CGImage`).
  ///
  /// - Parameters:
  ///   - image: Source image whose alpha channel defines the silhouette.
  ///   - frame: Output-space rectangle the image maps onto.
  ///   - maxResolution: Longest pixel side of the EDT grid (default `160`).
  ///   - alphaThreshold: Alpha threshold (`0...1`) treating pixels as solid.
  ///   - fillInteriorHoles: When `true`, encloses holes (like letter counters) as negative/protected.
  ///   - cacheKey: Optional stable key; derived from bitmap hash when omitted.
  public convenience init?(
    cgImage: CGImage,
    frame: CGRect,
    maxResolution: Int = 160,
    alphaThreshold: CGFloat = 0.08,
    fillInteriorHoles: Bool = true,
    cacheKey: UInt64? = nil,
  ) {
    guard frame.width > 0, frame.height > 0, cgImage.width > 0, cgImage.height > 0 else { return nil }

    let longest = max(frame.width, frame.height)
    let clampedRes = max(16, min(512, maxResolution))
    let scale = CGFloat(clampedRes) / longest
    let gridW = max(8, Int((frame.width * scale).rounded()))
    let gridH = max(8, Int((frame.height * scale).rounded()))
    // Add 2-pixel border so exterior flood-fill always reaches all sides cleanly.
    let pad = 2
    let w = gridW + pad * 2
    let h = gridH + pad * 2

    var alphaBytes = [UInt8](repeating: 0, count: w * h)
    guard let ctx = CGContext(
      data: &alphaBytes,
      width: w,
      height: h,
      bitsPerComponent: 8,
      bytesPerRow: w,
      space: CGColorSpaceCreateDeviceGray(),
      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue,
    ) else { return nil }

    ctx.interpolationQuality = .medium
    ctx.draw(cgImage, in: CGRect(x: pad, y: pad, width: gridW, height: gridH))

    let thresholdByte = UInt8(max(1, min(255, Int((alphaThreshold * 255).rounded()))))
    var solid = [Bool](repeating: false, count: w * h)
    var anySolid = false
    for i in 0..<(w * h) {
      if alphaBytes[i] >= thresholdByte {
        solid[i] = true
        anySolid = true
      }
    }
    guard anySolid else { return nil }

    let resolvedKey: UInt64
    if let cacheKey {
      resolvedKey = cacheKey
    } else {
      var hasher = DeterministicHasher()
      hasher.combine(w)
      hasher.combine(h)
      for i in stride(from: 0, to: alphaBytes.count, by: max(1, alphaBytes.count / 256)) {
        hasher.combine(Int(alphaBytes[i]))
      }
      resolvedKey = hasher.finalize()
    }

    self.init(
      solidMask: solid,
      width: w,
      height: h,
      padding: pad,
      frame: frame,
      fillInteriorHoles: fillInteriorHoles,
      cacheKey: resolvedKey,
    )
  }

  /// Creates a signed distance field from a SwiftUI view (e.g. Lock Screen clock, curved typography, logo).
  @MainActor
  public static func fromView(
    size: CGSize,
    frame: CGRect,
    maxResolution: Int = 160,
    alphaThreshold: CGFloat = 0.08,
    fillInteriorHoles: Bool = true,
    cacheKey: UInt64? = nil,
    @ViewBuilder content: () -> some View,
  ) -> AlphaDistanceField? {
    guard size.width > 0, size.height > 0 else { return nil }

    let scale = CGFloat(max(16, min(512, maxResolution))) / max(size.width, size.height)
    let renderer = ImageRenderer(content: content().frame(width: size.width, height: size.height))
    renderer.scale = scale
    guard let image = renderer.cgImage else { return nil }

    return AlphaDistanceField(
      cgImage: image,
      frame: frame,
      maxResolution: maxResolution,
      alphaThreshold: alphaThreshold,
      fillInteriorHoles: fillInteriorHoles,
      cacheKey: cacheKey,
    )
  }

  package init(
    solidMask: [Bool],
    width: Int,
    height: Int,
    padding: Int,
    frame: CGRect,
    fillInteriorHoles: Bool,
    cacheKey: UInt64,
  ) {
    self.cacheKey = cacheKey
    self.frame = frame
    self.width = width
    self.height = height
    let innerW = max(1, width - padding * 2)
    let innerH = max(1, height - padding * 2)
    unitsPerPixelX = frame.width / CGFloat(innerW)
    unitsPerPixelY = frame.height / CGFloat(innerH)

    var effectiveSolid = solidMask
    if fillInteriorHoles {
      var exterior = [Bool](repeating: false, count: width * height)
      var stack = [0]
      exterior[0] = true
      while let idx = stack.popLast() {
        let x = idx % width
        let y = idx / width
        func push(_ nx: Int, _ ny: Int) {
          let ni = ny * width + nx
          if !exterior[ni], !solidMask[ni] {
            exterior[ni] = true
            stack.append(ni)
          }
        }
        if x > 0 { push(x - 1, y) }
        if x + 1 < width { push(x + 1, y) }
        if y > 0 { push(x, y - 1) }
        if y + 1 < height { push(x, y + 1) }
      }
      for i in 0..<effectiveSolid.count {
        effectiveSolid[i] = !exterior[i]
      }
    }

    // Exact 2D Felzenszwalb-Huttenlocher EDT for both outside (>0) and inside (<0).
    let outsideDist = Self.exactEDT(width: width, height: height) { effectiveSolid[$0] }
    let insideDist = Self.exactEDT(width: width, height: height) { !effectiveSolid[$0] }
    var signed = [Float](repeating: 0, count: width * height)
    for i in 0..<signed.count {
      signed[i] = effectiveSolid[i] ? -(insideDist[i] - 0.5) : max(0, outsideDist[i] - 0.5)
    }
    distances = signed
  }

  /// Evaluates bilinearly interpolated signed distance in output points (negative inside).
  public func distance(at point: CGPoint) -> CGFloat {
    let pad: CGFloat = 2
    let gx = (point.x - frame.minX) / unitsPerPixelX + pad - 0.5
    let gy = (point.y - frame.minY) / unitsPerPixelY + pad - 0.5
    let clampedX = min(CGFloat(width - 2), max(0, gx))
    let clampedY = min(CGFloat(height - 2), max(0, gy))
    let ix = Int(floor(clampedX)), iy = Int(floor(clampedY))
    let fx = Float(clampedX - CGFloat(ix)), fy = Float(clampedY - CGFloat(iy))
    let row0 = iy * width + ix
    let row1 = (iy + 1) * width + ix
    let top = distances[row0] + fx * (distances[row0 + 1] - distances[row0])
    let bot = distances[row1] + fx * (distances[row1 + 1] - distances[row1])
    let localDist = CGFloat(top + fy * (bot - top))
    let extraX = (gx - clampedX) * unitsPerPixelX
    let extraY = (gy - clampedY) * unitsPerPixelY
    let unit = (unitsPerPixelX + unitsPerPixelY) * 0.5
    return localDist * unit + hypot(extraX, extraY)
  }

  public static func == (lhs: AlphaDistanceField, rhs: AlphaDistanceField) -> Bool {
    lhs.cacheKey == rhs.cacheKey && lhs.frame == rhs.frame && lhs.width == rhs.width && lhs.height == rhs.height
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(cacheKey)
    hasher.combine(frame.origin.x)
    hasher.combine(frame.origin.y)
    hasher.combine(frame.size.width)
    hasher.combine(frame.size.height)
  }

  /// Exact O(W·H) Felzenszwalb-Huttenlocher 2D Euclidean Distance Transform.
  private static func exactEDT(width: Int, height: Int, isFeature: (Int) -> Bool) -> [Float] {
    let inf: Float = 1e12
    let count = width * height
    var f = [Float](repeating: inf, count: count)
    for i in 0..<count where isFeature(i) { f[i] = 0 }

    let maxDim = max(width, height)
    var v = [Int](repeating: 0, count: maxDim)
    var z = [Float](repeating: 0, count: maxDim + 1)
    var d = [Float](repeating: 0, count: maxDim)
    var g = [Float](repeating: 0, count: count)

    func edt1D(_ input: [Float], offset: Int, stride: Int, length: Int, output: inout [Float]) {
      var k = 0
      v[0] = 0
      z[0] = -inf
      z[1] = inf
      for q in 1..<length {
        let fq = input[offset + q * stride]
        var s: Float = 0
        while true {
          let r = v[k]
          let fr = input[offset + r * stride]
          s = ((fq + Float(q * q)) - (fr + Float(r * r))) / Float(2 * (q - r))
          if s <= z[k] {
            k -= 1
            if k < 0 { k = 0; break }
          } else {
            break
          }
        }
        k += 1
        v[k] = q
        z[k] = s
        z[k + 1] = inf
      }
      k = 0
      for q in 0..<length {
        while z[k + 1] < Float(q) { k += 1 }
        let r = v[k]
        let diff = Float(q - r)
        d[q] = diff * diff + input[offset + r * stride]
      }
      for q in 0..<length {
        output[offset + q * stride] = d[q]
      }
    }

    // Pass 1: columns
    for x in 0..<width {
      edt1D(f, offset: x, stride: width, length: height, output: &g)
    }
    // Pass 2: rows
    var resultSq = [Float](repeating: 0, count: count)
    for y in 0..<height {
      edt1D(g, offset: y * width, stride: 1, length: width, output: &resultSq)
    }
    return resultSq.map { sqrt(max(0, $0)) }
  }
}
