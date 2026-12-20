// By Dennis Müller

import CoreGraphics
import Foundation

public extension TesseraComposition.Effect {
  /// Shrinks copies near a rounded content area while preserving their centers.
  /// Supply the protected rectangle in output points. Amounts above 1 increase clearance, up to 2.
  static func shrink(around area: CGRect, amount: CGFloat = 1) -> Self {
    makeRoom(around: area, amount: amount, movement: 0, bend: nil, keepingUpright: [])
  }

  /// Gently directs nearby copies around a rounded content area, then shrinks any that still intrude.
  /// Animate movement from 0 (Shrink) to 1 (Flow) without losing clearance.
  /// Amount is in 0...2. Above 1 the sweep widens and dense grids fade to clear.
  /// Movement and bend are in 0...1. Pass rendered symbol IDs to preserve their original rotation.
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

  /// A cluster of nearby rounded rectangles with a shared flow distance, in output points.
  /// Adjacent contours blend so that a motif can turn through a gap without flipping direction.
  /// Amounts from 1 to 2 increase reach and clearance beyond the standard sweep.
  struct FlowRegion: Sendable {
    let contours: [CGRect]
    let reach: CGFloat
    let amount: CGFloat

    public init(around contours: [CGRect], reach: CGFloat, amount: CGFloat = 1) {
      self.contours = contours
      self.reach = reach
      self.amount = amount
    }
  }

  /// Animate separated regions independently. Group adjacent shapes in the same region so they
  /// share a contour and spacing pass. Where distant regions overlap, keep the tighter fit.
  /// During a drag, preview the sweep without solving spacing between neighbors. Rebuild with
  /// previewingDrag set to false on release to resolve final positions even if the bounds match.
  static func flow(around regions: [FlowRegion], keepingUpright: Set<UUID> = [], previewingDrag: Bool = false) -> Self {
    let fields = regions.compactMap { region -> RoomField? in
      guard region.reach.isFinite, region.reach > 0, region.amount.isFinite, region.amount > 0 else { return nil }

      let contours = region.contours.filter { !$0.isEmpty && !$0.isInfinite && $0.midX.isFinite && $0.midY.isFinite }
      let bounds = contours.reduce(CGRect.null) { $0.union($1) }
      guard !bounds.isNull, bounds.width.isFinite, bounds.height.isFinite else { return nil }

      return RoomField(area: bounds, amount: region.amount, movement: 1, bend: 0.94,
                       contours: contours, reach: expandedReach(region.reach, amount: region.amount),
                       previewingDrag: previewingDrag)
    }
    var result = Self(maximumDisplacement: 2 * (fields.map(\.reach).max() ?? 0)) { copies in
      var result: [TesseraOccurrence.ID: TesseraOccurrence.Adjustment] = [:]
      for field in fields {
        result.merge(field.adjustments(for: copies, keepingUpright: keepingUpright)) { a, b in
          a.scale * a.opacity <= b.scale * b.opacity ? a : b
        }
      }
      return result
    }
    result.roomKey = .init(fields: fields, upright: keepingUpright)
    return result
  }

  private static func expandedReach(_ reach: CGFloat, amount: CGFloat) -> CGFloat {
    reach * (1 + 0.5 * min(1, max(0, amount - 1)))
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
      amount: amount,
      movement: movement,
      bend: bend.map { $0.isFinite ? max(0, min(1, $0)) : 0 },
      contours: [],
      reach: expandedReach(max(area.width, area.height) / 2, amount: amount),
    )
    // Include stationary neighbors beyond the sweep, even when the frame cuts through the field.
    var result = Self(maximumDisplacement: bend == nil ? 0 : field.reach * 2) { copies in
      field.adjustments(for: copies, keepingUpright: keepingUpright)
    }
    result.roomKey = .init(fields: [field], upright: keepingUpright)
    return result
  }
}

extension TesseraComposition.Effect {
  struct RoomKey: Equatable, Sendable {
    let fields: [RoomField]
    let upright: Set<UUID>
    var excluded: Set<UUID> = []
  }
}

struct RoomField: Equatable, Sendable {
  let area: CGRect
  let amount: CGFloat
  let movement: CGFloat
  let bend: CGFloat?

  let contours: [CGRect]
  let reach: CGFloat
  var previewingDrag = false

  private var extra: CGFloat { min(1, max(0, amount - 1)) }
  private var strength: CGFloat { min(1, amount) }
  private var clearance: CGFloat { reach * extra * 0.22 }

