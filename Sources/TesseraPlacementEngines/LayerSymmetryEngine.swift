// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore

/// The symmetric copies of a motif across a whole tile.
///
/// Copies always wrap, so the set stays symmetric across the tile edge even on a finite canvas.
package struct LayerSymmetryOrbit: Sendable {
  package struct Copy {
    package var position: CGPoint
    package var operation: WallpaperOperation
    /// See ``SymmetryCopy/surroundings``.
    package var surroundings: Int
  }

  package let tileSize: CGSize
  package let cellSize: CGSize
  /// Copies of one motif in the tile, the motif itself included.
  package let count: Int
  /// Largest distance any point of the cell keeps from the edge of its symmetric region.
  package let maximumClearance: CGFloat

  private let columns: Int
  private let rows: Int
  private let operations: [WallpaperOperation]
  package let stretch: CGFloat
  /// When the cell has the proportions the group needs, one copy that fits proves all of them fit.
  private var isExact: Bool { stretch == 1 }

  package init?(symmetry: LayerSymmetry, tileSize: CGSize) {
    guard symmetry.isEnabled, tileSize.width > 0, tileSize.height > 0 else { return nil }

    self.tileSize = tileSize
    columns = max(1, symmetry.columns)
    rows = max(1, symmetry.rows)
    let cell = CGSize(width: tileSize.width / CGFloat(columns), height: tileSize.height / CGFloat(rows))
    cellSize = cell
    operations = symmetry.group.operations(in: cell)
    count = operations.count * columns * rows
    stretch = symmetry.group.stretch(of: cell)

    let samples = 24
    var largest: CGFloat = 0
    for row in 0..<samples {
      for column in 0..<samples {
        let point = CGPoint(
          x: ((CGFloat(column) + 0.5) / CGFloat(samples) - 0.5) * cell.width,
          y: ((CGFloat(row) + 0.5) / CGFloat(samples) - 0.5) * cell.height,
        )
        largest = max(
          largest,
          Self.clearance(fromCenter: point, operations: operations, stretch: stretch, cellSize: cell),
        )
      }
    }
    maximumClearance = largest
  }

  /// Copies that need their own collision check. The first is the motif itself.
  package var copiesToCheck: Int {
    isExact ? 1 : operations.count
  }

  /// All copies of a motif at `position`, starting with the motif itself and then the rest of its cell.
  package func copies(of position: CGPoint) -> [Copy] {
    let column = Int((position.x / cellSize.width).rounded(.down)),
        row = Int((position.y / cellSize.height).rounded(.down))
    let local = CGPoint(
      x: position.x - (CGFloat(column) + 0.5) * cellSize.width,
      y: position.y - (CGFloat(row) + 0.5) * cellSize.height,
    )
    let offsets = operations.map { $0.apply(to: local, cellSize: cellSize, stretch: stretch) }

    var copies: [Copy] = []
    copies.reserveCapacity(count)
    for rowStep in 0..<rows {
      for columnStep in 0..<columns {
        let center = CGPoint(
          x: (CGFloat(column + columnStep) + 0.5) * cellSize.width,
          y: (CGFloat(row + rowStep) + 0.5) * cellSize.height,
        )
        for (index, (operation, offset)) in zip(operations, offsets).enumerated() {
          copies.append(Copy(
            position: ShapePlacementWrapping.wrappedPosition(
              CGPoint(x: center.x + offset.x, y: center.y + offset.y),
              in: tileSize,
            ),
            operation: operation,
            surroundings: isExact ? 0 : index,
          ))
        }
      }
    }
    copies[0].position = position
    return copies
  }

  /// Whether `position` is the one of its copies that stands for all of them.
  package func representsItsCopies(_ position: CGPoint) -> Bool {
    guard position.x < cellSize.width, position.y < cellSize.height else { return false }

    let local = CGPoint(x: position.x - cellSize.width / 2, y: position.y - cellSize.height / 2)
    // Any uneven direction works. It only has to rank mirrored and turned copies differently.
    func rank(_ point: CGPoint) -> CGFloat { point.x + point.y * 0.4142 }
    return operations.allSatisfy { operation in
      let copy = operation.apply(to: local, cellSize: cellSize, stretch: stretch)
      let wrapped = CGPoint(
        x: copy.x - (copy.x / cellSize.width).rounded() * cellSize.width,
        y: copy.y - (copy.y / cellSize.height).rounded() * cellSize.height,
      )
      return rank(wrapped) <= rank(local) + 0.001
    }
  }

  /// Half the distance from `position` to its nearest copy: the room a motif has before it touches its own mirror.
  package func clearance(at position: CGPoint) -> CGFloat {
    let local = CGPoint(
      x: position.x - ((position.x / cellSize.width).rounded(.down) + 0.5) * cellSize.width,
      y: position.y - ((position.y / cellSize.height).rounded(.down) + 0.5) * cellSize.height,
    )
    return Self.clearance(fromCenter: local, operations: operations, stretch: stretch, cellSize: cellSize)
  }

  private static func clearance(
    fromCenter point: CGPoint,
    operations: [WallpaperOperation],
    stretch: CGFloat,
    cellSize: CGSize,
  ) -> CGFloat {
    let copies = operations.map { $0.apply(to: point, cellSize: cellSize, stretch: stretch) }
    var nearest = min(cellSize.width, cellSize.height)
    for (index, first) in copies.enumerated().prefix(stretch == 1 ? 1 : copies.count) {
      for second in copies.dropFirst(index + 1) {
        var x = second.x - first.x, y = second.y - first.y
        x -= (x / cellSize.width).rounded() * cellSize.width
        y -= (y / cellSize.height).rounded() * cellSize.height
        nearest = min(nearest, hypot(x, y))
      }
    }
    return nearest / 2
  }
}

