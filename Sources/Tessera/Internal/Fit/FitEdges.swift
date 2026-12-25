// By Dennis Müller

import CoreGraphics
import TesseraCore
import TesseraPlacementEngines

// Reading a placed shape's edge, for links that end there.

extension FitField.Placement {
  /// Points to the shape's ink from an offset to its center, negative inside.
  func gap(at offset: CGPoint) -> CGFloat {
    let cosine = cos(rotation), sine = sin(rotation)
    let distance = CGFloat(shape.samples.reader.distance(
      Float((cosine * offset.x + sine * offset.y) / scaleX), Float((cosine * offset.y - sine * offset.x) / scaleY),
    )) * (abs(scaleX) * abs(scaleY)).squareRoot()
    guard let clip else { return distance }

    let point = CGPoint(x: center.x + offset.x, y: center.y + offset.y)
    return max(
      distance,
      max(max(clip.minX - point.x, point.x - clip.maxX), max(clip.minY - point.y, point.y - clip.maxY)),
    )
  }

  /// The spot of the shape's edge that is closest to a point in the tile.
  func closestInk(to point: CGPoint) -> CGPoint? {
    func distance(_ point: CGPoint) -> CGFloat { gap(at: CGPoint(x: point.x - center.x, y: point.y - center.y)) }
    var point = point
    for _ in 0..<12 {
      let gap = distance(point)
      guard gap.isFinite else { return nil }
      guard gap > 0.05 else { break }

      let nudge = max(0.05, gap * 0.02)
      let slope = CGVector(
        dx: distance(CGPoint(x: point.x + nudge, y: point.y)) - distance(CGPoint(x: point.x - nudge, y: point.y)),
        dy: distance(CGPoint(x: point.x, y: point.y + nudge)) - distance(CGPoint(x: point.x, y: point.y - nudge)),
      )
      let steepness = hypot(slope.dx, slope.dy)
      guard steepness > 0 else { return nil }

      point.x -= slope.dx / steepness * gap
      point.y -= slope.dy / steepness * gap
    }
    return point
  }

  /// Where a straight way first meets the ink, in a tile that lies `offset` away.
  func ink(from start: CGPoint, to end: CGPoint, offset: CGSize) -> CGPoint? {
    let way = CGVector(dx: end.x - start.x, dy: end.y - start.y), length = hypot(way.dx, way.dy)
    var walked: CGFloat = 0
    while walked < length {
      let point = CGPoint(x: start.x + way.dx / length * walked, y: start.y + way.dy / length * walked)
      let gap = gap(at: CGPoint(x: point.x - offset.width - center.x, y: point.y - offset.height - center.y))
      guard gap.isFinite else { return nil }

      if gap <= 0.05 { return point }

      // Distances are a little off in a stretched shape.
      walked += max(0.1, gap * 0.8)
    }
    return nil
  }

  /// Rounds the corner between a line and the shape with the edge of a ball that touches both.
  ///
  /// `place` finds a point along the line, from 0 in its middle to 1 at the shape, and an offset to the side.
  func addFillet(
    radius: CGFloat, beside edge: CGFloat, length: CGFloat, to path: CGMutablePath,
    place: (_ position: CGFloat, _ offset: CGFloat) -> CGPoint,
  ) {
    // The ball leaves the very middle to the line.
    let first: CGFloat = 0.04
    func room(_ position: CGFloat, _ radius: CGFloat) -> CGFloat { gap(at: place(position, edge + radius)) - radius }
    var radius = radius
    if room(first, radius) < 0 {
      var small: CGFloat = 0
      for _ in 0..<12 {
        let middle = (small + radius) / 2
        if room(first, middle) < 0 { radius = middle } else { small = middle }
      }
      radius = small
    }
    guard radius > 0.4 else { return }

    // Rolls it towards the shape until they touch, for a narrow point far down its side.
    let last = 1 + (radius + shape.radius * max(abs(scaleX), abs(scaleY))) / length
    var free = first, open = room(first, radius)
    while open > 0.02, free < last {
      free += max(open * 0.8, 0.02) / length
      open = room(free, radius)
    }
    guard free < last else { return }

    let ball = place(free, edge + radius), start = place(free, edge)
    guard let ink = closestInk(to: CGPoint(x: ball.x + center.x, y: ball.y + center.y)) else { return }

    let contact = CGPoint(x: ink.x - center.x, y: ink.y - center.y)
    let angle = atan2(start.y - ball.y, start.x - ball.x)
    let turn = (atan2(contact.y - ball.y, contact.x - ball.x) - angle).remainder(dividingBy: 2 * .pi)
    let arc = max(6, min(24, Int(abs(turn) * radius.squareRoot() * 3)))
    var points = (0...arc).map { step in
      let angle = angle + turn * CGFloat(step) / CGFloat(arc)
      return CGPoint(x: ball.x + cos(angle) * radius, y: ball.y + sin(angle) * radius)
    }
    // Back to the line below the shape's edge, so no gap stays open between its points.
    let base = place(max(1, free), 0)
    let core = shape.core.applying(.init(rotationAngle: rotation).scaledBy(x: scaleX, y: scaleY))
    for step in 0...12 {
      let share = CGFloat(step) / 12
      let point = CGPoint(x: contact.x + (base.x - contact.x) * share, y: contact.y + (base.y - contact.y) * share)
      let reach = max(hypot(core.x - point.x, core.y - point.y), 0.01)
      func inward(_ distance: CGFloat) -> CGPoint {
        let share = min(1, distance / reach)
        return CGPoint(x: point.x + (core.x - point.x) * share, y: point.y + (core.y - point.y) * share)
      }
      var walked: CGFloat = 0
      while walked < reach {
        let gap = gap(at: inward(walked))
        guard gap > 0 else { break }

        walked += gap * 0.8 + 0.1
      }
      // The ball reached across a hollow, like a moon's. A smaller one fits into it.
      guard walked <= max(radius, 2) else {
        return addFillet(radius: radius * 0.6, beside: edge, length: length, to: path, place: place)
      }

      // A little under the edge, where soft pixels can't show the ground.
      let under = inward(walked + 0.7), reached = max(hypot(under.x - ball.x, under.y - ball.y), 0.01)
      points.append(CGPoint(
        x: under.x + (under.x - ball.x) / reached * 0.7, y: under.y + (under.y - ball.y) / reached * 0.7,
      ))
    }
    points.append(place(free, 0))
    // All parts of a link run around the same way, or they would cancel out where they overlap.
    let area = zip(points, points.dropFirst() + points.prefix(1)).reduce(0) { $0 + $1.0.x * $1.1.y - $1.1.x * $1.0.y }
    path.addLines(between: area > 0 ? points.reversed() : points)
    path.closeSubpath()
  }
}
