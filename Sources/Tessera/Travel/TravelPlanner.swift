// By Dennis Müller

import Foundation
import TesseraCore

/// Decides which shape goes where.
struct TravelPlanner {
  typealias Point = SIMD2<Double>
  typealias Track = PatternTravel.Track

  /// What it costs to become another shape, measured in steps between neighbors.
  private static let identity: Float = 2
  /// How much more that counts for a leftover. High keeps like with like.
  private static let kinship: Float = 1.5
  /// The most shapes that can come out of one, or go into it.
  private static let largestSplit = 4
  /// Leftovers never come from across the page. In steps between neighbors, squared.
  private static let longestSplit = 1.6
  /// Up to this many shapes, the best solution is quick to find. Beyond that, a nearly perfect one is.
  private static let exactLimit = 600

  private struct Body {
    var layer: Int
    var artwork: TravelArtwork
    var kind: Int
    var position: Point
    var angle: Double
    var scale: Point
    var opacity: Double
    var blend: TesseraBlendMode
    var rank: PatternTravel.Rank
    var momentum: Point
  }

  let fromSize: Point
  let toSize: Point
  private let wraps: Bool
  private let layerCount: Int
  private let before: [Body]
  private let after: [Body]
  /// How different any two kinds of shape are, old by new.
  private let difference: [Float]
  private let newKindCount: Int
  private var result: [Track] = []

  var stretch: Double { max(abs(toSize.x / fromSize.x - 1), abs(toSize.y / fromSize.y - 1)) }

  init(from old: TravelScene, to new: TravelScene) {
    wraps = new.wraps
    layerCount = max(old.layerOpacities.count, new.layerOpacities.count)

    // Repeats of different sizes meet in the smallest block that holds whole repeats of both.
    let across = wraps ? Self.common(old.size.x, new.size.x) : (1, 1)
    let down = wraps ? Self.common(old.size.y, new.size.y) : (1, 1)
    fromSize = old.size * Point(Double(across.0), Double(down.0))
    toSize = new.size * Point(Double(across.1), Double(down.1))

    let oldKinds = Self.kinds(in: old), newKinds = Self.kinds(in: new)
    before = Self.bodies(of: old, kinds: oldKinds.numbers, columns: across.0, rows: down.0, size: fromSize)
    after = Self.bodies(of: new, kinds: newKinds.numbers, columns: across.1, rows: down.1, size: toSize)
    newKindCount = newKinds.artworks.count
    difference = oldKinds.artworks.flatMap { first in
      newKinds.artworks.map { second in
        let ink = first.ink - second.ink
        return Float(first.difference(from: second) + 0.4 * (ink * ink).sum().squareRoot())
      }
    }
  }

  /// The smallest whole numbers that bring two repeats to nearly the same length.
  private static func common(_ a: Double, _ b: Double) -> (Int, Int) {
    var best = (1, 1), low = Double.infinity
    for i in 1...4 {
      for j in 1...4 {
        // A little stretch is easier on the eye than many more shapes.
        let value = abs(log(a * Double(i) / (b * Double(j)))) + 0.035 * Double(i * j - 1)
        if value < low - 1e-9 { low = value; best = (i, j) }
      }
    }
    return best
  }

  private static func kinds(in scene: TravelScene) -> (artworks: [TravelArtwork], numbers: [ObjectIdentifier: Int]) {
    var artworks: [TravelArtwork] = [], numbers: [ObjectIdentifier: Int] = [:]
    for body in scene.bodies where numbers[ObjectIdentifier(body.artwork)] == nil {
      if let known = artworks.firstIndex(where: { $0.isSameShape(as: body.artwork) && $0.ink == body.artwork.ink }) {
        numbers[ObjectIdentifier(body.artwork)] = known
      } else {
        numbers[ObjectIdentifier(body.artwork)] = artworks.count
        artworks.append(body.artwork)
      }
    }
    return (artworks, numbers)
  }

