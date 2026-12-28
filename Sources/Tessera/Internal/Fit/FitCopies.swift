// By Dennis Müller

import Accelerate
import CoreGraphics
import TesseraCore
import TesseraPlacementEngines

/// Every copy of a tile's shapes that can be the closest one somewhere, laid out for finding it quickly.
///
/// A field asks for hundreds of thousands of distances each time a shape moves, so this is plain memory and plain
/// numbers, which stays usable in debug builds too.
final class FitCopies: Sendable {
  /// Where a field keeps its samples.
  struct Target: @unchecked Sendable {
    let distances: UnsafeMutablePointer<Float>
    let owners: UnsafeMutablePointer<FitField.Owner>
    let margins: UnsafeMutablePointer<Float>
    let columns: Int
    let rows: Int
    let origin: CGPoint
    let step: CGSize
  }

  private struct Copy {
    var shape: FitShape.Reader
    var owner: FitField.Owner
    var x: Float, y: Float
    /// Turns an offset in the tile into one in the shape.
    var acrossX: Float, acrossY: Float, downX: Float, downY: Float
    var scale: Float
    /// The most its distance can change over one point.
    var slope: Float
    var handicap: Float
    var isClipped: Bool
    /// The part of the tile it is cut to.
    var left: Float, top: Float, right: Float, bottom: Float

    @inline(__always)
    func distance(_ pointX: Float, _ pointY: Float) -> Float {
      let offsetX = pointX - x, offsetY = pointY - y
      let distance = shape.distance(acrossX * offsetX + downX * offsetY, acrossY * offsetX + downY * offsetY)
        * scale + handicap
      guard isClipped else { return distance }

      return max(distance, clipDistance(pointX, pointY))
    }

    func clipDistance(_ pointX: Float, _ pointY: Float) -> Float {
      max(max(left - pointX, pointX - right), max(top - pointY, pointY - bottom))
    }
  }

  /// Samples along one side of a block, and of the cells in it.
  static let block = 32
  private static let cell = 8

  private nonisolated(unsafe) let copies: UnsafeMutableBufferPointer<Copy>
  private let shapes: [FitShape.Samples]
  private let opening: FitField.Owner
  // The same for every copy, to rule out most of them at once.
  private let x: [Float], y: [Float], coreX: [Float], coreY: [Float]
  private let radius: [Float], slope: [Float], rise: [Float], handicap: [Float]

  init(_ placements: [FitField.Placement], in size: CGSize, wraps: Bool) {
    var copies: [Copy] = [], cores: [CGPoint] = [], radius: [Float] = [], rise: [Float] = []
    copies.reserveCapacity(placements.count)
    // No point in a repeating tile is farther from a shape than half the tile's diagonal.
    let diagonal = hypot(size.width, size.height) / 2
    for (index, placement) in placements.enumerated() {
      let scaleX = abs(placement.scaleX), scaleY = abs(placement.scaleY)
      let cosine = cos(placement.rotation), sine = sin(placement.rotation)
      let scale = (scaleX * scaleY).squareRoot(), core = placement.core
      let reach = placement.radius + diagonal
      func tiles(_ center: CGFloat, _ length: CGFloat) -> ClosedRange<Int> {
        guard wraps else { return 0...0 }

        let first = max(-7, Int(((-reach - center) / length).rounded(.up)))
        return first...max(first, min(7, Int(((length + reach - center) / length).rounded(.down))))
      }
      for row in tiles(placement.center.y, size.height) {
        for column in tiles(placement.center.x, size.width) {
          let moveX = CGFloat(column) * size.width, moveY = CGFloat(row) * size.height
          let clip = placement.clip?.offsetBy(dx: moveX, dy: moveY) ?? .zero
          copies.append(Copy(
            shape: placement.shape.samples.reader, owner: .init(placement: index, column: -column, row: -row),
            x: Float(placement.center.x + moveX), y: Float(placement.center.y + moveY),
            acrossX: Float(cosine / placement.scaleX), acrossY: Float(-sine / placement.scaleY),
            downX: Float(sine / placement.scaleX), downY: Float(cosine / placement.scaleY),
            scale: Float(scale), slope: Float(scale / min(scaleX, scaleY)), handicap: Float(placement.handicap),
            isClipped: placement.clip != nil,
            left: Float(clip.minX), top: Float(clip.minY), right: Float(clip.maxX), bottom: Float(clip.maxY),
          ))
          cores.append(CGPoint(x: core.x + moveX, y: core.y + moveY))
          radius.append(Float(placement.radius))
          rise.append(Float(min(scaleX, scaleY) / scale))
        }
      }
    }
    self.copies = .allocate(capacity: copies.count)
    _ = self.copies.initialize(from: copies)
    shapes = placements.map(\.shape.samples)
    opening = .init(placement: placements.count, column: 0, row: 0)
    x = copies.map(\.x)
    y = copies.map(\.y)
    coreX = cores.map { Float($0.x) }
    coreY = cores.map { Float($0.y) }
    slope = copies.map(\.slope)
    handicap = copies.map(\.handicap)
    self.radius = radius
    self.rise = rise
  }

