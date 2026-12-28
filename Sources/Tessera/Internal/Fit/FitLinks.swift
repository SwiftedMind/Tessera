// By Dennis Müller

import CoreGraphics
import Dispatch
import TesseraCore
import TesseraPlacementEngines

/// Links between neighboring shapes, each drawn from the spot where two shapes come closest.
///
/// That spot is as far from both shapes as they are from it, and nothing else is closer. So the circle around it, from
/// one shape to the other, has no artwork inside, and a link that stays in this circle never crosses any.
struct FitLinks {
  struct Style {
    var link: PatternFit.Link
    /// How many neighbors are joined, from the closest ones to all of them.
    var amount: Double
    var width: CGFloat
    /// How far links curve towards the more open side.
    var bend: Double
    /// How gently `Link.melt` flows into a shape.
    var softness: Double
    /// Lets links hang where neither side is more open. Reflected patterns stay straight there instead.
    var hangs: Bool
  }

  /// Two neighbors, seen from the tile of the first one.
  private struct Link {
    var first: Int, second: Int
    /// The point halfway between them, and how far it is from both.
    var middle: CGPoint
    var reach: CGFloat
    /// The middle of their whole border.
    var center: CGPoint
    /// Where the second one's copy lies from its original.
    var offset: CGSize
    var strength: CGFloat = 1
    /// Points to each side before an equally long link next to it.
    var room = CGFloat.infinity
    /// What is left of it next to links of shapes that have no copies, or that moved away from theirs.
    var share: CGFloat = 1
  }

  private struct Pair: Hashable {
    var first: Int, second: Int, column: Int, row: Int
  }

  private let field: FitField
  private let size: CGSize
  private var links: [Link]

  init(_ field: FitField, amount: Double) {
    self.field = field
    size = CGSize(width: CGFloat(field.columns) * field.step.width, height: CGFloat(field.rows) * field.step.height)
    links = Self.neighbors(in: field, size: size)
    settle(&links, link: \.self, length: \.reach)
    links.removeAll { $0.strength <= 0 }
    chooseClosest(amount: amount)
    settle(&links, link: \.self, length: \.reach)
    links.removeAll { $0.strength <= 0 }
  }

  /// Gives mirrored and turned copies of a link the same strength. Each is measured on its own, and a link that is
  /// about
  /// to go would otherwise be thin in one copy and missing in the next.
  private func settle<Element>(
    _ elements: inout [Element], link: WritableKeyPath<Element, Link>, length: KeyPath<Element, CGFloat>,
  ) {
    var copies: [SIMD2<Int>: [Int]] = [:]
    for index in elements.indices {
      let link = elements[index][keyPath: link]
      guard let first = field.placements[link.first].set,
            let second = field.placements[link.second].set else { continue }

      copies[SIMD2(min(first, second), max(first, second)), default: []].append(index)
    }
    let sample = max(field.step.width, field.step.height)
    for indices in copies.values where indices.count > 1 {
      let indices = indices.sorted { elements[$0][keyPath: length] < elements[$1][keyPath: length] }
      var start = 0
      while start < indices.count {
        // Two shapes can be linked in several ways. Copies of the same one are about equally
        // long. A shadow falls the same way in all of them, so it makes a difference of a few points.
        let shortest = elements[indices[start]][keyPath: length]
        let end = indices[start...]
          .firstIndex { elements[$0][keyPath: length] > shortest * 1.08 + sample * 0.5 } ?? indices.count
        let strengths = indices[start..<end].map { elements[$0][keyPath: link].strength }.sorted()
        for index in indices[start..<end] { elements[index][keyPath: link].strength = strengths[strengths.count / 2] }
        start = end
      }
    }
  }

  // MARK: Neighbors

