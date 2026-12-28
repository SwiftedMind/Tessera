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
  private(set) var colors: [Share]
  /// How much of the plane the ink covers, in square points.
  let area: CGFloat
  /// From 0 for an outline full of points and deep notches, like a star's, to 1 for a round or smooth one.
  let calm: CGFloat

  /// Only the canvas holds its mask and artwork key after the shared measurement is evicted.
  private(set) var canvasMeasurement: CanvasMeasurement?

  var forPreview: Self {
    var copy = self
    copy.canvasMeasurement = nil
    return copy
  }

  struct Share: Sendable {
    var color: VectorGraphic.RGBA
    var amount: Double
  }
}

extension FitShape {
  /// Owns the memory a `Reader` reads.
  final class Samples: Sendable {
    let id = UUID()
    let reader: Reader

    /// `coverage` is how much of each sample has ink, from 0 to 1. Its outer `margin` is all empty.
    init(origin: CGPoint, step: CGFloat, columns: Int, rows: Int, coverage: [Float], margin: Int = 0) {
      let count = columns * rows
      let dtSources = UnsafeMutablePointer<Int32>.allocate(capacity: count)
      defer { dtSources.deallocate() }

      let near = UnsafeMutablePointer<Float>.allocate(capacity: count)
      let edges: [SIMD2<Float>] = coverage.withUnsafeBufferPointer { cov in
        guard let cov = cov.baseAddress else { return [] }

        var transform = DistanceTransform(columns: columns)
        let edges = Self.edges(cov, columns, rows, inset: max(1, margin), transform: &transform)
        transform.fill(dtSources, rows: rows)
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
      _ coverage: UnsafePointer<Float>, _ columns: Int, _ rows: Int, inset: Int,
      transform: inout DistanceTransform,
    ) -> [SIMD2<Float>] {
      var edges: [SIMD2<Float>] = []
      edges.reserveCapacity(max(64, (columns + rows) * 2))
      // Index the inner scans explicitly. In parallel Debug builds, range iterators spend more
      // time looking up tuple metadata than measuring the ink.
      for row in inset..<(rows - inset) {
        let rowStart = row * columns, fy = Float(row)
        var cursor = inset
        while cursor < columns - inset {
          let column = cursor
          cursor += 1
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

          let upperLeft = coverage[index - columns - 1], upperRight = coverage[index - columns + 1]
          let lowerLeft = coverage[index + columns - 1], lowerRight = coverage[index + columns + 1]
          let dx = (right - left) * 1.4142 + upperRight + lowerRight - upperLeft - lowerLeft
          let dy = (below - above) * 1.4142 + lowerLeft + lowerRight - upperLeft - upperRight
          let length = (dx * dx + dy * dy).squareRoot()
          transform.mark(column: column, row: row, edge: Int32(edges.count))
          if length > 0.01 {
            edges.append(SIMD2(Float(column) + dx / length * (0.5 - ink), fy + dy / length * (0.5 - ink)))
          } else {
            edges.append(SIMD2(Float(column), fy))
          }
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
        _ edge: Int32, _ point: SIMD2<Float>,
        _ edges: UnsafePointer<SIMD2<Float>>, _ shortest: inout Float,
      ) {
        guard edge >= 0 else { return }

        let ink = edges[Int(edge)]
        let dx = ink.x - point.x, dy = ink.y - point.y
        let squared = dx * dx + dy * dy
        if squared < shortest { shortest = squared }
      }
      for row in 0..<rows {
        let rowStart = row * columns, fy = Float(row)
        var column = 0
        while column < columns {
          let index = rowStart + column
          // The closest sample on the edge isn't always the one with the closest edge, but a neighbor knows better.
          var shortest = Float.infinity
          if let edges {
            let point = SIMD2(Float(column), fy), e0 = sources[index]
            consider(e0, point, edges, &shortest)
            if column > 0, sources[index - 1] != e0 {
              consider(sources[index - 1], point, edges, &shortest)
            }
            if column + 1 < columns, sources[index + 1] != e0 {
              consider(sources[index + 1], point, edges, &shortest)
            }
            if row > 0, sources[index - columns] != e0 {
              consider(sources[index - columns], point, edges, &shortest)
            }
            if row + 1 < rows, sources[index + columns] != e0 {
              consider(sources[index + columns], point, edges, &shortest)
            }
          }
          let distance = shortest.squareRoot()
          near.advanced(by: index).initialize(to: coverage[index] >= 0.5 ? -distance : distance)
          column += 1
        }
      }
    }

    /// Fill a square at once when the same edge wins throughout. Along a boundary, split it into four
    /// smaller squares until the remaining cells are cheaper to check directly.
    private static func fillFar(
      _ far: UnsafeMutablePointer<SIMD2<Float>>, side: Int, origin: SIMD2<Float>, step: Float, visible: [SIMD2<Float>],
    ) {
      let count = visible.count
      guard count > 0 else {
        far.initialize(repeating: .zero, count: side * side)
        return
      }

      // The grid spans eight shape widths. Cover rounding of both squared distances at a corner
      // and again at an interior sample. Keep close calls for the exact comparison below.
      let length = vDSP_Length(count)
      let span = step * Float(side)
      let error = span * span * (32 * Float.ulpOfOne)
      withUnsafeTemporaryAllocation(of: Float.self, capacity: count * (side * 2 + 2)) { storage in
        let across = storage.baseAddress!, down = across + side * count
        let x = down + side * count, y = x + count
        for index in visible.indices {
          x[index] = visible[index].x
          y[index] = visible[index].y
        }
        // Every point in a row or column shares half of its squared distances.
        for at in 0..<side {
          let dx = across + at * count, dy = down + at * count
          var offsetX = -origin.x - step * Float(at), offsetY = -origin.y - step * Float(at)
          vDSP_vsadd(x, 1, &offsetX, dx, 1, length)
          vDSP_vsq(dx, 1, dx, 1, length)
          vDSP_vsadd(y, 1, &offsetY, dy, 1, length)
          vDSP_vsq(dy, 1, dy, 1, length)
        }

        // Halve even squares down to the first odd size (96 → 3). Siblings reuse the same scratch space.
        let levels = side.trailingZeroBitCount + 1
        withUnsafeTemporaryAllocation(of: Int.self, capacity: count * levels) { scratch in
          let first = scratch.baseAddress!
          for index in 0..<count { first[index] = index }

          func fill(_ left: Int, _ top: Int, _ width: Int, _ candidates: UnsafeMutablePointer<Int>, _ remaining: Int) {
            /// The candidates stay in edge order, so the first still wins ties.
            @inline(__always)
            func nearest(_ dx: UnsafePointer<Float>, _ dy: UnsafePointer<Float>) -> Int {
              var winner = candidates[0]
              var best = dx[winner] + dy[winner]
              var index = 1
              while index < remaining {
                let edge = candidates[index], squared = dx[edge] + dy[edge]
                if squared < best {
                  winner = edge
                  best = squared
                }
                index += 1
              }
              return winner
            }

            let right = left + width, bottom = top + width
            if !width.isMultiple(of: 2) {
              var row = top
              while row < bottom {
                let dy = down + row * count
                let base = far + row * side
                var column = left
                while column < right {
                  let winner = nearest(across + column * count, dy)
                  (base + column).initialize(to: visible[winner])
                  column += 1
                }
                row += 1
              }
              return
            }

            let half = width / 2
            let winner = nearest(across + (left + half) * count, down + (top + half) * count)
            // The difference between squared distances is linear in x and y. Each edge has one
            // most favorable corner relative to the center winner. If it loses even there, it loses
            // everywhere in this square.
            let x0 = across + left * count, x1 = across + (right - 1) * count
            let y0 = down + top * count, y1 = down + (bottom - 1) * count
            let active = candidates + remaining
            var found = 0, index = 0
            while index < remaining {
              let edge = candidates[index]
              let dx = x[edge] < x[winner] ? x0 : x1
              let dy = y[edge] < y[winner] ? y0 : y1
              if dx[edge] + dy[edge] - (dx[winner] + dy[winner]) <= error {
                active[found] = edge
                found += 1
              }
              index += 1
            }
            if found == 1 {
              var row = top
              let point = visible[winner]
              while row < bottom {
                (far + row * side + left).initialize(repeating: point, count: width)
                row += 1
              }
              return
            }

            fill(left, top, half, active, found)
            fill(left + half, top, half, active, found)
            fill(left, top + half, half, active, found)
            fill(left + half, top + half, half, active, found)
          }
          fill(0, 0, side, first, count)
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
  static let pictureSide = resolution * 1.3

  var sampleBytes: Int {
    let reader = samples.reader
    return reader.columns * reader.rows * MemoryLayout<Float>.stride
      + Reader.farSide * Reader.farSide * MemoryLayout<SIMD2<Float>>.stride
  }

  private static let sRGBColorSpace = CGColorSpace(name: CGColorSpace.sRGB)

  init?(_ graphic: VectorGraphic) {
    let bounds = graphic.inkBounds()
    guard !bounds.isNull, bounds.width > 0 || bounds.height > 0 else { return nil }

    let step = max(bounds.width, bounds.height) / Self.resolution
    let area = bounds.insetBy(dx: -step * 2, dy: -step * 2)
    self.init(area: area, step: step) { context in graphic.draw(in: context) }
  }

  /// Measures a picture of a view `size` points large.
  init?(_ image: CGImage, size: CGSize, candidate: Candidate? = nil) {
    let area = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    self.init(area: area, step: size.width / CGFloat(image.width), candidate: candidate) { context in
      context.scaleBy(x: 1, y: -1)
      context.draw(image, in: area)
    }
  }

  /// A view builder can keep its identity while any of its pixels change. The exact alpha
  /// samples, dimensions and drawing rect determine every distance and outline measurement.
  fileprivate struct Silhouette: Hashable, Sendable {
    let area: CGRect
    let width: Int
    let height: Int
    let alpha: Data

    func hash(into hasher: inout Hasher) {
      hasher.combine(area.minX)
      hasher.combine(area.minY)
      hasher.combine(area.width)
      hasher.combine(area.height)
      hasher.combine(width)
      hasher.combine(height)
      // Most shapes start with the same transparent rows. Include the interior too.
      alpha.withUnsafeBytes { hasher.combine(bytes: $0) }
    }
  }

  private struct Measurement: Sendable {
    let mask: Silhouette
    let pixels: [UInt8]
    let shape: FitShape
  }

  /// A canvas can outlive the preview cache. Reuse its detached measurement by exact artwork key,
  /// or just its grid when the mask still matches after a color change.
  final class CanvasMeasurement: Sendable {
    fileprivate let mask: Silhouette
    let shape: FitShape
    let artwork: any Hashable & Sendable

    fileprivate init(_ shape: FitShape, mask: Silhouette, artwork: any Hashable & Sendable) {
      self.mask = mask
      self.shape = shape.forPreview
      self.artwork = artwork
    }

    /// Keep a link only on the returned canvas shape. The measurement itself owns a detached copy.
    func carriedForward(within budget: inout CanvasBudget) -> FitShape {
      var measured = shape
      if budget.reserve(bytes: mask.alpha.count) { measured.canvasMeasurement = self }
      return measured
    }
  }

  struct Candidate: Sendable {
    weak var canvas: CanvasMeasurement?
    var refresh: (any Hashable & Sendable)?
  }

  private static let measurements = GeometryCache<Silhouette, Measurement>(bytes: 16 * 1024 * 1024, count: 64)

  private static func dimensions(_ size: CGSize, step: CGFloat) -> (Int, Int) {
    (max(2, Int((size.width / step).rounded())), max(2, Int((size.height / step).rounded())))
  }

  /// A small or narrow picture needs less space than a square. Keep the same total
  /// number of alpha bytes as 128 full squares and limit the number of artwork keys.
  struct CanvasBudget {
    private static let side = Int(FitShape.pictureSide.rounded(.up))
    private var remainingBytes = 128 * side * side
    private var remainingKeys = 256

    mutating func reserve(_ image: CGImage, size: CGSize) -> Bool {
      let (width, height) = FitShape.dimensions(size, step: size.width / CGFloat(image.width))
      return reserve(bytes: width * height)
    }

    fileprivate mutating func reserve(bytes: Int) -> Bool {
      guard remainingKeys > 0, bytes <= remainingBytes else { return false }

      remainingBytes -= bytes
      remainingKeys -= 1
      return true
    }
  }

  /// Samples whatever `draw` paints into `area`, a rectangle around the shape's center.
  private init?(area: CGRect, step target: CGFloat, candidate: Candidate? = nil, draw: (CGContext) -> Void) {
    let (width, height) = Self.dimensions(area.size, step: target)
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
    var alpha = Data(count: width * height)
    let result = pixels.withUnsafeMutableBytes { source in
      alpha.withUnsafeMutableBytes { destination in
        let image = vImage_Buffer(
          data: source.baseAddress,
          height: UInt(height),
          width: UInt(width),
          rowBytes: 4 * width,
        )
        let plane = vImage_Buffer(
          data: destination.baseAddress,
          height: UInt(height),
          width: UInt(width),
          rowBytes: width,
        )
        return vImageExtractChannel_ARGB8888([image], [plane], 3, vImage_Flags(kvImageDoNotTile))
      }
    }
    guard result == kvImageNoError else { return nil }

    let key = Silhouette(area: area, width: width, height: height, alpha: alpha)
    let margin = Int((CGFloat(max(width, height)) * 0.4).rounded(.up))
    let columns = width + margin * 2, rows = height + margin * 2
    let refresh = candidate?.refresh
    let previous = Self.measurements[key]
    // Variants can have identical masks. Keep this variant's grid identity even if a different
    // measurement has since won the shared cache. The bounds and every alpha byte must still match.
    if let existing = candidate?.canvas, existing.shape.samples !== previous?.shape.samples, existing.mask == key {
      let inks: [Share] = if let previous, previous.pixels == pixels {
        previous.shape.colors
      } else {
        Self.mainColors(in: pixels)
      }
      self = existing.shape
      colors = inks
      if let refresh { canvasMeasurement = CanvasMeasurement(self, mask: existing.mask, artwork: refresh) }
      return
    }

    if let previous {
      self = previous.shape
      if previous.pixels == pixels {
        if let refresh { canvasMeasurement = CanvasMeasurement(self, mask: previous.mask, artwork: refresh) }
        return
      }
      colors = Self.mainColors(in: pixels)
    } else {
      // Faint artwork counts in full, but the soft end of a shadow or blur doesn't.
      let peak = alpha.withUnsafeBytes { Float($0.max() ?? 0) }
      guard peak > 8 else { return nil }

      let step = area.width / CGFloat(width)
      let origin = CGPoint(x: area.minX + (0.5 - CGFloat(margin)) * step,
                           y: area.minY + (0.5 - CGFloat(margin)) * step)
      var coverage = [Float](repeating: 0, count: columns * rows)
      var radius: CGFloat = 0, inked = 0
      var core = CGPoint.zero, closest = CGFloat.infinity
      alpha.withUnsafeBytes { bytes in
        coverage.withUnsafeMutableBufferPointer { cov in
          guard let mask = bytes.bindMemory(to: UInt8.self).baseAddress, let cov = cov.baseAddress else { return }

          for y in 0..<height {
            let row = (y + margin) * columns + margin
            let pointY = origin.y + CGFloat(y + margin) * step
            let pixels = mask + y * width
            var cursor = 0
            while cursor < width {
              let x = cursor
              cursor += 1
              guard pixels[x] > 0 else { continue }

              let value = Float(pixels[x]) / peak
              cov[row + x] = value
              guard value >= 0.5 else { continue }

              let point = CGPoint(x: origin.x + CGFloat(x + margin) * step, y: pointY)
              let reach = hypot(point.x, point.y)
              radius = max(radius, reach + step)
              inked += 1
              if reach < closest { (closest, core) = (reach, point) }
            }
          }
        }
      }
      guard columns > 4, rows > 4, closest < .infinity else { return nil }

      self.init(
        samples: Samples(origin: origin, step: step, columns: columns, rows: rows, coverage: coverage, margin: margin),
        radius: radius, core: core, colors: Self.mainColors(in: pixels),
        area: CGFloat(inked) * step * step,
        calm: min(1, max(0, (Self.solidity(coverage, columns, rows, margin) - 0.6) / 0.25)),
      )
    }

    let mask = previous?.mask ?? key
    Self.measurements.store(Measurement(mask: mask, pixels: pixels, shape: self), for: mask,
                            bytes: sampleBytes + alpha.count + pixels.count)
    if let refresh { canvasMeasurement = CanvasMeasurement(self, mask: mask, artwork: refresh) }
  }

  /// How much of the smallest shape without notches around the ink it fills. Holes count as filled.
  private static func solidity(_ coverage: [Float], _ columns: Int, _ rows: Int, _ margin: Int) -> CGFloat {
    // All the padding is empty. A single ring around the picture connects the whole outside.
    let inset = max(0, margin - 1)
    let width = columns - 2 * inset, height = rows - 2 * inset
    let first = inset * columns + inset
    let count = coverage.count
    let (filled, ends): (Int, [(left: CGPoint, right: CGPoint)]) = coverage.withUnsafeBufferPointer { cov in
      withUnsafeTemporaryAllocation(of: UInt8.self, capacity: count) { isOutside in
        withUnsafeTemporaryAllocation(of: Int32.self, capacity: width * height) { stack in
          guard let cov = cov.baseAddress, let outside = isOutside.baseAddress, let stack = stack.baseAddress else {
            return (0, [])
          }

          outside.initialize(repeating: 0, count: count)
          // Whatever the empty edge of the grid connects to is outside.
          outside[first] = 1
          stack[0] = Int32(first)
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
            if column > inset { visit(index - 1, &top) }
            if column + 1 < columns - inset { visit(index + 1, &top) }
            if index >= (inset + 1) * columns { visit(index - columns, &top) }
            if index + columns < (rows - inset) * columns { visit(index + columns, &top) }
          }
          // The ends of every row, in order, are all a hull needs.
          var filled = 0, ends: [(left: CGPoint, right: CGPoint)] = []
          for row in inset..<(rows - inset) {
            let rowStart = row * columns
            var left = -1, right = -1, rowFilled = 0
            var column = inset
            while column < columns - inset {
              if outside[rowStart + column] == 0 {
                if left < 0 { left = column }
                right = column
                rowFilled += 1
              }
              column += 1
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
        var cursor = 0
        while cursor < px.count {
          let index = cursor
          cursor += 4
          guard base[index + 3] > 127 else { continue }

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
    groups.sort { $0.count == $1.count ? $0.key > $1.key : $0.count > $1.count }
    var shares: [Share] = []
    var palette: [SIMD3<Double>] = []
    for group in groups {
      let color = VectorGraphic.RGBA(
        red: min(1, group.red / group.count), green: min(1, group.green / group.count),
        blue: min(1, group.blue / group.count),
      )
      if groups.count == 1 { return [Share(color: color, amount: 1)] }

      // Each candidate is compared with up to 24 fixed colors. Convert each to Oklab just once.
      let lab = color.oklab
      if let similar = palette.firstIndex(where: { VectorGraphic.RGBA.oklabDifference($0, lab) < 0.07 }) {
        shares[similar].amount += group.count / total
      } else if shares.count < 24 {
        palette.append(lab)
        shares.append(Share(color: color, amount: group.count / total))
      }
    }
    return shares.filter { $0.amount >= 0.04 }.sorted { $0.amount > $1.amount }
  }
}

/// Finds the closest marked sample to every sample (Felzenszwalb and Huttenlocher).
private struct DistanceTransform {
  private struct Mark {
    let row: Int32
    let edge: Int32
  }

  private struct Parabola {
    let column: Int
    let edge: Int32
    let height: Float
    let start: Float
  }

  private var marks: [[Mark]]

  init(columns: Int) { marks = Array(repeating: [], count: columns) }

  mutating func mark(column: Int, row: Int, edge: Int32) {
    marks[column].append(Mark(row: Int32(row), edge: edge))
  }

  /// Each column's marks are already in raster order. Cache the nearest until we pass
  /// the midpoint to the next mark. An exact tie stays with the first.
  func fill(_ sources: UnsafeMutablePointer<Int32>, rows: Int) {
    struct Active {
      let column: Int, next: Int, until: Int
      let nearest: Mark
    }
    func source(_ column: Int, _ index: Int) -> Active {
      let seeds = marks[column], next = index + 1
      let mark = seeds[index]
      let until = next < seeds.count ? (Int(mark.row) + Int(seeds[next].row)) / 2 : rows
      return Active(column: column, next: next, until: until, nearest: mark)
    }
    let columns = marks.count
    var active = marks.indices.compactMap { marks[$0].isEmpty ? nil : source($0, 0) }
    guard !active.isEmpty else {
      sources.initialize(repeating: -1, count: columns * rows)
      return
    }

    withUnsafeTemporaryAllocation(of: Parabola.self, capacity: active.count) { buffer in
      let hull = buffer.baseAddress!
      for row in 0..<rows {
        var count = 0
        var current = 0
        while current < active.count {
          var seed = active[current]
          let column = seed.column
          if row > seed.until {
            seed = source(column, seed.next)
            active[current] = seed
          }
          current += 1
          let mark = seed.nearest, delta = Float(row - Int(mark.row))
          let height = delta * delta + Float(column * column)
          // The lower envelope contains only the marks which are closest somewhere on this row.
          var crossing: Float = -.infinity
          while count > 0 {
            let previous = hull[count - 1]
            crossing = (height - previous.height) / Float(2 * (column - previous.column))
            if crossing > previous.start { break }
            count -= 1
          }
          hull[count] = Parabola(column: column, edge: mark.edge, height: height, start: crossing)
          count += 1
        }

        // A sample on a crossing keeps the earlier mark.
        var first = 0
        let target = sources + row * columns
        var index = 0
        while index < count {
          let end = index + 1 == count ? columns : min(columns, Int(hull[index + 1].start.rounded(.down)) + 1)
          if end > first {
            (target + first).initialize(repeating: hull[index].edge, count: end - first)
            first = end
          }
          index += 1
        }
      }
    }
  }
}
