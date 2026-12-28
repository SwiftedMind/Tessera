// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore

/// Turns drawings into closed outlines, and measures them.
enum TravelOutlines {
  typealias Point = SIMD2<Double>
  typealias Part = TravelArtwork.Part

  // MARK: - Reading

  /// Every inked piece from back to front. Holes and islands share the even-odd rule.
  ///
  /// Not `isExact` when pieces fade or blend as a group, which they can't do one by one.
  static func parts(of graphic: VectorGraphic) -> (parts: [Part], isExact: Bool) {
    var parts: [Part] = [], isExact = true
    collect(graphic.elements, transform: .identity, opacity: 1, clip: nil, into: &parts, isExact: &isExact)
    return (parts, isExact)
  }

  /// Whether any piece lies on another.
  static func overlap(_ parts: some Collection<Part>) -> Bool {
    let pieces = parts.map(Piece.init)
    return pieces.indices.contains { above in pieces[..<above].contains { $0.touches(pieces[above]) } }
  }

  /// Only a reversal or an ambiguous image can change the stacking of two inks.
  /// Save exact path intersections for those pairs.
  static func keepsOrder(_ parts: [Part], images: [Int?]) -> Bool {
    guard parts.count > 1 else { return true }

    let pieces = parts.map(Piece.init)
    for above in parts.indices {
      for below in 0..<above {
        if let first = images[below], let second = images[above], first < second { continue }
        if parts[below].color == parts[above].color, parts[below].shade == parts[above].shade { continue }
        if pieces[below].touches(pieces[above]) { return false }
      }
    }
    return true
  }

  private struct Piece {
    let path: CGPath
    let bounds: CGRect

    init(_ part: Part) {
      path = part.path
      bounds = path.boundingBoxOfPath
    }

    func touches(_ other: Self) -> Bool {
      bounds.intersects(other.bounds) && path.intersects(other.path, using: .evenOdd)
    }
  }

  private static func collect(
    _ elements: [VectorGraphic.Element], transform: CGAffineTransform, opacity: Double, clip: CGPath?,
    into parts: inout [Part], isExact: inout Bool,
  ) {
    func add(_ path: CGPath, _ paint: VectorGraphic.Paint, _ opacity: Double) {
      var transform = transform
      guard var ink = path.copy(using: &transform) else { return }

      if let clip { ink = ink.intersection(clip, using: .winding) }
      let rings = rings(of: ink)
      var color = average(paint)
      color.w *= opacity
      guard !rings.isEmpty, color.w > 0.01 else { return }

      if !keepsShape(of: paint, transform) { isExact = false }
      parts.append(Part(rings: rings, color: color, shade: shade(paint, opacity: opacity, transform: transform)))
    }
    for element in elements {
      let first = parts.count
      switch element {
      case let .shape(path, fill, eoFill, stroke, own, blendMode):
        // Over nothing, every blend mode looks the same.
        if blendMode != .normal, first > 0 { isExact = false }
        let path = path.makeCGPath()
        if let fill, fill.isVisible {
          add(path.normalized(using: eoFill ? .evenOdd : .winding), fill, opacity * own)
        }
        if let stroke, stroke.lineWidth > 0, stroke.paint.isVisible {
          let dashed = stroke.dash.isEmpty
            ? path : path.copy(dashingWithPhase: stroke.dashPhase, lengths: stroke.dash)
          add(dashed.copy(
            strokingWithWidth: stroke.lineWidth, lineCap: stroke.lineCap.cgCap, lineJoin: stroke.lineJoin.cgJoin,
            miterLimit: stroke.miterLimit,
          ).normalized(using: .winding), stroke.paint, opacity * own)
        }

      case let .group(translation, rotation, scaleX, scaleY, own, blendMode, clipPath, children):
        let inner = CGAffineTransform(translationX: translation.x, y: translation.y)
          .rotated(by: rotation).scaledBy(x: scaleX, y: scaleY).concatenating(transform)
        var childClip = clip
        if let clipPath {
          var inner = inner
          let own = clipPath.makeCGPath().copy(using: &inner)
          childClip = own.map { own in clip.map { own.intersection($0, using: .winding) } ?? own } ?? clip
        }
        collect(
          children, transform: inner, opacity: opacity * own, clip: childClip, into: &parts, isExact: &isExact,
        )
        if blendMode != .normal, first > 0 { isExact = false }
        if own < 1, children.count > 1, isExact, overlap(parts[first...]) { isExact = false }
      }
    }
  }

