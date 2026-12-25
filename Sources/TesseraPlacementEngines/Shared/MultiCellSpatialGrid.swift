// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore

/// Multi-cell spatial hash grid that inserts each collider into all cells overlapped by its bounding box.
///
/// Unlike single-point spatial grids (whose cell size must exceed `2 * maxRadius + maxSpacing`),
/// multi-cell insertion keeps cells fine even when symbol sizes vary widely, reducing per-candidate
/// neighbor checks by an order of magnitude. Deduplication uses a zero-allocation stamp array.
package struct MultiCellSpatialGrid {
  package let columnCount: Int
  package let rowCount: Int
  package let cellWidth: CGFloat
  package let cellHeight: CGFloat
  package let inverseCellWidth: CGFloat
  package let inverseCellHeight: CGFloat
  package let edgeBehavior: TesseraEdgeBehavior

  /// Flat intrusive linked list per cell: `cellHead[cell]` points to the first entry in `entryColliderIndex`.
  private var cellHead: [Int32]
  private var entryColliderIndex: [Int32]
  private var entryNext: [Int32]
  private var cellOccupancy: [Int32]

  /// O(1) duplicate suppression across cells during a single query (no Set allocations).
  private var visitStamp: [UInt32]
  private var currentStamp: UInt32 = 0

  package var totalCellCount: Int {
    cellHead.count
  }

  package init(
    tileSize: CGSize,
    preferredCellSize: CGFloat,
    edgeBehavior: TesseraEdgeBehavior,
    expectedColliderCapacity: Int,
  ) {
    let safeWidth = max(tileSize.width, 1)
    let safeHeight = max(tileSize.height, 1)
    let safeCell = max(preferredCellSize, 4)

    // Cap grid resolution so memory stays compact in L1/L2 cache (~4k cells max).
    let maxAxisCells = 64
    let rawColumns = max(1, min(maxAxisCells, Int(floor(safeWidth / safeCell))))
    let rawRows = max(1, min(maxAxisCells, Int(floor(safeHeight / safeCell))))

    columnCount = rawColumns
    rowCount = rawRows
    cellWidth = safeWidth / CGFloat(rawColumns)
    cellHeight = safeHeight / CGFloat(rawRows)
    inverseCellWidth = 1 / cellWidth
    inverseCellHeight = 1 / cellHeight
    self.edgeBehavior = edgeBehavior

    let totalCells = rawColumns * rawRows
    cellHead = Array(repeating: -1, count: totalCells)
    cellOccupancy = Array(repeating: 0, count: totalCells)

    let capacity = max(expectedColliderCapacity, 16)
    entryColliderIndex = []
    entryColliderIndex.reserveCapacity(capacity * 4)
    entryNext = []
    entryNext.reserveCapacity(capacity * 4)
    visitStamp = []
    visitStamp.reserveCapacity(capacity)
  }

  /// Inserts a collider into every cell overlapped by its expanded bounding circle (`radius + halfSpacing`).
  package mutating func insert(
    colliderIndex: Int,
    position: CGPoint,
    paddedRadius: CGFloat,
  ) {
    if visitStamp.count <= colliderIndex {
      visitStamp.append(contentsOf: repeatElement(0, count: colliderIndex - visitStamp.count + 1))
    }

    let radius = max(paddedRadius, 0)
    let minCol = Int(floor((position.x - radius) * inverseCellWidth))
    let maxCol = Int(floor((position.x + radius) * inverseCellWidth))
    let minRow = Int(floor((position.y - radius) * inverseCellHeight))
    let maxRow = Int(floor((position.y + radius) * inverseCellHeight))

    let colliderID = Int32(colliderIndex)

    switch edgeBehavior {
    case .finite:
      let clampedMinCol = max(0, min(columnCount - 1, minCol))
      let clampedMaxCol = max(0, min(columnCount - 1, maxCol))
      let clampedMinRow = max(0, min(rowCount - 1, minRow))
      let clampedMaxRow = max(0, min(rowCount - 1, maxRow))
      for row in clampedMinRow...clampedMaxRow {
        let rowOffset = row * columnCount
        for col in clampedMinCol...clampedMaxCol {
          appendEntry(colliderID: colliderID, cellIndex: rowOffset + col)
        }
      }

    case .seamlessWrapping:
      let colSpan = min(maxCol - minCol + 1, columnCount)
      let rowSpan = min(maxRow - minRow + 1, rowCount)
      for rowStep in 0..<rowSpan {
        let row = ShapePlacementWrapping.wrappedIndex(minRow + rowStep, modulus: rowCount)
        let rowOffset = row * columnCount
        for colStep in 0..<colSpan {
          let col = ShapePlacementWrapping.wrappedIndex(minCol + colStep, modulus: columnCount)
          appendEntry(colliderID: colliderID, cellIndex: rowOffset + col)
        }
      }
    }
  }

  /// Tests a candidate against every unique collider whose cells overlap the candidate's query box.
  ///
  /// Because each inserted collider covers `collider.radius + collider.minSpacing` and the query covers
  /// `candidate.radius + candidate.minSpacing`, any pair with `dist <= rA + rB + max(sA, sB)` is
  /// guaranteed to share at least one cell!
  package mutating func isPlacementValid(
    candidate: ShapePlacementCollision.PlacementCandidate,
    queryRadius: CGFloat,
    allColliders: [ShapePlacementEngine.PlacedCollider],
    tileSize: CGSize,
    wrapOffsets: [CGPoint],
    trackMinimumSurfaceGap: Bool,
    minimumSurfaceGap: inout CGFloat,
    diagnostics: ShapePlacementCollision.Diagnostics?,
  ) -> Bool {
    currentStamp &+= 1
    if currentStamp == 0 {
      for idx in visitStamp.indices {
        visitStamp[idx] = 0
      }
      currentStamp = 1
    }
    let stamp = currentStamp

    let position = candidate.transformBasis.position
    let radius = max(queryRadius, 0)
    let minCol = Int(floor((position.x - radius) * inverseCellWidth))
    let maxCol = Int(floor((position.x + radius) * inverseCellWidth))
    let minRow = Int(floor((position.y - radius) * inverseCellHeight))
    let maxRow = Int(floor((position.y + radius) * inverseCellHeight))

    let minimumTileHalfDimension = min(tileSize.width, tileSize.height) * 0.5
    let candidateAbsRadius = abs(candidate.boundingRadius)
    let preparedCandidate = ShapePlacementCollision.PreparedCandidate(candidate: candidate)

    switch edgeBehavior {
    case .finite:
      let clampedMinCol = max(0, min(columnCount - 1, minCol))
      let clampedMaxCol = max(0, min(columnCount - 1, maxCol))
      let clampedMinRow = max(0, min(rowCount - 1, minRow))
      let clampedMaxRow = max(0, min(rowCount - 1, maxRow))
      for row in clampedMinRow...clampedMaxRow {
        let rowOffset = row * columnCount
        for col in clampedMinCol...clampedMaxCol {
          var entry = cellHead[rowOffset + col]
          while entry >= 0 {
            let colliderIndex = Int(entryColliderIndex[Int(entry)])
            if visitStamp[colliderIndex] != stamp {
              visitStamp[colliderIndex] = stamp
              if ShapePlacementCollision.checkPreparedCandidate(
                preparedCandidate,
                candidateAbsBoundingRadius: candidateAbsRadius,
                against: allColliders[colliderIndex],
                tileSize: tileSize,
                minimumTileHalfDimension: minimumTileHalfDimension,
                edgeBehavior: edgeBehavior,
                wrapOffsets: wrapOffsets,
                trackMinimumSurfaceGap: trackMinimumSurfaceGap,
                minimumSurfaceGap: &minimumSurfaceGap,
                diagnostics: diagnostics,
              ) == false {
                return false
              }
            }
            entry = entryNext[Int(entry)]
          }
        }
      }

    case .seamlessWrapping:
      let colSpan = min(maxCol - minCol + 1, columnCount)
      let rowSpan = min(maxRow - minRow + 1, rowCount)
      for rowStep in 0..<rowSpan {
        let row = ShapePlacementWrapping.wrappedIndex(minRow + rowStep, modulus: rowCount)
        let rowOffset = row * columnCount
        for colStep in 0..<colSpan {
          let col = ShapePlacementWrapping.wrappedIndex(minCol + colStep, modulus: columnCount)
          var entry = cellHead[rowOffset + col]
          while entry >= 0 {
            let colliderIndex = Int(entryColliderIndex[Int(entry)])
            if visitStamp[colliderIndex] != stamp {
              visitStamp[colliderIndex] = stamp
              if ShapePlacementCollision.checkPreparedCandidate(
                preparedCandidate,
                candidateAbsBoundingRadius: candidateAbsRadius,
                against: allColliders[colliderIndex],
                tileSize: tileSize,
                minimumTileHalfDimension: minimumTileHalfDimension,
                edgeBehavior: edgeBehavior,
                wrapOffsets: wrapOffsets,
                trackMinimumSurfaceGap: trackMinimumSurfaceGap,
                minimumSurfaceGap: &minimumSurfaceGap,
                diagnostics: diagnostics,
              ) == false {
                return false
              }
            }
            entry = entryNext[Int(entry)]
          }
        }
      }
    }

    return true
  }

  /// Visits all unique neighbor collider indices within a radius (used by toroidal relaxation).
  package mutating func forEachNeighbor(
    around position: CGPoint,
    radius: CGFloat,
    _ body: (Int) -> Void,
  ) {
    currentStamp &+= 1
    if currentStamp == 0 {
      for idx in visitStamp.indices {
        visitStamp[idx] = 0
      }
      currentStamp = 1
    }
    let stamp = currentStamp

    let r = max(radius, 0)
    let minCol = Int(floor((position.x - r) * inverseCellWidth))
    let maxCol = Int(floor((position.x + r) * inverseCellWidth))
    let minRow = Int(floor((position.y - r) * inverseCellHeight))
    let maxRow = Int(floor((position.y + r) * inverseCellHeight))

    switch edgeBehavior {
    case .finite:
      let clampedMinCol = max(0, min(columnCount - 1, minCol))
      let clampedMaxCol = max(0, min(columnCount - 1, maxCol))
      let clampedMinRow = max(0, min(rowCount - 1, minRow))
      let clampedMaxRow = max(0, min(rowCount - 1, maxRow))
      for row in clampedMinRow...clampedMaxRow {
        let rowOffset = row * columnCount
        for col in clampedMinCol...clampedMaxCol {
          var entry = cellHead[rowOffset + col]
          while entry >= 0 {
            let colliderIndex = Int(entryColliderIndex[Int(entry)])
            if visitStamp[colliderIndex] != stamp {
              visitStamp[colliderIndex] = stamp
              body(colliderIndex)
            }
            entry = entryNext[Int(entry)]
          }
        }
      }

    case .seamlessWrapping:
      let colSpan = min(maxCol - minCol + 1, columnCount)
      let rowSpan = min(maxRow - minRow + 1, rowCount)
      for rowStep in 0..<rowSpan {
        let row = ShapePlacementWrapping.wrappedIndex(minRow + rowStep, modulus: rowCount)
        let rowOffset = row * columnCount
        for colStep in 0..<colSpan {
          let col = ShapePlacementWrapping.wrappedIndex(minCol + colStep, modulus: columnCount)
          var entry = cellHead[rowOffset + col]
          while entry >= 0 {
            let colliderIndex = Int(entryColliderIndex[Int(entry)])
            if visitStamp[colliderIndex] != stamp {
              visitStamp[colliderIndex] = stamp
              body(colliderIndex)
            }
            entry = entryNext[Int(entry)]
          }
        }
      }
    }
  }

  package func occupancy(atCellIndex cellIndex: Int) -> Int {
    guard cellIndex >= 0, cellIndex < cellOccupancy.count else { return 0 }

    return Int(cellOccupancy[cellIndex])
  }

  package func randomPoint(
    inCellAt cellIndex: Int,
    tileSize: CGSize,
    using randomGenerator: inout some RandomNumberGenerator,
  ) -> CGPoint? {
    guard cellIndex >= 0, cellIndex < cellHead.count else { return nil }

    let row = cellIndex / columnCount
    let column = cellIndex % columnCount
    let minX = CGFloat(column) * cellWidth
    let minY = CGFloat(row) * cellHeight
    let maxX = min(tileSize.width, minX + cellWidth)
    let maxY = min(tileSize.height, minY + cellHeight)
    guard maxX > minX, maxY > minY else { return nil }

    return CGPoint(
      x: CGFloat.random(in: minX..<maxX, using: &randomGenerator),
      y: CGFloat.random(in: minY..<maxY, using: &randomGenerator),
    )
  }

  @inline(__always)
  private mutating func appendEntry(colliderID: Int32, cellIndex: Int) {
    let entryIndex = Int32(entryColliderIndex.count)
    entryColliderIndex.append(colliderID)
    entryNext.append(cellHead[cellIndex])
    cellHead[cellIndex] = entryIndex
    cellOccupancy[cellIndex] += 1
  }
}