  private static func neighbors(in field: FitField, size: CGSize) -> [Link] {
    // A stretch of the border between two shapes.
    struct Crossing {
      var pair: Int
      var point: CGPoint
      var distance: CGFloat
    }
    var pairs: [Pair: Int] = [:], keys: [Pair] = []
    var crossings: [Crossing] = []
    let count = field.placements.count, columns = field.columns, rows = field.rows
    var latest: (first: FitField.Owner, second: FitField.Owner, pair: Int, isFlipped: Bool)?

    func add(_ sample: Int, _ next: Int, _ share: Float, column: Int, row: Int, isAcross: Bool) {
      let owner = field.owners[sample]
      var other = field.owners[next]
      guard owner.placement < count, other.placement < count, owner != .none, other != .none else { return }

      // The next sample can lie in the next tile, where the same shape goes by another name.
      if isAcross, column + 1 == columns {
        other = .init(placement: other.placement, column: other.column - 1, row: other.row)
      } else if !isAcross, row + 1 == rows {
        other = .init(placement: other.placement, column: other.column, row: other.row - 1)
      }
      if latest?.first != owner || latest?.second != other {
        var pair = Pair(
          first: owner.placement, second: other.placement, column: owner.column - other.column,
          row: owner.row - other.row,
        )
        let isFlipped = pair.first > pair.second
          || pair.first == pair.second && (pair.column, pair.row) < (0, 0)
        if isFlipped {
          pair = Pair(first: pair.second, second: pair.first, column: -pair.column, row: -pair.row)
        }
        let index = pairs[pair] ?? keys.count
        if index == keys.count {
          pairs[pair] = index
          keys.append(pair)
        }
        latest = (owner, other, index, isFlipped)
      }
      guard let latest else { return }

      // Measured from the first shape's own tile.
      let home = latest.isFlipped ? other : owner
      let share = CGFloat(share)
      let distance = CGFloat(field.distances[sample]) * (1 - share) + CGFloat(field.distances[next]) * share
      crossings.append(Crossing(
        pair: latest.pair,
        point: CGPoint(
          x: field.origin.x + (CGFloat(column) + (isAcross ? share : 0)) * field.step.width
            + CGFloat(home.column) * size.width,
          y: field.origin.y + (CGFloat(row) + (isAcross ? 0 : share)) * field.step.height
            + CGFloat(home.row) * size.height,
        ),
        distance: distance,
      ))
    }
    let acrossSamples = field.crossingsAcross, downSamples = field.crossingsDown
    for row in 0..<rows {
      guard !field.isCancelled else { return [] }

      let start = row * columns
      var column = 0
      while column < columns {
        let sample = start + column
        let across = acrossSamples[sample], down = downSamples[sample]
        if across < .infinity {
          let next = column + 1 == columns ? sample + 1 - columns : sample + 1
          add(sample, next, across, column: column, row: row, isAcross: true)
        }
        if down < .infinity {
          add(sample, row + 1 == rows ? column : sample + columns, down, column: column, row: row, isAcross: false)
        }
        column += 1
      }
    }

    // The closest spot, as an average that glides along parallel edges instead of jumping while shapes move.
    let sample = max(field.step.width, field.step.height)
    var closest = [CGFloat](repeating: .infinity, count: keys.count)
    for crossing in crossings { closest[crossing.pair] = min(closest[crossing.pair], crossing.distance) }
    var spots = [(x: CGFloat, y: CGFloat, distance: CGFloat, weight: CGFloat)](
      repeating: (0, 0, 0, 0), count: keys.count,
    )
    var centers = [(x: CGFloat, y: CGFloat, count: CGFloat, squares: CGFloat)](
      repeating: (0, 0, 0, 0),
      count: keys.count,
    )
    for crossing in crossings {
      // Distance is signed inside overlapping ink. Only open space widens
      // the blend. The nearest point always weighs one and the rest at most one.
      let nearest = closest[crossing.pair]
      let softness = sample * 0.7 + max(0, nearest) * 0.07
      let weight = exp(-(crossing.distance - nearest) / softness)
      spots[crossing.pair].x += crossing.point.x * weight
      spots[crossing.pair].y += crossing.point.y * weight
      spots[crossing.pair].distance += crossing.distance * weight
      spots[crossing.pair].weight += weight
      centers[crossing.pair].x += crossing.point.x
      centers[crossing.pair].y += crossing.point.y
      centers[crossing.pair].count += 1
      centers[crossing.pair].squares += crossing.point.x * crossing.point.x + crossing.point.y * crossing.point.y
    }
    return keys.indices.compactMap { index in
      let key = keys[index], spot = spots[index], center = centers[index]
      guard spot.weight > 0 else { return nil }

      // Shapes that only meet at a corner between others, like on a diagonal of a grid, aren't neighbors. Their border
      // is short for how far apart they are.
      let middle = CGPoint(x: center.x / center.count, y: center.y / center.count)
      let spread = center.squares / center.count - middle.x * middle.x - middle.y * middle.y
      let border = (max(0, spread) * 12).squareRoot()
      let reach = spot.distance / spot.weight
      let strength = min(1, max(0, border / (reach + sample * 4) - 0.3) / 0.25)
      return Link(
        first: key.first, second: key.second, middle: CGPoint(x: spot.x / spot.weight, y: spot.y / spot.weight),
        reach: reach, center: middle,
        offset: CGSize(width: CGFloat(key.column) * size.width, height: CGFloat(key.row) * size.height),
        strength: strength,
      )
    }
  }

