// By Dennis Müller

import CoreGraphics
import Foundation

/// Star layouts with a symmetry that no repeating grid can have.
///
/// Rosettes with this many points come back again and again, but never at an even distance. A finite canvas gets a
/// layout that never repeats. A seamless tile gets the closest one that joins at its edges.
public enum LatticeStar: Int, CaseIterable, Hashable, Sendable {
  case five = 5
  case seven = 7
  case eight = 8
  case twelve = 12

  /// How many kinds of spots the layout has: the centers of its stars, then the spaces between them.
  public var spotKinds: Int { 1 + acuteAngles.count }

  /// Emits the sites of a seamless tile: position in points, turn in radians, and the kind of spot. Centers of stars
  /// are kind `0`, followed by the spaces between them from narrow to wide.
  ///
  /// Preview illustrations can sample the same geometry without creating a pattern.
  public func forEachSite(
    in size: CGSize, edge: CGFloat, shift: Double = 0, seed: UInt64 = 0,
    _ emit: (_ position: CGPoint, _ turn: Double, _ kind: Int) -> Void,
  ) {
    guard let layout = StarLayout(self, in: size, edge: edge, shift: shift, seed: seed, wraps: true) else { return }

    for site in layout.sites { emit(site.position, site.turn, site.kind) }
  }
}

package extension LatticeStar {
  /// Opposite directions of an even symmetry describe the same family of lines.
  var directions: [CGVector] {
    let count = rawValue.isMultiple(of: 2) ? rawValue / 2 : rawValue
    return (0..<count).map { index in
      let angle = Double(index) * 2 * .pi / Double(rawValue)
      return CGVector(dx: cos(angle), dy: sin(angle))
    }
  }

  /// The sharp corners of the rhombs that make up the layout, from narrow to wide.
  var acuteAngles: [Double] {
    let divisions = rawValue.isMultiple(of: 2) ? rawValue / 2 : rawValue
    return (1...(divisions / 2)).map { Double($0) * .pi / Double(divisions) }
  }

  /// How far each family of lines moves until the layout is back where it started. Except for eight points, none of
  /// these move the layout as a whole.
  var loop: [Double] {
    switch self {
    case .five, .seven: Array(repeating: 1, count: rawValue)
    case .eight: [1, -1, 0, 1]
    case .twelve: [1, 1, -1, -1, 1, 1]
    }
  }
}

