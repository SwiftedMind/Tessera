// By Dennis Müller

import Accelerate
import CoreGraphics

/// Divides a tile between its shapes: which shape each point is closest to, and how far that shape's ink is.
///
/// Changes only when shapes move. Every amount, gap and look reads the same field.
struct FitField: Sendable {
  struct Placement: Sendable {
    var shape: FitShape
    var center: CGPoint
    var rotation: Double
    var scaleX: CGFloat
    var scaleY: CGFloat
    /// The part of the tile this placement is cut to.
    var clip: CGRect?
    /// Counts every point as this many points farther away, so a disappearing shape hands its space over gradually.
    var handicap: CGFloat = 0
    /// How much more a point's distance counts than from other shapes. Large values put the border right at the ink.
    var weight: CGFloat = 1
  }

  /// A placement and how many tiles after its original a sample lies. The original's own samples count from zero.
  struct Owner: Hashable {
    static let none = Owner(code: -1)

    fileprivate var code: Int32
    var placement: Int { Int(code >> 8) }
    fileprivate var column: Int { Int(code >> 4 & 15) - 8 }
    fileprivate var row: Int { Int(code & 15) - 8 }

    fileprivate init(code: Int32) { self.code = code }
    fileprivate init(placement: Int, column: Int, row: Int) {
      code = Int32(placement) << 8 | Int32(max(-8, min(7, column)) + 8) << 4 | Int32(max(-8, min(7, row)) + 8)
    }
  }

  let placements: [Placement]
  let columns: Int
  let rows: Int
  /// Points between samples.
  let step: CGSize
  /// The first sample's position in the tile. Finite canvases have a margin so tiles run off their edges.
  let origin: CGPoint
  let wraps: Bool
  /// How far around a finite canvas borders are known, in points.
  let margin: CGFloat
  /// Points to the closest ink, negative inside it.
  private(set) var distances: [Float]
  private(set) var owners: [Owner]
  /// The open samples, counted by their distance.
  private var open: (counts: [Int], farthest: Float) = ([], 0)

  /// The samples around a placement that are closest to it, counted from the first tile.
  fileprivate struct Territory {
    var x: ClosedRange<Int>, y: ClosedRange<Int>
  }

  private var territories: [Territory?] = []
  /// How far after each sample two shapes are equally close, on the way to the next sample in the row and in the
  /// column. Infinite where both samples belong to the same shape.
  private var crossingsAcross: [Float] = []
  private var crossingsDown: [Float] = []

  /// About how many samples a whole tile gets.
  static let standardSamples: CGFloat = 360_000

  init?(
    placements: [Placement], size: CGSize, wraps: Bool, margin: CGFloat, samples: CGFloat = Self.standardSamples,
  ) {
    guard !placements.isEmpty, placements.count < 1 << 22, size.width > 0, size.height > 0 else { return nil }

    let area = size.width * size.height
    let spacing = (area / min(samples, area * 9)).squareRoot()
    let border = wraps ? 0 : 3 + Int((margin / spacing).rounded(.up))
    let inner = (
      columns: max(8, Int((size.width / spacing).rounded())),
      rows: max(8, Int((size.height / spacing).rounded())),
    )
    let step = CGSize(width: size.width / CGFloat(inner.columns), height: size.height / CGFloat(inner.rows))

    self.placements = placements
    self.wraps = wraps
    self.margin = margin
    self.step = step
    columns = inner.columns + border * 2
    rows = inner.rows + border * 2
    origin = CGPoint(x: (0.5 - CGFloat(border)) * step.width, y: (0.5 - CGFloat(border)) * step.height)
    distances = [Float](repeating: .infinity, count: columns * rows)
    owners = [Owner](repeating: .none, count: columns * rows)
    findBorders(margins: measure(size: size))
    open = Self.openSpace(in: distances)
    territories = Self.territories(of: owners, columns: columns, rows: rows, count: placements.count)
  }

  /// One copy of a placement, in this tile or one next to it.
  private struct Copy {
    var shape: FitShape.Reader
    var owner: Owner
    var center: SIMD2<Float>
    var core: SIMD2<Float>
    /// Turns an offset in the tile into one in the shape.
    var across: SIMD2<Float>, down: SIMD2<Float>
    var scale: Float
    /// The most its distance can change over one point.
    var slope: Float
    /// The least its distance changes over one point away from the shape.
    var rise: Float
    var handicap: Float
    var radius: Float
    /// Smallest and largest corner of the part it is cut to.
    var clip: (SIMD2<Float>, SIMD2<Float>)?

