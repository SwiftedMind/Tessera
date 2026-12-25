// By Dennis Müller

import CoreGraphics
import Foundation

/// One symmetry operation of a wallpaper group: flip, rotate in points, then shift by a fraction of the cell.
///
/// Tiling and Scatter both build their copies from these operations, so an option means the same in either layout.
package struct WallpaperOperation: Hashable, Sendable {
  package var shiftX: Double = 0
  package var shiftY: Double = 0
  package var rotationDegrees: Double = 0
  package var flipX = false
  package var flipY = false

  package var rotationRadians: Double {
    rotationDegrees * .pi / 180
  }

  /// Applies the operation to a point measured from the cell center.
  ///
  /// - Parameter stretch: See ``WallpaperSymmetry/stretch(of:)``.
  package func apply(to point: CGPoint, cellSize: CGSize, stretch: CGFloat = 1) -> CGPoint {
    let x = flipX ? -point.x : point.x
    let y = flipY ? -point.y : point.y
    let cosine = CGFloat(cos(rotationRadians)), sine = CGFloat(sin(rotationRadians))
    return CGPoint(
      x: x * cosine - y * sine / stretch + CGFloat(shiftX) * cellSize.width,
      y: x * sine * stretch + y * cosine + CGFloat(shiftY) * cellSize.height,
    )
  }

  /// Applies the operation to a motif's rotation. A single flip reverses the direction it turns.
  package func apply(toRotation radians: Double) -> Double {
    rotationRadians + (flipX != flipY ? -radians : radians)
  }

  package func shifted(_ x: Double, _ y: Double) -> Self {
    var copy = self
    copy.shiftX += x
    copy.shiftY += y
    return copy
  }
}

/// A motif copy inside one lattice cell, offset from the cell center in points.
package struct WallpaperCopy: Hashable, Sendable {
  package var offset: CGPoint
  package var operation: WallpaperOperation
}