/// The rhombs of a star layout, found as the crossings of evenly spaced parallel lines in several directions
/// (de Bruijn's multigrid). Shapes sit in the middle of each rhomb and in the center of each star.
package struct StarLayout {
  /// Identifies a spot while `shift` changes. A rhomb keeps its two lines wherever it goes.
  package enum Spot: Hashable {
    case star([Int])
    case rhomb(first: Int, second: Int, p: Int, q: Int)

    /// Tells spots apart that look alike, and stays the same while `shift` moves them. Never negative.
    package var number: Int {
      let number = switch self {
      case let .star(lines): lines.enumerated().reduce(0) { $0 + ($1.offset + 1) * $1.element }
      case let .rhomb(first, second, p, q): p + 2 * q + 5 * (first + 3 * second)
      }
      return number + 1 << 24
    }
  }

  package struct Site {
    package var spot: Spot
    package var position: CGPoint
    /// The direction that is up for the shape, which is away from the closest star.
    package var turn: Double
    /// `0` is the center of a star, followed by rhombs from narrow to wide.
    package var kind: Int
    /// The closest star, and how far away it is in edge lengths.
    package var star: Int
    package var distance = 0.0
  }

  /// The space a kind of spot has, in edge lengths.
  package struct Room {
    package var length: Double
    /// Half diagonals, or `nil` for the round center of a star.
    package var diagonals: (long: Double, short: Double)?

    /// How much larger than its outline a shape can be drawn. `isTurned` lays wide shapes along the rhomb.
    package func scale(for outline: [CGPoint], isTurned: Bool) -> Double {
      let extent = outline.reduce(0.0) { extent, point in
        guard let diagonals else { return max(extent, hypot(point.x, point.y) / length) }

        let along = abs(isTurned ? point.x : point.y), across = abs(isTurned ? point.y : point.x)
        return max(extent, along / length, (along / diagonals.long + across / diagonals.short) / 0.88)
      }
      return extent > 0 ? 1 / extent : 1
    }
  }

  package let star: LatticeStar
  package let size: CGSize
  package let wraps: Bool
  /// Points per edge of a rhomb. The two differ by a few percent at most, so the layout meets the edges of its tile.
  package private(set) var edge = CGSize.zero
  package private(set) var sites: [Site] = []

  private let directions: [CGVector]
  /// Lines crossed per tile in each family, or per edge length on a finite canvas.
  private var across: [Double] = []
  private var down: [Double] = []
  private var phases: [Double] = []

  /// `isLarge` is for a size of several tiles, which must not fall apart into equal parts.
  package init?(
    _ star: LatticeStar, in size: CGSize, edge target: CGFloat, shift: Double, seed: UInt64, wraps: Bool,
    isLarge: Bool = false,
  ) {
    guard size.width > 0, size.height > 0, target.isFinite, target > 0 else { return nil }

    self.star = star
    self.size = size
    self.wraps = wraps
    directions = star.directions
    // A tiny edge on a huge canvas would never finish.
    let edge = max(Double(target), (size.width * size.height / 12000).squareRoot())
    guard chooseLines(edge: edge, isLarge: isLarge) else { return nil }

    var generator = SeededGenerator(seed: seed ^ 0x57A2_1A5E)
    var start: [Double] = []
    // A small tile has room for few stars. Start where there is one.
    for _ in 0..<8 {
      start = directions.map { _ in Double.random(in: 0..<1, using: &generator) }
      // Directions that cancel out tie their families together. These sums give the most complete stars, and turn five
      // families into a Penrose tiling.
      switch star {
      case .five, .seven: start[0] = 1 - start[1...].reduce(0, +)
      case .eight: break
      case .twelve: (start[0], start[1]) = (0.5 + start[2] - start[4], 0.5 + start[3] - start[5])
      }
      phases = start
      if min(size.width, size.height) > edge * 8 || makeSites(drift: 0)?
        .contains(where: { $0.kind == 0 }) == true { break }
    }
    let shift = shift.isFinite ? shift - shift.rounded(.down) : 0
    let base = zip(start, star.loop).map { $0 + $1 * shift }
    // Three lines through one point leave a rhomb undecided. A nudge too small to see separates them.
    for attempt in 0..<6 {
      phases = base.enumerated()
        .map { $1 + Double(attempt) * 1e-5 * (Double($0 * $0 + 1) * 0.618).truncatingRemainder(dividingBy: 1) }
      if let sites = makeSites(drift: shift) {
        self.sites = sites
        return
      }
    }
    return nil
  }

  package func room(for kind: Int) -> Room {
    guard kind > 0 else { return Room(length: 0.33, diagonals: nil) }

    let half = star.acuteAngles[min(kind, star.acuteAngles.count) - 1] / 2
    // Ends early enough to leave the center of a star free.
    return Room(length: min(0.47, cos(half) - 0.38), diagonals: (cos(half), sin(half)))
  }

  // MARK: - Lines

  /// Whole numbers of lines per tile stand in for the exact sines and cosines, so both ends of the tile match.
  private mutating func chooseLines(edge target: Double, isLarge: Bool) -> Bool {
    let pull = 2 / Double(directions.count)
    guard wraps else {
      across = directions.map { $0.dx * pull }
      down = directions.map { $0.dy * pull }
      edge = CGSize(width: target, height: target)
      return true
    }

    // The best counts along one side for a trial number of edges, and how far they are from the exact ones.
    func lines(_ edges: Double,
               _ axis: KeyPath<CGVector, CGFloat>) -> (counts: [Double], length: Double, error: Double) {
      let exact = directions.map { Double($0[keyPath: axis]) * pull * edges }
      // Rounds mirrored directions the same way.
      var counts = exact.map { (($0 * 1e6).rounded() / 1e6).rounded() }
      // Directions that cancel out need counts that cancel out too, or stars would break up along the tile.
      switch (star, axis == \CGVector.dx) {
      case (.five, true), (.seven, true): counts[0] = -counts[1...].reduce(0, +)
      case (.twelve, true): counts[0] = counts[2] - counts[4]
      case (.twelve, false): counts[3] = counts[1] + counts[5]
      default: break
      }
      let length = zip(counts, directions).reduce(0) { $0 + $1.0 * Double($1.1[keyPath: axis]) }
      return (counts, length, zip(counts, exact).reduce(0) { $0 + ($1.0 - $1.1) * ($1.0 - $1.1) })
    }
    var best: (cost: Double, across: [Double], down: [Double], edge: CGSize)?
    for step in -14...14 {
      let trial = target * (1 + Double(step) * 0.0125)
      let across = lines(max(2.4, size.width / trial), \.dx), down = lines(max(2.4, size.height / trial), \.dy)
      guard across.length > 1, down.length > 1 else { continue }

      let edge = CGSize(width: size.width / across.length, height: size.height / down.length)
      let stretch = log(edge.width / edge.height), change = log((edge.width * edge.height).squareRoot() / target)
      let repeats = isLarge ? Self.repeats(across: across.counts, down: down.counts) : 1
      let cost = stretch * stretch * 90 + change * change * 6 + (repeats > 1 ? 1 : 0)
        + across.error / (across.length * across.length) * 6 + down.error / (down.length * down.length) * 6
      if best.map({ cost < $0.cost }) ?? true { best = (cost, across.counts, down.counts, edge) }
    }
    guard let best else { return false }

    (across, down, edge) = (best.across, best.down, best.edge)
    return true
  }

  /// How many equal parts a layout with these counts has.
  private static func repeats(across: [Double], down: [Double]) -> Int {
    var divisor = 0
    for first in across.indices {
      for second in across.indices.dropFirst(first + 1) {
        var other = Int(abs(across[first] * down[second] - across[second] * down[first]))
        while other != 0 { (divisor, other) = (other, divisor % other) }
      }
    }
    return divisor
  }

  // MARK: - Sites

  private struct Corner {
    package var position: SIMD2<Double>
    package var rhombs = 0
    package var isStar = true
    package var turn = Double.pi
    mutating func add(isSharp: Bool, first: Double, second: Double) {
      rhombs += 1
      if !isSharp { isStar = false }
      if abs(first) < abs(turn) - 1e-9 { turn = first }
      if abs(second) < abs(turn) - 1e-9 { turn = second }
    }
  }

  /// Candidate stars in drawing order for a rhomb. The cell and its eight
  /// neighbors include every center closer than either cell dimension.
  private struct StarCenters {
    let points: [SIMD2<Double>]
    let canvas: SIMD2<Double>
    let wraps: Bool
    let side: Int
    let reach: Double
    private var candidates: [[Int]]

    init(_ points: [SIMD2<Double>], canvas: SIMD2<Double>, wraps: Bool) {
      self.points = points
      self.canvas = canvas
      self.wraps = wraps
      // Aim for two centers per cell. For three cells or fewer in each
      // direction every cell would already be a neighbor.
      side = max(1, Int((Double(points.count) / 2).squareRoot()))
      let distance = min(canvas.x, canvas.y) / Double(side)
      reach = distance * distance
      candidates = Array(repeating: [], count: side * side)
      guard side > 3 else { return }

      for (index, point) in points.enumerated() {
        let home = cell(point)
        for row in (home.y - 1)...(home.y + 1) {
          for column in (home.x - 1)...(home.x + 1) {
            if wraps {
              candidates[(row + side) % side * side + (column + side) % side].append(index)
            } else if (0..<side).contains(row), (0..<side).contains(column) {
              candidates[row * side + column].append(index)
            }
          }
        }
      }
    }

    private func cell(_ point: SIMD2<Double>) -> SIMD2<Int> {
      var u = point / canvas
      if wraps { u -= u.rounded(.down) }
      let xy = u * Double(side)
      // On a very narrow finite canvas the margin can span many cell widths.
      let last = Double(side - 1)
      return SIMD2(Int(max(0, min(last, xy.x))), Int(max(0, min(last, xy.y))))
    }

    typealias Match = (index: Int, distance: Double, away: SIMD2<Double>)

    func closest(to point: SIMD2<Double>) -> Match {
      func search(_ indices: some Collection<Int>) -> Match {
        var closest = (index: 0, distance: Double.infinity, away: SIMD2(0.0, -1))
        for index in indices {
          var away = point - points[index]
          if wraps { away -= (away / canvas).rounded(.toNearestOrAwayFromZero) * canvas }
          let distance = (away * away).sum()
          if distance < closest.distance - 1e-9 { closest = (index, distance, away) }
        }
        return closest
      }
      if side > 3 {
        let center = cell(point)
        let match = search(candidates[center.y * side + center.x])
        // Leave room for the tie tolerance at every comparison. Near
        // the search boundary, replay the whole list in drawing order.
        if match.distance < reach - Double(points.count) * 1e-9 { return match }
      }
      return search(points.indices)
    }
  }

  /// `nil` when three lines meet in one point.
  private func makeSites(drift: Double) -> [Site]? {
    let count = directions.count
    let edgeSize = SIMD2(Double(edge.width), Double(edge.height))
    let vectors = directions.map { SIMD2(Double($0.dx), Double($0.dy)) }
    // The visible part of the plane of lines: one tile, or the canvas with a margin in edge lengths.
    let canvas = SIMD2(Double(size.width), Double(size.height)) / edgeSize
    let low = wraps ? SIMD2(0.0, 0) : SIMD2(repeating: -2.5), high = wraps ? SIMD2(1.0, 1) : canvas + 2.5
    let loop = star.loop
    let travel = zip(loop, vectors).reduce(SIMD2<Double>.zero) { $0 + $1.0 * drift * $1.1 }
    // Corners count lines from an arbitrary place. This moves a finite layout back over its canvas.
    let origin = wraps ? .zero : zip(phases, vectors).reduce(SIMD2<Double>.zero) { $0 + ($1.0 + 0.5) * $1.1 }

    func place(_ lines: [Int]) -> SIMD2<Double> {
      var point = SIMD2<Double>.zero
      for index in 0..<count { point += Double(lines[index]) * vectors[index] }
      return point - (wraps ? travel : origin)
    }
    // The same corner in the first tile.
    func folded(_ lines: [Int], at point: SIMD2<Double>) -> (lines: [Int], position: SIMD2<Double>) {
      guard wraps else { return (lines, point) }

      let tiles = (point / canvas + 0.0137).rounded(.down)
      guard tiles != .zero else { return (lines, point) }

      return (lines.indices.map { lines[$0] - Int(tiles.x * across[$0] + tiles.y * down[$0]) }, point - tiles * canvas)
    }

    struct Rhomb { var first, second, p, q, kind: Int; var center, axis: SIMD2<Double> }
    var rhombs: [Rhomb] = []
    var corners: [[Int]: Corner] = [:]
    let turns = vectors.map { (away: atan2($0.x, -$0.y), back: atan2(-$0.x, $0.y)) }
    let angles = star.acuteAngles
    func range(_ index: Int) -> ClosedRange<Int> {
      let ends = [(low.x, low.y), (high.x, low.y), (low.x, high.y), (high.x, high.y)]
        .map { across[index] * $0.0 + down[index] * $0.1 + phases[index] }
      return Int(ends.min()!.rounded(.down))...Int(ends.max()!.rounded(.up))
    }

    var lines = Array(repeating: 0, count: count)
    for first in 0..<count {
      for second in (first + 1)..<count {
        let determinant = across[first] * down[second] - across[second] * down[first]
        guard abs(determinant) > 1e-9 else { continue }

        let dot = (vectors[first] * vectors[second]).sum()
        let axis = vectors[first] + (dot < 0 ? -1 : 1) * vectors[second]
        let acute = acos(min(1, abs(dot)))
        let kind = 1 + (angles.indices.min { abs(angles[$0] - acute) < abs(angles[$1] - acute) } ?? 0)
        for p in range(first) {
          for q in range(second) {
            let u = Double(p) - phases[first], v = Double(q) - phases[second]
            let x = (u * down[second] - v * down[first]) / determinant
            let y = (across[first] * v - across[second] * u) / determinant
            guard x >= low.x, x < high.x, y >= low.y, y < high.y else { continue }

            for index in 0..<count where index != first && index != second {
              let line = across[index] * x + down[index] * y + phases[index]
              guard abs(line - line.rounded()) > 1e-7 else { return nil }

              lines[index] = Int(line.rounded(.up))
            }
            for (a, b) in [(0, 0), (1, 0), (1, 1), (0, 1)] {
              lines[first] = p + a
              lines[second] = q + b
              let corner = folded(lines, at: place(lines))
              // The corner is sharp where both edges leave less than a quarter turn apart.
              corners[corner.lines, default: Corner(position: corner.position)].add(
                isSharp: (a == b ? dot : -dot) >= -1e-9,
                first: a == 0 ? turns[first].away : turns[first].back,
                second: b == 0 ? turns[second].away : turns[second].back,
              )
            }
            lines[first] = p
            lines[second] = q
            let center = place(lines) + (vectors[first] + vectors[second]) / 2
            rhombs.append(Rhomb(
              first: first,
              second: second,
              p: p,
              q: q,
              kind: kind,
              center: center,
              axis: axis,
            ))
          }
        }
      }
    }

    // A star is a corner where only sharp ends meet. Sorting keeps the order the same in every run.
    let stars = corners.filter { $0.value.isStar && $0.value.rhombs >= 5 }
      .sorted { ($0.value.position.y, $0.value.position.x) < ($1.value.position.y, $1.value.position.x) }
    var sites: [Site] = []
    sites.reserveCapacity(rhombs.count + stars.count)
    let margin = 0.6
    func add(_ spot: Spot, _ position: SIMD2<Double>, _ turn: Double, kind: Int, star: Int, distance: Double = 0) {
      if wraps == false {
        guard position.x > -margin, position.y > -margin, position.x < canvas.x + margin,
              position.y < canvas.y + margin else { return }
      }
      let folded = wraps ? position - (position / canvas).rounded(.down) * canvas : position
      let points = folded * edgeSize
      sites.append(Site(
        spot: spot, position: CGPoint(x: points.x, y: points.y), turn: turn, kind: kind, star: star, distance: distance,
      ))
    }
    for (index, entry) in stars.enumerated() {
      add(.star(entry.key), entry.value.position, entry.value.turn, kind: 0, star: index)
    }
    let centers = StarCenters(stars.map(\.value.position), canvas: canvas, wraps: wraps)
    for rhomb in rhombs {
      let closest = centers.closest(to: rhomb.center)
      // A square can point along either diagonal.
      let isSquare = rhomb.kind == angles.count && abs(angles[angles.count - 1] - .pi / 2) < 1e-6
      var up = rhomb.axis
      func consider(_ candidate: SIMD2<Double>) {
        if (up * closest.away).sum() < (candidate * closest.away).sum() - 1e-9 { up = candidate }
      }
      consider(-rhomb.axis)
      if isSquare {
        let other = SIMD2(-rhomb.axis.y, rhomb.axis.x)
        consider(other)
        consider(-other)
      }
      add(
        .rhomb(first: rhomb.first, second: rhomb.second, p: rhomb.p, q: rhomb.q),
        rhomb.center, atan2(up.x, -up.y), kind: rhomb.kind, star: closest.index,
        distance: closest.distance.squareRoot(),
      )
    }
    return sites
  }
}

