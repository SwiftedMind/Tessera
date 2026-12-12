// By Dennis Müller

import CoreGraphics
import Foundation

public extension TesseraComposition.Effect {
  /// Shrinks copies near a rounded content area while preserving their centers.
  /// Supply the protected rectangle in output points, including any desired padding.
  static func shrink(around area: CGRect, amount: CGFloat = 1) -> Self {
    makeRoom(around: area, amount: amount, movement: 0, bend: nil, keepingUpright: [])
  }

  /// Gently directs nearby copies around a rounded content area, then shrinks any that still intrude.
  /// Animate movement from 0 (Shrink) to 1 (Flow) without losing clearance.
  /// Amount, movement and bend are in 0...1. Pass rendered symbol IDs to preserve their original rotation.
  static func flow(
    around area: CGRect,
    amount: CGFloat = 1,
    movement: CGFloat = 1,
    bend: CGFloat = 0.86,
    keepingUpright: Set<UUID> = [],
  ) -> Self {
    guard movement.isFinite, movement > 0 else { return .shrink(around: area, amount: amount) }

    return makeRoom(
      around: area,
      amount: amount,
      movement: min(1, movement),
      bend: bend,
      keepingUpright: keepingUpright,
    )
  }

  private static func makeRoom(
    around area: CGRect,
    amount: CGFloat,
    movement: CGFloat,
    bend: CGFloat?,
    keepingUpright: Set<UUID>,
  ) -> Self {
    guard !area.isEmpty, !area.isInfinite, area.midX.isFinite, area.midY.isFinite,
          amount.isFinite, amount > 0 else {
      return Self(maximumDisplacement: 0) { _ in [:] }
    }

    let field = RoomField(
      area: area,
      strength: min(1, amount),
      movement: movement,
      bend: bend.map { $0.isFinite ? max(0, min(1, $0)) : 0 },
    )
    // Include stationary neighbors beyond the sweep, even when the frame cuts through the field.
    return Self(maximumDisplacement: bend == nil ? 0 : field.reach * 2) { copies in
      field.adjustments(for: copies, keepingUpright: keepingUpright)
    }
  }
}

private struct RoomField: Sendable {
  let area: CGRect
  let strength: CGFloat
  let movement: CGFloat
  let bend: CGFloat?

  /// Normalize to the long side so extending the protected area vertically doesn't double the sweep.
  var reach: CGFloat { max(area.width, area.height) / 2 }

  struct Motif {
    let source: TesseraOccurrence
    let radius: CGFloat
    let amount: CGFloat
    let influence: CGFloat
    var center: CGPoint
    var turn: CGFloat = 0
    var fit: CGFloat = 1
  }

  func adjustments(
    for copies: [TesseraOccurrence],
    keepingUpright: Set<UUID>,
  ) -> [TesseraOccurrence.ID: TesseraOccurrence.Adjustment] {
    // Interlocking cells share edges. As the gaps close, transfer the motion into the
    // falloff around the contour, leaving the grid anchored and aligned.
    let packing = ease(((copies.first?.alignedCoverage ?? 0) - 0.53) / 0.28)
    let flows = bend != nil && packing < 1
    var motifs: [Motif] = []
    for copy in copies {
      let radius = max(copy.size.width, copy.size.height) / 2
      guard radius > 0, !copy.isPinned || flows else { continue }

      let gap = sample(copy.center).gap
      // Retain stationary neighbors as obstacles along the outer edge of the influence band.
      guard gap < radius + reach * (flows ? 3 : 1) else { continue }

      let proximity = ease(1 - (gap - radius) / reach)
      // Let the closest motifs lead. This varies the path through intermediate states
      // without changing endpoints or carrying velocity between frames.
      let lead = ease(0.55 - gap / reach) - 0.5
      let amount = strength + lead * strength * (1 - strength)
      let travel = movement * (1 - 0.65 * (1 - proximity) * (1 - movement))
      let influence = copy.isPinned ? 0 : amount * travel * proximity * (1 - packing)
      var motif = Motif(source: copy, radius: radius, amount: amount, influence: influence, center: copy.center)
      if let bend, influence > 0 {
        sweep(&motif, bend: bend, canTurn: !keepingUpright.contains(copy.symbolID))
      }
      motifs.append(motif)
    }
    if flows, !motifs.isEmpty {
      redistribute(&motifs)
    }

    var changes: [TesseraOccurrence.ID: TesseraOccurrence.Adjustment] = [:]
    for motif in motifs where !motif.source.isPinned {
      let gap = sample(motif.center).gap
      guard motif.influence > 0 || gap < motif.radius + reach else { continue }

      let clearance = ease((gap - reach * 0.035) / (motif.radius + reach * 0.12))
      let open = 1 - motif.amount * (1 - clearance)
      let looseScale = open * motif.fit
      // Fade the last few points instead of leaving pinpricks along the rim.
      let visibility = ease((looseScale - 0.18) / 0.30)
      var scale = looseScale
      var opacity = visibility
      if packing > 0 {
        let local = motif.center
        let phase = ((local.x - area.midX) * 3.4 + (local.y - area.midY) * 2.2) / reach
        let wave = movement * (bend ?? 0) * (0.5 + 0.5 * sin(phase + 2 * movement))
        let feather = reach * (0.40 + 0.26 * wave)
        let falloff = ease((gap + motif.radius * 0.42) / (motif.radius + feather))
        let amount = motif.amount * (1 - falloff)
        scale += packing * (1 - amount * (0.55 - 0.41 * movement) - scale)
        opacity += packing * (1 - amount * (0.96 - 0.12 * movement) - opacity)
      }
      guard scale < 1 || opacity < 1 || motif.influence > 0 else { continue }

      changes[motif.source.id] = .init(
        translation: CGSize(
          width: motif.center.x - motif.source.center.x,
          height: motif.center.y - motif.source.center.y,
        ),
        rotation: .radians(motif.turn),
        scale: scale,
        opacity: opacity,
      )
    }
    return changes
  }

