// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore
import TesseraPlacementEngines

/// Traces where a grid of values crosses zero, as smooth curves with their corners kept.
struct FitContour {
  let values: [Float]
  let columns: Int
  let rows: Int

  /// `rounding` is how far from a corner its curve starts. Outer lines can keep their corners to meet other shapes
  /// there.
  func path(origin: CGPoint, step: CGSize, smallestArea: CGFloat, rounding: CGFloat = 0,
            roundsOutside: Bool = true) -> CGPath? {
    let path = CGMutablePath()
    for loop in loops() {
      let points = loop.map {
        CGPoint(x: origin.x + CGFloat($0.x) * step.width, y: origin.y + CGFloat($0.y) * step.height)
      }
      let area = Self.area(of: points)
      guard abs(area) >= smallestArea else { continue }

      // Holes run the other way around.
      var line = Self.simplified(points, tolerance: max(step.width, step.height) * 0.1)
      if rounding > 0, roundsOutside || area > 0 { line = Self.rounded(line, by: rounding) }
      Self.append(line, to: path)
    }
    return path.isEmpty ? nil : path
  }

  /// Closed lines with the positive side always on the same hand.
  private func loops() -> [[SIMD2<Float>]] {
    guard columns > 1, rows > 1 else { return [] }

    precondition(values.count == columns * rows)

    return values.withUnsafeBufferPointer { loops(in: $0.baseAddress!) }
  }

  private func loops(in values: UnsafePointer<Float>) -> [[SIMD2<Float>]] {
    // Every crossed edge between two samples leads to exactly one other.
    let edges = columns * rows
    var next = FitField.plane(Int32(-1), count: edges * 2)
    var starts: [Int] = []
    for row in 0..<rows - 1 {
      var index = row * columns
      let end = index + columns - 1
      var a = values[index], d = values[index + columns]
      while index < end {
        let b = values[index + 1], c = values[index + columns + 1]
        let sides = (a > 0 ? 1 : 0) | (b > 0 ? 2 : 0) | (c > 0 ? 4 : 0) | (d > 0 ? 8 : 0)
        if sides != 0, sides != 15 {
          let top = index, bottom = index + columns, left = edges + index, right = left + 1
          func link(_ from: Int, _ to: Int) {
            next[from] = Int32(to)
            starts.append(from)
          }
          switch sides {
          case 1: link(left, top)
          case 2: link(top, right)
          case 3: link(left, right)
          case 4: link(right, bottom)
          case 6: link(top, bottom)
          case 7: link(left, bottom)
          case 8: link(bottom, left)
          case 9: link(bottom, top)
          case 11: link(bottom, right)
          case 12: link(right, left)
          case 13: link(right, top)
          case 14: link(top, left)
          case 5:
            if a + b + c + d > 0 { link(left, bottom); link(right, top) } else { link(left, top); link(right, bottom) }
          default:
            if a + b + c + d > 0 { link(top, left); link(bottom, right) } else { link(top, right); link(bottom, left) }
          }
        }
        a = b
        d = c
        index += 1
      }
    }

    func position(_ edge: Int) -> SIMD2<Float> {
      let isDown = edge >= edges
      let index = isDown ? edge - edges : edge
      let first = values[index], second = values[isDown ? index + columns : index + 1]
      let share = first / (first - second)
      let column = Float(index % columns), row = Float(index / columns)
      return isDown ? SIMD2(column, row + share) : SIMD2(column + share, row)
    }

    var result: [[SIMD2<Float>]] = []
    for start in starts where next[start] >= 0 {
      var loop: [SIMD2<Float>] = []
      var edge = start
      while next[edge] >= 0 {
        loop.append(position(edge))
        let following = Int(next[edge])
        next[edge] = -1
        edge = following
      }
      if loop.count > 2 { result.append(loop) }
    }
    return result
  }

  private static func area(of points: [CGPoint]) -> CGFloat {
    var sum: CGFloat = 0
    var index = 0
    while index < points.count {
      let point = points[index], next = points[(index + 1) % points.count]
      sum += point.x * next.y - next.x * point.y
      index += 1
    }
    return sum / 2
  }

  /// Leaves out points that lie on the line between their neighbors (Douglas and Peucker).
  private static func simplified(_ points: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
    guard points.count > 4 else { return points }

    // Start from two points far apart, so neither end of the line sits on a straight stretch.
    func farthest(in line: [CGPoint]) -> Int {
      var best = 0, longest: CGFloat = 0
      var index = 1
      while index < line.count {
        let reach = distance(line[index], line[0])
        if reach > longest { (best, longest) = (index, reach) }
        index += 1
      }
      return best
    }
    let anchor = farthest(in: points)
    var ring: [CGPoint] = []
    ring.reserveCapacity(points.count + 1)
    ring.append(contentsOf: points[anchor...])
    ring.append(contentsOf: points[...anchor])
    let opposite = farthest(in: ring)
    var keeps = [Bool](repeating: false, count: ring.count)
    keeps[0] = true
    keeps[opposite] = true
    var spans = [(0, opposite), (opposite, ring.count - 1)]
    while let (first, last) = spans.popLast() {
      guard last > first + 1 else { continue }

      let start = ring[first], end = ring[last]
      let length = max(distance(start, end), 1e-9)
      var farthest = first, most = tolerance
      let dx = end.x - start.x, dy = end.y - start.y
      var index = first + 1
      while index < last {
        let point = ring[index]
        let offset = abs(dx * (start.y - point.y) - (start.x - point.x) * dy) / length
        if offset > most { (farthest, most) = (index, offset) }
        index += 1
      }
      guard farthest > first else { continue }

      keeps[farthest] = true
      spans.append((first, farthest))
      spans.append((farthest, last))
    }
    var result: [CGPoint] = []
    var index = 0
    while index < ring.count - 1 {
      if keeps[index] { result.append(ring[index]) }
      index += 1
    }
    return result
  }