    @inline(__always)
    func distance(at point: SIMD2<Float>) -> Float {
      let offset = point - center
      let distance = shape.distance(at: across * offset.x + down * offset.y) * scale + handicap
      guard let clip else { return distance }

      return max(distance, max((clip.0 - point).max(), (point - clip.1).max()))
    }

    /// The least and the most the distance can be, without looking at the shape.
    @inline(__always)
    func estimate(at point: SIMD2<Float>) -> (Float, Float) {
      let toCenter = point - center, toCore = point - core
      return (
        ((toCenter * toCenter).sum().squareRoot() - radius) * rise + handicap,
        clip == nil ? (toCore * toCore).sum().squareRoot() * slope + handicap : distance(at: point),
      )
    }
  }

  private func copies(in size: CGSize) -> [Copy] {
    placements.enumerated().flatMap { index, placement -> [Copy] in
      let scaleX = abs(placement.scaleX), scaleY = abs(placement.scaleY)
      let cosine = Float(cos(placement.rotation)), sine = Float(sin(placement.rotation))
      let across = SIMD2(cosine / Float(placement.scaleX), -sine / Float(placement.scaleY))
      let down = SIMD2(sine / Float(placement.scaleX), cosine / Float(placement.scaleY))
      let scale = (scaleX * scaleY).squareRoot()
      let core = placement.core
      // No point in a repeating tile is farther from this shape than half the tile's diagonal.
      let reach = placement.radius + hypot(size.width, size.height) / 2
      func tiles(_ center: CGFloat, _ length: CGFloat) -> ClosedRange<Int> {
        guard wraps else { return 0...0 }

        let first = max(-7, Int(((-reach - center) / length).rounded(.up)))
        return first...max(first, min(7, Int(((length + reach - center) / length).rounded(.down))))
      }
      return tiles(placement.center.y, size.height).flatMap { row in
        tiles(placement.center.x, size.width).map { column in
          let offset = SIMD2(Float(CGFloat(column) * size.width), Float(CGFloat(row) * size.height))
          return Copy(
            shape: placement.shape.samples.reader, owner: Owner(placement: index, column: -column, row: -row),
            center: SIMD2(Float(placement.center.x), Float(placement.center.y)) + offset,
            core: SIMD2(Float(core.x), Float(core.y)) + offset,
            across: across, down: down, scale: Float(scale * placement.weight),
            slope: Float(scale / min(scaleX, scaleY) * placement.weight),
            rise: Float(min(scaleX, scaleY) / scale * placement.weight), handicap: Float(placement.handicap),
            radius: Float(placement.radius),
            clip: placement.clip.map {
              (SIMD2(Float($0.minX), Float($0.minY)) + offset, SIMD2(Float($0.maxX), Float($0.maxY)) + offset)
            },
          )
        }
      }
    }
  }

