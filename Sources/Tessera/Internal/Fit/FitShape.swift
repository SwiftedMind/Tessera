// By Dennis Müller

import CoreGraphics
import SwiftUI
import TesseraCore
import TesseraPlacementEngines

/// Where one shape has ink, as the distance to its edge from every point around it.
///
/// Measured once per shape and read for every copy, however it is placed, turned or scaled.
struct FitShape: Sendable {
  let samples: Samples
  /// Farthest ink from the shape's center.
  let radius: CGFloat
  /// Any point with ink, close to the middle.
  let core: CGPoint
  /// The shape's main colors and how much of its ink each covers, largest first.
  let colors: [Share]
  /// How much of the plane the ink covers, in square points.
  let area: CGFloat
  /// From 0 for an outline full of points and deep notches, like a star's, to 1 for a round or smooth one.
  let calm: CGFloat

  struct Share: Sendable {
    var color: VectorGraphic.RGBA
    var amount: Double
  }
}

extension FitShape {
  /// Owns the memory a `Reader` reads.
  final class Samples: Sendable {
    let reader: Reader

    /// `coverage` is how much of each sample has ink, from 0 to 1.
    init(origin: CGPoint, step: CGFloat, columns: Int, rows: Int, coverage: [Float]) {
      let count = columns * rows
      let dtValues = UnsafeMutablePointer<Float>.allocate(capacity: count)
      let dtSources = UnsafeMutablePointer<Int32>.allocate(capacity: count)
      defer {
        dtValues.deallocate()
        dtSources.deallocate()
      }
      dtValues.initialize(repeating: 1e12, count: count)
      dtSources.initialize(repeating: -1, count: count)

      let near = UnsafeMutablePointer<Float>.allocate(capacity: count)
      let edges: [SIMD2<Float>] = coverage.withUnsafeBufferPointer { cov in
        guard let cov = cov.baseAddress else { return [] }

        let edges = Self.edges(cov, columns, rows, dtValues: dtValues, dtSources: dtSources)
        DistanceTransform.run(values: dtValues, sources: dtSources, columns: columns, rows: rows)
        edges.withUnsafeBufferPointer { edges in
          Self.fillNear(near, coverage: cov, sources: dtSources, edges: edges.baseAddress, columns: columns, rows: rows)
        }
        return edges
      }

      // A straight line from a far point to its closest ink leaves the grid through a sample with the same closest ink.
      var visible: [SIMD2<Float>] = []
      if !edges.isEmpty {
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: edges.count) { seen in
          seen.initialize(repeating: 0)
          for column in 0..<columns {
            let top = Int(dtSources[column]), bottom = Int(dtSources[(rows - 1) * columns + column])
            if top >= 0 { seen[top] = 1 }
            if bottom >= 0 { seen[bottom] = 1 }
          }
          for row in 0..<rows {
            let left = Int(dtSources[row * columns]), right = Int(dtSources[(row + 1) * columns - 1])
            if left >= 0 { seen[left] = 1 }
            if right >= 0 { seen[right] = 1 }
          }
          for index in 0..<edges.count where seen[index] != 0 { visible.append(edges[index]) }
        }
      }
      let side = Reader.farSide
      let farStep = Float(max(columns, rows)) * 8 / Float(side - 1)
      let farOrigin = SIMD2(Float(columns), Float(rows)) / 2 - farStep * Float(side - 1) / 2
      let far = UnsafeMutablePointer<SIMD2<Float>>.allocate(capacity: side * side)
      Self.fillFar(far, side: side, origin: farOrigin, step: farStep, visible: visible)

      reader = Reader(
        origin: SIMD2(Float(origin.x), Float(origin.y)), step: Float(step), columns: columns, rows: rows,
        near: near, farOrigin: farOrigin, farStep: farStep, far: far,
      )
    }