  private static func bodies(
    of scene: TravelScene, kinds: [ObjectIdentifier: Int], columns: Int, rows: Int, size: Point,
  ) -> [Body] {
    var result: [Body] = []
    let total = Double(max(1, scene.bodies.count * columns * rows))
    result.reserveCapacity(Int(total))
    let bandCount = (scene.bodies.compactMap(\.band).max() ?? 0) + 1
    for body in scene.bodies {
      var angle = body.angle, x = body.scale.x, y = body.scale.y
      if y < 0 { y = -y; x = -x; angle += .pi }
      // A mirrored copy of a symmetric motif is the same motif, turned.
      if x < 0, let turn = body.artwork.mirrorTurn { x = -x; angle -= turn }
      for row in 0..<rows {
        for column in 0..<columns {
          // The view keeps the middle of a repeat in its center, so an even number of repeats starts off half a step.
          let step = Point(Double(column - (columns - 1) / 2), Double(row - (rows - 1) / 2))
          var position = (body.center + step * scene.size) / size
          if scene.wraps { position = TravelMatching.wrapped(position, true) }
          result.append(Body(
            layer: body.layer, artwork: body.artwork, kind: kinds[ObjectIdentifier(body.artwork), default: 0],
            position: position, angle: angle, scale: Point(x, y), opacity: body.opacity, blend: body.blendMode,
            rank: body.band.map {
              // Rows of every repeat go on in the next one.
              .init(base: Double(body.layer) + Double($0) / Double(bandCount), spread: 1 / Double(bandCount))
            } ?? .init(base: Double(body.layer) + Double(result.count) / total),
            momentum: body.momentum * scene.size / size,
          ))
        }
      }
    }
    return result
  }

  // MARK: - Pairing

  mutating func tracks() -> [Track] {
    // Layers pair up from back to front. What only one pattern has comes and goes in place.
    for layer in 0..<layerCount {
      let old = before.filter { $0.layer == layer }, new = after.filter { $0.layer == layer }
      if old.isEmpty || new.isEmpty {
        old.forEach { fold($0) }
        new.forEach { bloom($0) }
      } else {
        pair(old, new)
      }
    }
    return result
  }

