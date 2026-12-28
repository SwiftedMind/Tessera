// By Dennis Müller

import CoreGraphics
import TesseraCore

/// Performs collision tests for candidate symbol placements.
package enum ShapePlacementCollision {
  /// Stack-only precomputed candidate narrow-phase geometry (zero heap allocations).
  fileprivate enum CandidateFastGeometry {
    case circle(center: CGPoint, radius: CGFloat)
    case obb(center: CGPoint, axisX: CGVector, axisY: CGVector, halfWidth: CGFloat, halfHeight: CGFloat)
    case polygons
  }

  /// Stores precomputed candidate collision data used during validity checks.
  package struct PlacementCandidate {
    package var collisionShape: CollisionShape
    package var collisionTransform: CollisionTransform
    package var transformBasis: CollisionTransformBasis
    package var polygons: [CollisionPolygon]
    package var boundingRadius: CGFloat
    package var minimumSpacing: CGFloat

    package init(
      collisionShape: CollisionShape,
      collisionTransform: CollisionTransform,
      transformBasis: CollisionTransformBasis? = nil,
      polygons: [CollisionPolygon],
      boundingRadius: CGFloat,
      minimumSpacing: CGFloat,
    ) {
      self.collisionShape = collisionShape
      self.collisionTransform = collisionTransform
      self.transformBasis = transformBasis ?? CollisionTransformBasis(transform: collisionTransform)
      self.polygons = polygons
      self.boundingRadius = boundingRadius
      self.minimumSpacing = minimumSpacing
    }
  }

  /// Lightweight counters for profiling collision behavior in tests/benchmarks.
  package final class Diagnostics {
    package struct Summary: Equatable, Sendable {
      package var pairChecks = 0
      package var broadPhaseRejects = 0
      package var circleFastPathChecks = 0
      package var polygonChecks = 0
      package var placementOuterAttempts = 0
      package var placementSuccesses = 0
      package var placementSuccessesUsingRescue = 0
      package var placementFailures = 0
      package var terminatedForSaturation = false
      package var centerPointMaskRejects = 0
      package var sampledGeometryMaskRejects = 0
      package var symbolCollisionRejects = 0
    }

    package var pairChecks = 0
    package var broadPhaseRejects = 0
    package var circleFastPathChecks = 0
    package var polygonChecks = 0
    package var placementOuterAttempts = 0
    package var placementSuccesses = 0
    package var placementSuccessesUsingRescue = 0
    package var placementFailures = 0
    package var terminatedForSaturation = false
    package var centerPointMaskRejects = 0
    package var sampledGeometryMaskRejects = 0
    package var symbolCollisionRejects = 0

    package init() {}

    package func summary() -> Summary {
      Summary(
        pairChecks: pairChecks,
        broadPhaseRejects: broadPhaseRejects,
        circleFastPathChecks: circleFastPathChecks,
        polygonChecks: polygonChecks,
        placementOuterAttempts: placementOuterAttempts,
        placementSuccesses: placementSuccesses,
        placementSuccessesUsingRescue: placementSuccessesUsingRescue,
        placementFailures: placementFailures,
        terminatedForSaturation: terminatedForSaturation,
        centerPointMaskRejects: centerPointMaskRejects,
        sampledGeometryMaskRejects: sampledGeometryMaskRejects,
        symbolCollisionRejects: symbolCollisionRejects,
      )
    }
  }

  /// Returns whether a candidate placement clears all existing colliders.
  package static func isPlacementValid(
    candidate: PlacementCandidate,
    existingColliderIndices: [Int],
    allColliders: [ShapePlacementEngine.PlacedCollider],
    tileSize: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
    wrapOffsets: [CGPoint],
    diagnostics: Diagnostics? = nil,
  ) -> Bool {
    guard existingColliderIndices.isEmpty == false else { return true }

    var unusedMinimumSurfaceGap = CGFloat.greatestFiniteMagnitude
    return isPlacementValid(
      candidate: candidate,
      existingColliderIndices: existingColliderIndices,
      allColliders: allColliders,
      tileSize: tileSize,
      edgeBehavior: edgeBehavior,
      wrapOffsets: wrapOffsets,
      trackMinimumSurfaceGap: false,
      minimumSurfaceGap: &unusedMinimumSurfaceGap,
      diagnostics: diagnostics,
    )
  }

  /// Returns whether a candidate clears existing colliders and optionally computes the minimum surface gap
  /// during the same broad-phase pass (avoiding a separate neighbor scan in dense fill mode).
  package static func isPlacementValid(
    candidate: PlacementCandidate,
    existingColliderIndices: [Int],
    allColliders: [ShapePlacementEngine.PlacedCollider],
    tileSize: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
    wrapOffsets: [CGPoint],
    trackMinimumSurfaceGap: Bool,
    minimumSurfaceGap: inout CGFloat,
    diagnostics: Diagnostics? = nil,
  ) -> Bool {
    guard existingColliderIndices.isEmpty == false else { return true }

    let candidatePosition = candidate.transformBasis.position
    let candidateFastGeometry = makeCandidateFastGeometry(for: candidate)
    let candidateAbsBoundingRadius = abs(candidate.boundingRadius)
    let minimumTileHalfDimension = min(tileSize.width, tileSize.height) * 0.5

    for colliderIndex in existingColliderIndices {
      if checkSingleCollider(
        candidate: candidate,
        candidatePosition: candidatePosition,
        candidateAbsBoundingRadius: candidateAbsBoundingRadius,
        candidateFastGeometry: candidateFastGeometry,
        collider: allColliders[colliderIndex],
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

    return true
  }

  /// Precomputed per-candidate narrow-phase geometry shared across all neighbor checks of one attempt.
  package struct PreparedCandidate {
    package var candidate: PlacementCandidate
    package var position: CGPoint
    fileprivate var fastGeometry: CandidateFastGeometry

    package init(candidate: PlacementCandidate) {
      self.candidate = candidate
      position = candidate.transformBasis.position
      fastGeometry = ShapePlacementCollision.makeCandidateFastGeometry(for: candidate)
    }
  }

  /// Checks a prepared candidate against a single collider with zero redundant setup.
  @inline(__always)
  package static func checkPreparedCandidate(
    _ prepared: PreparedCandidate,
    candidateAbsBoundingRadius: CGFloat,
    against collider: ShapePlacementEngine.PlacedCollider,
    tileSize: CGSize,
    minimumTileHalfDimension: CGFloat,
    edgeBehavior: TesseraEdgeBehavior,
    wrapOffsets: [CGPoint],
    trackMinimumSurfaceGap: Bool,
    minimumSurfaceGap: inout CGFloat,
    diagnostics: Diagnostics?,
  ) -> Bool {
    checkSingleCollider(
      candidate: prepared.candidate,
      candidatePosition: prepared.position,
      candidateAbsBoundingRadius: candidateAbsBoundingRadius,
      candidateFastGeometry: prepared.fastGeometry,
      collider: collider,
      tileSize: tileSize,
      minimumTileHalfDimension: minimumTileHalfDimension,
      edgeBehavior: edgeBehavior,
      wrapOffsets: wrapOffsets,
      trackMinimumSurfaceGap: trackMinimumSurfaceGap,
      minimumSurfaceGap: &minimumSurfaceGap,
      diagnostics: diagnostics,
    )
  }

  @inline(__always)
  package static func checkCandidateAgainstCollider(
    candidate: PlacementCandidate,
    collider: ShapePlacementEngine.PlacedCollider,
    tileSize: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
    wrapOffsets: [CGPoint],
    trackMinimumSurfaceGap: Bool,
    minimumSurfaceGap: inout CGFloat,
    diagnostics: Diagnostics? = nil,
  ) -> Bool {
    checkSingleCollider(
      candidate: candidate,
      candidatePosition: candidate.transformBasis.position,
      candidateAbsBoundingRadius: abs(candidate.boundingRadius),
      candidateFastGeometry: makeCandidateFastGeometry(for: candidate),
      collider: collider,
      tileSize: tileSize,
      minimumTileHalfDimension: min(tileSize.width, tileSize.height) * 0.5,
      edgeBehavior: edgeBehavior,
      wrapOffsets: wrapOffsets,
      trackMinimumSurfaceGap: trackMinimumSurfaceGap,
      minimumSurfaceGap: &minimumSurfaceGap,
      diagnostics: diagnostics,
    )
  }

  /// Checks a candidate against a range of colliders stored in an intrusive flat spatial grid with zero allocations.
  package static func isPlacementValidInFlatGrid(
    candidate: PlacementCandidate,
    neighboringCellIndices: [Int],
    cellHead: [Int32],
    nextCollider: [Int32],
    allColliders: [ShapePlacementEngine.PlacedCollider],
    tileSize: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
    wrapOffsets: [CGPoint],
    trackMinimumSurfaceGap: Bool,
    minimumSurfaceGap: inout CGFloat,
    diagnostics: Diagnostics? = nil,
  ) -> Bool {
    let candidatePosition = candidate.transformBasis.position
    let candidateFastGeometry = makeCandidateFastGeometry(for: candidate)
    let candidateAbsBoundingRadius = abs(candidate.boundingRadius)
    let minimumTileHalfDimension = min(tileSize.width, tileSize.height) * 0.5

    for cellIndex in neighboringCellIndices {
      var colliderIndex = cellHead[cellIndex]
      while colliderIndex >= 0 {
        let index = Int(colliderIndex)
        if checkSingleCollider(
          candidate: candidate,
          candidatePosition: candidatePosition,
          candidateAbsBoundingRadius: candidateAbsBoundingRadius,
          candidateFastGeometry: candidateFastGeometry,
          collider: allColliders[index],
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
        colliderIndex = nextCollider[index]
      }
    }

    return true
  }

  /// Checks a candidate against a flat array of colliders (e.g., pinned symbols separated from the spatial grid).
  package static func isPlacementValidAgainstAll(
    candidate: PlacementCandidate,
    colliders: [ShapePlacementEngine.PlacedCollider],
    tileSize: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
    wrapOffsets: [CGPoint],
    trackMinimumSurfaceGap: Bool,
    minimumSurfaceGap: inout CGFloat,
    diagnostics: Diagnostics? = nil,
  ) -> Bool {
    guard colliders.isEmpty == false else { return true }

    let candidatePosition = candidate.transformBasis.position
    let candidateFastGeometry = makeCandidateFastGeometry(for: candidate)
    let candidateAbsBoundingRadius = abs(candidate.boundingRadius)
    let minimumTileHalfDimension = min(tileSize.width, tileSize.height) * 0.5

    for collider in colliders {
      if checkSingleCollider(
        candidate: candidate,
        candidatePosition: candidatePosition,
        candidateAbsBoundingRadius: candidateAbsBoundingRadius,
        candidateFastGeometry: candidateFastGeometry,
        collider: collider,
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

    return true
  }

  private static func checkSingleCollider(
    candidate: PlacementCandidate,
    candidatePosition: CGPoint,
    candidateAbsBoundingRadius: CGFloat,
    candidateFastGeometry: CandidateFastGeometry,
    collider: ShapePlacementEngine.PlacedCollider,
    tileSize: CGSize,
    minimumTileHalfDimension: CGFloat,
    edgeBehavior: TesseraEdgeBehavior,
    wrapOffsets: [CGPoint],
    trackMinimumSurfaceGap: Bool,
    minimumSurfaceGap: inout CGFloat,
    diagnostics: Diagnostics?,
  ) -> Bool {
    diagnostics?.pairChecks += 1
    let colliderPosition = collider.collisionTransform.position
    let pairMinimumSpacing = max(candidate.minimumSpacing, collider.minimumSpacing)
    let combinedRadius = candidateAbsBoundingRadius + abs(collider.boundingRadius)
    let bufferedDistance = combinedRadius + pairMinimumSpacing
    let bufferedDistanceSquared = bufferedDistance * bufferedDistance

    if edgeBehavior == .finite || !collider.repeats {
      let deltaX = candidatePosition.x - colliderPosition.x
      let deltaY = candidatePosition.y - colliderPosition.y
      let distanceSquared = deltaX * deltaX + deltaY * deltaY
      if trackMinimumSurfaceGap {
        updateMinimumSurfaceGap(
          distanceSquared: distanceSquared,
          combinedRadius: combinedRadius,
          minimumSurfaceGap: &minimumSurfaceGap,
        )
      }
      guard distanceSquared < bufferedDistanceSquared else {
        diagnostics?.broadPhaseRejects += 1
        return true
      }

      if intersects(
        candidate: candidate,
        candidateFastGeometry: candidateFastGeometry,
        collider: collider,
        colliderOffset: .zero,
        pairMinimumSpacing: pairMinimumSpacing,
        diagnostics: diagnostics,
      ) {
        return false
      }
      return true
    }

    let shouldUseNearestPeriodicImage = bufferedDistance < minimumTileHalfDimension
    if shouldUseNearestPeriodicImage {
      let offset = nearestPeriodicOffset(
        from: colliderPosition,
        to: candidatePosition,
        tileSize: tileSize,
      )
      let deltaX = candidatePosition.x - (colliderPosition.x + offset.x)
      let deltaY = candidatePosition.y - (colliderPosition.y + offset.y)
      let distanceSquared = deltaX * deltaX + deltaY * deltaY
      if trackMinimumSurfaceGap {
        updateMinimumSurfaceGap(
          distanceSquared: distanceSquared,
          combinedRadius: combinedRadius,
          minimumSurfaceGap: &minimumSurfaceGap,
        )
      }
      guard distanceSquared < bufferedDistanceSquared else {
        diagnostics?.broadPhaseRejects += 1
        return true
      }

      if intersects(
        candidate: candidate,
        candidateFastGeometry: candidateFastGeometry,
        collider: collider,
        colliderOffset: offset,
        pairMinimumSpacing: pairMinimumSpacing,
        diagnostics: diagnostics,
      ) {
        return false
      }
      return true
    }

    // Large shapes near half the tile dimension can touch multiple periodic images.
    if trackMinimumSurfaceGap {
      let offset = nearestPeriodicOffset(from: colliderPosition, to: candidatePosition, tileSize: tileSize)
      let dx = candidatePosition.x - (colliderPosition.x + offset.x)
      let dy = candidatePosition.y - (colliderPosition.y + offset.y)
      let gap = max(0, (dx * dx + dy * dy).squareRoot() - combinedRadius)
      if gap < minimumSurfaceGap {
        minimumSurfaceGap = gap
      }
    }

    for offset in wrapOffsets {
      let deltaX = candidatePosition.x - (colliderPosition.x + offset.x)
      let deltaY = candidatePosition.y - (colliderPosition.y + offset.y)
      let distanceSquared = deltaX * deltaX + deltaY * deltaY
      guard distanceSquared < bufferedDistanceSquared else {
        diagnostics?.broadPhaseRejects += 1
        continue
      }

      if intersects(
        candidate: candidate,
        candidateFastGeometry: candidateFastGeometry,
        collider: collider,
        colliderOffset: offset,
        pairMinimumSpacing: pairMinimumSpacing,
        diagnostics: diagnostics,
      ) {
        return false
      }
    }
    return true
  }

  private static func makeCandidateFastGeometry(for candidate: PlacementCandidate) -> CandidateFastGeometry {
    let basis = candidate.transformBasis
    let absScale = abs(basis.scale)
    switch candidate.collisionShape {
    case let .circle(center, radius):
      return .circle(
        center: basis.apply(to: center),
        radius: abs(radius) * absScale,
      )
    case let .rectangle(center, size):
      return .obb(
        center: basis.apply(to: center),
        axisX: CGVector(dx: basis.cosine, dy: basis.sine),
        axisY: CGVector(dx: -basis.sine, dy: basis.cosine),
        halfWidth: abs(size.width) * 0.5 * absScale,
        halfHeight: abs(size.height) * 0.5 * absScale,
      )
    default:
      return .polygons
    }
  }

  private static func intersects(
    candidate: PlacementCandidate,
    candidateFastGeometry: CandidateFastGeometry,
    collider: ShapePlacementEngine.PlacedCollider,
    colliderOffset: CGPoint,
    pairMinimumSpacing: CGFloat,
    diagnostics: Diagnostics?,
  ) -> Bool {
    switch (candidateFastGeometry, collider.worldGeometry) {
    // 1. Circle vs Circle (exact O(1) fast path)
    case let (.circle(candCenter, candRadius), .circle(colCenter, colRadius)):
      diagnostics?.circleFastPathChecks += 1
      let dx = candCenter.x - (colCenter.x + colliderOffset.x)
      let dy = candCenter.y - (colCenter.y + colliderOffset.y)
      let buffered = candRadius + colRadius + pairMinimumSpacing
      return dx * dx + dy * dy < buffered * buffered

    // 2. Circle vs OBB (exact analytic fast path — zero polygon SAT)
    case let (.circle(candCenter, candRadius), .obb(colCenter, axisX, axisY, hW, hH, _, _, _, _)):
      diagnostics?.polygonChecks += 1
      let shiftedCenter = CGPoint(x: colCenter.x + colliderOffset.x, y: colCenter.y + colliderOffset.y)
      return CollisionMath.circleIntersectsOBB(
        circleCenter: candCenter,
        circleRadius: candRadius,
        obbCenter: shiftedCenter,
        axisX: axisX,
        axisY: axisY,
        halfWidth: hW,
        halfHeight: hH,
        buffer: pairMinimumSpacing,
      )

    // 3. OBB vs Circle (exact analytic fast path)
    case let (.obb(candCenter, axisX, axisY, hW, hH), .circle(colCenter, colRadius)):
      diagnostics?.polygonChecks += 1
      let shiftedCenter = CGPoint(x: colCenter.x + colliderOffset.x, y: colCenter.y + colliderOffset.y)
      return CollisionMath.circleIntersectsOBB(
        circleCenter: shiftedCenter,
        circleRadius: colRadius,
        obbCenter: candCenter,
        axisX: axisX,
        axisY: axisY,
        halfWidth: hW,
        halfHeight: hH,
        buffer: pairMinimumSpacing,
      )

    // 4. OBB vs OBB (exact closed-form 4-axis SAT — zero vertex loops)
    case let (
      .obb(candCenter, candAxisX, candAxisY, candHW, candHH),
      .obb(colCenter, colAxisX, colAxisY, colHW, colHH, _, _, _, _),
    ):
      diagnostics?.polygonChecks += 1
      let shiftedCenter = CGPoint(x: colCenter.x + colliderOffset.x, y: colCenter.y + colliderOffset.y)
      return CollisionMath.obbIntersectsOBB(
        centerA: candCenter,
        axisXA: candAxisX,
        axisYA: candAxisY,
        halfWidthA: candHW,
        halfHeightA: candHH,
        centerB: shiftedCenter,
        axisXB: colAxisX,
        axisYB: colAxisY,
        halfWidthB: colHW,
        halfHeightB: colHH,
        buffer: pairMinimumSpacing,
      )

    // 5. Circle vs Polygons (exact circle-to-convex-polygon test — no 12-gon approximation)
    case let (.circle(candCenter, candRadius), .polygons(minX, minY, maxX, maxY, pieces)):
      diagnostics?.polygonChecks += 1
      let pad = candRadius + pairMinimumSpacing
      guard candCenter.x + pad >= minX + colliderOffset.x,
            candCenter.x - pad <= maxX + colliderOffset.x,
            candCenter.y + pad >= minY + colliderOffset.y,
            candCenter.y - pad <= maxY + colliderOffset.y
      else { return false }

      for piece in pieces {
        if CollisionMath.circleIntersectsWorldPolygon(
          circleCenter: candCenter,
          circleRadius: candRadius,
          polygon: piece,
          polygonOffset: colliderOffset,
          buffer: pairMinimumSpacing,
        ) {
          return true
        }
      }
      return false

    // 6. Polygons vs Circle (exact circle-to-local-convex-polygon test)
    case let (.polygons, .circle(colCenter, colRadius)):
      diagnostics?.polygonChecks += 1
      let shiftedCenter = CGPoint(x: colCenter.x + colliderOffset.x, y: colCenter.y + colliderOffset.y)
      for piece in candidate.polygons {
        if CollisionMath.circleIntersectsLocalPolygon(
          circleCenter: shiftedCenter,
          circleRadius: colRadius,
          polygon: piece,
          polygonBasis: candidate.transformBasis,
          buffer: pairMinimumSpacing,
        ) {
          return true
        }
      }
      return false

    // 7. OBB vs Polygons (zero-trig SAT against cached world polygons)
    case let (.obb(candCenter, axisX, axisY, hW, hH), .polygons(minX, minY, maxX, maxY, pieces)):
      diagnostics?.polygonChecks += 1
      let extentX = abs(axisX.dx) * hW + abs(axisY.dx) * hH + pairMinimumSpacing
      let extentY = abs(axisX.dy) * hW + abs(axisY.dy) * hH + pairMinimumSpacing
      guard candCenter.x + extentX >= minX + colliderOffset.x,
            candCenter.x - extentX <= maxX + colliderOffset.x,
            candCenter.y + extentY >= minY + colliderOffset.y,
            candCenter.y - extentY <= maxY + colliderOffset.y
      else { return false }

      return CollisionMath.obbIntersectsWorldPolygons(
        obbCenter: candCenter,
        axisX: axisX,
        axisY: axisY,
        halfWidth: hW,
        halfHeight: hH,
        worldPolygons: pieces,
        offsetB: colliderOffset,
        buffer: pairMinimumSpacing,
      )

    // 8. Polygons vs OBB (zero-trig SAT)
    case let (.polygons, .obb(colCenter, axisX, axisY, hW, hH, _, _, _, _)):
      diagnostics?.polygonChecks += 1
      let shiftedCenter = CGPoint(x: colCenter.x + colliderOffset.x, y: colCenter.y + colliderOffset.y)
      return CollisionMath.localPolygonsIntersectOBB(
        localPolygonsA: candidate.polygons,
        basisA: candidate.transformBasis,
        obbCenter: shiftedCenter,
        axisX: axisX,
        axisY: axisY,
        halfWidth: hW,
        halfHeight: hH,
        buffer: pairMinimumSpacing,
      )

    // 9. Polygons vs Polygons (zero-trig, zero-alloc SAT using cached world geometry + AABB reject)
    case let (.polygons, .polygons(minX, minY, maxX, maxY, pieces)):
      diagnostics?.polygonChecks += 1
      let candPos = candidate.transformBasis.position
      let pad = abs(candidate.boundingRadius) + pairMinimumSpacing
      guard candPos.x + pad >= minX + colliderOffset.x,
            candPos.x - pad <= maxX + colliderOffset.x,
            candPos.y + pad >= minY + colliderOffset.y,
            candPos.y - pad <= maxY + colliderOffset.y
      else { return false }

      return CollisionMath.localPolygonsIntersectWorldPolygons(
        localPolygonsA: candidate.polygons,
        basisA: candidate.transformBasis,
        worldPolygonsB: pieces,
        offsetB: colliderOffset,
        buffer: pairMinimumSpacing,
      )
    }
  }

  /// Returns the nearest periodic offset between two positions in a wrapped tile.
  @inline(__always)
  private static func nearestPeriodicOffset(
    from colliderPosition: CGPoint,
    to candidatePosition: CGPoint,
    tileSize: CGSize,
  ) -> CGPoint {
    guard tileSize.width > 0, tileSize.height > 0 else { return .zero }

    let deltaX = candidatePosition.x - colliderPosition.x
    let deltaY = candidatePosition.y - colliderPosition.y

    let offsetX = (deltaX / tileSize.width).rounded() * tileSize.width
    let offsetY = (deltaY / tileSize.height).rounded() * tileSize.height

    return CGPoint(x: offsetX, y: offsetY)
  }

  /// Avoids `sqrt` when `distanceSquared` cannot possibly improve `minimumSurfaceGap`.
  @inline(__always)
  private static func updateMinimumSurfaceGap(
    distanceSquared: CGFloat,
    combinedRadius: CGFloat,
    minimumSurfaceGap: inout CGFloat,
  ) {
    if minimumSurfaceGap.isFinite {
      let maxUsefulDistance = minimumSurfaceGap + combinedRadius
      if distanceSquared >= maxUsefulDistance * maxUsefulDistance {
        return
      }
    }
    let gap = max(0, distanceSquared.squareRoot() - combinedRadius)
    if gap < minimumSurfaceGap {
      minimumSurfaceGap = gap
    }
  }
}
