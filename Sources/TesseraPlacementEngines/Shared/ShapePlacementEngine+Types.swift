// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore

package extension ShapePlacementEngine {
  /// Describes a symbol that can be placed, including its collision metadata.
  struct PlacementSymbolDescriptor: Hashable, Sendable {
    /// Leaf metadata used when this node resolves to a renderable symbol.
    package struct RenderDescriptor: Hashable, Sendable {
      /// The unique identifier for the renderable symbol.
      package var id: UUID
      /// The allowed rotation range, expressed in degrees.
      package var allowedRotationRangeDegrees: ClosedRange<Double>
      /// The resolved scale range for the current placement mode.
      package var resolvedScaleRange: ClosedRange<Double>
      /// The collision shape used for overlap testing.
      package var collisionShape: CollisionShape
      /// Precomputed unscaled bounding radius to avoid allocating polygon arrays inside hot placement loops.
      package var unscaledBoundingRadius: CGFloat

      package init(
        id: UUID,
        allowedRotationRangeDegrees: ClosedRange<Double>,
        resolvedScaleRange: ClosedRange<Double>,
        collisionShape: CollisionShape,
      ) {
        self.id = id
        self.allowedRotationRangeDegrees = allowedRotationRangeDegrees
        self.resolvedScaleRange = resolvedScaleRange
        self.collisionShape = collisionShape
        unscaledBoundingRadius = collisionShape.boundingRadius(atScale: 1)
      }

      @inline(__always)
      package func boundingRadius(atScale scale: CGFloat) -> CGFloat {
        unscaledBoundingRadius * scale
      }
    }

    /// The unique identifier for the symbol.
    package var id: UUID
    /// The selection weight used by top-level symbol selection.
    package var weight: Double
    /// Draw order for generated symbols. Lower values render behind higher values.
    package var zIndex: Double
    /// The source-array position of the top-level symbol.
    package var sourceOrder: Int
    /// The strategy used when `choices` is non-empty.
    package var choiceStrategy: TesseraSymbolChoiceStrategy
    /// Optional seed salt mixed into choice resolution.
    package var choiceSeed: UInt64?
    /// Leaf metadata for renderable symbols. `nil` for pure choice nodes.
    package var renderDescriptor: RenderDescriptor?
    /// Child symbols used for nested choices.
    package var choices: [PlacementSymbolDescriptor]

    package init(
      id: UUID,
      weight: Double,
      zIndex: Double,
      sourceOrder: Int,
      choiceStrategy: TesseraSymbolChoiceStrategy,
      choiceSeed: UInt64?,
      renderDescriptor: RenderDescriptor?,
      choices: [PlacementSymbolDescriptor],
    ) {
      self.id = id
      self.weight = weight
      self.zIndex = zIndex
      self.sourceOrder = sourceOrder
      self.choiceStrategy = choiceStrategy
      self.choiceSeed = choiceSeed
      self.renderDescriptor = renderDescriptor
      self.choices = choices
    }

    /// Returns all renderable leaf descriptors in this subtree.
    package var renderableLeafDescriptors: [RenderDescriptor] {
      if let renderDescriptor {
        return [renderDescriptor]
      }
      return choices.flatMap(\.renderableLeafDescriptors)
    }
  }

  /// Describes a symbol that must appear at a fixed position.
  struct PinnedSymbolDescriptor: Hashable, Sendable {
    /// The unique identifier for the symbol.
    package var id: UUID
    /// The fixed position within the tile.
    package var position: CGPoint
    /// The fixed rotation in radians.
    package var rotationRadians: Double
    /// The fixed scale to apply.
    package var scale: CGFloat
    /// The collision shape used for overlap testing.
    package var collisionShape: CollisionShape
    /// Whether every repeat of the tile has this symbol. One that belongs to a single repeat stays where it is.
    package var repeats = true

    package init(
      id: UUID,
      position: CGPoint,
      rotationRadians: Double,
      scale: CGFloat,
      collisionShape: CollisionShape,
      repeats: Bool = true,
    ) {
      self.id = id
      self.position = position
      self.rotationRadians = rotationRadians
      self.scale = scale
      self.collisionShape = collisionShape
      self.repeats = repeats
    }
  }

  /// Represents a symbol that has been accepted into the tile.
  struct PlacedSymbolDescriptor: Sendable {
    /// The identifier of the selected top-level symbol.
    package var symbolId: UUID
    /// The identifier of the resolved render symbol (leaf choice).
    package var renderSymbolId: UUID
    /// Draw order for generated symbols. Lower values render behind higher values.
    package var zIndex: Double
    /// The source-array position of the top-level symbol.
    package var sourceOrder: Int
    /// The final position of the symbol in tile coordinates.
    package var position: CGPoint
    /// The final rotation in radians.
    package var rotationRadians: Double
    /// The final scale of the symbol.
    package var scale: CGFloat
    /// Horizontal axis scale/flip multiplier (`1` normal, `-1` mirrored horizontally).
    package var scaleX: CGFloat = 1
    /// Vertical axis scale/flip multiplier (`1` normal, `-1` mirrored vertically).
    package var scaleY: CGFloat = 1
    /// Per-instance opacity multiplier (`0...1`).
    package var opacity: Double = 1
    /// Optional render-time clip rectangle in tile coordinates.
    package var clipRect: CGRect?
    /// The set of symmetric copies this placement belongs to.
    package var symmetryCopy: SymmetryCopy?
    /// Stands in for the count of placements before this one, where that changes while the layout moves.
    package var spotNumber: Int?
    /// The collision shape used for overlap testing.
    package var collisionShape: CollisionShape

    package init(
      symbolId: UUID,
      renderSymbolId: UUID,
      zIndex: Double,
      sourceOrder: Int,
      position: CGPoint,
      rotationRadians: Double,
      scale: CGFloat,
      scaleX: CGFloat = 1,
      scaleY: CGFloat = 1,
      opacity: Double = 1,
      clipRect: CGRect? = nil,
      symmetryCopy: SymmetryCopy? = nil,
      spotNumber: Int? = nil,
      collisionShape: CollisionShape,
    ) {
      self.symbolId = symbolId
      self.renderSymbolId = renderSymbolId
      self.zIndex = zIndex
      self.sourceOrder = sourceOrder
      self.position = position
      self.rotationRadians = rotationRadians
      self.scale = scale
      self.scaleX = scaleX
      self.scaleY = scaleY
      self.opacity = opacity
      self.clipRect = clipRect
      self.symmetryCopy = symmetryCopy
      self.spotNumber = spotNumber
      self.collisionShape = collisionShape
    }

    /// The collision transform derived from the placement values.
    package var collisionTransform: CollisionTransform {
      CollisionTransform(
        position: position,
        rotation: CGFloat(rotationRadians),
        scale: scale,
      )
    }
  }

  /// Stores collision data for a placed symbol to speed up overlap checks.
  struct PlacedCollider: Sendable {
    /// The collision shape used for overlap testing.
    package var collisionShape: CollisionShape
    /// The transform to apply when testing collisions.
    package var collisionTransform: CollisionTransform
    /// The precomputed polygons for the collision shape.
    package var polygons: [CollisionPolygon]
    /// Cached world-space collision geometry computed once at placement acceptance.
    package var worldGeometry: PreparedCollisionGeometry
    /// The maximum radius of the shape at the applied scale.
    package var boundingRadius: CGFloat
    /// Local spacing requirement used for pairwise spacing checks.
    package var minimumSpacing: CGFloat
    /// See ``PinnedSymbolDescriptor/repeats``.
    package var repeats: Bool

    package init(
      collisionShape: CollisionShape,
      collisionTransform: CollisionTransform,
      polygons: [CollisionPolygon],
      boundingRadius: CGFloat,
      minimumSpacing: CGFloat,
      worldGeometry: PreparedCollisionGeometry? = nil,
      repeats: Bool = true,
    ) {
      self.collisionShape = collisionShape
      self.collisionTransform = collisionTransform
      self.polygons = polygons
      self.boundingRadius = boundingRadius
      self.minimumSpacing = minimumSpacing
      self.repeats = repeats
      self.worldGeometry = worldGeometry ?? CollisionMath.prepareWorldGeometry(
        for: collisionShape,
        transform: collisionTransform,
        polygons: polygons,
      )
    }
  }

  /// Identifies a cell in the spatial grid used by organic placement.
  struct CellCoordinate: Hashable, Sendable {
    /// The column index in the spatial grid.
    package var column: Int
    /// The row index in the spatial grid.
    package var row: Int
  }

  /// Stores the resolved grid dimensions and derived cell size.
  struct ResolvedGrid: Sendable {
    package enum SizingSource: Hashable, Sendable {
      case count
      case fixed
    }

    /// Whether the resolved grid came from count-based or fixed-cell sizing.
    package var sizingSource: SizingSource
    /// The visible lattice columns that intersect the placement bounds.
    package var columnRange: Range<Int>
    /// The visible lattice rows that intersect the placement bounds.
    package var rowRange: Range<Int>
    /// The size of each resolved cell in points.
    package var cellSize: CGSize
    /// The top-left position of lattice cell `(0, 0)` in placement-bounds-local coordinates.
    package var origin: CGPoint

    /// The number of visible columns in the resolved grid window.
    package var columnCount: Int {
      columnRange.count
    }

    /// The number of visible rows in the resolved grid window.
    package var rowCount: Int {
      rowRange.count
    }

    /// The total number of cells in the resolved grid.
    package var totalCellCount: Int {
      columnCount * rowCount
    }

    /// Checked total cell count used before allocating grid-backed buffers.
    package var safeTotalCellCount: Int? {
      let (count, overflow) = columnCount.multipliedReportingOverflow(by: rowCount)
      return overflow ? nil : count
    }

    package func absoluteColumnIndex(forVisibleColumnIndex visibleColumnIndex: Int) -> Int {
      columnRange.lowerBound + visibleColumnIndex
    }

    package func absoluteRowIndex(forVisibleRowIndex visibleRowIndex: Int) -> Int {
      rowRange.lowerBound + visibleRowIndex
    }

    package func x(forLatticeColumn columnIndex: Int) -> CGFloat {
      origin.x + CGFloat(columnIndex) * cellSize.width
    }

    package func y(forLatticeRow rowIndex: Int) -> CGFloat {
      origin.y + CGFloat(rowIndex) * cellSize.height
    }
  }
}