  /// Leaves out links whose ends are already joined by a shorter way through a third shape.
  private mutating func chooseClosest(amount: Double) {
    // From a few constellations through a single connected web to every neighbor.
    let limit = 1.5 * (1 - CGFloat(amount))
    guard limit > 0.001 else { return }

    struct End { var shape: Int, column: CGFloat, row: CGFloat, reach: CGFloat }
    var ends = [[End]](repeating: [], count: field.placements.count)
    for link in links {
      ends[link.first].append(End(
        shape: link.second, column: link.offset.width, row: link.offset.height, reach: link.reach,
      ))
      ends[link.second].append(End(
        shape: link.first, column: -link.offset.width, row: -link.offset.height, reach: link.reach,
      ))
    }
    for index in links.indices {
      let link = links[index]
      var detour = CGFloat.infinity
      for end in ends[link.first] {
        for other in ends[link.second] where other.shape == end.shape
          && abs(link.offset.width + other.column - end.column) < 0.5
          && abs(link.offset.height + other.row - end.row) < 0.5 {
          detour = min(detour, max(end.reach, other.reach))
        }
      }
      // Links thin out before they go, so nothing pops while shapes or the slider move.
      let ratio = detour / max(link.reach, 0.01)
      links[index].strength *= min(1, max(0, (ratio / limit - 0.94) / 0.12))
    }
  }

  // MARK: Drawing

  /// The part of a link that belongs to one of its shapes, measured from that shape's center.
  struct Half {
    var shape: Int, neighbor: Int
    var path: CGPath
    /// Where it meets the neighbor's half, and where it meets the shape.
    var middle: CGPoint, end: CGPoint
  }