  /// A stretched gradient can't be described by two points and two radii anymore.
  private static func keepsShape(of paint: VectorGraphic.Paint, _ transform: CGAffineTransform) -> Bool {
    func moved(_ x: Double, _ y: Double) -> Point {
      Point(transform.a * x + transform.c * y, transform.b * x + transform.d * y)
    }
    func length(_ way: Point) -> Double { (way * way).sum().squareRoot() }
    let along: Point, across: Point
    switch paint {
    case .solid: return true
    case let .linearGradient(_, start, end):
      let x = end.x - start.x, y = end.y - start.y
      (along, across) = (moved(x, y), moved(-y, x))
    case .radialGradient:
      (along, across) = (moved(1, 0), moved(0, 1))
      guard abs(length(along) - length(across)) < 0.01 * length(along) else { return false }
    }
    return abs((along * across).sum()) < 0.01 * length(along) * length(across) + 1e-12
  }

  private static func shade(
    _ paint: VectorGraphic.Paint, opacity: Double, transform: CGAffineTransform,
  ) -> TravelShade? {
    func point(_ x: Double, _ y: Double) -> Point {
      let point = CGPoint(x: x, y: y).applying(transform)
      return Point(point.x, point.y)
    }
    func stops(_ stops: [VectorGraphic.Paint.GradientStop]) -> [TravelShade.Stop] {
      stops.map {
        TravelShade.Stop(
          color: SIMD4($0.color.red, $0.color.green, $0.color.blue, $0.color.alpha * opacity), location: $0.location,
        )
      }
    }
    switch paint {
    case .solid: return nil

    case let .linearGradient(colors, start, end):
      return TravelShade(
        isRadial: false, start: point(start.x, start.y), end: point(end.x, end.y), stops: stops(colors),
      )

    case let .radialGradient(colors, center, startRadius, endRadius):
      let scale = abs(transform.a * transform.d - transform.b * transform.c).squareRoot()
      let center = point(center.x, center.y)
      return TravelShade(
        isRadial: true, start: center, end: center, startRadius: startRadius * scale, endRadius: endRadius * scale,
        stops: stops(colors),
      )
    }
  }

  private static func average(_ paint: VectorGraphic.Paint) -> SIMD4<Double> {
    func vector(_ color: VectorGraphic.RGBA) -> SIMD4<Double> {
      SIMD4(color.red, color.green, color.blue, color.alpha)
    }
    switch paint {
    case let .solid(color, _): return vector(color)
    case let .linearGradient(stops, _, _), let .radialGradient(stops, _, _, _):
      return stops.reduce(SIMD4<Double>.zero) { $0 + vector($1.color) } / Double(max(1, stops.count))
    }
  }

  /// Straight pieces close enough to the curve that nobody can tell while a shape moves.
  static func rings(of path: CGPath, isUnit: Bool = false) -> [[Point]] {
    let bounds = path.boundingBoxOfPath
    guard !bounds.isNull, !bounds.isEmpty else { return [] }

    let flat = isUnit ? path : path
      .flattened(threshold: (max(bounds.width, bounds.height) * 0.004).clamped(to: 0.02...0.1))
    var rings: [[Point]] = [], ring: [Point] = []
    func close() {
      while let first = ring.first, let last = ring.last, ring.count > 1,
            abs(first.x - last.x) + abs(first.y - last.y) < 1e-4 { ring.removeLast() }
      if ring.count > 2 { rings.append(ring) }
      ring = []
    }
    flat.applyWithBlock { element in
      let element = element.pointee
      switch element.type {
      case .moveToPoint:
        close()
        ring = [Point(element.points[0].x, element.points[0].y)]
      case .addLineToPoint: ring.append(Point(element.points[0].x, element.points[0].y))
      case .closeSubpath: close()
      default: break
      }
    }
    close()
    return rings.filter { abs(area($0)) > (isUnit ? 1e-4 : 0.01) }
  }

  // MARK: - Measuring

  static func area(_ ring: [Point]) -> Double {
    guard var last = ring.last else { return 0 }

    var sum = 0.0
    for point in ring {
      sum += last.x * point.y - point.x * last.y
      last = point
    }
    return sum / 2
  }

  static func center(of ring: [Point]) -> Point {
    ring.reduce(.zero, +) / Double(max(1, ring.count))
  }

  static func contains(_ ring: [Point], _ point: Point) -> Bool {
    guard var a = ring.last else { return false }

    var isInside = false
    for b in ring {
      if (a.y > point.y) != (b.y > point.y), point.x < (b.x - a.x) * (point.y - a.y) / (b.y - a.y) + a.x {
        isInside.toggle()
      }
      a = b
    }
    return isInside
  }