  /// Whether the line turns sharply at a point.
  private static func isCorner(_ index: Int, of points: [CGPoint]) -> Bool {
    let before = points[(index + points.count - 1) % points.count], here = points[index]
    let after = points[(index + 1) % points.count]
    let arriving = CGVector(dx: here.x - before.x, dy: here.y - before.y)
    let leaving = CGVector(dx: after.x - here.x, dy: after.y - here.y)
    let lengths = max(hypot(arriving.dx, arriving.dy), 1e-9) * max(hypot(leaving.dx, leaving.dy), 1e-9)
    return (arriving.dx * leaving.dx + arriving.dy * leaving.dy) / lengths <= 0.82
  }

  /// Replaces every corner with a curve that starts and ends `reach` along the line from it.
  private static func rounded(_ points: [CGPoint], by reach: CGFloat) -> [CGPoint] {
    let count = points.count
    let corners = points.indices.filter { isCorner($0, of: points) }
    guard count > 3, !corners.isEmpty else { return points }

    // How far along the line each point lies.
    var places: [CGFloat] = [0]
    for index in points.indices { places.append(places[index] + distance(points[index], points[(index + 1) % count])) }
    let length = places[count]
    func point(at place: CGFloat) -> CGPoint {
      let place = (place.truncatingRemainder(dividingBy: length) + length).truncatingRemainder(dividingBy: length)
      var low = 0, high = count
      while high - low > 1 {
        let middle = (low + high) / 2
        if places[middle] <= place { low = middle } else { high = middle }
      }
      let share = (place - places[low]) / max(places[low + 1] - places[low], 1e-9)
      let start = points[low], end = points[(low + 1) % count]
      return CGPoint(x: start.x + (end.x - start.x) * share, y: start.y + (end.y - start.y) * share)
    }

    var result: [CGPoint] = []
    for (order, corner) in corners.enumerated() {
      let next = corners[(order + 1) % corners.count], previous = corners[(order + corners.count - 1) % corners.count]
      func gap(_ from: Int, _ to: Int) -> CGFloat { places[to] - places[from] + (to <= from ? length : 0) }
      let before = min(reach, gap(previous, corner) * 0.46), after = min(reach, gap(corner, next) * 0.46)
      let start = point(at: places[corner] - before), end = point(at: places[corner] + after)
      for step in 0...6 {
        let t = CGFloat(step) / 6, u = 1 - t
        result.append(CGPoint(
          x: u * u * start.x + 2 * u * t * points[corner].x + t * t * end.x,
          y: u * u * start.y + 2 * u * t * points[corner].y + t * t * end.y,
        ))
      }
      // The untouched stretch up to the next corner's curve.
      let stretch = gap(corner, next), last = stretch - min(reach, stretch * 0.46)
      var index = (corner + 1) % count
      while index != next {
        let place = gap(corner, index)
        if place > after + 1e-6, place < last - 1e-6 { result.append(points[index]) }
        index = (index + 1) % count
      }
    }
    return result
  }

  /// Draws gentle bends as curves and leaves sharp ones as corners.
  private static func append(_ points: [CGPoint], to path: CGMutablePath) {
    let count = points.count
    guard count > 2 else { return }

    func rounded(_ point: CGPoint) -> CGPoint {
      CGPoint(x: (point.x * 100).rounded() / 100, y: (point.y * 100).rounded() / 100)
    }
    // The direction a curve passes through each point, or none at a corner.
    let directions: [CGVector?] = points.indices.map { index in
      guard !isCorner(index, of: points) else { return nil }

      let before = points[(index + count - 1) % count], after = points[(index + 1) % count]
      let through = CGVector(dx: after.x - before.x, dy: after.y - before.y)
      let length = max(hypot(through.dx, through.dy), 1e-9)
      return CGVector(dx: through.dx / length, dy: through.dy / length)
    }
    path.move(to: rounded(points[0]))
    for index in points.indices {
      let start = points[index], end = points[(index + 1) % count]
      let leaving = directions[index], arriving = directions[(index + 1) % count]
      guard leaving != nil || arriving != nil else {
        if index + 1 < count { path.addLine(to: rounded(end)) }
        continue
      }

      let third = distance(start, end) / 3
      let straight = CGVector(dx: (end.x - start.x) / 3, dy: (end.y - start.y) / 3)
      let out = leaving.map { CGVector(dx: $0.dx * third, dy: $0.dy * third) } ?? straight
      let back = arriving.map { CGVector(dx: $0.dx * third, dy: $0.dy * third) } ?? straight
      path.addCurve(
        to: rounded(end), control1: rounded(CGPoint(x: start.x + out.dx, y: start.y + out.dy)),
        control2: rounded(CGPoint(x: end.x - back.dx, y: end.y - back.dy)),
      )
    }
    path.closeSubpath()
  }

  private static func distance(_ first: CGPoint, _ second: CGPoint) -> CGFloat {
    hypot(first.x - second.x, first.y - second.y)
  }
}
