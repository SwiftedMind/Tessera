// By Dennis Müller

import Foundation

/// Decides which shape goes where. Everything here works on unit coordinates: one repeat is 1 × 1.
enum TravelMatching {
  typealias Point = SIMD2<Double>

  static func wrapped(_ delta: Point, _ wraps: Bool) -> Point {
    wraps ? delta - delta.rounded(.toNearestOrEven) : delta
  }

  // MARK: - Symmetry

  /// A turn or flip of the repeat followed by a shift, and where it sends every shape of both patterns.
  struct Operation {
    var xx = 1.0, xy = 0.0, yx = 0.0, yy = 1.0
    var shift = Point.zero
    var before: [Int] = []
    var after: [Int] = []
    var turnsOver: Bool { xx * yy - xy * yx < 0 }

    func apply(_ p: Point) -> Point { Point(xx * p.x + xy * p.y, yx * p.x + yy * p.y) + shift }
    func turn(_ p: Point) -> Point { Point(xx * p.x + xy * p.y, yx * p.x + yy * p.y) }
  }

  struct Site {
    var position: Point
    /// Equal for shapes that may stand in for each other in a symmetry.
    var kind: Int
  }

  /// Finds sites by position without searching all of them.
  private struct Lookup {
    let side: Int
    var cells: [[Int32]]
    let sites: [Site]
    static let tolerance = 0.004

    init(_ sites: [Site]) {
      self.sites = sites
      side = max(1, min(128, Int(Double(max(1, sites.count)).squareRoot())))
      cells = Array(repeating: [], count: side * side)
      for (index, site) in sites.enumerated() { cells[cell(site.position)].append(Int32(index)) }
    }

    private func slot(_ x: Double) -> Int {
      let unit = x - x.rounded(.down)
      return min(side - 1, Int(unit * Double(side)))
    }

    private func cell(_ p: Point) -> Int { slot(p.y) * side + slot(p.x) }

    func find(_ p: Point, kind: Int) -> Int? {
      let e = Self.tolerance
      var previous = -1
      for dy in [-e, e] {
        for dx in [-e, e] {
          let c = cell(p + Point(dx, dy))
          if c == previous { continue }
          previous = c
          for index in cells[c] where sites[Int(index)].kind == kind {
            let d = wrapped(sites[Int(index)].position - p, true)
            if abs(d.x) < e, abs(d.y) < e { return Int(index) }
          }
        }
      }
      return nil
    }
  }

  /// Every movement of the repeat that changes neither pattern, starting with staying put.
  static func sharedSymmetry(_ a: [Site], _ b: [Site], isSquare: Bool, wraps: Bool) -> [Operation] {
    var result = [Operation(before: Array(a.indices), after: Array(b.indices))]
    guard wraps, a.count > 1, b.count > 1 else { return result }

    let first = Lookup(a), second = Lookup(b)
    let turns: [(Double, Double, Double, Double)] = [
      (1, 0, 0, 1), (-1, 0, 0, -1), (-1, 0, 0, 1), (1, 0, 0, -1),
    ] + (isSquare ? [(0, -1, 1, 0), (0, 1, -1, 0), (0, 1, 1, 0), (0, -1, -1, 0)] : [])
    // The rarest shape leaves the fewest possible shifts to try.
    let groups = Dictionary(grouping: a.indices, by: { a[$0].kind }).values.map { (a, $0) }
      + Dictionary(grouping: b.indices, by: { b[$0].kind }).values.map { (b, $0) }
    guard let (sites, anchors) = groups.min(by: { $0.1.count < $1.1.count }), let anchor = anchors.first,
          anchors.count <= 1024 else { return result }

    for (xx, xy, yx, yy) in turns {
      for other in anchors {
        var operation = Operation(xx: xx, xy: xy, yx: yx, yy: yy)
        operation.shift = sites[other].position - operation.turn(sites[anchor].position)
        operation.shift -= operation.shift.rounded(.down)
        let e = Lookup.tolerance
        let shift = operation.shift
        let staysPut = min(shift.x, 1 - shift.x) < e && min(shift.y, 1 - shift.y) < e
        if xx == 1, yy == 1, staysPut { continue }

        func images(_ sites: [Site], _ lookup: Lookup) -> [Int]? {
          var images: [Int] = [], isTaken = [Bool](repeating: false, count: sites.count)
          images.reserveCapacity(sites.count)
          for site in sites {
            guard let image = lookup.find(operation.apply(site.position), kind: site.kind),
                  // Two shapes in one place can't both go to the same one.
                  !isTaken[image] else { return nil }

            isTaken[image] = true
            images.append(image)
          }
          return images
        }
        guard let before = images(a, first), let after = images(b, second) else { continue }

        operation.before = before
        operation.after = after
        result.append(operation)
      }
    }
    return result
  }