    /// Where the edge of the ink runs through each sample, in samples. A sample that is partly covered tells how far
    /// from its center the edge is, which makes distances much finer than the samples.
    private static func edges(
      _ coverage: UnsafePointer<Float>, _ columns: Int, _ rows: Int,
      dtValues: UnsafeMutablePointer<Float>, dtSources: UnsafeMutablePointer<Int32>,
    ) -> [SIMD2<Float>] {
      var edges: [SIMD2<Float>] = []
      edges.reserveCapacity(max(64, (columns + rows) * 2))
      for row in 1..<(rows - 1) {
        let rowStart = row * columns, fy = Float(row)
        for column in 1..<(columns - 1) {
          let index = rowStart + column
          let ink = coverage[index]
          if ink <= 0 { continue }

          let left = coverage[index - 1], right = coverage[index + 1]
          let above = coverage[index - columns], below = coverage[index + columns]
          // Faint pixels farther out are the soft end of a shadow, not an edge.
          if ink >= 0.5 {
            if left >= 0.5, right >= 0.5, above >= 0.5, below >= 0.5 { continue }
          } else if left < 0.5, right < 0.5, above < 0.5, below < 0.5 {
            continue
          }

          let corners = SIMD4(
            coverage[index - columns - 1], coverage[index - columns + 1],
            coverage[index + columns - 1], coverage[index + columns + 1],
          )
          let inward = SIMD2(
            (right - left) * 1.4142 + corners[1] + corners[3] - corners[0] - corners[2],
            (below - above) * 1.4142 + corners[2] + corners[3] - corners[0] - corners[1],
          )
          let length = (inward * inward).sum().squareRoot()
          let center = SIMD2(Float(column), fy)
          dtValues[index] = 0
          dtSources[index] = Int32(edges.count)
          edges.append(length > 0.01 ? center + inward / length * (0.5 - ink) : center)
        }
      }
      return edges
    }

    private static func fillNear(
      _ near: UnsafeMutablePointer<Float>, coverage: UnsafePointer<Float>, sources: UnsafePointer<Int32>,
      edges: UnsafePointer<SIMD2<Float>>?, columns: Int, rows: Int,
    ) {
      @inline(__always)
      func consider(
        _ edge: Int32, _ skip: Int32, _ point: SIMD2<Float>,
        _ edges: UnsafePointer<SIMD2<Float>>, _ shortest: inout Float,
      ) {
        guard edge != skip, edge >= 0 else { return }

        let offset = edges[Int(edge)] - point
        shortest = min(shortest, (offset * offset).sum())
      }
      for row in 0..<rows {
        let rowStart = row * columns, fy = Float(row)
        for column in 0..<columns {
          let index = rowStart + column
          // The closest sample on the edge isn't always the one with the closest edge, but a neighbor knows better.
          var shortest = Float.infinity
          if let edges {
            let point = SIMD2(Float(column), fy), e0 = sources[index]
            consider(e0, -1, point, edges, &shortest)
            if column > 0 { consider(sources[index - 1], e0, point, edges, &shortest) }
            if column + 1 < columns { consider(sources[index + 1], e0, point, edges, &shortest) }
            if row > 0 { consider(sources[index - columns], e0, point, edges, &shortest) }
            if row + 1 < rows { consider(sources[index + columns], e0, point, edges, &shortest) }
          }
          let distance = shortest.squareRoot()
          near.advanced(by: index).initialize(to: coverage[index] >= 0.5 ? -distance : distance)
        }
      }
    }