package extension ShapePlacementEngine.PlacementSymbolDescriptor {
  /// Convenience initializer for a non-choice (leaf) symbol descriptor.
  init(
    id: UUID,
    weight: Double,
    zIndex: Double = 0,
    sourceOrder: Int = 0,
    allowedRotationRangeDegrees: ClosedRange<Double>,
    resolvedScaleRange: ClosedRange<Double>,
    collisionShape: CollisionShape,
  ) {
    self.init(
      id: id,
      weight: weight,
      zIndex: zIndex,
      sourceOrder: sourceOrder,
      choiceStrategy: .weightedRandom,
      choiceSeed: nil,
      renderDescriptor: RenderDescriptor(
        id: id,
        allowedRotationRangeDegrees: allowedRotationRangeDegrees,
        resolvedScaleRange: resolvedScaleRange,
        collisionShape: collisionShape,
      ),
      choices: [],
    )
  }

  func scaled(by factor: Double) -> Self {
    var copy = self
    if let range = renderDescriptor?.resolvedScaleRange {
      copy.renderDescriptor?.resolvedScaleRange = range.lowerBound * factor...range.upperBound * factor
    }
    copy.choices = choices.map { $0.scaled(by: factor) }
    return copy
  }

  var allowedRotationRangeDegrees: ClosedRange<Double> {
    renderDescriptor?.allowedRotationRangeDegrees ?? 0...0
  }

  var resolvedScaleRange: ClosedRange<Double> {
    renderDescriptor?.resolvedScaleRange ?? 1...1
  }

  var collisionShape: CollisionShape {
    renderDescriptor?.collisionShape ?? .circle(center: .zero, radius: 0)
  }
}

package extension ShapePlacementEngine.PlacedSymbolDescriptor {
  /// Convenience initializer that uses `symbolId` as the render symbol ID.
  init(
    symbolId: UUID,
    zIndex: Double = 0,
    sourceOrder: Int = 0,
    position: CGPoint,
    rotationRadians: Double,
    scale: CGFloat,
    scaleX: CGFloat = 1,
    scaleY: CGFloat = 1,
    opacity: Double = 1,
    clipRect: CGRect? = nil,
    collisionShape: CollisionShape,
  ) {
    self.init(
      symbolId: symbolId,
      renderSymbolId: symbolId,
      zIndex: zIndex,
      sourceOrder: sourceOrder,
      position: position,
      rotationRadians: rotationRadians,
      scale: scale,
      scaleX: scaleX,
      scaleY: scaleY,
      opacity: opacity,
      clipRect: clipRect,
      collisionShape: collisionShape,
    )
  }
}