  // MARK: - Assignment

  /// The cheapest way to give every row its own column (Jonker and Volgenant). Needs `rows <= columns`.
  static func assign(rows: Int, columns: Int, cost: [Float]) -> [Int] {
    guard rows > 0 else { return [] }

    var u = [Float](repeating: 0, count: rows + 1), v = [Float](repeating: 0, count: columns + 1)
    var match = [Int](repeating: 0, count: columns + 1), way = [Int](repeating: 0, count: columns + 1)
    var low = [Float](repeating: 0, count: columns + 1), used = [Bool](repeating: false, count: columns + 1)
    cost.withUnsafeBufferPointer { cost in
      for row in 1...rows {
        match[0] = row
        var column = 0
        for j in 0...columns { low[j] = .infinity; used[j] = false }
        repeat {
          used[column] = true
          let i = match[column]
          var delta = Float.infinity, next = 0
          let base = (i - 1) * columns - 1, ui = u[i]
          for j in 1...columns where !used[j] {
            let current = cost[base + j] - ui - v[j]
            if current < low[j] { low[j] = current; way[j] = column }
            if low[j] < delta { delta = low[j]; next = j }
          }
          for j in 0...columns {
            if used[j] { u[match[j]] += delta; v[j] -= delta } else { low[j] -= delta }
          }
          column = next
        } while match[column] != 0
        repeat {
          let previous = way[column]
          match[column] = match[previous]
          column = previous
        } while column != 0
      }
    }
    var result = [Int](repeating: -1, count: rows)
    for j in 1...columns where match[j] > 0 { result[match[j] - 1] = j - 1 }
    return result
  }

  /// Nearly as good, for patterns too dense for `assign`: take the nearest, then let neighbors trade until nobody
  /// gains.
  static func trade(_ a: [Point], _ b: [Point], wraps: Bool, cost: (Int, Int) -> Float) -> [Int] {
    guard !a.isEmpty, a.count <= b.count else { return [] }

    let side = max(1, Int((Double(b.count) / 2).squareRoot()))
    func cell(_ p: Point) -> (Int, Int) {
      let u = p - p.rounded(.down)
      return (min(side - 1, Int(u.x * Double(side))), min(side - 1, Int(u.y * Double(side))))
    }
    func buckets(_ points: [Point]) -> [[Int32]] {
      var cells = [[Int32]](repeating: [], count: side * side)
      for (index, point) in points.enumerated() { let c = cell(point); cells[c.1 * side + c.0].append(Int32(index)) }
      return cells
    }
    let targets = buckets(b), sources = buckets(a)
    var partner = [Int](repeating: -1, count: a.count), owner = [Int](repeating: -1, count: b.count)
    func ring(_ c: (Int, Int), _ r: Int, _ visit: (Int) -> Void) {
      for y in -r...r {
        for x in -r...r where max(abs(x), abs(y)) == r {
          visit((((c.1 + y) % side + side) % side) * side + ((c.0 + x) % side + side) % side)
        }
      }
    }
    for i in a.indices {
      var best = -1, low = Float.infinity, r = 0
      while r <= side / 2 + 1 {
        ring(cell(a[i]), r) { c in
          for j in targets[c] where owner[Int(j)] < 0 {
            let value = cost(i, Int(j))
            if value < low { low = value; best = Int(j) }
          }
        }
        if best >= 0, r > 0 { break }
        r += 1
      }
      if best < 0, let free = owner.firstIndex(of: -1) { best = free }
      partner[i] = best
      owner[best] = i
    }
    for _ in 0..<12 {
      var changed = false
      for i in a.indices {
        let mine = cost(i, partner[i])
        var gain: Float = 1e-5, choice = -1
        for spot in [cell(a[i]), cell(b[partner[i]])] {
          for r in 0...1 {
            ring(spot, r) { c in
              for j in targets[c] where Int(j) != partner[i] {
                let other = owner[Int(j)]
                let before = mine + (other < 0 ? 0 : cost(other, Int(j)))
                let after = cost(i, Int(j)) + (other < 0 ? 0 : cost(other, partner[i]))
                if before - after > gain { gain = before - after; choice = Int(j) }
              }
              for k in sources[c] where Int(k) != i {
                let j = partner[Int(k)]
                let before = mine + cost(Int(k), j), after = cost(i, j) + cost(Int(k), partner[i])
                if before - after > gain { gain = before - after; choice = j }
              }
            }
          }
        }
        guard choice >= 0 else { continue }

        let other = owner[choice], old = partner[i]
        partner[i] = choice
        owner[choice] = i
        owner[old] = other
        if other >= 0 { partner[other] = old }
        changed = true
      }
      if !changed { break }
    }
    return partner
  }
}
