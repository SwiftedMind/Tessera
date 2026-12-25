// By Dennis Müller

import CoreGraphics
import TesseraCore

package protocol ShapePlacementMaskOptimizing: PlacementMask {
  func shapePlacementMaskValidationResult(
    collisionTransform: CollisionTransform,
    transformBasis: CollisionTransformBasis,
    polygons: [CollisionPolygon],
    mode: ShapePlacementMaskConstraint.Mode,
    centerAlreadyValidated: Bool,
    boundingRadius: CGFloat,
  ) -> ShapePlacementMaskConstraint.ValidationResult
}

/// Shared mask-boundary validation used by organic and grid placement engines.
package enum ShapePlacementMaskConstraint {
  /// Defines how strictly collision geometry must stay inside an alpha mask.
  package enum Mode {
    /// Requires only the placement center point to be inside the mask.
    case centerPoint
    /// Requires sampled collision geometry points to stay inside the mask.
    case sampledCollisionGeometry
  }

  package enum ValidationResult: Equatable {
    case accepted
    case rejectedAtCenterPoint
    case rejectedAtSampledGeometry
  }

  /// Returns `true` when the candidate collision geometry stays inside the mask.
  package static func isPlacementInsideMask(
    _ alphaMask: any PlacementMask,
    collisionTransform: CollisionTransform,
    polygons: [CollisionPolygon],
    mode: Mode,
    centerAlreadyValidated: Bool = false,
    boundingRadius: CGFloat = 0,
  ) -> Bool {
    validationResult(
      alphaMask,
      collisionTransform: collisionTransform,
      polygons: polygons,
      mode: mode,
      centerAlreadyValidated: centerAlreadyValidated,
      boundingRadius: boundingRadius,
    ) == .accepted
  }

  /// Returns the exact stage that rejected the candidate, if any.
  package static func validationResult(
    _ alphaMask: any PlacementMask,
    collisionTransform: CollisionTransform,
    transformBasis: CollisionTransformBasis? = nil,
    polygons: [CollisionPolygon],
    mode: Mode,
    centerAlreadyValidated: Bool = false,
    boundingRadius: CGFloat = 0,
  ) -> ValidationResult {
    let basis = transformBasis ?? CollisionTransformBasis(transform: collisionTransform)
    if let optimizedMask = alphaMask as? any ShapePlacementMaskOptimizing {
      return optimizedMask.shapePlacementMaskValidationResult(
        collisionTransform: collisionTransform,
        transformBasis: basis,
        polygons: polygons,
        mode: mode,
        centerAlreadyValidated: centerAlreadyValidated,
        boundingRadius: boundingRadius,
      )
    }

    return validationResult(
      contains: PlacementMaskContainment.containsFunction(for: alphaMask),
      collisionTransform: collisionTransform,
      transformBasis: basis,
      polygons: polygons,
      mode: mode,
      centerAlreadyValidated: centerAlreadyValidated,
    )
  }

  /// Returns `true` when all required sampled points satisfy the provided inclusion closure.
  package static func isPlacementInsideMask(
    contains: (CGPoint) -> Bool,
    collisionTransform: CollisionTransform,
    polygons: [CollisionPolygon],
    mode: Mode,
    centerAlreadyValidated: Bool = false,
  ) -> Bool {
    validationResult(
      contains: contains,
      collisionTransform: collisionTransform,
      polygons: polygons,
      mode: mode,
      centerAlreadyValidated: centerAlreadyValidated,
    ) == .accepted
  }

  /// Returns the exact stage that rejected the candidate, if any.
  package static func validationResult(
    contains: (CGPoint) -> Bool,
    collisionTransform: CollisionTransform,
    transformBasis: CollisionTransformBasis? = nil,
    polygons: [CollisionPolygon],
    mode: Mode,
    centerAlreadyValidated: Bool = false,
  ) -> ValidationResult {
    if centerAlreadyValidated == false, contains(collisionTransform.position) == false {
      return .rejectedAtCenterPoint
    }
    guard mode == .sampledCollisionGeometry, polygons.isEmpty == false else { return .accepted }

    let basis = transformBasis ?? CollisionTransformBasis(transform: collisionTransform)
    for polygon in polygons {
      for point in polygon.localMaskSamplePoints {
        if contains(basis.apply(to: point)) == false {
          return .rejectedAtSampledGeometry
        }
      }
    }

    return .accepted
  }

  /// Produces mask-validation sample points for transformed collision geometry.
  ///
  /// Sampling includes shape centers, polygon vertices, and edge midpoints.
  package static func sampledPoints(
    collisionTransform: CollisionTransform,
    polygons: [CollisionPolygon],
  ) -> [CGPoint] {
    var sampled: [CGPoint] = [collisionTransform.position]
    sampled.reserveCapacity(1 + polygons.reduce(0) { $0 + $1.localMaskSamplePoints.count })

    for polygon in polygons {
      for point in polygon.localMaskSamplePoints {
        sampled.append(CollisionMath.applyTransform(point, using: collisionTransform))
      }
    }

    return sampled
  }
}