  private mutating func pair(_ old: [Body], _ new: [Body]) {
    let size = (fromSize + toSize) / 2
    // One step between neighbors is the measure of every distance.
    let unit = size / (size.x * size.y / Double(min(old.count, new.count))).squareRoot()

    func distance(_ x: Body, _ y: Body) -> Double {
      let way = TravelMatching.wrapped(y.position - x.position, wraps) * unit
      return (way * way).sum()
    }
    func unlikeness(_ x: Body, _ y: Body) -> Float { difference[x.kind * newKindCount + y.kind] }
    func cost(_ x: Body, _ y: Body) -> Float {
      let ratio = log(max(0.05, y.scale.y) / max(0.05, x.scale.y)), angle = Self.turn(x, y) / .pi
      return Float(distance(x, y) + 0.12 * ratio * ratio + 0.25 * angle * angle)
        + Self.identity * (unlikeness(x, y) + ((x.scale.x > 0) == (y.scale.x > 0) ? 0 : 0.25))
    }

    // Shapes that a shared symmetry carries into each other act as one.
    var group = TravelMatching.sharedSymmetry(
      Self.sites(old), Self.sites(new),
      isSquare: abs(size.x / size.y - 1) < 0.005 && abs(fromSize.x / fromSize.y - 1) < 0.005, wraps: wraps,
    )
    var fromSets = Self.orbits(old.count, images: group.map(\.before))
    var toSets = Self.orbits(new.count, images: group.map(\.after))
    if group.count > 1, max(fromSets.count, toSets.count) > Self.exactLimit {
      // So many separate ways that nobody would notice the symmetry.
      group = Array(group.prefix(1))
      fromSets = old.indices.map { [$0] }
      toSets = new.indices.map { [$0] }
    }

    // The best way to bring one set to the other, as the partner of the first set's first shape.
    func meet(_ x: Int, _ y: Int, isLeftover: Bool = false) -> (cost: Float, partner: Int) {
      let first = fromSets[x][0], size = max(fromSets[x].count, toSets[y].count)
      var best = (cost: Float.infinity, partner: toSets[y][0])
      for partner in toSets[y] {
        var value = cost(old[first], new[partner])
        if isLeftover { value += Self.identity * (Self.kinship - 1) * unlikeness(old[first], new[partner]) }
        if group.count > 1, value < best.cost {
          // Off a shared mirror line, one shape would have to become two that meet again.
          let ways = group.count / group.count { $0.before[first] == first && $0.after[partner] == partner }
          value += Float(ways - size) / Float(size) * 3
        }
        if value < best.cost { best = (value, partner) }
      }
      return best
    }

    let hasLeftoverOld = fromSets.count > toSets.count
    let rows = min(fromSets.count, toSets.count), columns = max(fromSets.count, toSets.count)
    func meetRow(_ row: Int, _ column: Int, isLeftover: Bool = false) -> (cost: Float, partner: Int) {
      hasLeftoverOld ? meet(column, row, isLeftover: isLeftover) : meet(row, column, isLeftover: isLeftover)
    }
    let partners: [Int]
    if columns <= Self.exactLimit {
      var matrix = [Float](repeating: 0, count: rows * columns)
      for row in 0..<rows {
        for column in 0..<columns { matrix[row * columns + column] = meetRow(row, column).cost }
      }
      partners = TravelMatching.assign(rows: rows, columns: columns, cost: matrix)
    } else {
      // Without a symmetry every set is a single shape, in the same order.
      let few = (hasLeftoverOld ? new : old).map(\.position), many = (hasLeftoverOld ? old : new).map(\.position)
      partners = TravelMatching.trade(few, many, wraps: wraps) { row, column in
        hasLeftoverOld ? cost(old[column], new[row]) : cost(old[row], new[column])
      }
    }

    var isTaken = [Bool](repeating: false, count: columns), children = [Int](repeating: 1, count: rows)
    var links: [(old: Int, new: Int, role: PatternTravel.Role)] = []
    for (row, column) in partners.enumerated() {
      isTaken[column] = true
      links.append(hasLeftoverOld ? (column, row, .travel) : (row, column, .travel))
    }
    // Extra shapes come out of the nearest neighbor, or go into it.
    for column in 0..<columns where !isTaken[column] {
      var best = -1, low = Float.infinity
      for row in 0..<rows where children[row] < Self.largestSplit {
        let value = meetRow(row, column, isLeftover: true).cost + 0.1 * Float(children[row])
        if value < low { low = value; best = row }
      }
      let link = hasLeftoverOld ? (old: column, new: best) : (old: best, new: column)
      if best >= 0, distance(old[fromSets[link.old][0]], new[meet(link.old, link.new).partner]) < Self.longestSplit {
        children[best] += 1
        links.append((link.old, link.new, hasLeftoverOld ? .merge : .split))
      } else if hasLeftoverOld {
        fromSets[column].forEach { fold(old[$0]) }
      } else {
        toSets[column].forEach { bloom(new[$0]) }
      }
    }

    for link in links {
      let first = fromSets[link.old][0], partner = meet(link.old, link.new).partner
      let way = TravelMatching.wrapped(new[partner].position - old[first].position, wraps)
      var left: Set<Int> = [], arrived: Set<Int> = []
      for operation in group {
        let x = operation.before[first], y = operation.after[partner]
        let leaves = left.insert(x).inserted, arrives = arrived.insert(y).inserted
        // Sets of different sizes share shapes. Each one is still seen exactly once at either end.
        let role: PatternTravel.Role
        switch (link.role, leaves, arrives) {
        case (.merge, true, _), (.travel, true, false): role = .merge
        case (.split, _, true), (.travel, false, true): role = .split
        case (.travel, true, true): role = .travel
        default: continue
        }
        connect(old[x], new[y], role, way: operation.turn(way), unit: unit, isMirrored: operation.turnsOver)
      }
    }
  }