  /// Whether this point is close to any edge of the unit drawing.
  static func isNear(_ rings: [[Point]], _ point: Point) -> Bool {
    let tolerance = 0.02
    // The outline has unit radius. Allow for rounding in the projection before rejecting a side.
    let margin = tolerance + 32 * Double.ulpOfOne
    let low = point - margin, high = point + margin
    for ring in rings {
      guard var a = ring.last else { continue }

      for b in ring {
        defer { a = b }
        if a.y < low.y && b.y < low.y || a.y > high.y && b.y > high.y
          || a.x < low.x && b.x < low.x || a.x > high.x && b.x > high.x { continue }

        let side = b - a, step = point - a
        let length = (side * side).sum()
        let share = length > 0 ? ((side * step).sum() / length).clamped(to: 0...1) : 0
        let gap = step - side * share
        if (gap * gap).sum() < tolerance * tolerance { return true }
      }
    }
    return false
  }

  /// Where every point sits along the outline, from 0 to 1. One more stop than points.
  private static func stops(along ring: [Point]) -> [Double] {
    var length = 0.0, stops = [0.0]
    for index in ring.indices {
      let step = ring[(index + 1) % ring.count] - ring[index]
      length += (step * step).sum().squareRoot()
      stops.append(length)
    }
    return length > 0 ? stops.map { $0 / length } : stops
  }

  /// `count` points at equal distances along the outline.
  static func resample(_ ring: [Point], count: Int) -> [Point] {
    let stops = stops(along: ring)
    var segment = 0
    return (0..<count).map { step in
      let time = Double(step) / Double(count)
      while segment < ring.count - 1, stops[segment + 1] <= time { segment += 1 }
      let span = stops[segment + 1] - stops[segment]
      let share = span > 0 ? (time - stops[segment]) / span : 0
      return ring[segment] + (ring[(segment + 1) % ring.count] - ring[segment]) * share
    }
  }

  /// Enough points along straight sides for them to become round.
  static func dense(_ ring: [Point]) -> [Point] {
    let stops = stops(along: ring)
    return ring.indices.flatMap { index -> [Point] in
      let steps = max(1, Int(((stops[index + 1] - stops[index]) * 48).rounded(.up)))
      let next = ring[(index + 1) % ring.count]
      return (0..<steps).map { ring[index] + (next - ring[index]) * (Double($0) / Double(steps)) }
    }
  }

  /// Every point of an outline on a circle, as far along as it was, turned so that it travels least.
  static func circle(for ring: [Point], radius: Double) -> [Point] {
    let stops = stops(along: ring)
    var x = 0.0, y = 0.0
    for index in ring.indices {
      let angle = -stops[index] * 2 * .pi
      x += ring[index].x * cos(angle) - ring[index].y * sin(angle)
      y += ring[index].x * sin(angle) + ring[index].y * cos(angle)
    }
    let turn = atan2(y, x)
    return ring.indices.map { index in
      let angle = stops[index] * 2 * .pi + turn
      return Point(cos(angle), sin(angle)) * radius
    }
  }
}

/// Color between two inks.
enum TravelInk {
  static func lab(_ c: SIMD4<Double>) -> SIMD3<Double> {
    func linear(_ x: Double) -> Double { x <= 0.04045 ? x / 12.92 : pow((x + 0.055) / 1.055, 2.4) }
    let r = linear(c.x), g = linear(c.y), b = linear(c.z)
    let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    return SIMD3(0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
                 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
                 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s)
  }

  static func rgb(_ lab: SIMD3<Double>, alpha: Double) -> SIMD4<Double> {
    let l = pow(lab.x + 0.3963377774 * lab.y + 0.2158037573 * lab.z, 3)
    let m = pow(lab.x - 0.1055613458 * lab.y - 0.0638541728 * lab.z, 3)
    let s = pow(lab.x - 0.0894841775 * lab.y - 1.2914855480 * lab.z, 3)
    func gamma(_ x: Double) -> Double {
      (x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1 / 2.4) - 0.055).clamped(to: 0...1)
    }
    return SIMD4(gamma(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
                 gamma(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
                 gamma(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s), alpha)
  }

  /// Blends lightness and hue evenly, and keeps the ink as strong as the two it lies between.
  static func mix(_ a: SIMD4<Double>, _ b: SIMD4<Double>, _ t: Double) -> SIMD4<Double> {
    if t <= 0 || a == b { return a }
    if t >= 1 { return b }
    let first = lab(a), second = lab(b)
    var mixed = first + (second - first) * t
    let chroma = hypot(mixed.y, mixed.z), wanted = hypot(first.y, first.z) * (1 - t) + hypot(second.y, second.z) * t
    // Exact opposites have no hue halfway. Leave some of the dip there instead of inventing a color.
    if chroma > 0.004 {
      let lift = min(wanted / chroma, 1 + 1.6 * min(1, chroma / 0.05))
      mixed.y *= lift
      mixed.z *= lift
    }
    return rgb(mixed, alpha: a.w + (b.w - a.w) * t)
  }
}