package extension WallpaperSymmetry {
  /// Every operation of the group in one rectangular cell, starting with the identity.
  ///
  /// Three- and six-fold groups describe a honeycomb cell and include its centered second site. `cellSize` decides
  /// which way that honeycomb is turned, which matters for their mirrors.
  func operations(in cellSize: CGSize) -> [WallpaperOperation] {
    let identity = WallpaperOperation()
    let halfTurn = WallpaperOperation(rotationDegrees: 180)
    let flipX = WallpaperOperation(flipX: true)
    let flipY = WallpaperOperation(flipY: true)

    func turns(_ count: Int, mirroring mirror: WallpaperOperation? = nil) -> [WallpaperOperation] {
      (0..<count).flatMap { step in
        [identity, mirror].compactMap(\.self).map { operation in
          var turned = operation
          turned.rotationDegrees += Double(step) * 360 / Double(count)
          return turned
        }
      }
    }
    func centered(_ operations: [WallpaperOperation]) -> [WallpaperOperation] {
      operations + operations.map { $0.shifted(0.5, 0.5) }
    }

    return switch self {
    case .none: [identity]
    case .halfTurn: [identity, halfTurn]
    case .mirrorX: [identity, flipX]
    case .mirrorY: [identity, flipY]
    case .glideX: [identity, flipY.shifted(0.5, 0)]
    case .glideY: [identity, flipX.shifted(0, 0.5)]
    case .centeredMirror: centered([identity, flipX])
    case .mirrorXY: [identity, flipX, flipY, WallpaperOperation(flipX: true, flipY: true)]
    case .mirrorGlide: [identity, halfTurn, flipX.shifted(0.5, 0), flipY.shifted(0.5, 0)]
    case .doubleGlide: [identity, halfTurn, flipX.shifted(0.5, 0.5), flipY.shifted(0.5, 0.5)]
    case .centeredMirrorXY: centered([identity, flipX, flipY, WallpaperOperation(flipX: true, flipY: true)])
    case .pinwheel4: turns(4)
    case .kaleidoscope4: turns(4, mirroring: flipX)
    // Any quarter turn after this flip and shift is a mirror across a diagonal between the pinwheels.
    case .pinwheelMirror4: turns(4, mirroring: flipX.shifted(0.5, 0.5))
    case .triad3: centered(turns(3))
    case .triadMirror3: centered(turns(3, mirroring: cellSize.width > cellSize.height ? flipY : flipX))
    case .triadGlide3: centered(turns(3, mirroring: cellSize.width > cellSize.height ? flipX : flipY))
    case .hex6: centered(turns(6))
    case .hexKaleidoscope6: centered(turns(6, mirroring: flipX))
    }
  }

  /// How much taller the cell is than the proportions the group needs, or 1 when it has them.
  ///
  /// Turns only cover the tile evenly in a square or honeycomb cell. In any other, the circle a turn follows has to
  /// stretch along with the cell, or copies crowd in some places and leave others empty.
  func stretch(of cellSize: CGSize) -> CGFloat {
    guard let ratio = requiredCellAspectRatio, cellSize.width > 0, cellSize.height > 0 else { return 1 }

    let needed = cellSize.width > cellSize.height ? 1 / CGFloat(ratio) : CGFloat(ratio)
    let stretch = cellSize.height / cellSize.width / needed
    return abs(stretch - 1) < 0.0005 ? 1 : stretch
  }

  var usesHoneycomb: Bool {
    switch self {
    case .triad3, .triadMirror3, .triadGlide3, .hex6, .hexKaleidoscope6: true
    default: false
    }
  }

  /// Copies placed around one lattice site.
  ///
  /// - Parameters:
  ///   - spread: How far the first copy sits from the cell center, `0...0.5`.
  ///   - cellSize: Size of the lattice cell in points.
  ///   - hasCenteredSites: Whether the lattice already repeats at the middle of its cell. The group's own centered
  ///     copies are left out then, because they would land on the neighboring site.
  func copies(spread: Double, cellSize: CGSize, hasCenteredSites: Bool) -> [WallpaperCopy] {
    let start = startingPoint(spread: spread, cellSize: cellSize)
    let operations = operations(in: cellSize)
    let siteOperations = hasCenteredSites || usesHoneycomb
      ? operations.filter { operation in
        operation.shiftX != 0.5 || operation.shiftY != 0.5
          || operations.contains(operation.shifted(-0.5, -0.5)) == false
      }
      : operations
    return siteOperations.map { WallpaperCopy(offset: $0.apply(to: start, cellSize: cellSize), operation: $0) }
  }

  /// Position of the first copy, chosen so copies stay evenly spaced at the default spread.
  private func startingPoint(spread s: Double, cellSize: CGSize) -> CGPoint {
    func inCell(_ x: Double, _ y: Double) -> CGPoint {
      CGPoint(x: CGFloat(x) * cellSize.width, y: CGFloat(y) * cellSize.height)
    }
    let honeycombTurn: Double = usesHoneycomb && cellSize.width <= cellSize.height ? 90 : 0
    func around(_ radius: Double, degrees: Double) -> CGPoint {
      let length = CGFloat(radius) * min(cellSize.width, cellSize.height)
      let angle = (degrees + honeycombTurn) * .pi / 180
      return CGPoint(x: length * CGFloat(cos(angle)), y: length * CGFloat(sin(angle)))
    }

    return switch self {
    case .none: .zero
    case .halfTurn, .mirrorXY: inCell(-s, -s)
    case .mirrorX: inCell(-s, 0)
    case .mirrorY: inCell(0, -s)
    // The glide itself is always half a cell. Spread separates the two rows.
    case .glideX: inCell(-0.25, -s)
    case .glideY: inCell(-s, -0.25)
    case .centeredMirror: inCell(-s * 0.7, -0.25)
    // Measured from the mirror a quarter cell off center.
    case .mirrorGlide: inCell(0.25 - s, -s)
    case .doubleGlide: inCell(-s * 0.5, -s)
    case .centeredMirrorXY: inCell(-s * 0.65, -s * 0.65)
    case .pinwheel4, .triad3, .triadGlide3, .hex6: around(s, degrees: 0)
    case .pinwheelMirror4: around(s * 0.7, degrees: 0)
    case .kaleidoscope4: around(s, degrees: 22.5)
    case .triadMirror3: around(s, degrees: 25)
    case .hexKaleidoscope6: around(s, degrees: 15)
    }
  }
}

package extension LatticeGeometry {
  /// Whether the geometry repeats at the middle of its cell as well as at its corner.
  var hasCenteredSites: Bool {
    switch self {
    case .diamond, .hexagonal: true
    default: false
    }
  }
}