  struct Motif {
    let source: TesseraOccurrence
    let radius: CGFloat
    let originalGap: CGFloat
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
    let resolveNeighbors = bend != nil && packing < 1 && !previewingDrag
    var motifs: [Motif] = []
    for copy in copies {
      let radius = max(copy.size.width, copy.size.height) / 2
      guard radius > 0, !copy.isPinned || resolveNeighbors else { continue }

      let margin = radius + reach * (resolveNeighbors ? 3 : 1) + clearance
      guard contours.isEmpty || area.insetBy(dx: -margin, dy: -margin).contains(copy.center) else { continue }

      let gap = sample(copy.center).gap
      // Retain stationary neighbors as obstacles along the outer edge of the influence band.
      guard gap < margin else { continue }

      let proximity = ease(1 - (gap - radius) / reach)
      // Let the closest motifs lead. This varies the path through intermediate states
      // without changing endpoints or carrying velocity between frames.
      var lead = ease(0.55 - gap / reach) - 0.5
      if !contours.isEmpty {
        // Sweep across a cluster during the transition. The endpoints stay independent of timing.
        let phase = area.width > area.height
          ? abs(copy.center.x - area.midX) / area.width
          : (copy.center.y - area.minY) / (2 * area.height)
        lead += 0.45 - 0.9 * ease(phase * 2)
      }
      let amount = strength + lead * strength * (1 - strength)
      let travel = movement * (1 - 0.65 * (1 - proximity) * (1 - movement))
      let influence = copy.isPinned ? 0 : amount * travel * proximity * (1 - packing)
      var motif = Motif(
        source: copy,
        radius: radius,
        originalGap: gap,
        amount: amount,
        influence: influence,
        center: copy.center,
      )
      if let bend, influence > 0 {
        sweep(&motif, bend: bend, canTurn: !keepingUpright.contains(copy.symbolID))
      }
      motifs.append(motif)
    }
    if resolveNeighbors, motifs.contains(where: { $0.influence > 0 }) {
      redistribute(&motifs)
    }

    var changes: [TesseraOccurrence.ID: TesseraOccurrence.Adjustment] = [:]
    for motif in motifs where !motif.source.isPinned {
      let gap = motif.center == motif.source.center ? motif.originalGap : sample(motif.center).gap
      guard motif.influence > 0 || gap < motif.radius + reach else { continue }

      let shoulder = contours.isEmpty ? 0.12 : 0.28
      let clearance = ease((gap - reach * 0.035) / (motif.radius + reach * shoulder))
      let open = 1 - motif.amount * (1 - clearance)
      let looseScale = open * motif.fit
      // Fade the last few points instead of leaving pinpricks along the rim.
      let visibility = ease((looseScale - (contours.isEmpty ? 0.18 : 0.30)) / 0.30)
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
        let dimming = 0.96 - 0.12 * movement
        opacity += packing * (1 - amount * (dimming + extra * (1 - dimming)) - opacity)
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
    if !contours.isEmpty { return roundedSample(point) }

    let x = (point.x - area.midX) / (area.width / 2)
    let y = (point.y - area.midY) / (area.height / 2)
    let gx = x * x * x * reach / area.width
    let gy = y * y * y * reach / area.height
    let length = sqrt(gx * gx + gy * gy + 0.0009)
    let distance = sqrt(sqrt(x * x * x * x + y * y * y * y))
    return ((distance - 1) * min(area.width, area.height) / 2 - clearance, gx / length, gy / length)
  }

  /// Distance to a rounded rectangle, combined with a smooth minimum. A fixed reach keeps a
  /// long thin shape from displacing motifs across the entire composition.
  private func roundedSample(_ point: CGPoint) -> (gap: CGFloat, nx: CGFloat, ny: CGFloat) {
    var gap = CGFloat.infinity
    var nx: CGFloat = 0
    var ny: CGFloat = 0
    let blend = reach * 0.38
    for rect in contours {
      let corner = min(rect.width, rect.height) * 0.42
      let x = abs(point.x - rect.midX) - rect.width / 2 + corner
      let y = abs(point.y - rect.midY) - rect.height / 2 + corner
      // Even the nearest edge cannot affect the smooth minimum outside this band.
      if max(x, y) - corner >= gap + blend { continue }
      let distance = hypot(max(0, x), max(0, y))
      let next = distance + min(0, max(x, y)) - corner
      let weight = min(1, max(0, 0.5 + 0.5 * (gap - next) / blend))
      guard weight > 0 else { continue }

      let dx = max(0, x) / max(distance, corner * 0.25)
      let dy = max(0, y) / max(distance, corner * 0.25)
      nx += weight * ((point.x < rect.midX ? -dx : dx) - nx)
      ny += weight * ((point.y < rect.midY ? -dy : dy) - ny)
      gap = weight == 1 ? next : gap + (next - gap) * weight - blend * weight * (1 - weight)
    }
    return (gap - clearance, nx, ny)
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
      // Index moving shapes only. Stationary neighbors still act as obstacles, but
      // two stationary shapes never need to be tested against one another.
      for index in motifs.indices where motifs[index].influence > 0 {
        let motif = motifs[index]
        let point = CGPoint(x: motif.center.x - bounds.minX, y: motif.center.y - bounds.minY)
        grid.insert(colliderIndex: index, position: point, paddedRadius: motif.radius)
      }
      for (index, motif) in motifs.enumerated() {
        let point = CGPoint(x: motif.center.x - bounds.minX, y: motif.center.y - bounds.minY)
        grid.forEachNeighbor(around: point, radius: motif.radius) { otherIndex in
          guard motif.influence == 0 || otherIndex < index else { return }

          let other = motifs[otherIndex]
          let dx = motif.center.x - other.center.x
          let dy = motif.center.y - other.center.y
          let contact = (motif.radius + other.radius) * 0.90
          guard dx * dx + dy * dy < contact * contact else { return }

          let original = hypot(
            motif.source.center.x - other.source.center.x,
            motif.source.center.y - other.source.center.y,
          )
          let space = min(original, contact)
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
