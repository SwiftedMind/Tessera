// By Dennis Müller

import CoreGraphics
import Foundation
@testable import Tessera
@testable import TesseraCore
@testable import TesseraPlacementEngines
import Testing

@Test func `seamless wrapping rejects collisions across tile edges`() throws {
  let size = CGSize(width: 100, height: 100)
  let collisionShape = CollisionShape.circle(center: .zero, radius: 10)
  let polygons = CollisionMath.polygons(for: collisionShape)

  let colliderTransform = CollisionTransform(position: CGPoint(x: 5, y: 50), rotation: 0, scale: 1)
  let collider = ShapePlacementEngine.PlacedCollider(
    collisionShape: collisionShape,
    collisionTransform: colliderTransform,
    polygons: polygons,
    boundingRadius: collisionShape.boundingRadius(atScale: colliderTransform.scale),
    minimumSpacing: 0,
  )

  let candidate = try ShapePlacementEngine.PlacedSymbolDescriptor(
    symbolId: #require(UUID(uuidString: "00000000-0000-0000-0000-000000000001")),
    position: CGPoint(x: 95, y: 50),
    rotationRadians: 0,
    scale: 1,
    collisionShape: collisionShape,
  )
  let candidateCollision = ShapePlacementCollision.PlacementCandidate(
    collisionShape: candidate.collisionShape,
    collisionTransform: candidate.collisionTransform,
    polygons: polygons,
    boundingRadius: candidate.collisionShape.boundingRadius(atScale: candidate.collisionTransform.scale),
    minimumSpacing: 0,
  )

  let wrappedOffsets = ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: .seamlessWrapping)
  let isValidWhenWrapped = ShapePlacementCollision.isPlacementValid(
    candidate: candidateCollision,
    existingColliderIndices: [0],
    allColliders: [collider],
    tileSize: size,
    edgeBehavior: .seamlessWrapping,
    wrapOffsets: wrappedOffsets,
  )

  let finiteOffsets = ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: .finite)
  let isValidWhenFinite = ShapePlacementCollision.isPlacementValid(
    candidate: candidateCollision,
    existingColliderIndices: [0],
    allColliders: [collider],
    tileSize: size,
    edgeBehavior: .finite,
    wrapOffsets: finiteOffsets,
  )

  #expect(isValidWhenWrapped == false)
  #expect(isValidWhenFinite == true)
}

@Test func `circle collision fast path skips polygon narrow phase`() {
  let size = CGSize(width: 100, height: 100)
  let collisionShape = CollisionShape.circle(center: .zero, radius: 10)
  let polygons = CollisionMath.polygons(for: collisionShape)

  let colliderTransform = CollisionTransform(position: CGPoint(x: 20, y: 50), rotation: 0, scale: 1)
  let collider = ShapePlacementEngine.PlacedCollider(
    collisionShape: collisionShape,
    collisionTransform: colliderTransform,
    polygons: polygons,
    boundingRadius: collisionShape.boundingRadius(atScale: colliderTransform.scale),
    minimumSpacing: 0,
  )

  let candidateCollision = ShapePlacementCollision.PlacementCandidate(
    collisionShape: collisionShape,
    collisionTransform: CollisionTransform(position: CGPoint(x: 30, y: 50), rotation: 0, scale: 1),
    polygons: polygons,
    boundingRadius: collisionShape.boundingRadius(atScale: 1),
    minimumSpacing: 0,
  )
  let diagnostics = ShapePlacementCollision.Diagnostics()

  let isValid = ShapePlacementCollision.isPlacementValid(
    candidate: candidateCollision,
    existingColliderIndices: [0],
    allColliders: [collider],
    tileSize: size,
    edgeBehavior: .finite,
    wrapOffsets: ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: .finite),
    diagnostics: diagnostics,
  )

  #expect(isValid == false)
  #expect(diagnostics.pairChecks == 1)
  #expect(diagnostics.circleFastPathChecks == 1)
  #expect(diagnostics.polygonChecks == 0)
}

@Test func `mixed shape collision falls back to polygon narrow phase`() {
  let size = CGSize(width: 100, height: 100)
  let candidateShape = CollisionShape.circle(center: .zero, radius: 10)
  let candidatePolygons = CollisionMath.polygons(for: candidateShape)

  let colliderShape = CollisionShape.rectangle(center: .zero, size: CGSize(width: 18, height: 18))
  let colliderTransform = CollisionTransform(position: CGPoint(x: 35, y: 50), rotation: 0, scale: 1)
  let collider = ShapePlacementEngine.PlacedCollider(
    collisionShape: colliderShape,
    collisionTransform: colliderTransform,
    polygons: CollisionMath.polygons(for: colliderShape),
    boundingRadius: colliderShape.boundingRadius(atScale: colliderTransform.scale),
    minimumSpacing: 0,
  )

  let candidateCollision = ShapePlacementCollision.PlacementCandidate(
    collisionShape: candidateShape,
    collisionTransform: CollisionTransform(position: CGPoint(x: 30, y: 50), rotation: 0, scale: 1),
    polygons: candidatePolygons,
    boundingRadius: candidateShape.boundingRadius(atScale: 1),
    minimumSpacing: 0,
  )
  let diagnostics = ShapePlacementCollision.Diagnostics()

  let isValid = ShapePlacementCollision.isPlacementValid(
    candidate: candidateCollision,
    existingColliderIndices: [0],
    allColliders: [collider],
    tileSize: size,
    edgeBehavior: .finite,
    wrapOffsets: ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: .finite),
    diagnostics: diagnostics,
  )

  #expect(isValid == false)
  #expect(diagnostics.pairChecks == 1)
  #expect(diagnostics.circleFastPathChecks == 0)
  #expect(diagnostics.polygonChecks == 1)
}

