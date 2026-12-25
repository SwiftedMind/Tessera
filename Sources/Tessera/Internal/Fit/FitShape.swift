// By Dennis Müller

import Accelerate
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
      let edges = Self.edges(coverage, columns, rows)
      let nearest = DistanceTransform(edges.map { $0 == nil ? .infinity : 0 }, columns, rows).nearest
      let near = UnsafeMutablePointer<Float>.allocate(capacity: columns * rows)
      for row in 0..<rows {
        for column in 0..<columns {
          let index = row * columns + column
          // The closest sample on the edge isn't always the one with the closest edge, but a neighbor knows better.
          var shortest = Float.infinity
          for neighbor in [
            index, column > 0 ? index - 1 : index, column + 1 < columns ? index + 1 : index,
            row > 0 ? index - columns : index, row + 1 < rows ? index + columns : index,
          ] {
            guard let edge = edges[Int(nearest[neighbor])] else { continue }

            let offset = edge - SIMD2(Float(column), Float(row))
            shortest = min(shortest, (offset * offset).sum())
          }
          near.advanced(by: index)
            .initialize(to: coverage[index] >= 0.5 ? -shortest.squareRoot() : shortest.squareRoot())
        }
      }

      // A straight line from a far point to its closest ink leaves the grid through a sample with the same closest ink.
      var inks: Set<Int32> = []
      for column in 0..<columns {
        inks.insert(nearest[column])
        inks.insert(nearest[(rows - 1) * columns + column])
      }
      for row in 0..<rows {
        inks.insert(nearest[row * columns])
        inks.insert(nearest[(row + 1) * columns - 1])
      }
      let visible = inks.sorted().compactMap { edges[Int($0)] }
      let side = Reader.farSide
      let farStep = Float(max(columns, rows)) * 8 / Float(side - 1)
      let farOrigin = SIMD2(Float(columns), Float(rows)) / 2 - farStep * Float(side - 1) / 2
      let far = UnsafeMutablePointer<SIMD2<Float>>.allocate(capacity: side * side)
      // Every row and column of far points shares half of its distances.
      func squares(_ inks: [Float], from origin: Float) -> [[Float]] {
        (0..<side).map { vDSP.square(vDSP.add(-origin - farStep * Float($0), inks)) }
      }
      let across = squares(visible.map(\.x), from: farOrigin.x), down = squares(visible.map(\.y), from: farOrigin.y)
      var lengths = [Float](repeating: 0, count: visible.count)
      for row in 0..<side {
        for column in 0..<side {
          vDSP.add(across[column], down[row], result: &lengths)
          far.advanced(by: row * side + column).initialize(to: visible[Int(vDSP.indexOfMinimum(lengths).0)])
        }
      }
      reader = Reader(
        origin: SIMD2(Float(origin.x), Float(origin.y)), step: Float(step), columns: columns, rows: rows,
        near: near, farOrigin: farOrigin, farStep: farStep, far: far,
      )
    }

    /// Where the edge of the ink runs through each sample, in samples. A sample that is partly covered tells how far
    /// from its center the edge is, which makes distances much finer than the samples.
    private static func edges(_ coverage: [Float], _ columns: Int, _ rows: Int) -> [SIMD2<Float>?] {
      var edges = [SIMD2<Float>?](repeating: nil, count: coverage.count)
      for row in 1..<rows - 1 {
        for column in 1..<columns - 1 {
          let index = row * columns + column
          let ink = coverage[index]
          let left = coverage[index - 1], right = coverage[index + 1]
          let above = coverage[index - columns], below = coverage[index + columns]
          // Faint pixels farther out are the soft end of a shadow, not an edge.
          guard max(ink, left, right, above, below) >= 0.5, min(ink, left, right, above, below) < 0.5,
                ink > 0 else { continue }

          let corners = SIMD4(
            coverage[index - columns - 1], coverage[index - columns + 1],
            coverage[index + columns - 1], coverage[index + columns + 1],
          )
          let inward = SIMD2(
            (right - left) * 1.4142 + corners[1] + corners[3] - corners[0] - corners[2],
            (below - above) * 1.4142 + corners[2] + corners[3] - corners[0] - corners[1],
          )
          let length = (inward * inward).sum().squareRoot()
          let center = SIMD2(Float(column), Float(row))
          edges[index] = length > 0.01 ? center + inward / length * (0.5 - ink) : center
        }
      }
      return edges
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
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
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
    for index in stride(from: 3, to: pixels.count, by: 4) { strongest = max(strongest, pixels[index]) }
    guard strongest > 8 else { return nil }

    let margin = Int((CGFloat(max(width, height)) * 0.4).rounded(.up))
    let columns = width + margin * 2, rows = height + margin * 2
    var coverage = [Float](repeating: 0, count: columns * rows)
    for y in 0..<height {
      for x in 0..<width {
        coverage[(y + margin) * columns + x + margin] = Float(pixels[(y * width + x) * 4 + 3]) / Float(strongest)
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
      for column in 0..<columns where coverage[row * columns + column] >= 0.5 {
        let point = CGPoint(x: origin.x + CGFloat(column) * step, y: origin.y + CGFloat(row) * step)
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
    // Whatever the empty edge of the grid connects to is outside.
    var isOutside = [Bool](repeating: false, count: coverage.count)
    var open = [0]
    isOutside[0] = true
    while let index = open.popLast() {
      let column = index % columns
      for next in [
        column > 0 ? index - 1 : index, column + 1 < columns ? index + 1 : index, index - columns, index + columns,
      ] where coverage.indices.contains(next) && !isOutside[next] && coverage[next] < 0.5 {
        isOutside[next] = true
        open.append(next)
      }
    }
    // The ends of every row, in order, are all a hull needs.
    var filled = 0, ends: [(left: CGPoint, right: CGPoint)] = []
    for row in 0..<rows {
      let inside = (row * columns..<(row + 1) * columns).filter { !isOutside[$0] }
      guard let left = inside.first, let right = inside.last else { continue }

      filled += inside.count
      let y = CGFloat(row)
      ends.append((CGPoint(x: CGFloat(left % columns), y: y), CGPoint(x: CGFloat(right % columns + 1), y: y)))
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
    var groups: [Int: (red: Double, green: Double, blue: Double, count: Double)] = [:]
    for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] > 127 {
      let alpha = Double(pixels[index + 3])
      let red = Double(pixels[index]) / alpha, green = Double(pixels[index + 1]) / alpha
      let blue = Double(pixels[index + 2]) / alpha
      let key = Int(red * 15.99) << 8 | Int(green * 15.99) << 4 | Int(blue * 15.99)
      let group = groups[key] ?? (0, 0, 0, 0)
      groups[key] = (group.red + red, group.green + green, group.blue + blue, group.count + 1)
    }
    let total = groups.values.reduce(0) { $0 + $1.count }
    var shares: [Share] = []
    for (_, group) in groups.sorted(by: { ($0.value.count, $0.key) > ($1.value.count, $1.key) }) {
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
private struct DistanceTransform {
  let nearest: [Int32]

  /// `seeds` is zero for marked samples and infinite for the rest.
  init(_ seeds: [Float], _ columns: Int, _ rows: Int) {
    var values = seeds.map { min($0, 1e12) }
    var sources = [Int32](repeating: 0, count: seeds.count)
    for index in sources.indices { sources[index] = Int32(index) }
    let longest = max(columns, rows)
    var line = [Float](repeating: 0, count: longest), origins = [Int32](repeating: 0, count: longest)
    var hull = [Int](repeating: 0, count: longest), limits = [Float](repeating: 0, count: longest + 1)

    values.withUnsafeMutableBufferPointer { values in
      sources.withUnsafeMutableBufferPointer { sources in
        func sweep(count: Int, start: Int, stride: Int) {
          for index in 0..<count {
            line[index] = values[start + index * stride]
            origins[index] = sources[start + index * stride]
          }
          var top = 0
          hull[0] = 0
          limits[0] = -.infinity
          limits[1] = .infinity
          for index in 1..<count {
            var crossing: Float = 0
            while true {
              let other = hull[top]
              crossing = ((line[index] + Float(index * index)) - (line[other] + Float(other * other)))
                / Float(2 * (index - other))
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
          for index in 0..<count {
            while limits[top + 1] < Float(index) { top += 1 }
            let other = hull[top], offset = Float(index - other)
            values[start + index * stride] = offset * offset + line[other]
            sources[start + index * stride] = origins[other]
          }
        }
        for column in 0..<columns { sweep(count: rows, start: column, stride: columns) }
        for row in 0..<rows { sweep(count: columns, start: row * columns, stride: 1) }
      }
    }
    nearest = sources
  }
}