  deinit {
    copies.deinitialize()
    copies.deallocate()
  }

  /// The copies that can be closest within `reach` points of a middle.
  private func nearby(_ middleX: Float, _ middleY: Float, reach: Float) -> [Int] {
    let count = copies.count, length = vDSP_Length(copies.count)
    // Keep four vectors for the whole block. Every operation reuses its input or a single scratch row.
    return withUnsafeTemporaryAllocation(of: Float.self, capacity: 4 * count) { buffer in
      let least = buffer.baseAddress!, most = least + count, margin = most + count, work = margin + count
      func distances(_ x: [Float], _ y: [Float], into result: UnsafeMutablePointer<Float>) {
        var dx = -middleX, dy = -middleY, size = Int32(count)
        vDSP_vsadd(x, 1, &dx, result, 1, length)
        vDSP_vsq(result, 1, result, 1, length)
        vDSP_vsadd(y, 1, &dy, work, 1, length)
        vDSP_vsq(work, 1, work, 1, length)
        vDSP_vadd(result, 1, work, 1, result, 1, length)
        vvsqrtf(result, result, &size)
      }
      // The least and the most each distance can be, without looking at the shape.
      var reach = reach
      vDSP_vsmul(slope, 1, &reach, margin, 1, length)
      distances(x, y, into: least)
      vDSP_vsub(radius, 1, least, 1, least, 1, length)
      vDSP_vmul(least, 1, rise, 1, least, 1, length)
      vDSP_vadd(least, 1, handicap, 1, least, 1, length)
      vDSP_vsub(margin, 1, least, 1, least, 1, length)
      distances(coreX, coreY, into: most)
      vDSP_vmul(most, 1, slope, 1, most, 1, length)
      vDSP_vadd(most, 1, handicap, 1, most, 1, length)
      vDSP_vadd(most, 1, margin, 1, most, 1, length)

      var limit = Float.infinity, index = 0
      while index < count {
        if copies[index].isClipped {
          // Clipping can only increase the distance, so a clip already past the limit needs no ink lookup.
          if copies[index].clipDistance(middleX, middleY) + margin[index] < limit {
            limit = min(limit, copies[index].distance(middleX, middleY) + margin[index])
          }
        } else if most[index] < limit {
          limit = most[index]
        }
        index += 1
      }
      var result: [Int] = []
      index = 0
      while index < count {
        if least[index] <= limit { result.append(index) }
        index += 1
      }
      return result
    }
  }