@Test func `circle collision fast path handles negative scale radii`() {
  let size = CGSize(width: 100, height: 100)
  let collisionShape = CollisionShape.circle(center: .zero, radius: 10)
  let polygons = CollisionMath.polygons(for: collisionShape)

  let candidateCollision = ShapePlacementCollision.PlacementCandidate(
    collisionShape: collisionShape,
    collisionTransform: CollisionTransform(position: CGPoint(x: 20, y: 50), rotation: 0, scale: -1),
    polygons: polygons,
    boundingRadius: collisionShape.boundingRadius(atScale: -1),
    minimumSpacing: 0,
  )
  let colliderTransform = CollisionTransform(position: CGPoint(x: 20, y: 50), rotation: 0, scale: 1)
  let collider = ShapePlacementEngine.PlacedCollider(
    collisionShape: collisionShape,
    collisionTransform: colliderTransform,
    polygons: polygons,
    boundingRadius: collisionShape.boundingRadius(atScale: colliderTransform.scale),
    minimumSpacing: 0,
  )
  let diagnostics = ShapePlacementCollision.Diagnostics()

  let isValid = ShapePlacementCollision.isPlacementValid(
    candidate: candidateCollision,
    existingColliderIndices: [0],
    allColliders: [collider],
    tileSize: size,
    edgeBehavior: .finite,
    wrapOffsets: ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: .finite),
    diagnostics: diagnostics,
  )

  #expect(isValid == false)
  #expect(diagnostics.pairChecks == 1)
  #expect(diagnostics.circleFastPathChecks == 1)
  #expect(diagnostics.polygonChecks == 0)
}

/// The top and bottom vertices miss the contact. Only the flat side reaches the gap, across the seam.
@Test(arguments: [CGFloat(1.5), -1.5])
func `A cutout at the spacing limit touches its wrapped neighbor, even at negative scale`(scale: CGFloat) {
  let shape = CollisionShape.centeredPolygon(points: [
    CGPoint(x: 0, y: -2), CGPoint(x: 3, y: -1), CGPoint(x: 3, y: 1),
    CGPoint(x: 0, y: 2), CGPoint(x: -3, y: 1), CGPoint(x: -3, y: -1),
  ])
  let polygons = CollisionMath.polygons(for: shape)
  let placed = CollisionTransform(position: CGPoint(x: 94, y: 0), rotation: 0, scale: 1)
  let offset = CGPoint(x: -100, y: 0)
  guard case let .polygons(_, _, _, _, pieces) = CollisionMath.prepareWorldGeometry(
    for: shape, transform: placed, polygons: polygons,
  ) else {
    Issue.record("Expected polygon geometry")
    return
  }

  let axisX = CGVector(dx: 1, dy: 0), axisY = CGVector(dx: 0, dy: 1)
  for x in [CGFloat(1.875), 2, 2.125] {
    let candidate = CollisionTransform(position: CGPoint(x: x, y: 0), rotation: 0, scale: scale)
    let basis = CollisionTransformBasis(transform: candidate)
    let touches = x <= 2
    #expect(CollisionMath.localPolygonsIntersectWorldPolygons(
      localPolygonsA: polygons, basisA: basis, worldPolygonsB: pieces, offsetB: offset, buffer: 0.5,
    ) == touches)
    #expect(CollisionMath.obbIntersectsWorldPolygons(
      obbCenter: candidate.position, axisX: axisX, axisY: axisY, halfWidth: 4.5, halfHeight: 3,
      worldPolygons: pieces, offsetB: offset, buffer: 0.5,
    ) == touches)
    #expect(CollisionMath.localPolygonsIntersectOBB(
      localPolygonsA: polygons, basisA: basis, obbCenter: CGPoint(x: -6, y: 0),
      axisX: axisX, axisY: axisY, halfWidth: 3, halfHeight: 2, buffer: 0.5,
    ) == touches)
  }
}

/// At 6.2 the horizontal gap exceeds the spacing, but the tilted edge projections still overlap.
@Test func `Rotated cutouts measure spacing on their own edges`() {
  let shape = CollisionShape.centeredPolygon(points: [
    CGPoint(x: -3, y: -1), CGPoint(x: 3, y: -1), CGPoint(x: 3, y: 1), CGPoint(x: -3, y: 1),
  ])
  let polygons = CollisionMath.polygons(for: shape)
  let placed = CollisionTransform(position: .zero, rotation: .pi / 4, scale: 1)
  guard case let .polygons(_, _, _, _, pieces) = CollisionMath.prepareWorldGeometry(
    for: shape, transform: placed, polygons: polygons,
  ) else {
    Issue.record("Expected polygon geometry")
    return
  }

  for x in [CGFloat(6.2), 6.25] {
    let candidate = CollisionTransform(position: CGPoint(x: x, y: 2.7), rotation: .pi / 4, scale: 1)
    #expect(CollisionMath.localPolygonsIntersectWorldPolygons(
      localPolygonsA: polygons, basisA: CollisionTransformBasis(transform: candidate),
      worldPolygonsB: pieces, buffer: 0.5,
    ) == (x == 6.2))
  }
}