    /// Every row and column of far points shares half of its squared distances.
    private static func fillFar(
      _ far: UnsafeMutablePointer<SIMD2<Float>>, side: Int, origin: SIMD2<Float>, step: Float, visible: [SIMD2<Float>],
    ) {
      let count = visible.count
      guard count > 0 else {
        far.initialize(repeating: .zero, count: side * side)
        return
      }

      let chunks = (count + 7) / 8, stride = chunks * 8
      withUnsafeTemporaryAllocation(of: SIMD8<Float>.self, capacity: side * chunks * 2) { scratch in
        visible.withUnsafeBufferPointer { visible in
          guard let vecBase = scratch.baseAddress, let visible = visible.baseAddress else { return }

          let acrossVec = vecBase, downVec = vecBase + side * chunks
          vecBase.withMemoryRebound(to: Float.self, capacity: side * stride * 2) { floats in
            let across = floats, down = floats + side * stride
            for i in 0..<side {
              let xOff = -origin.x - step * Float(i), yOff = -origin.y - step * Float(i), row = i * stride
              for k in 0..<count {
                let dx = visible[k].x + xOff, dy = visible[k].y + yOff
                across[row + k] = dx * dx
                down[row + k] = dy * dy
              }
              for k in count..<stride {
                across[row + k] = .infinity
                down[row + k] = .infinity
              }
            }
          }
          let laneOffset = SIMD8<Int32>(0, 1, 2, 3, 4, 5, 6, 7), laneStep = SIMD8<Int32>(repeating: 8)
          for row in 0..<side {
            let downRow = downVec + row * chunks, farRow = far.advanced(by: row * side)
            for column in 0..<side {
              let acrossCol = acrossVec + column * chunks
              var best = SIMD8<Float>(repeating: .infinity), bestIndex = SIMD8<Int32>(repeating: 0)
              var indices = laneOffset
              for chunk in 0..<chunks {
                let sum = acrossCol[chunk] + downRow[chunk]
                let closer = sum .< best
                best.replace(with: sum, where: closer)
                bestIndex.replace(with: indices, where: closer)
                indices &+= laneStep
              }
              var chosen = best[0], chosenIndex = bestIndex[0]
              for lane in 1..<8 {
                let value = best[lane], index = bestIndex[lane]
                if value < chosen || (value == chosen && index < chosenIndex) {
                  chosen = value
                  chosenIndex = index
                }
              }
              farRow.advanced(by: column).initialize(to: visible[Int(chosenIndex)])
            }
          }
        }
      }
    }

    deinit {
      reader.near.deallocate()
      reader.far.deallocate()
    }
  }

  /// Signed distances on a fine grid around the shape, and the closest ink on a coarse one far beyond it.
  ///
  /// Plain memory, because every tile reads millions of samples. Valid while its `Samples` are.
  struct Reader: @unchecked Sendable {
    fileprivate static let farSide = 96

    /// Center of the first sample, in shape points from the shape's center.
    fileprivate let origin: SIMD2<Float>
    /// Shape points between samples.
    fileprivate let step: Float
    fileprivate let columns: Int
    fileprivate let rows: Int
    fileprivate let near: UnsafePointer<Float>
    fileprivate let farOrigin: SIMD2<Float>
    fileprivate let farStep: Float
    fileprivate let far: UnsafePointer<SIMD2<Float>>

    /// Signed distance in shape points at a position measured from the shape's center.
    @inline(__always)
    func distance(_ x: Float, _ y: Float) -> Float {
      let placeX = (x - origin.x) / step, placeY = (y - origin.y) / step
      if placeX >= 0, placeY >= 0, placeX < Float(columns - 1), placeY < Float(rows - 1) {
        let left = Int(placeX), top = Int(placeY)
        let u = placeX - Float(left), v = placeY - Float(top)
        let corner = near + (top * columns + left)
        return ((corner[0] * (1 - u) + corner[1] * u) * (1 - v)
          + (corner[columns] * (1 - u) + corner[columns + 1] * u) * v) * step
      }

      // Points beyond the coarse grid look along the line to its middle, where the closest ink barely changes.
      let middle = Float(Self.farSide - 1) / 2, last = Self.farSide - 2
      var cellX = (placeX - farOrigin.x) / farStep - middle, cellY = (placeY - farOrigin.y) / farStep - middle
      let reach = max(abs(cellX), abs(cellY))
      if reach > middle {
        cellX *= middle / reach
        cellY *= middle / reach
      }
      let left = max(0, min(last, Int(cellX + middle))), top = max(0, min(last, Int(cellY + middle)))
      let corner = far + (top * Self.farSide + left)
      func square(_ ink: SIMD2<Float>) -> Float {
        let offsetX = ink.x - placeX, offsetY = ink.y - placeY
        return offsetX * offsetX + offsetY * offsetY
      }
      return min(
        min(square(corner[0]), square(corner[1])),
        min(square(corner[Self.farSide]), square(corner[Self.farSide + 1])),
      ).squareRoot() * step
    }
  }
}