package extension ShapePlacementEngine.PlacedSymbolDescriptor {
  /// The collision shape as drawn, with this placement's flips applied.
  var drawnCollisionShape: CollisionShape {
    collisionShape.flipped(horizontally: scaleX < 0, vertically: scaleY < 0)
  }

  /// - Parameter set: Number shared by all copies of one motif.
  func copied(to copy: LayerSymmetryOrbit.Copy, set: Int, stretch: CGFloat) -> Self {
    var descriptor = self
    descriptor.symmetryCopy = SymmetryCopy(
      set: set,
      surroundings: copy.surroundings,
      operation: copy.operation,
      stretch: stretch,
    )
    descriptor.position = copy.position
    descriptor.rotationRadians = copy.operation.apply(toRotation: rotationRadians)
    if copy.operation.flipX { descriptor.scaleX.negate() }
    if copy.operation.flipY { descriptor.scaleY.negate() }
    return descriptor
  }
}

package extension CollisionShape {
  func flipped(horizontally: Bool, vertically: Bool) -> CollisionShape {
    guard horizontally || vertically else { return self }

    func flip(_ point: CGPoint) -> CGPoint {
      CGPoint(x: horizontally ? -point.x : point.x, y: vertically ? -point.y : point.y)
    }
    return switch self {
    case let .circle(center, radius): .circle(center: flip(center), radius: radius)
    case let .rectangle(center, size): .rectangle(center: flip(center), size: size)
    default: .centeredPolygons(pointSets: CollisionMath.polygonPointSets(for: self).map { $0.map(flip) })
    }
  }
}

/// Repeats finished placements by a layer's symmetry.
///
/// Scatter looks for room for whole sets while it places, see ``OrganicShapePlacementEngine``. Layouts with fixed
/// positions come through here, and a set that would overlap itself or an earlier set is left out.
package enum LayerSymmetryEngine {
  package static func expand(
    placements: [ShapePlacementEngine.PlacedSymbolDescriptor],
    symmetry: LayerSymmetry,
    tileSize: CGSize,
    pinnedSymbolDescriptors: [ShapePlacementEngine.PinnedSymbolDescriptor] = [],
  ) -> [ShapePlacementEngine.PlacedSymbolDescriptor] {
    guard let orbit = LayerSymmetryOrbit(symmetry: symmetry, tileSize: tileSize) else { return placements }

    let wrapOffsets = ShapePlacementWrapping.wrapOffsets(for: tileSize, edgeBehavior: .seamlessWrapping)
    let pins = pinnedSymbolDescriptors.map { pin in
      ShapePlacementEngine.PlacedCollider(
        collisionShape: pin.collisionShape,
        collisionTransform: CollisionTransform(
          position: pin.position,
          rotation: CGFloat(pin.rotationRadians),
          scale: pin.scale,
        ),
        polygons: CollisionMath.polygons(for: pin.collisionShape),
        boundingRadius: pin.collisionShape.boundingRadius(atScale: pin.scale),
        minimumSpacing: 0,
        repeats: pin.repeats,
      )
    }
    var expanded: [ShapePlacementEngine.PlacedSymbolDescriptor] = []
    var colliders: [ShapePlacementEngine.PlacedCollider] = []

    for (set, placement) in placements.enumerated() {
      if Task.isCancelled { return expanded }

      let copies = orbit.copies(of: placement.position)
        .map { placement.copied(to: $0, set: set, stretch: orbit.stretch) }
      let copyColliders = copies.map { copy in
        let shape = copy.drawnCollisionShape
        return ShapePlacementEngine.PlacedCollider(
          collisionShape: shape,
          collisionTransform: copy.collisionTransform,
          polygons: CollisionMath.polygons(for: shape),
          boundingRadius: shape.boundingRadius(atScale: copy.scale),
          minimumSpacing: 0,
        )
      }
      let fits = copyColliders.enumerated().allSatisfy { index, collider in
        let candidate = ShapePlacementCollision.PlacementCandidate(
          collisionShape: collider.collisionShape,
          collisionTransform: collider.collisionTransform,
          polygons: collider.polygons,
          boundingRadius: collider.boundingRadius,
          minimumSpacing: 0,
        )
        var gap = CGFloat.greatestFiniteMagnitude
        let neighbors = index < orbit.copiesToCheck
          ? [pins, colliders, Array(copyColliders[..<index]), Array(copyColliders[(index + 1)...])]
          : [pins]
        return neighbors.allSatisfy {
          ShapePlacementCollision.isPlacementValidAgainstAll(
            candidate: candidate,
            colliders: $0,
            tileSize: tileSize,
            edgeBehavior: .seamlessWrapping,
            wrapOffsets: wrapOffsets,
            trackMinimumSurfaceGap: false,
            minimumSurfaceGap: &gap,
          )
        }
      }
      guard fits else { continue }

      expanded += copies
      colliders += copyColliders
    }
    return expanded
  }
}