// MARK: - Shapes

package extension StarLayout {
  struct Sizing {
    package let bounds: CGRect
    package let isWide: Bool
    package let scales: [Double]
  }

  /// A shape's size and orientation depend on the kind of spot, never on its location.
  /// Measure each outline once per kind, even when the tile has thousands of spots.
  func sizing(for outlines: [UUID: [CGPoint]], cellSize: CGSize) -> [UUID: Sizing] {
    let measured = outlines.mapValues { (outline: $0, bounds: $0.boundingBox) }
    let largest = measured.values.map { max($0.bounds.width, $0.bounds.height) }.max() ?? 0
    let edge = min(edge.width, edge.height), cell = min(cellSize.width, cellSize.height)
    let rooms = (0..<star.spotKinds).map { room(for: $0) }
    return measured.mapValues { shape in
      let box = shape.bounds, span = max(box.width, box.height)
      let wide = box.height < box.width * 0.75
      // A shape that is smaller than the others only stays a little smaller.
      let family = span > 0 ? pow(span / largest, 0.35) : 1
      let scales = rooms.map { room in
        span > 0 ? room.scale(for: shape.outline, isTurned: wide) * edge * largest * family / cell : 1
      }
      return Sizing(bounds: box, isWide: wide, scales: scales)
    }
  }

  /// Round shapes suit the centers of stars, and slim ones narrow rhombs.
  struct Assignment {
    /// The shapes for each kind of spot, from the closest to the farthest from a star.
    private(set) var shapes: [[Int]]
    private let rings: [[Double]]

    package init(bounds: [CGRect], star: LatticeStar) {
      let roundness = bounds.map { min($0.width, $0.height) / max($0.width, $0.height, 0.001) }
      var rest = Array(bounds.indices)
      let center = rest.first { roundness[$0] >= 0.72 } ?? rest.max { roundness[$0] < roundness[$1] }
      // A slim shape alone in the middle points somewhere at random. The star reads better without it.
      var shapes = [center.map { roundness[$0] >= 0.55 ? [$0] : [] } ?? []]
      if rest.count > 1, let center, shapes[0].isEmpty == false { rest.removeAll { $0 == center } }
      rest = rest.enumerated()
        .sorted { (roundness[$0.element], $0.offset) < (roundness[$1.element], $1.offset) }
        .map(\.element)

      let spaces = star.spotKinds - 1
      for space in 0..<spaces {
        shapes.append(rest.count <= spaces
          ? rest.isEmpty ? [] : [rest[space * rest.count / spaces]]
          : rest.indices.filter { $0 * spaces / rest.count == space }.map { rest[$0] })
      }
      self.shapes = shapes
      rings = shapes.enumerated().map { $1.count > 1 ? star.rings($1.count, kind: $0) : [] }
    }

    /// The shape for every site, or `nil` where none fits. Shapes that share a kind of spot form rings, so all stars
    /// look alike.
    package func shapes(for sites: [Site]) -> [Int?] {
      var result = sites.map { site -> Int? in
        let choices = shapes[site.kind], ring = rings[site.kind].count { $0 < site.distance }
        return choices.isEmpty ? nil : choices[min(ring, choices.count - 1)]
      }
      // A tiny tile can miss a ring. Every shape still shows up.
      for (kind, choices) in shapes.enumerated() where choices.count > 1 {
        for shape in choices where result.contains(shape) == false {
          let common = Dictionary(grouping: result.indices.filter { sites[$0].kind == kind }) { result[$0] }
            .max { ($0.value.count, $0.key ?? 0) < ($1.value.count, $1.key ?? 0) }
          for (offset, index) in (common?.value ?? []).enumerated() where offset.isMultiple(of: 2) == false {
            result[index] = shape
          }
        }
      }
      return result
    }
  }
}

