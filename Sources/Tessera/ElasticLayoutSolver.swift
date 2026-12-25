// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore
import TesseraPlacementEngines

/// Built-in toroidal elastic push-aside solver for direct canvas manipulation across any layer.
///
/// When dragging, scaling, or rotating an occurrence, neighboring unlocked occurrences gently
/// make room (up to `maxYieldFraction` of their effective radius, propagating across contact rings),
/// while locked symbols stay anchored and interrupted drags recover cleanly.
public struct ElasticLayoutSolver: Sendable {
  public struct Site: Sendable {
    public var index: Int
    public var symbolID: UUID
    public var center: CGPoint
    public var radius: CGFloat
    public var isLocked: Bool

    public init(index: Int, symbolID: UUID, center: CGPoint, radius: CGFloat, isLocked: Bool = false) {
      self.index = index
      self.symbolID = symbolID
      self.center = center
      self.radius = radius
      self.isLocked = isLocked
    }
  }

  public let tileSize: CGSize
  public let wraps: Bool
  public let sites: [Site]
  public let maxYieldFraction: CGFloat
  public let maxRings: Int

  public init(
    snapshot: TesseraSnapshot,
    layerID: UUID? = nil,
    lockedSymbolIDs: Set<UUID> = [],
    maxYieldFraction: CGFloat = 0.42,
    maxRings: Int = 2,
  ) {
    tileSize = snapshot.size
    wraps = snapshot.wrapsPlacements
    self.maxYieldFraction = max(0, min(1, maxYieldFraction))
    self.maxRings = max(1, min(4, maxRings))
    let placements = snapshot.originalPlacements(inLayer: layerID)
    sites = placements.enumerated().map { idx, p in
      Site(
        index: idx,
        symbolID: p.symbolID,
        center: p.displayedCenter,
        radius: max(1, p.radius),
        isLocked: !p.isEditable || lockedSymbolIDs.contains(p.symbolID) || lockedSymbolIDs.contains(p.placedSymbolID),
      )
    }
  }

  /// Resolves a proposed drag of `activeIndex` to `proposedCenter` (with optional `scaleMultiplier`),
  /// returning updated centers for the active occurrence and every nudged neighbor.
  public func solveDrag(
    activeIndex: Int,
    proposedCenter: CGPoint,
    scaleMultiplier: CGFloat = 1,
    padding: CGFloat = 2,
  ) -> [Int: CGPoint] {
    guard sites.indices.contains(activeIndex) else { return [:] }

    var positions = sites.map(\.center)
    let clampedActive = wrapIfNeeded(proposedCenter)
    positions[activeIndex] = clampedActive

    var activeRadii = sites.map(\.radius)
    activeRadii[activeIndex] *= max(0.1, scaleMultiplier)

    var frontier: Set<Int> = [activeIndex]
    var moved: Set<Int> = [activeIndex]

    for _ in 0..<maxRings {
      var nextFrontier: Set<Int> = []
      for mover in frontier {
        let moverPos = positions[mover]
        let moverR = activeRadii[mover]
        for other in sites.indices where other != mover && other != activeIndex && !sites[other].isLocked {
          let otherPos = positions[other]
          let delta = shortestDelta(from: moverPos, to: otherPos)
          let dist = hypot(delta.x, delta.y)
          let required = moverR + activeRadii[other] + padding
          guard dist < required else { continue }

          let nx: CGFloat, ny: CGFloat
          if dist > 0.001 {
            nx = delta.x / dist; ny = delta.y / dist
          } else {
            nx = 1; ny = 0
          }
          let push = required - dist
          let candidate = CGPoint(x: otherPos.x + nx * push, y: otherPos.y + ny * push)

          // Clamp displacement relative to the site's resting home so neighbors yield gracefully and recover.
          let home = sites[other].center
          let fromHome = shortestDelta(from: home, to: candidate)
          let maxYield = sites[other].radius * maxYieldFraction * 2
          let yieldDist = hypot(fromHome.x, fromHome.y)
          let finalPos: CGPoint
          if yieldDist > maxYield, yieldDist > 0.001 {
            let scale = maxYield / yieldDist
            finalPos = wrapIfNeeded(CGPoint(x: home.x + fromHome.x * scale, y: home.y + fromHome.y * scale))
          } else {
            finalPos = wrapIfNeeded(candidate)
          }

          positions[other] = finalPos
          moved.insert(other)
          nextFrontier.insert(other)
        }
      }
      frontier = nextFrontier
      if frontier.isEmpty { break }
    }

    var result: [Int: CGPoint] = [:]
    for idx in moved {
      result[idx] = positions[idx]
    }
    return result
  }

  private func wrapIfNeeded(_ p: CGPoint) -> CGPoint {
    guard wraps, tileSize.width > 0, tileSize.height > 0 else { return p }

    return ShapePlacementWrapping.wrappedPosition(p, in: tileSize)
  }

  private func shortestDelta(from a: CGPoint, to b: CGPoint) -> CGPoint {
    var dx = b.x - a.x
    var dy = b.y - a.y
    if wraps, tileSize.width > 0, tileSize.height > 0 {
      dx -= (dx / tileSize.width).rounded() * tileSize.width
      dy -= (dy / tileSize.height).rounded() * tileSize.height
    }
    return CGPoint(x: dx, y: dy)
  }
}