  private static func sites(_ bodies: [Body]) -> [TravelMatching.Site] {
    bodies.map { body in
      let size = Int((log2(max(0.01, body.scale.y)) * 8).rounded()) % 64
      return TravelMatching.Site(position: body.position, kind: body.kind * 64 + size)
    }
  }

  private static func orbits(_ count: Int, images: [[Int]]) -> [[Int]] {
    var isSeen = [Bool](repeating: false, count: count), result: [[Int]] = []
    for index in 0..<count where !isSeen[index] {
      var orbit: [Int] = []
      for image in images where !isSeen[image[index]] {
        isSeen[image[index]] = true
        orbit.append(image[index])
      }
      result.append(orbit)
    }
    return result
  }

  /// The shortest turn that ends on the target, given how often the artwork looks the same in a circle. A shape that
  /// becomes another one is round in between, so it never has to turn.
  private static func turn(_ x: Body, _ y: Body) -> Double {
    guard x.artwork.isSameShape(as: y.artwork) else { return 0 }

    let most = max(x.artwork.turns, y.artwork.turns), least = min(x.artwork.turns, y.artwork.turns)
    return (y.angle - x.angle).remainder(dividingBy: 2 * .pi / Double(most.isMultiple(of: least) ? most : 1))
  }

  // MARK: - Tracks

  private mutating func connect(
    _ x: Body, _ y: Body, _ role: PatternTravel.Role, way: Point, unit: Point, isMirrored: Bool,
  ) {
    let length = (way * unit * way * unit).sum().squareRoot()
    var track = Track(
      role: role, layer: x.layer, artwork: x.artwork, from: x.position, way: way,
      bow: (isMirrored ? -1 : 1) * min(1, length), angle: x.angle, fromScale: x.scale, toScale: y.scale,
      fromOpacity: x.opacity, toOpacity: y.opacity, fromRank: x.rank, toRank: y.rank, fromBlend: x.blend,
      toBlend: y.blend, momentum: x.momentum,
    )
    switch role {
    case .merge, .split:
      // A leftover stays itself. It slides under the neighbor it joins, or out from under the one it leaves.
      let own = role == .merge ? x : y
      track.artwork = own.artwork
      track.angle = own.angle
      (track.fromScale, track.toScale) = (own.scale, own.scale)
      (track.fromOpacity, track.toOpacity) = (own.opacity, own.opacity)
      (track.fromBlend, track.toBlend) = (own.blend, own.blend)
      if role == .merge { track.toRank.base -= 1e-6 } else { track.fromRank.base -= 1e-6 }

    case .travel, .bloom, .fold:
      let isSame = x.artwork.isSameShape(as: y.artwork) && (x.scale.x > 0) == (y.scale.x > 0)
      track.isDrop = !isSame
      if !isSame {
        track.next = y.artwork
        track.nextAngle = y.angle
      } else {
        track.next = x.artwork.looksLike(y.artwork) ? nil : y.artwork
        track.turn = Self.turn(x, y)
        // The shape with more symmetry can start or arrive turned, because nobody can tell.
        if x.artwork.turns >= y.artwork.turns { track.angle = y.angle - track.turn }
      }
    }
    result.append(track)
  }

  private mutating func fold(_ body: Body) {
    result.append(Track(
      role: .fold, layer: body.layer, artwork: body.artwork, from: body.position, way: .zero, bow: 0, angle: body.angle,
      turn: 0.3, fromScale: body.scale, toScale: .zero, fromOpacity: body.opacity, toOpacity: body.opacity,
      fromRank: body.rank, toRank: body.rank, fromBlend: body.blend, toBlend: body.blend, momentum: body.momentum,
    ))
  }

  private mutating func bloom(_ body: Body) {
    result.append(Track(
      role: .bloom, layer: body.layer, artwork: body.artwork, from: body.position, way: .zero, bow: 0,
      angle: body.angle - 0.3, turn: 0.3, fromScale: .zero, toScale: body.scale, fromOpacity: body.opacity,
      toOpacity: body.opacity, fromRank: body.rank, toRank: body.rank, fromBlend: body.blend, toBlend: body.blend,
    ))
  }
}