  /// Fills in a block of samples with the closest copy, its distance, and how much closer it is than the next one.
  func fill(_ target: Target, left: Int, top: Int, opening: FitField.Opening?) {
    let block = Self.block, cell = Self.cell, columns = target.columns
    let stepX = Float(target.step.width), stepY = Float(target.step.height)
    let originX = Float(target.origin.x), originY = Float(target.origin.y)
    // One more sample on every side, so both shapes at a border are known on each side of it.
    let diagonal = (stepX * stepX + stepY * stepY).squareRoot()
    let cellReach = diagonal * (Float(cell) / 2 + 1)
    let nearby = nearby(
      originX + stepX * (Float(left) + Float(block - 1) / 2), originY + stepY * (Float(top) + Float(block - 1) / 2),
      reach: diagonal * (Float(block) / 2 + 1),
    )
    let right = min(columns, left + block), bottom = min(target.rows, top + block)
    withUnsafeTemporaryAllocation(of: Int.self, capacity: nearby.count) { candidates in
      withUnsafeTemporaryAllocation(of: Float.self, capacity: nearby.count) { values in
        var cellTop = top
        while cellTop < bottom {
          var cellLeft = left
          while cellLeft < right {
            let middleX = originX + stepX * (Float(cellLeft) + Float(cell - 1) / 2)
            let middleY = originY + stepY * (Float(cellTop) + Float(cell - 1) / 2)
            var limit = Float.infinity, count = 0, index = 0
            while index < nearby.count {
              let copy = nearby[index]
              let value = copies[copy].distance(middleX, middleY), most = value + copies[copy].slope * cellReach
              values[index] = value
              if most < limit { limit = most }
              index += 1
            }
            index = 0
            var least = Float.infinity
            while index < nearby.count {
              let copy = nearby[index]
              let value = values[index] - copies[copy].slope * cellReach
              if value <= limit {
                candidates[count] = copy
                count += 1
                if value < least { least = value }
              }
              index += 1
            }

            // How the opening compares here: out of reach, over the whole cell, or with its edge running through.
            var meetsOpening = false, isOpen = false
            if let opening {
              let value = Self.weighted(opening, middleX, middleY), reach = cellReach * Self.openingWeight * 1.3
              isOpen = value + reach < least
              meetsOpening = !isOpen && value - reach <= limit
            }

            let endColumn = min(right, cellLeft + cell), endRow = min(bottom, cellTop + cell)
            var row = cellTop
            while row < endRow {
              let pointY = originY + stepY * Float(row)
              var column = cellLeft, sample = row * columns + cellLeft
              while column < endColumn {
                if isOpen {
                  target.distances[sample] = -cellReach
                  target.owners[sample] = self.opening
                } else {
                  let pointX = originX + stepX * Float(column)
                  var closest = Float.infinity, second = Float.infinity, owner = FitField.Owner.none
                  index = 0
                  while index < count {
                    let copy = candidates[index]
                    let distance = copies[copy].distance(pointX, pointY)
                    if distance < closest {
                      second = closest
                      closest = distance
                      owner = copies[copy].owner
                    } else if distance < second {
                      second = distance
                    }
                    index += 1
                  }
                  if meetsOpening, let opening {
                    let distance = Self.weighted(opening, pointX, pointY)
                    if distance < closest {
                      second = closest
                      closest = distance
                      owner = self.opening
                    } else if distance < second {
                      second = distance
                    }
                  }
                  target.distances[sample] = closest
                  target.owners[sample] = owner
                  target.margins[sample] = second - closest
                }
                column += 1
                sample += 1
              }
              row += 1
            }
            cellLeft += cell
          }
          cellTop += cell
        }
      }
    }
  }

  /// How much more a point's distance to an opening counts than to a shape, which puts the border right at its edge.
  private static let openingWeight: Float = 40

  private static func weighted(_ opening: FitField.Opening, _ x: Float, _ y: Float) -> Float {
    Float(opening.distance(CGPoint(x: CGFloat(x), y: CGFloat(y)))) * openingWeight
  }
}