  func halves(_ style: Style) -> [Half] {
    var curves = links.concurrentMap(preparation: field.preparation) { link -> (link: Link, curve: Curve)? in
      let first = field.placements[link.first], second = field.placements[link.second]
      func far(_ point: CGPoint) -> CGPoint? {
        second.closestInk(to: CGPoint(x: point.x - link.offset.width, y: point.y - link.offset.height))
          .map { CGPoint(x: $0.x + link.offset.width, y: $0.y + link.offset.height) }
      }
      func across(_ point: CGPoint) -> CGPoint {
        CGPoint(x: link.middle.x * 2 - point.x, y: link.middle.y * 2 - point.y)
      }
      // From the middle of a round shape every direction is as good. The one straight across from the other end is
      // best.
      guard let near = first.closestInk(to: link.middle), let opposite = far(link.middle),
            let before = first.closestInk(to: across(opposite)), let beyond = far(across(near)) else { return nil }

      // The shorter way wins. Mirrored neighbors have two that are equally long, and the one between them is symmetric.
      let lengths = (hypot(near.x - beyond.x, near.y - beyond.y), hypot(before.x - opposite.x, before.y - opposite.y))
      let share = min(1, max(0, 0.5 + (lengths.1 - lengths.0) / (min(lengths.0, lengths.1) * 0.1 + 0.5)))
      func between(_ first: CGPoint, _ second: CGPoint) -> CGPoint {
        CGPoint(x: second.x + (first.x - second.x) * share, y: second.y + (first.y - second.y) * share)
      }
      guard var start = first.closestInk(to: between(near, before)), var end = far(between(beyond, opposite)) else {
        return nil
      }

      align(&start, &end, of: link)
      let curve = Curve(from: start, to: end, link: link, style: style)
      // Shapes that almost touch need no link.
      var link = link
      link.strength *= min(1, max(0, curve.length / style.width - 0.35) / 0.3)
      return link.strength > 0 ? (link, curve) : nil
    }.compactMap(\.self)
    guard !field.isCancelled else { return [] }

    untangle(&curves, width: style.width)
    settle(&curves, link: \.link, length: \.curve.length)
    for index in curves.indices { curves[index].link.strength *= curves[index].link.share }
    return curves.filter { $0.link.strength > 0.3 }.concurrentMap(preparation: field.preparation) { link, curve in
      let width = min(style.width * link.strength, link.room * 0.85 / style.link.breadth)
      return [true, false].map { isFirst in
        let index = isFirst ? link.first : link.second, offset = isFirst ? .zero : link.offset
        let shape = field.placements[index], path = CGMutablePath()
        let center = CGPoint(x: shape.center.x + offset.width, y: shape.center.y + offset.height)
        Self.draw(
          curve, width: width, softness: style.softness, link: style.link, isFirst: isFirst, shape: shape,
          around: center, into: path,
        )
        func local(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x - center.x, y: point.y - center.y) }
        return Half(
          shape: index, neighbor: isFirst ? link.second : link.first, path: path, middle: local(curve.point(0)),
          end: local(curve.point(isFirst ? -1 : 1)),
        )
      }
    }.flatMap(\.self)
  }

  /// Moves both ends onto the line between the shapes' centers when that way is about as short.
  ///
  /// The closest spot of a star is one of its points, a different one on each copy. Along the centers, links in a row
  /// line up however the shapes in it are turned.
  private func align(_ start: inout CGPoint, _ end: inout CGPoint, of link: Link) {
    let first = field.placements[link.first], second = field.placements[link.second]
    let center = CGPoint(x: second.center.x + link.offset.width, y: second.center.y + link.offset.height)
    guard let near = first.ink(from: center, to: first.center, offset: .zero),
          let far = second.ink(from: first.center, to: center, offset: link.offset) else { return }

    let toFar = CGVector(dx: far.x - near.x, dy: far.y - near.y)
    // Shapes that reach around each other meet the line in the wrong order.
    guard toFar.dx * (center.x - first.center.x) + toFar.dy * (center.y - first.center.y) > 0 else { return }

    let length = hypot(toFar.dx, toFar.dy), shortest = max(hypot(end.x - start.x, end.y - start.y), 1)
    // Next to a third shape, the closest way stays clear of it.
    let steps = 8
    let foreign = (0...steps).count { step in
      let share = CGFloat(step) / CGFloat(steps)
      let owner = field.owner(at: CGPoint(x: near.x + toFar.dx * share, y: near.y + toFar.dy * share))
      return owner.map { $0 != link.first && $0 != link.second } ?? false
    }
    let pull = min(1, max(0, (2.4 - length / shortest) / 0.5)) * (1 - min(1, CGFloat(foreign) / 2))
    start = CGPoint(x: start.x + (near.x - start.x) * pull, y: start.y + (near.y - start.y) * pull)
    end = CGPoint(x: end.x + (far.x - end.x) * pull, y: end.y + (far.y - end.y) * pull)
  }

  /// Gives way to a shorter link where two cross or run side by side. Equally long ones, like mirrored pairs, both
  /// stay.
  private func untangle(_ curves: inout [(link: Link, curve: Curve)], width: CGFloat) {
    guard curves.count > 1 else { return }

    curves.sort { $0.curve.length < $1.curve.length }
    let side = max(1, min(64, Int(Double(curves.count).squareRoot())))
    let cell = CGSize(width: size.width / CGFloat(side), height: size.height / CGFloat(side))
    var cells = [[Int]](repeating: [], count: side * side)
    func wrapped(_ value: Int) -> Int { (value % side + side) % side }

    for index in curves.indices {
      let curve = curves[index].curve
      let column = Int((curve.middle.x / cell.width).rounded(.down)),
          row = Int((curve.middle.y / cell.height).rounded(.down))
      // Shorter links beyond the sum of both lengths can't touch this one.
      let reach = curve.length * 2 + width * 3
      let across = min(side / 2, Int((reach / cell.width).rounded(.up)))
      let down = min(side / 2, Int((reach / cell.height).rounded(.up)))
      var strength = curves[index].link.strength, share: CGFloat = 1
      for y in (row - down)...(row - down + min(side - 1, down * 2)) {
        for x in (column - across)...(column - across + min(side - 1, across * 2)) {
          for other in cells[wrapped(y) * side + wrapped(x)] {
            let (link, rival) = curves[other]
            let yields = min(1, max(0, curve.length / rival.length - 1.04) / 0.08) * link.strength * link.share
            // The closest copy of the other link.
            var offset = CGVector(dx: rival.middle.x - curve.middle.x, dy: rival.middle.y - curve.middle.y)
            offset.dx -= (offset.dx / size.width).rounded() * size.width
            offset.dy -= (offset.dy / size.height).rounded() * size.height
            let distance = hypot(offset.dx, offset.dy)
            let room = max(width * 3, curve.length * 0.55)
            let isCrossed = curve.crosses(rival, at: offset)
            let overlap = isCrossed ? 1 : min(1, max(0, 1.3 - distance / room) / 0.3)
            let hasCopies = field.placements[link.first].set != nil && field.placements[link.second].set != nil
            if hasCopies { strength *= 1 - yields * overlap } else { share *= 1 - yields * overlap }
            // Mirrored twins stand next to each other instead.
            if yields == 0, !isCrossed, let gap = curve.gap(to: rival, at: offset) {
              curves[index].link.room = min(curves[index].link.room, gap / 2)
              curves[other].link.room = min(curves[other].link.room, gap / 2)
            }
          }
        }
      }
      curves[index].link.strength = strength
      curves[index].link.share = share
      if strength * share > 0.05 { cells[wrapped(row) * side + wrapped(column)].append(index) }
    }
  }

  /// The middle line of a link. Positions run from -1 at the first shape to 1 at the second.
  private struct Curve {
    let middle: CGPoint
    /// Half of the way from one shape to the other.
    let along: CGVector
    /// How far the middle moves to the side.
    let side: CGVector
    let length: CGFloat

    init(from start: CGPoint, to end: CGPoint, link: Link, style: Style) {
      middle = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
      along = CGVector(dx: (end.x - start.x) / 2, dy: (end.y - start.y) / 2)
      length = max(hypot(along.dx, along.dy), 0.001)
      let normal = CGVector(dx: -along.dy / length, dy: along.dx / length)
      // Positive where the border reaches farther on that side.
      let open = (link.center.x - middle.x) * normal.dx + (link.center.y - middle.y) * normal.dy
      // Hardly more open on one side is as good as even, so links in a grid run straight.
      let clear = open * abs(open) / (abs(open) + length * 0.25)
      var lean = clear / (abs(clear) + length * 0.25)
      if style.hangs { lean += normal.dy * (1 - abs(lean)) }
      let sagitta = lean * CGFloat(style.bend) * length * 0.62
      side = CGVector(dx: normal.dx * sagitta, dy: normal.dy * sagitta)
    }

    /// Whether the straight ways of two links cross, with the other's middle at `offset` from this one's.
    func crosses(_ other: Self, at offset: CGVector) -> Bool {
      let turn = along.dx * other.along.dy - along.dy * other.along.dx
      guard abs(turn) > 1e-6 else { return false }

      let mine = (offset.dx * other.along.dy - offset.dy * other.along.dx) / turn
      let theirs = (offset.dx * along.dy - offset.dy * along.dx) / turn
      return abs(mine) < 1 && abs(theirs) < 1
    }

    /// How far apart two links are that run side by side.
    func gap(to other: Self, at offset: CGVector) -> CGFloat? {
      let facing = abs(along.dx * other.along.dx + along.dy * other.along.dy) / (length * other.length)
      guard facing > 0.8, abs(offset.dx * along.dx + offset.dy * along.dy) < length * length * 1.6 else { return nil }

      return abs(offset.dx * along.dy - offset.dy * along.dx) / length
    }

    /// A point `offset` to the side of the line.
    func point(_ position: CGFloat, offset: CGFloat = 0) -> CGPoint {
      let bow = 1 - position * position
      let slope = CGVector(dx: along.dx - 2 * position * side.dx, dy: along.dy - 2 * position * side.dy)
      let steepness = max(hypot(slope.dx, slope.dy), 0.001)
      return CGPoint(
        x: middle.x + along.dx * position + side.dx * bow - slope.dy / steepness * offset,
        y: middle.y + along.dy * position + side.dy * bow + slope.dx / steepness * offset,
      )
    }
  }

  private static func draw(
    _ curve: Curve, width: CGFloat, softness: Double, link: PatternFit.Link, isFirst: Bool,
    shape: FitField.Placement, around center: CGPoint, into path: CGMutablePath,
  ) {
    let sign: CGFloat = isFirst ? -1 : 1
    let length = curve.length, half = width / 2
    // A hair past the middle, so two halves of the same color leave no seam.
    let past = -min(0.3, length * 0.1) / length

    let end = CGPoint(x: curve.point(sign).x - center.x, y: curve.point(sign).y - center.y)
    let depth = hypot(end.x, end.y)

    // Positions past 1 lie below the shape, on the way to its center. A curved link would miss the inside of a point.
    func place(_ position: CGFloat, _ offset: CGFloat) -> CGPoint {
      guard position > 1, depth > 0.5 else {
        let point = curve.point(position * sign, offset: offset)
        return CGPoint(x: point.x - center.x, y: point.y - center.y)
      }

      let inward = CGVector(dx: -end.x / depth, dy: -end.y / depth), walked = (position - 1) * length
      return CGPoint(
        x: end.x + inward.dx * walked - inward.dy * sign * offset,
        y: end.y + inward.dy * walked + inward.dx * sign * offset,
      )
    }
    // A strip between two distances from the middle, `width` and `offset` depending on where along it.
    func strip(
      _ from: CGFloat, _ to: CGFloat, steps: Int = 10, offset: (CGFloat) -> CGFloat = { _ in 0 },
      _ half: (CGFloat) -> CGFloat,
    ) {
      let positions = (0...steps).map { from + (to - from) * CGFloat($0) / CGFloat(steps) }
      // Every part runs around the same way, whichever shape it starts from. Overlaps that turn against each other
      // would cancel out and leave holes.
      path.move(to: place(from, offset(from) + half(from) * sign))
      for position in positions.dropFirst() {
        path.addLine(to: place(position, offset(position) + half(position) * sign))
      }
      for position in positions.reversed() {
        path.addLine(to: place(position, offset(position) - half(position) * sign))
      }
      path.closeSubpath()
    }
    func dot(_ position: CGFloat, _ radius: CGFloat, offset: CGFloat = 0) {
      let point = place(position, offset)
      let turned = CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: point.x, ty: point.y)
      path.addEllipse(in: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2), transform: turned)
    }
    // An even line that runs on into a narrow point until the shape is as wide as the line itself.
    func line(_ half: CGFloat) {
      var stop: CGFloat = 1, reached = stop
      while reached < 1 + half * 6 / length {
        let open = max(shape.gap(at: place(reached, half)), shape.gap(at: place(reached, -half)))
        // The edge of a round shape is only a little farther away there, and the round end covers that.
        if open <= half * 0.3 {
          stop = reached
          break
        }
        reached += max(open, half * 0.2) / length
        // Past the tip of a horn there is nothing to run into.
        guard shape.gap(at: place(reached, 0)) <= 0 else { break }

        stop = reached
      }
      strip(past, stop) { _ in half }
      // Rounds the bend where a curved link turns towards the center.
      if stop > 1 { dot(1, half) }
      dot(stop, half)
    }
    // This half's share of marks spread evenly from one shape to the other. A mark in the very middle is in both.
    func marks(every spacing: CGFloat) -> (middles: [CGFloat], spacing: CGFloat) {
      let count = max(1, Int((length * 2 / spacing).rounded()))
      return ((0..<count).map { (CGFloat($0) * 2 + 1) / CGFloat(count) - 1 }.filter { $0 > -0.001 }, 2 / CGFloat(count))
    }

    switch link {
    case .thread:
      line(half)
    case .melt:
      // The softer it flows, the thinner the middle that is left.
      let softness = CGFloat(softness), waist: CGFloat = half * (0.95 - 0.35 * softness)
      line(waist)
      // A large corner would swallow the points of a star.
      let widest = min(width * (1 + 9 * softness * softness), length * (0.25 + softness))
      let radius = widest * (0.35 + 0.65 * shape.shape.calm)
      for side in [CGFloat(-1), 1] {
        shape.addFillet(radius: radius, beside: waist, length: length, to: path) { place($0, $1 * side) }
      }
    case .petal:
      let belly = min(width * 2.2, length * 0.42)
      strip(past, 1, steps: 14) { belly * max(0, 1 - $0 * $0) }
    case .dashes:
      let dash = width * 2.6
      let marks = marks(every: dash * 1.75)
      let reach = min((dash - width) / 2 / length, marks.spacing * 0.24)
      for middle in marks.middles {
        strip(middle - reach, middle + reach, steps: 4) { _ in half }
        dot(middle - reach, half)
        dot(middle + reach, half)
      }
    case .beads:
      let marks = marks(every: width * 2.9)
      for middle in marks.middles { dot(middle, min(width * 0.95, marks.spacing * length * 0.36)) }
    case .twin:
      let spread = min(width * 1.15, length * 0.5), line = min(half * 0.72, spread * 0.6)
      // Next to the closest spot, a round shape is a little farther away.
      let ends = [CGFloat(-1), 1].map { side in
        var end: CGFloat = 1
        for _ in 0..<4 { end += max(0, shape.gap(at: place(end, spread * side))) / length }
        return end
      }
      // Both lines run past a narrow point, so they come together on it instead.
      let excess = (ends.max() ?? 1) - 1 - spread / length
      let closing = min(1, max(0, excess * length / spread))
      for (side, end) in zip([CGFloat(-1), 1], ends) {
        let end = min(end, 1 + spread / length * (1 - closing))
        func offset(_ position: CGFloat) -> CGFloat {
          let share = min(1, max(0, (position - 0.35) / (end - 0.35)))
          return spread * side * (1 - closing * share * share * (3 - 2 * share))
        }
        strip(past, end, steps: 16, offset: offset) { _ in line }
        dot(end, line, offset: offset(end))
      }
    case .braid:
      // Whole crossings on each side of the middle, where the strands are farthest apart.
      let turns = max(0, ((length / (width * 6.5)) - 0.5).rounded()) + 0.5
      let spread = min(width * 1.6, length * 0.36)
      for side in [-1.0, 1] {
        strip(past, 1, steps: Int(turns * 12) + 6, offset: { cos($0 * turns * .pi) * spread * side }) { _ in
          half * 0.8
        }
      }
      dot(1, half * 0.8)
    case .stitch:
      line(half * 0.62)
      let rung = min(width * 1.7, length * 0.4)
      for middle in marks(every: width * 2.6).middles {
        let reach = half * 0.62 / length
        strip(middle - reach, middle + reach, steps: 1) { _ in rung }
      }
    }
  }
}