package extension LatticeStar {
  private static let distances = Dictionary(uniqueKeysWithValues: allCases.map { star -> (LatticeStar, [[Double]]) in
    let layout = StarLayout(
      star, in: CGSize(width: 30, height: 30), edge: 1, shift: 0, seed: 1, wraps: false,
    )
    return (star, (0..<star.spotKinds).map { kind in
      (layout?.sites ?? []).filter { $0.kind == kind }.map(\.distance).sorted()
    })
  })

  /// The distances from a star that split the spots of `kind` into `count` rings of about the same size.
  ///
  /// They come from one large layout, so a shape keeps its ring while `shift` moves the stars.
  func rings(_ count: Int, kind: Int) -> [Double] {
    guard let distances = Self.distances[self]?[kind], distances.isEmpty == false else { return [] }

    return (1..<count).map { ring in
      let split = distances[distances.count * ring / count]
      // Spots at the same distance stay together.
      let before = distances.last { $0 < split - 1e-3 }, after = distances.first { $0 > split + 1e-3 }
      let share = Double(distances.count * ring / count)
      let below = Double(distances.count { $0 < split - 1e-3 }), above = Double(distances.count { $0 <= split + 1e-3 })
      if share - below < above - share, let before { return (before + split) / 2 }
      return after.map { ($0 + split) / 2 } ?? split - 1e-3
    }
  }
}

package extension Collection<CGPoint> {
  var boundingBox: CGRect {
    reduce(CGRect.null) { box, point in box.union(CGRect(origin: point, size: .zero)) }
  }
}