  /// Fills in the closest shape everywhere and returns how much closer it is than the next one.
  ///
  /// Rules shapes out for whole blocks, then for small cells in them. Few samples have more than two or three left.
  private mutating func measure(size: CGSize) -> [Float] {
    let block = 64, cell = 8
    let columns = columns, rows = rows, copies = copies(in: size)
    let origin = SIMD2(Float(origin.x), Float(origin.y)), step = SIMD2(Float(step.width), Float(step.height))
    // One more sample on every side, so both shapes at a border are known on each side of it.
    let blockReach = (step * step).sum().squareRoot() * (Float(block) / 2 + 1)
    let cellReach = (step * step).sum().squareRoot() * (Float(cell) / 2 + 1)
    var margins = [Float](repeating: .infinity, count: columns * rows)

    distances.withUnsafeMutableBufferPointer { distances in
      owners.withUnsafeMutableBufferPointer { owners in
        margins.withUnsafeMutableBufferPointer { margins in
          copies.withUnsafeBufferPointer { copies in
            // Blocks never touch the same samples, so they can fill in at the same time.
            nonisolated(unsafe) let distances = distances, owners = owners, margins = margins, copies = copies
            let across = (columns + block - 1) / block, down = (rows + block - 1) / block
            DispatchQueue.concurrentPerform(iterations: across * down) { index in
              let left = index % across * block, top = index / across * block
              let middle = origin + step * (SIMD2(Float(left), Float(top)) + Float(block - 1) / 2)
              let estimates = copies.map { $0.estimate(at: middle) }
              let limit = zip(copies, estimates).reduce(Float.infinity) { min($0, $1.1.1 + $1.0.slope * blockReach) }
              let nearby = copies.indices.filter { estimates[$0].0 - copies[$0].slope * blockReach <= limit }

              var values = [Float](repeating: 0, count: nearby.count)
              var candidates: [Int] = []
              candidates.reserveCapacity(nearby.count)
              for cellTop in stride(from: top, to: min(rows, top + block), by: cell) {
                for cellLeft in stride(from: left, to: min(columns, left + block), by: cell) {
                  let middle = origin + step * (SIMD2(Float(cellLeft), Float(cellTop)) + Float(cell - 1) / 2)
                  var limit = Float.infinity
                  for (index, copy) in nearby.enumerated() {
                    values[index] = copies[copy].distance(at: middle)
                    limit = min(limit, values[index] + copies[copy].slope * cellReach)
                  }
                  candidates.removeAll(keepingCapacity: true)
                  for (index, copy) in nearby.enumerated()
                    where values[index] - copies[copy].slope * cellReach <= limit { candidates.append(copy) }

                  for row in cellTop..<min(rows, cellTop + cell) {
                    for column in cellLeft..<min(columns, cellLeft + cell) {
                      let point = origin + step * SIMD2(Float(column), Float(row))
                      var closest = Float.infinity, second = Float.infinity, owner = Owner.none
                      for candidate in candidates {
                        let distance = copies[candidate].distance(at: point)
                        if distance < closest {
                          (second, closest, owner) = (closest, distance, copies[candidate].owner)
                        } else if distance < second {
                          second = distance
                        }
                      }
                      let sample = row * columns + column
                      distances[sample] = closest
                      owners[sample] = owner
                      margins[sample] = second - closest
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    return margins
  }

  private mutating func findBorders(margins: [Float]) {
    var across = [Float](repeating: .infinity, count: columns * rows), down = across
    for row in 0..<rows {
      let isLastRow = row + 1 == rows
      for column in 0..<columns {
        let index = row * columns + column
        let owner = owners[index]
        let isLastColumn = column + 1 == columns
        if !isLastColumn || wraps {
          let next = isLastColumn ? index + 1 - columns : index + 1
          if owner != (isLastColumn ? owners[next].seenFrom(columns: 1, rows: 0) : owners[next]) {
            across[index] = Self.crossing(margins[index], margins[next])
          }
        }
        if !isLastRow || wraps {
          let next = isLastRow ? column : index + columns
          if owner != (isLastRow ? owners[next].seenFrom(columns: 0, rows: 1) : owners[next]) {
            down[index] = Self.crossing(margins[index], margins[next])
          }
        }
      }
    }
    crossingsAcross = across
    crossingsDown = down
  }

  /// Where between two samples both shapes are equally far away, from how much closer each sample's own shape is.
  private static func crossing(_ first: Float, _ second: Float) -> Float {
    let sum = first + second
    return sum > 0 && sum < .infinity ? first / sum : 0.5
  }
}

private extension FitField.Owner {
  /// The same copy, counted from a tile this many columns and rows before this one.
  func seenFrom(columns: Int, rows: Int) -> Self {
    self == .none ? self : Self(placement: placement, column: column - columns, row: row - rows)
  }
}

extension FitField.Placement {
  var radius: CGFloat { shape.radius * max(abs(scaleX), abs(scaleY)) }

  /// A point with ink in the tile.
  var core: CGPoint {
    shape.core.applying(
      CGAffineTransform(translationX: center.x, y: center.y).rotated(by: rotation).scaledBy(x: scaleX, y: scaleY),
    )
  }
}

// MARK: - Tiles

extension FitField {
  /// The part of the open space a tile may use.
  struct Bounds {
    /// Points to stay away from the border with a neighbor. Negative values reach past it.
    var inset: CGFloat
    /// Points a tile may reach from its ink.
    var growth: CGFloat
    /// Repeats bands of this width, starting with an empty one.
    var band: CGFloat?
    /// Leaves only a line of this width along the edge. Neighbors draw half of it each where they meet.
    var line: CGFloat?
  }

  /// How far tiles reach to fill a share of the open space.
  func growth(filling amount: Double) -> CGFloat {
    guard amount < 0.9995 else { return .infinity }

    var remaining = Double(open.counts.reduce(0, +)) * amount
    for (index, count) in open.counts.enumerated() {
      if remaining <= Double(count) {
        let position = Double(index) + (count > 0 ? remaining / Double(count) : 0)
        return CGFloat(open.farthest) * CGFloat(position / Double(open.counts.count))
      }
      remaining -= Double(count)
    }
    return .infinity
  }

  /// Counts the open samples by their distance, from zero to the farthest one.
  private static func openSpace(in distances: [Float]) -> (counts: [Int], farthest: Float) {
    distances.withUnsafeBufferPointer { distances in
      var farthest: Float = 0
      for distance in distances where distance < .infinity { farthest = max(farthest, distance) }
      guard farthest > 0 else { return ([], 0) }

      var counts = [Int](repeating: 0, count: 2048)
      for distance in distances where distance > 0 && distance < .infinity {
        counts[min(2047, Int(distance / farthest * 2048))] += 1
      }
      return (counts, farthest)
    }
  }

  /// Outlines for every set of bounds, one per placement, measured from its center in the tile's directions.
  func outlines(_ bounds: [Bounds]) -> [[CGPath?]] {
    let border = distancesToBorder(within: max(0, bounds.map { $0.inset + ($0.line ?? 0) / 2 }.max() ?? 0))
    let count = placements.count
    var result = [CGPath?](repeating: nil, count: bounds.count * count)
    result.withUnsafeMutableBufferPointer { result in
      owners.withUnsafeBufferPointer { owners in
        distances.withUnsafeBufferPointer { distances in
          border.withUnsafeBufferPointer { border in
            nonisolated(unsafe) let result = result
            let samples = Samples(
              owners: owners.baseAddress!, distances: distances.baseAddress!, border: border.baseAddress!,
              columns: columns, rows: rows, wraps: wraps, origin: origin, step: step,
            )
            // Threads that share arrays wait for each other to count references, so each outline gets its own values.
            let jobs = zip(placements, territories).map { ($0.center, $1) }
            DispatchQueue.concurrentPerform(iterations: result.count) { index in
              let (center, territory) = jobs[index % count]
              guard let territory else { return }

              result[index] = samples.outline(
                of: index % count, around: center, in: territory, bounds: bounds[index / count],
              )
            }
          }
        }
      }
    }
    return bounds.indices.map { Array(result[$0 * count..<($0 + 1) * count]) }
  }

  /// Round dots on a fixed screen, so they stay where they are and only change size while shapes move.
  struct Dots {
    /// About how far dots in a row are apart.
    var spacing: CGFloat
    /// Dots begin at this distance from the ink and have their full size at `end`.
    var start: CGFloat, end: CGFloat
  }

  /// The dots closest to each placement, measured from its center. `size` is the whole tile before scaling.
  func dots(_ dots: Dots, size: CGSize, scale: CGFloat, origin corner: CGPoint) -> [CGPath?] {
    // Whole numbers of dots keep the seams, and multiples of four the mirror lines of symmetric patterns.
    func count(_ length: CGFloat, _ spacing: CGFloat) -> CGFloat { max(4, (length / spacing / 4).rounded() * 4) }
    let columns = count(size.width, max(2, dots.spacing))
    let rows = count(size.height, size.width / columns)
    let step = CGSize(width: size.width / columns * scale, height: size.height / rows * scale)
    let largest = min(step.width, step.height) * 0.31, air = largest * 0.3
    let start = dots.start * scale + air, end = max(start + largest, dots.end * scale)

    let paths = placements.map { _ in CGMutablePath() }
    let left = origin.x - self.step.width / 2, top = origin.y - self.step.height / 2
    let area = CGRect(
      x: left, y: top, width: CGFloat(self.columns) * self.step.width, height: CGFloat(self.rows) * self.step.height,
    )
    // Every other row moves over by half a step.
    let firstRow = Int(((area.minY - corner.y) / step.height * 2 - 0.001).rounded(.up))
    var row = firstRow
    while true {
      let y = corner.y + CGFloat(row) * step.height / 2
      guard y < area.maxY - 0.001 * step.height else { break }

      let shift = row.isMultiple(of: 2) ? 0 : 0.5
      var column = ((area.minX - corner.x) / step.width - shift - 0.001).rounded(.up)
      while true {
        let x = corner.x + (column + shift) * step.width
        guard x < area.maxX - 0.001 * step.width else { break }

        column += 1
        let point = CGPoint(x: x, y: y)
        let (distance, owner) = measure(at: point)
        guard owner != .none, distance > start else { continue }

        let radius = min(largest * pow((distance - start) / (end - start), 0.75), largest, distance - air)
        guard radius > largest * 0.22 else { continue }

        let center = placements[owner.placement].center
        paths[owner.placement].addEllipse(in: CGRect(
          x: x + CGFloat(owner.column) * area.width - center.x - radius,
          y: y + CGFloat(owner.row) * area.height - center.y - radius, width: radius * 2, height: radius * 2,
        ))
      }
      row += 1
    }
    return paths.map { $0.isEmpty ? nil : $0 }
  }

  /// The distance to the closest ink between samples, and whose it is.
  private func measure(at point: CGPoint) -> (distance: CGFloat, owner: Owner) {
    let x = (point.x - origin.x) / step.width, y = (point.y - origin.y) / step.height
    let column = Int(x.rounded(.down)), row = Int(y.rounded(.down))
    let across = x - CGFloat(column), down = y - CGFloat(row)
    func index(_ position: Int, _ count: Int) -> Int {
      wraps ? (position % count + count) % count : max(0, min(count - 1, position))
    }
    func distance(_ column: Int, _ row: Int) -> CGFloat {
      CGFloat(distances[index(row, rows) * columns + index(column, columns)])
    }
    let above = distance(column, row) * (1 - across) + distance(column + 1, row) * across
    let below = distance(column, row + 1) * (1 - across) + distance(column + 1, row + 1) * across
    // The closest sample may lie in the next tile, where the same shape goes by another name.
    let sampleColumn = Int(x.rounded()), sampleRow = Int(y.rounded())
    let owner = owners[index(sampleRow, rows) * columns + index(sampleColumn, columns)]
    let tileColumn = wraps ? Int((CGFloat(sampleColumn) / CGFloat(columns)).rounded(.down)) : 0
    let tileRow = wraps ? Int((CGFloat(sampleRow) / CGFloat(rows)).rounded(.down)) : 0
    return (above * (1 - down) + below * down, owner.seenFrom(columns: tileColumn, rows: tileRow))
  }

  /// Points to the closest border, exact up to `limit` and capped a little beyond it.
  private func distancesToBorder(within limit: CGFloat) -> [Float] {
    let width = Float(step.width), height = Float(step.height)
    let reach = Float(limit) + max(width, height) * 2.5

    // Crossings between rows lie on columns, so the closest one in each column settles them, and the other way around.
    let down = Self.squaredDistances(
      toCrossings: crossingsDown, columns: columns, rows: rows, step: (width, height), reach: reach, wraps: wraps,
    )
    let across = Self.squaredDistances(
      toCrossings: Self.transposed(crossingsAcross, columns: columns, rows: rows), columns: rows, rows: columns,
      step: (height, width), reach: reach, wraps: wraps,
    )
    return vForce.sqrt(vDSP.minimum(down, Self.transposed(across, columns: rows, rows: columns)))
  }

  /// Squared points to the closest crossing, up to `reach`. `crossings` lie between a sample and the one below it.
  ///
  /// Works on whole rows at a time, which is fast in debug builds too.
  private static func squaredDistances(
    toCrossings crossings: [Float], columns: Int, rows: Int, step: (Float, Float), reach: Float, wraps: Bool,
  ) -> [Float] {
    let far: Float = 1e6
    // How far each crossing is from the sample above and the one below it.
    let above = vDSP.clip(crossings, to: 0...far)
    var below = [Float](repeating: far, count: crossings.count)
    for (index, crossing) in crossings.enumerated() where crossing < .infinity { below[index] = 1 - crossing }

    var column = [Float](repeating: far, count: crossings.count)
    var result = [Float](repeating: reach * reach, count: crossings.count)
    column.withUnsafeMutableBufferPointer { column in
      result.withUnsafeMutableBufferPointer { result in
        above.withUnsafeBufferPointer { above in
          below.withUnsafeBufferPointer { below in
            nonisolated(unsafe) let column = column.baseAddress!, result = result.baseAddress!
            nonisolated(unsafe) let above = above.baseAddress!, below = below.baseAddress!
            inBands(of: columns) { band in
              let count = vDSP_Length(band.count)
              var one: Float = 1, scale = step.1 * step.1
              // Repeating columns go around twice, so crossings past the edge count.
              let turns = wraps ? 2 * rows : rows
              withUnsafeTemporaryAllocation(of: Float.self, capacity: band.count) { nearest in
                let nearest = nearest.baseAddress!
                nearest.initialize(repeating: far, count: band.count)
                for turn in 0..<turns {
                  let start = turn % rows * columns + band.lowerBound
                  vDSP_vmin(column + start, 1, nearest, 1, column + start, 1, count)
                  vDSP_vsadd(nearest, 1, &one, nearest, 1, count)
                  vDSP_vmin(nearest, 1, below + start, 1, nearest, 1, count)
                }
                nearest.update(repeating: far, count: band.count)
                for turn in 0..<turns {
                  let start = (rows - 1 - turn % rows) * columns + band.lowerBound
                  vDSP_vsadd(nearest, 1, &one, nearest, 1, count)
                  vDSP_vmin(nearest, 1, above + start, 1, nearest, 1, count)
                  vDSP_vmin(column + start, 1, nearest, 1, column + start, 1, count)
                }
              }
              for row in 0..<rows {
                let start = column + (row * columns + band.lowerBound)
                vDSP_vsq(start, 1, start, 1, count)
                vDSP_vsmul(start, 1, &scale, start, 1, count)
              }
            }

            let sideways = min(columns - 1, Int((reach / step.0).rounded(.up)))
            inBands(of: rows) { band in
              withUnsafeTemporaryAllocation(of: Float.self, capacity: columns) { moved in
                let moved = moved.baseAddress!
                for row in band {
                  let source = column + row * columns, target = result + row * columns
                  func add(_ first: Int, _ end: Int, shift: Int, offset: Int) {
                    var straight = Float(offset * offset) * step.0 * step.0
                    let count = vDSP_Length(end - first)
                    vDSP_vsadd(source + (first + shift), 1, &straight, moved, 1, count)
                    vDSP_vmin(target + first, 1, moved, 1, target + first, 1, count)
                  }
                  for offset in -sideways...sideways {
                    add(max(0, -offset), min(columns, columns - offset), shift: offset, offset: offset)
                    guard wraps, offset != 0 else { continue }

                    if offset < 0 {
                      add(0, -offset, shift: offset + columns, offset: offset)
                    } else {
                      add(columns - offset, columns, shift: offset - columns, offset: offset)
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
    return result
  }

  private static func transposed(_ values: [Float], columns: Int, rows: Int) -> [Float] {
    [Float](unsafeUninitializedCapacity: values.count) { result, count in
      vDSP_mtrans(values, 1, result.baseAddress!, 1, vDSP_Length(columns), vDSP_Length(rows))
      count = values.count
    }
  }

  private static func inBands(of rows: Int, _ body: @Sendable (Range<Int>) -> Void) {
    let bands = min(rows, 24)
    DispatchQueue.concurrentPerform(iterations: bands) { band in
      body(rows * band / bands..<rows * (band + 1) / bands)
    }
  }

  /// The samples around each placement that are closest to it, counted from the first tile.
  private static func territories(of owners: [Owner], columns: Int, rows: Int, count: Int) -> [Territory?] {
    var territories = [Territory?](repeating: nil, count: count)
    for row in 0..<rows {
      var column = 0
      while column < columns {
        let first = column, owner = owners[row * columns + column]
        repeat { column += 1 } while column < columns && owners[row * columns + column] == owner
        guard owner != .none else { continue }

        let left = first + owner.column * columns, right = column - 1 + owner.column * columns
        let y = row + owner.row * rows
        let known = territories[owner.placement]
        territories[owner.placement] = Territory(
          x: min(known?.x.lowerBound ?? left, left)...max(known?.x.upperBound ?? right, right),
          y: min(known?.y.lowerBound ?? y, y)...max(known?.y.upperBound ?? y, y),
        )
      }
    }
    return territories
  }
}

private extension FitField {
  /// What outlines are read from, as plain memory because every one reads thousands of samples.
  struct Samples: @unchecked Sendable {
    let owners: UnsafePointer<Owner>
    let distances: UnsafePointer<Float>
    let border: UnsafePointer<Float>
    let columns: Int
    let rows: Int
    let wraps: Bool
    let origin: CGPoint
    let step: CGSize

    /// Whether this copy is closest to a sample, counted from its own tile.
    private func owns(_ x: Int, _ y: Int, _ placement: Int) -> Bool {
      guard wraps || (0..<columns).contains(x) && (0..<rows).contains(y) else { return false }

      let tileColumn = Self.tile(x, columns), tileRow = Self.tile(y, rows)
      return owners[(y - tileRow * rows) * columns + x - tileColumn * columns]
        == Owner(placement: placement, column: tileColumn, row: tileRow)
    }

    private static func tile(_ position: Int, _ length: Int) -> Int {
      position >= 0 ? position / length : (position + 1) / length - 1
    }

    fileprivate func outline(of placement: Int, around center: CGPoint, in territory: Territory,
                             bounds: Bounds) -> CGPath? {
      let left = territory.x.lowerBound - 2, top = territory.y.lowerBound - 2
      let width = territory.x.count + 4, height = territory.y.count + 4
      let inset = Float(bounds.inset), growth = Float(min(bounds.growth, 1e6))
      let pixel = Float(max(step.width, step.height)), band = bounds.band.map { Float($0) } ?? 0

      // Positive inside the tile, with zero exactly on its edge.
      var values = [Float](repeating: -pixel, count: width * height)
      values.withUnsafeMutableBufferPointer { values in
        for row in 0..<height {
          let sampleY = top + row
          let tileRow = Self.tile(sampleY, rows)
          guard wraps || tileRow == 0 else { continue }

          // Every stretch of a row lies in one tile, where this copy goes by a single name.
          var column = 0
          while column < width {
            let tileColumn = Self.tile(left + column, columns)
            let end = min(width, (tileColumn + 1) * columns - left)
            defer { column = end }
            guard wraps || tileColumn == 0 else { continue }

            let owner = Owner(placement: placement, column: tileColumn, row: tileRow)
            let start = (sampleY - tileRow * rows) * columns + left - tileColumn * columns
            for column in column..<end {
              let sample = start + column, border = border[sample]
              let isOwned = owners[sample].code == owner.code
              if !isOwned {
                // Tiles that reach past their border only do so right next to their own samples.
                let x = left + column
                let reaches = inset < 0 && border < pixel * 1.5
                  && (owns(x - 1, sampleY, placement) || owns(x + 1, sampleY, placement)
                    || owns(x, sampleY - 1, placement) || owns(x, sampleY + 1, placement))
                guard reaches else {
                  values[row * width + column] = -border - max(0, inset)
                  continue
                }
              }
              let distance = distances[sample]
              var value = min((isOwned ? border : -border) - inset, growth - distance)
              if let line = bounds.line.map({ Float($0) }) {
                let edge = isOwned ? border : -border
                value = min(value, -min(edge - line / 2, growth - distance - line))
              }
              if band > 0 {
                // Rings are centered one and a half bands from the ink and then every two.
                let ring = max(0, ((distance / band - 1.5) / 2).rounded())
                value = min(value, band / 2 - abs(distance - band * (1.5 + 2 * ring)))
              }
              values[row * width + column] = value
            }
          }
        }
      }
      let corner = CGPoint(
        x: origin.x + CGFloat(left) * step.width - center.x, y: origin.y + CGFloat(top) * step.height - center.y,
      )
      return FitContour(values: values, columns: width, rows: height)
        .path(origin: corner, step: step, smallestArea: max(1, pow(max(0, bounds.inset), 2)))
    }
  }
}
