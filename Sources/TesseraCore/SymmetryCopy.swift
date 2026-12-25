// By Dennis Müller

import CoreGraphics

/// One copy of a motif in a symmetric layout.
///
/// Move one copy and ``carry(_:to:)`` tells where each of the others has to go for the layout to stay symmetric.
public struct SymmetryCopy: Hashable, Sendable {
  /// Equal for all copies of one motif, within one snapshot.
  public package(set) var set: Int
  /// Copies in a set that share this number have the same neighbors at the same distances, so what fits around one
  /// fits around all of them. Turned copies differ when a tile stretches its cells, and cells may hold other motifs.
  public let surroundings: Int
  package let operation: WallpaperOperation
  // How the operation turns and flips a direction, kept because a drag carries thousands of them per frame.
  private let xx, xy, yx, yy: CGFloat

  /// - Parameter stretch: See ``WallpaperSymmetry/stretch(of:)``.
  package init(set: Int, surroundings: Int, operation: WallpaperOperation, stretch: CGFloat = 1) {
    self.set = set
    self.surroundings = surroundings
    self.operation = operation
    let cosine = CGFloat(cos(operation.rotationRadians)), sine = CGFloat(sin(operation.rotationRadians))
    xx = operation.flipX ? -cosine : cosine
    yx = (operation.flipX ? -sine : sine) * stretch
    xy = (operation.flipY ? sine : -sine) / stretch
    yy = operation.flipY ? -cosine : cosine
  }

  /// Whether `other` is this copy's mirror image, so that turning one clockwise turns the other counterclockwise.
  public func isMirrored(from other: Self) -> Bool {
    (operation.flipX != operation.flipY) != (other.operation.flipX != other.operation.flipY)
  }

  /// Whether both copies face the same way. They move alike, so the distance between them never changes.
  public func isAligned(with other: Self) -> Bool {
    abs(xx - other.xx) < 1e-9 && abs(xy - other.xy) < 1e-9 && abs(yx - other.yx) < 1e-9 && abs(yy - other.yy) < 1e-9
  }

  /// Turns and mirrors a movement of this copy into the matching movement of `other`.
  public func carry(_ vector: CGVector, to other: Self) -> CGVector {
    // Undo this copy's turn and flip, then apply the other's. Shifts don't affect a direction.
    let side: CGFloat = xx * yy - xy * yx < 0 ? -1 : 1
    let x = side * (yy * vector.dx - xy * vector.dy), y = side * (xx * vector.dy - yx * vector.dx)
    return CGVector(dx: other.xx * x + other.xy * y, dy: other.yx * x + other.yy * y)
  }
}