  /// A fourth-power contour gives the content room at the corners without square edges.
  /// Soften the gradient near its singularity so a pan through the center cannot flip a visible motif.
  private func sample(_ point: CGPoint) -> (gap: CGFloat, nx: CGFloat, ny: CGFloat) {
    let x = (point.x - area.midX) / (area.width / 2)
    let y = (point.y - area.midY) / (area.height / 2)
    let gx = x * x * x * reach / area.width
    let gy = y * y * y * reach / area.height
    let length = sqrt(gx * gx + gy * gy + 0.0009)
    let distance = sqrt(sqrt(x * x * x * x + y * y * y * y))
    return ((distance - 1) * min(area.width, area.height) / 2, gx / length, gy / length)
  }

  private func sweep(_ motif: inout Motif, bend: CGFloat, canTurn: Bool) {
    let size = motif.source.size
    let elongated = abs(size.width - size.height) / max(1, max(size.width, size.height))
    let heading = motif.source.rotation.radians + (size.height > size.width ? .pi / 2 : 0)
    let phase = (motif.center.y - area.midY) * 2.7 + (motif.center.x - area.midX) * 2.1
    let curl = bend * (0.70 + 0.30 * sin(phase / reach))
    let mobility = 1 - 0.35 * ease(motif.radius / reach)
    // Integrate from the original point on every draw. There is no frame-to-frame simulation state.
    for _ in 0..<8 {
      let (gap, nx, ny) = sample(motif.center)
      let power = mobility * motif.influence * ease(1 - (gap - motif.radius * 0.6) / (reach * 1.22))
      let radial = power * (reach * (0.011 + 0.057 * ease((0.34 - gap / reach) / 0.61)) + motif.radius * 0.015)
      let tangent = power * reach * (0.007 + 0.125 * curl) * (0.72 + 0.28 * elongated)
      motif.center.x += radial * nx - tangent * ny
      motif.center.y += radial * ny + tangent * nx
      if canTurn {
        let angle = atan2(nx, -ny) - heading - motif.turn
        // Choose the nearer axis without snapping the symbol through a half turn.
        motif.turn += power * (0.038 * curl + 0.29 * bend * elongated * (nx * nx + ny * ny) * sin(2 * angle))
      }
    }
  }

  /// Resolve only extra crowding created by Flow. Accumulate a pass before moving any neighbor.
  private func redistribute(_ motifs: inout [Motif]) {
    let bounds = area.insetBy(dx: -reach * 3, dy: -reach * 3)
    for pass in 0..<3 {
      var grid = MultiCellSpatialGrid(
        tileSize: bounds.size,
        preferredCellSize: reach / 4,
        edgeBehavior: .finite,
        expectedColliderCapacity: motifs.count,
      )
      var offsets = Array(repeating: CGSize.zero, count: motifs.count)
      var fits = Array(repeating: CGFloat(1), count: motifs.count)
      for (index, motif) in motifs.enumerated() {
        let point = CGPoint(x: motif.center.x - bounds.minX, y: motif.center.y - bounds.minY)
        grid.forEachNeighbor(around: point, radius: motif.radius) { otherIndex in
          let other = motifs[otherIndex]
          guard motif.influence > 0 || other.influence > 0 else { return }

          let original = hypot(
            motif.source.center.x - other.source.center.x,
            motif.source.center.y - other.source.center.y,
          )
          let space = min(original, (motif.radius + other.radius) * 0.90)
          let dx = motif.center.x - other.center.x
          let dy = motif.center.y - other.center.y
          let distance = hypot(dx, dy)
          guard distance < space else { return }

          let correction = (space - distance) * 0.42 / max(distance, 0.01)
          offsets[index].width += dx * correction
          offsets[index].height += dy * correction
          offsets[otherIndex].width -= dx * correction
          offsets[otherIndex].height -= dy * correction
          fits[index] = min(fits[index], distance / space)
          fits[otherIndex] = min(fits[otherIndex], distance / space)
        }
        grid.insert(colliderIndex: index, position: point, paddedRadius: motif.radius)
      }
      for index in motifs.indices where motifs[index].influence > 0 {
        let influence = motifs[index].influence
        motifs[index].center.x += offsets[index].width * influence
        motifs[index].center.y += offsets[index].height * influence
        if pass == 2 {
          motifs[index].fit = 1 - (1 - fits[index]) * ease(influence * 2.7)
        }
      }
    }
  }

  private func ease(_ value: CGFloat) -> CGFloat {
    let x = max(0, min(1, value))
    return x * x * (3 - 2 * x)
  }
}