private extension Array {
  /// Busy patterns have thousands of links, and none needs to know another while its shape's edge is followed.
  func concurrentMap<Result>(preparation: FitField.Preparation?, _ transform: (Element) -> Result) -> [Result] {
    guard preparation?.isCancelled != true else { return [] }

    // Keep preparation batches short even in very dense patterns so a superseded request can stop.
    let groups = (count + 15) / 16
    let batches = preparation == nil ? Swift.min(24, groups) : groups
    guard batches > 1 else { return map(transform) }

    var parts = [[Result]](repeating: [], count: batches)
    parts.withUnsafeMutableBufferPointer { parts in
      nonisolated(unsafe) let parts = parts, elements = self, transform = transform
      DispatchQueue.concurrentPerform(iterations: batches) { batch in
        guard preparation?.isCancelled != true else { return }

        let range = elements.count * batch / batches..<elements.count * (batch + 1) / batches
        parts[batch] = elements[range].map(transform)
      }
    }
    return preparation?.isCancelled == true ? [] : parts.flatMap(\.self)
  }
}

private extension PatternFit.Link {
  /// How far it reaches to each side, in line widths.
  var breadth: CGFloat {
    switch self {
    case .thread, .dashes: 0.5
    case .beads: 0.95
    case .twin: 1.5
    case .stitch: 1.7
    case .braid: 2
    case .petal: 2.2
    case .melt: 3
    }
  }
}