extension MosaicShapeMask: ShapePlacementMaskOptimizing {
  package func shapePlacementMaskValidationResult(
    collisionTransform: CollisionTransform,
    transformBasis: CollisionTransformBasis,
    polygons: [CollisionPolygon],
    mode: ShapePlacementMaskConstraint.Mode,
    centerAlreadyValidated: Bool,
    boundingRadius: CGFloat,
  ) -> ShapePlacementMaskConstraint.ValidationResult {
    if centerAlreadyValidated == false, contains(collisionTransform.position) == false {
      return .rejectedAtCenterPoint
    }
    guard mode == .sampledCollisionGeometry, polygons.isEmpty == false else { return .accepted }

    if fitsInsideExactShape(
      transformBasis: transformBasis,
      polygons: polygons,
      boundingRadius: boundingRadius,
    ) == false {
      return .rejectedAtSampledGeometry
    }

    return .accepted
  }

  private func fitsInsideExactShape(
    transformBasis: CollisionTransformBasis,
    polygons: [CollisionPolygon],
    boundingRadius: CGFloat,
  ) -> Bool {
    if let exactShape {
      switch exactShape {
      case let .circle(circle):
        let centerDeltaX = transformBasis.position.x - circle.center.x
        let centerDeltaY = transformBasis.position.y - circle.center.y
        let centerDistanceSquared = centerDeltaX * centerDeltaX + centerDeltaY * centerDeltaY
        let paddedBoundingRadius = max(0, boundingRadius)
        let maximumInsideDistance = circle.radius - paddedBoundingRadius
        let minimumOutsideDistance = circle.radius + paddedBoundingRadius

        if maximumInsideDistance >= 0,
           centerDistanceSquared <= maximumInsideDistance * maximumInsideDistance {
          return true
        }

        if centerDistanceSquared > minimumOutsideDistance * minimumOutsideDistance {
          return false
        }

        let radiusSquared = circle.radius * circle.radius
        for polygon in polygons {
          for point in polygon.localMaskSamplePoints {
            let transformedPoint = transformBasis.apply(to: point)
            let deltaX = transformedPoint.x - circle.center.x
            let deltaY = transformedPoint.y - circle.center.y
            if deltaX * deltaX + deltaY * deltaY > radiusSquared {
              return false
            }
          }
        }
        return true

      case let .rectangle(rectangle):
        let expandedHalfWidth = rectangle.halfWidth + max(0, boundingRadius)
        let expandedHalfHeight = rectangle.halfHeight + max(0, boundingRadius)
        let deltaX = transformBasis.position.x - rectangle.position.x
        let deltaY = transformBasis.position.y - rectangle.position.y
        let localX = (deltaX * rectangle.cosineRotation + deltaY * rectangle.sineRotation) * rectangle.inverseScale
        let localY = (-deltaX * rectangle.sineRotation + deltaY * rectangle.cosineRotation) * rectangle.inverseScale
        let epsilon: CGFloat = 0.000_1
        if abs(localX - rectangle.localCenter.x) > expandedHalfWidth + epsilon ||
          abs(localY - rectangle.localCenter.y) > expandedHalfHeight + epsilon {
          return false
        }

        for polygon in polygons {
          for point in polygon.localMaskSamplePoints {
            if containsRectanglePoint(
              transformBasis.apply(to: point),
              rectangle: rectangle,
            ) == false {
              return false
            }
          }
        }
        return true
      }
    }

    for polygon in polygons {
      for point in polygon.localMaskSamplePoints {
        if contains(transformBasis.apply(to: point)) == false {
          return false
        }
      }
    }

    return true
  }

  private func containsRectanglePoint(
    _ point: CGPoint,
    rectangle: ExactShape.Rectangle,
  ) -> Bool {
    guard rectangle.inverseScale != 0 else {
      return false
    }

    let deltaX = point.x - rectangle.position.x
    let deltaY = point.y - rectangle.position.y
    let localX = (deltaX * rectangle.cosineRotation + deltaY * rectangle.sineRotation) * rectangle.inverseScale
    let localY = (-deltaX * rectangle.sineRotation + deltaY * rectangle.cosineRotation) * rectangle.inverseScale
    let epsilon: CGFloat = 0.000_1
    return abs(localX - rectangle.localCenter.x) <= rectangle.halfWidth + epsilon &&
      abs(localY - rectangle.localCenter.y) <= rectangle.halfHeight + epsilon
  }
}