extension FitShape {
  /// Shapes are measured with about this many samples along their longer side.
  static let resolution: CGFloat = 112
  private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)

  init?(_ graphic: VectorGraphic) {
    let bounds = graphic.inkBounds()
    guard !bounds.isNull, bounds.width > 0 || bounds.height > 0 else { return nil }

    let step = max(bounds.width, bounds.height) / Self.resolution
    let area = bounds.insetBy(dx: -step * 2, dy: -step * 2)
    self.init(area: area, step: step) { context in graphic.draw(in: context) }
  }

  /// Measures a picture of a view `size` points large.
  init?(_ image: CGImage, size: CGSize) {
    let area = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    self.init(area: area, step: size.width / CGFloat(image.width)) { context in
      context.scaleBy(x: 1, y: -1)
      context.draw(image, in: area)
    }
  }

  /// Samples whatever `draw` paints into `area`, a rectangle around the shape's center.
  private init?(area: CGRect, step target: CGFloat, draw: (CGContext) -> Void) {
    let width = max(2, Int((area.width / target).rounded())), height = max(2, Int((area.height / target).rounded()))
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    pixels.withUnsafeMutableBytes { buffer in
      guard let space = Self.sRGBColorSpace,
            let context = CGContext(
              data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ) else { return }

      context.translateBy(x: 0, y: CGFloat(height))
      context.scaleBy(x: CGFloat(width) / area.width, y: -CGFloat(height) / area.height)
      context.translateBy(x: -area.minX, y: -area.minY)
      draw(context)
    }
    // Faint artwork counts in full, but the soft end of a shadow or blur doesn't.
    var strongest: UInt8 = 0
    for index in stride(from: 3, to: pixels.count, by: 4) where pixels[index] > strongest { strongest = pixels[index] }
    guard strongest > 8 else { return nil }

    let margin = Int((CGFloat(max(width, height)) * 0.4).rounded(.up))
    let columns = width + margin * 2, rows = height + margin * 2
    var coverage = [Float](repeating: 0, count: columns * rows)
    let peak = Float(strongest)
    pixels.withUnsafeBufferPointer { px in
      coverage.withUnsafeMutableBufferPointer { cov in
        guard let px = px.baseAddress, let cov = cov.baseAddress else { return }

        for y in 0..<height {
          let covRow = (y + margin) * columns + margin, pxRow = y * width * 4
          for x in 0..<width where px[pxRow + x * 4 + 3] > 0 {
            cov[covRow + x] = Float(px[pxRow + x * 4 + 3]) / peak
          }
        }
      }
    }

    let step = area.width / CGFloat(width)
    self.init(
      coverage: coverage, columns: columns, rows: rows, step: step,
      origin: CGPoint(x: area.minX + (0.5 - CGFloat(margin)) * step, y: area.minY + (0.5 - CGFloat(margin)) * step),
      colors: Self.mainColors(in: pixels),
    )
  }

  private init?(coverage: [Float], columns: Int, rows: Int, step: CGFloat, origin: CGPoint, colors: [Share]) {
    guard columns > 4, rows > 4, coverage.contains(where: { $0 >= 0.5 }) else { return nil }

    samples = Samples(origin: origin, step: step, columns: columns, rows: rows, coverage: coverage)

    var radius: CGFloat = 0, inked = 0
    var core = CGPoint.zero, closest = CGFloat.infinity
    for row in 0..<rows {
      let rowStart = row * columns, pointY = origin.y + CGFloat(row) * step
      for column in 0..<columns where coverage[rowStart + column] >= 0.5 {
        let point = CGPoint(x: origin.x + CGFloat(column) * step, y: pointY)
        let reach = hypot(point.x, point.y)
        radius = max(radius, reach + step)
        inked += 1
        if reach < closest { (closest, core) = (reach, point) }
      }
    }
    guard closest < .infinity else { return nil }

    self.radius = radius
    self.core = core
    self.colors = colors
    area = CGFloat(inked) * step * step
    calm = min(1, max(0, (Self.solidity(coverage, columns, rows) - 0.6) / 0.25))
  }

  /// How much of the smallest shape without notches around the ink it fills. Holes count as filled.
  private static func solidity(_ coverage: [Float], _ columns: Int, _ rows: Int) -> CGFloat {
    let count = coverage.count
    let (filled, ends): (Int, [(left: CGPoint, right: CGPoint)]) = coverage.withUnsafeBufferPointer { cov in
      withUnsafeTemporaryAllocation(of: UInt8.self, capacity: count) { isOutside in
        withUnsafeTemporaryAllocation(of: Int32.self, capacity: count) { stack in
          guard let cov = cov.baseAddress, let outside = isOutside.baseAddress, let stack = stack.baseAddress else {
            return (0, [])
          }

          outside.initialize(repeating: 0, count: count)
          // Whatever the empty edge of the grid connects to is outside.
          outside[0] = 1
          stack[0] = 0
          var top = 1
          @inline(__always)
          func visit(_ next: Int, _ top: inout Int) {
            guard outside[next] == 0, cov[next] < 0.5 else { return }

            outside[next] = 1
            stack[top] = Int32(next)
            top += 1
          }
          while top > 0 {
            top -= 1
            let index = Int(stack[top]), column = index % columns
            if column > 0 { visit(index - 1, &top) }
            if column + 1 < columns { visit(index + 1, &top) }
            if index >= columns { visit(index - columns, &top) }
            if index + columns < count { visit(index + columns, &top) }
          }
          // The ends of every row, in order, are all a hull needs.
          var filled = 0, ends: [(left: CGPoint, right: CGPoint)] = []
          for row in 0..<rows {
            let rowStart = row * columns
            var left = -1, right = -1, rowFilled = 0
            for column in 0..<columns where outside[rowStart + column] == 0 {
              if left < 0 { left = column }
              right = column
              rowFilled += 1
            }
            guard rowFilled > 0 else { continue }

            filled += rowFilled
            let y = CGFloat(row)
            ends.append((CGPoint(x: CGFloat(left), y: y), CGPoint(x: CGFloat(right + 1), y: y)))
          }
          return (filled, ends)
        }
      }
    }
    func side(_ points: [CGPoint], _ sign: CGFloat) -> [CGPoint] {
      points.reduce(into: []) { hull, point in
        while hull.count > 1 {
          let last = hull[hull.count - 1], before = hull[hull.count - 2]
          let turn = (last.x - before.x) * (point.y - before.y) - (last.y - before.y) * (point.x - before.x)
          guard turn * sign <= 0 else { break }

          hull.removeLast()
        }
        hull.append(point)
      }
    }
    let hull = side(ends.map(\.right), 1) + side(ends.map(\.left), -1).reversed()
    guard hull.count > 2 else { return 1 }

    let area = zip(hull, hull.dropFirst() + hull.prefix(1)).reduce(0) { $0 + $1.0.x * $1.1.y - $1.1.x * $1.0.y } / 2
    return CGFloat(filled) / max(abs(area), 1)
  }

  /// Groups similar pixels and keeps the colors people would name.
  private static func mainColors(in pixels: [UInt8]) -> [Share] {
    typealias Group = (key: Int, red: Double, green: Double, blue: Double, count: Double)
    var (groups, total): ([Group], Double) = pixels.withUnsafeBufferPointer { px in
      withUnsafeTemporaryAllocation(of: Int32.self, capacity: 4096) { table in
        guard let base = px.baseAddress, let table = table.baseAddress else { return ([], 0) }

        table.initialize(repeating: -1, count: 4096)
        var groups: [Group] = [], overflow: [Int: Int] = [:], total = 0.0
        groups.reserveCapacity(64)
        for index in stride(from: 0, to: px.count, by: 4) where base[index + 3] > 127 {
          let alpha = Double(base[index + 3])
          let red = Double(base[index]) / alpha, green = Double(base[index + 1]) / alpha
          let blue = Double(base[index + 2]) / alpha
          let key = Int(red * 15.99) << 8 | Int(green * 15.99) << 4 | Int(blue * 15.99)
          let slot: Int
          if key >= 0, key < 4096 {
            if table[key] < 0 {
              table[key] = Int32(groups.count)
              groups.append((key, 0, 0, 0, 0))
            }
            slot = Int(table[key])
          } else if let existing = overflow[key] {
            slot = existing
          } else {
            slot = groups.count
            overflow[key] = slot
            groups.append((key, 0, 0, 0, 0))
          }
          var group = groups[slot]
          group.red += red
          group.green += green
          group.blue += blue
          group.count += 1
          groups[slot] = group
          total += 1
        }
        return (groups, total)
      }
    }
    groups.sort { ($0.count, $0.key) > ($1.count, $1.key) }
    var shares: [Share] = []
    for group in groups {
      let color = VectorGraphic.RGBA(
        red: min(1, group.red / group.count), green: min(1, group.green / group.count),
        blue: min(1, group.blue / group.count),
      )
      if let similar = shares.firstIndex(where: { $0.color.difference(to: color) < 0.07 }) {
        shares[similar].amount += group.count / total
      } else if shares.count < 24 {
        shares.append(Share(color: color, amount: group.count / total))
      }
    }
    return shares.filter { $0.amount >= 0.04 }.sorted { $0.amount > $1.amount }
  }
}

/// Finds the closest marked sample to every sample (Felzenszwalb and Huttenlocher).
private enum DistanceTransform {
  static func run(values: UnsafeMutablePointer<Float>, sources: UnsafeMutablePointer<Int32>, columns: Int, rows: Int) {
    let longest = max(columns, rows)
    withUnsafeTemporaryAllocation(of: Float.self, capacity: longest * 3 + 1) { floats in
      withUnsafeTemporaryAllocation(of: Int32.self, capacity: longest) { origins in
        withUnsafeTemporaryAllocation(of: Int.self, capacity: longest) { hull in
          guard let line = floats.baseAddress, let origins = origins.baseAddress, let hull = hull.baseAddress else {
            return
          }

          let shifted = line + longest, limits = line + longest * 2
          for column in 0..<columns {
            sweep(
              values: values, sources: sources, count: rows, start: column, stride: columns,
              line: line, shifted: shifted, origins: origins, hull: hull, limits: limits,
            )
          }
          for row in 0..<rows {
            sweep(
              values: values, sources: sources, count: columns, start: row * columns, stride: 1,
              line: line, shifted: shifted, origins: origins, hull: hull, limits: limits,
            )
          }
        }
      }
    }
  }

  private static func sweep(
    values: UnsafeMutablePointer<Float>, sources: UnsafeMutablePointer<Int32>,
    count: Int, start: Int, stride: Int,
    line: UnsafeMutablePointer<Float>, shifted: UnsafeMutablePointer<Float>,
    origins: UnsafeMutablePointer<Int32>, hull: UnsafeMutablePointer<Int>, limits: UnsafeMutablePointer<Float>,
  ) {
    var offset = start, hasSeed = false
    for index in 0..<count {
      let value = values[offset]
      if value < 1e12 { hasSeed = true }
      line[index] = value
      shifted[index] = value + Float(index * index)
      origins[index] = sources[offset]
      offset += stride
    }
    guard hasSeed else { return }

    var top = 0
    hull[0] = 0
    limits[0] = -.infinity
    limits[1] = .infinity
    for index in 1..<count {
      let current = shifted[index]
      var crossing: Float = 0
      while true {
        let other = hull[top]
        crossing = (current - shifted[other]) / Float(2 * (index - other))
        if crossing <= limits[top], top > 0 { top -= 1 } else { break }
      }
      if crossing <= limits[top] { hull[top] = index } else {
        top += 1
        hull[top] = index
        limits[top] = crossing
      }
      limits[top + 1] = .infinity
    }
    top = 0
    offset = start
    for index in 0..<count {
      let floatIndex = Float(index)
      while limits[top + 1] < floatIndex { top += 1 }
      let other = hull[top], delta = Float(index - other)
      values[offset] = delta * delta + line[other]
      sources[offset] = origins[other]
      offset += stride
    }
  }
}
