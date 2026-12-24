// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI

/// How independent motifs respond around a `BoundarySDF` protected area.
public enum RoomBehavior: Hashable, Sendable {
  /// Sweeps motifs smoothly along the contour normal and tangent, resolving neighbor collisions.
  case flow(movement: CGFloat = 1, bend: CGFloat = 0.86)
  /// Keeps centers anchored while tapering scale and opacity cleanly to the exact silhouette.
  case shrink
  /// Pulls nearby motifs onto the outer rim iso-contour and aligns them tangentially like a wreath or garland.
  /// `blend` (`0...1`) smoothly interpolates from Flow (`0`) to a full decorative Garland wreath (`1`).
  case garland(rimAttraction: CGFloat = 0.82, alignTangent: Bool = true, blend: CGFloat = 1)
  /// Keeps motif geometry in place while softly fading opacity inside the contour.
  case veil(minimumOpacity: CGFloat = 0.12)
}

/// One arbitrary signed-distance protected region for SDF-native Make Room.
public struct SDFRoomRegion: Hashable, Sendable {
  public var boundary: BoundarySDF
  public var reach: CGFloat
  public var amount: CGFloat
  public var behavior: RoomBehavior

  public init(
    boundary: BoundarySDF,
    reach: CGFloat = 64,
    amount: CGFloat = 1,
    behavior: RoomBehavior = .flow(),
  ) {
    self.boundary = boundary
    self.reach = reach.isFinite ? max(1, reach) : 64
    self.amount = amount.isFinite ? max(0, min(2, amount)) : 1
    self.behavior = behavior
  }
}

public extension TesseraComposition.Effect {
  /// Arbitrary SDF-native Make Room supporting Flow, Shrink, Garland Frame, and Veil on any composable
  /// `BoundarySDF` (including typography EDT, Vision foreground cutouts, drawn strokes, and smooth metaballs),
  /// with cached async solving, directional `MotifFootprint` clearance, and 3-pass neighbor redistribution.
  static func makeRoom(
    around regions: [SDFRoomRegion],
    footprints: [UUID: MotifFootprint] = [:],
    keepingUpright: Set<UUID> = [],
    previewingDrag: Bool = false,
  ) -> Self {
    let active = regions.filter { $0.amount > 0 && $0.reach > 0 }
    guard !active.isEmpty else {
      return Self(maximumDisplacement: 0) { _ in [:] }
    }

    let maxReach = active.map { expandedReach($0.reach, amount: $0.amount) }.max() ?? 64
    let solver = SDFRoomSolver(
      regions: active,
      footprints: footprints,
      upright: keepingUpright,
      previewingDrag: previewingDrag,
    )
    var result = Self(maximumDisplacement: maxReach * 2) { copies in
      solver.adjustments(for: copies)
    }
    result.roomKey = .init(fields: [], sdfRegions: active, upright: keepingUpright, previewingDrag: previewingDrag)
    return result
  }

  /// Convenience single-boundary SDF Make Room effect.
  static func makeRoom(
    around boundary: BoundarySDF,
    reach: CGFloat = 64,
    amount: CGFloat = 1,
    behavior: RoomBehavior = .flow(),
    footprints: [UUID: MotifFootprint] = [:],
    keepingUpright: Set<UUID> = [],
    previewingDrag: Bool = false,
  ) -> Self {
    makeRoom(
      around: [SDFRoomRegion(boundary: boundary, reach: reach, amount: amount, behavior: behavior)],
      footprints: footprints,
      keepingUpright: keepingUpright,
      previewingDrag: previewingDrag,
    )
  }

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
    var sdfRegions: [SDFRoomRegion] = []
    let upright: Set<UUID>
    var excluded: Set<UUID> = []
    var previewingDrag: Bool = false
  }
}

extension TesseraComposition.Effect.RoomKey {
  var isDragging: Bool { previewingDrag || fields.contains(where: \.previewingDrag) }

  /// The area that stays clear of tiles, and nothing where shapes only fade in place.
  var opening: FitField.Opening? {
    var bounds: [CGRect] = [], distances: [@Sendable (CGPoint) -> CGFloat] = []
    for field in fields {
      let margin = field.reach * Self.openingMargin
      // Neighboring contours melt together, which reaches a little past both.
      let around = margin + field.reach * 0.1
      bounds += field.openBounds.map { $0.insetBy(dx: -around, dy: -around) }
      distances.append { field.opening($0) - margin }
    }
    for region in sdfRegions {
      if case .veil = region.behavior { continue }
      guard let box = region.boundary.boundingBox else { continue }

      let extra = min(1, max(0, region.amount - 1))
      let margin = region.reach * ((1 + 0.5 * extra) * extra * 0.22 + Self.openingMargin)
      let closing = (1 - min(1, region.amount)) * min(box.width, box.height) / 2
      bounds.append(box.insetBy(dx: -margin, dy: -margin))
      distances.append { region.boundary.distance(at: $0) - margin + closing }
    }
    guard let first = distances.first else { return nil }

    let others = distances.dropFirst()
    return .init(bounds: bounds, distance: { point in others.reduce(first(point)) { min($0, $1(point)) } })
  }

  /// Tiles end this share of the reach before the area, so lettering that fills it never touches them.
  private static let openingMargin: CGFloat = 0.12
}

/// Cached, neighbor-aware, directional-footprint solver for arbitrary `BoundarySDF` regions.
private struct SDFRoomSolver: Sendable {
  let regions: [SDFRoomRegion]
  let footprints: [UUID: MotifFootprint]
  let upright: Set<UUID>
  let previewingDrag: Bool

  private struct MovingMotif {
    let source: TesseraOccurrence
    let radius: CGFloat
    let reach: CGFloat
    let amount: CGFloat
    let influence: CGFloat
    var center: CGPoint
    var turn: CGFloat
    var fit: CGFloat = 1
    var garlandBoost: CGFloat = 1
    let behavior: RoomBehavior
    let regionIndex: Int
  }

  func adjustments(for copies: [TesseraOccurrence]) -> [TesseraOccurrence.ID: TesseraOccurrence.Adjustment] {
    var result: [TesseraOccurrence.ID: TesseraOccurrence.Adjustment] = [:]
    let packing = ease(((copies.first?.alignedCoverage ?? 0) - 0.53) / 0.28)

    for (regionIndex, region) in regions.enumerated() {
      let extra = min(1, max(0, region.amount - 1))
      let strength = min(1, region.amount)
      let reach = region.reach * (1 + 0.5 * extra)
      let clearance = reach * extra * 0.22
      let bounds = region.boundary.boundingBox
      let isMovingBehavior = switch region.behavior {
      case .flow, .garland: true
      case .shrink, .veil: false
      }
      let resolveNeighbors = isMovingBehavior && packing < 1 && !previewingDrag

      var motifs: [MovingMotif] = []
      motifs.reserveCapacity(min(copies.count, 512))

      for copy in copies {
        let radius = max(copy.size.width, copy.size.height) * 0.5
        guard radius > 0, !copy.isPinned || resolveNeighbors else { continue }

        let margin = radius + reach * (resolveNeighbors ? 2.5 : 1.1) + clearance
        if let bounds, !bounds.insetBy(dx: -margin, dy: -margin).contains(copy.center) { continue }

        let d0 = region.boundary.distance(at: copy.center) - clearance
        guard d0 < margin else { continue }

        let proximity = ease(1 - (d0 - radius) / reach)
        var center = copy.center
        var turn: CGFloat = 0
        var garlandBoost: CGFloat = 1
        let canTurn = !upright.contains(copy.symbolID)
        let influence: CGFloat

        switch region.behavior {
        case let .flow(movement, bend):
          let mv = min(1, max(0, movement))
          influence = copy.isPinned ? 0 : strength * mv * proximity * (1 - packing)
          if influence > 0 {
            let size = copy.size
            let elongated = abs(size.width - size.height) / max(1, max(size.width, size.height))
            let heading = copy.rotation.radians + (size.height > size.width ? .pi * 0.5 : 0)
            let mobility = 1 - 0.35 * ease(radius / reach)
            for _ in 0..<7 {
              let d = region.boundary.distance(at: center) - clearance
              if d > reach * 1.35 { break }
              let n = region.boundary.gradient(at: center, epsilon: max(1, reach * 0.03))
              let power = mobility * influence * ease(1 - (d - radius * 0.6) / (reach * 1.22))
              let radial = power * (reach * (0.014 + 0.062 * ease((0.35 - d / reach) / 0.62)) + radius * 0.018)
              let tangent = power * reach * (0.008 + 0.11 * bend) * (0.72 + 0.28 * elongated)
              center.x += radial * n.x - tangent * n.y
              center.y += radial * n.y + tangent * n.x
              if canTurn {
                let targetAngle = atan2(n.x, -n.y) - heading - turn
                turn += power * (0.04 * bend + 0.30 * bend * elongated * sin(2 * targetAngle))
              }
            }
          }

        case let .garland(rimAttraction, alignTangent, blend):
          let g = min(1, max(0, blend))
          let attract = min(1, max(0, rimAttraction))
          let size = copy.size
          let elongated = abs(size.width - size.height) / max(1, max(size.width, size.height))
          let heading = copy.rotation.radians + (size.height > size.width ? .pi * 0.5 : 0)
          let targetD = radius * 0.65 + 4
          let rimBand = ease(1 - abs(d0 - targetD) / (reach * 1.35))
          influence = copy.isPinned ? 0 : strength * max(proximity, rimBand * g) * (1 - packing)
          if influence > 0 {
            let mobility = 1 - 0.35 * ease(radius / reach)
            let steps = previewingDrag ? 4 : 7
            let stepScale: CGFloat = previewingDrag ? 1.65 : 1
            for _ in 0..<steps {
              let d = region.boundary.distance(at: center) - clearance
              if d > reach * 1.45 { break }
              let n = region.boundary.gradient(at: center, epsilon: max(1.5, reach * 0.035))
              // Smoothly blend between outward Flow (g=0) and rim-hugging Garland wreath (g=1).
              let flowPower = mobility * influence * ease(1 - (d - radius * 0.6) / (reach * 1.22))
              let flowRadial = flowPower * (reach * (0.014 + 0.062 * ease((0.35 - d / reach) / 0.62)) + radius * 0.018)
              let flowTangent = flowPower * reach * 0.102 * (0.72 + 0.28 * elongated)

              let localBand = ease(1 - abs(d - targetD) / (reach * 1.25))
              let garlandPull = (targetD - d) * 0.34 * attract * localBand * influence
              let garlandTangent = localBand * influence * reach * 0.025 * (0.6 + 0.4 * elongated)

              let dx =
                ((1 - g) * (flowRadial * n.x - flowTangent * n.y) + g * (garlandPull * n.x - garlandTangent * n.y)) *
                stepScale
              let dy =
                ((1 - g) * (flowRadial * n.y + flowTangent * n.x) + g * (garlandPull * n.y + garlandTangent * n.x)) *
                stepScale
              center.x += dx
              center.y += dy
              if canTurn {
                let targetAngle = atan2(n.x, -n.y) - heading - turn
                let flowTurn = flowPower * (0.034 + 0.26 * elongated * sin(2 * targetAngle))
                let garlandTurn = alignTangent ? localBand * influence * 0.42 * sin(2 * targetAngle) : 0
                turn += ((1 - g) * flowTurn + g * garlandTurn) * stepScale
              }
            }
            let dAfter = region.boundary.distance(at: center) - clearance
            // Bloom rim motifs (+22%) into a clear floral/geometric collar and gently quiet the outer halo behind it.
            let onRim = ease(1 - abs(dAfter - targetD) / max(radius * 1.35, reach * 0.38))
            let behindRim = ease(1 - abs(dAfter - (targetD + reach * 0.65)) / max(radius * 1.2, reach * 0.55)) *
              (1 - onRim)
            garlandBoost = 1 + g * strength * (0.22 * onRim - 0.22 * behindRim)
          }

        case .shrink, .veil:
          influence = 0
        }

        motifs.append(MovingMotif(
          source: copy,
          radius: radius,
          reach: reach,
          amount: strength,
          influence: influence,
          center: center,
          turn: turn,
          garlandBoost: garlandBoost,
          behavior: region.behavior,
          regionIndex: regionIndex,
        ))
      }

      if resolveNeighbors, motifs.contains(where: { $0.influence > 0 }) {
        redistribute(&motifs, reach: reach, bounds: bounds)
      }

      for motif in motifs where !motif.source.isPinned {
        let gap = region.boundary.distance(at: motif.center) - clearance
        guard motif.influence > 0 || gap < motif.radius + reach else { continue }

        let footprint = footprints[motif.source.symbolID] ?? motif.source.footprint
        let effectiveSpan: CGFloat
        if let footprint {
          let n = region.boundary.gradient(at: motif.center, epsilon: max(1, motif.radius * 0.1))
          effectiveSpan = max(
            motif.radius * 0.25,
            footprint.supportRadius(
              size: motif.source.size,
              rotation: Angle.radians(motif.source.rotation.radians + Double(motif.turn)),
              isMirroredX: motif.source.isMirroredX,
              isMirroredY: motif.source.isMirroredY,
              toward: CGPoint(x: -n.x, y: -n.y),
            ),
          )
        } else {
          effectiveSpan = motif.radius
        }

        var scale: CGFloat = 1
        var opacity: Double = 1

        switch region.behavior {
        case let .veil(minOpacity):
          let falloff = ease((gap + effectiveSpan * 0.35) / (effectiveSpan + reach * 0.55))
          opacity = Double(1 - strength * (1 - minOpacity) * (1 - falloff))

        case .flow, .shrink, .garland:
          let isGarland = if case .garland = region.behavior { true } else { false }
          let shoulder: CGFloat = isGarland ? 0.16 : 0.26
          let clear = ease((gap - reach * 0.035) / (effectiveSpan + reach * shoulder))
          let open = 1 - strength * (1 - clear)
          // Allow Garland rim motifs to bloom up to 1.24x; keep Flow/Shrink capped at 1.0x.
          let maxScale: CGFloat = isGarland ? 1.24 : 1.0
          let looseScale = min(maxScale, open * motif.fit * motif.garlandBoost)
          // Fade out tiny slivers instead of leaving pinprick confetti along the rim.
          let visibility = ease((looseScale - 0.28) / 0.30)
          scale = looseScale
          opacity = Double(visibility)

          if packing > 0 {
            let falloff = ease((gap + effectiveSpan * 0.42) / (effectiveSpan + reach * 0.45))
            let a = strength * (1 - falloff)
            scale += packing * (1 - a * 0.45 - scale)
            let dimming = 0.90 + extra * 0.10
            opacity += Double(packing) * (Double(1 - a * dimming) - opacity)
          }
        }

        guard abs(scale - 1) > 0.001 || opacity < 0.999 || motif.influence > 0 else { continue }

        let adj = TesseraOccurrence.Adjustment(
          translation: CGSize(
            width: motif.center.x - motif.source.center.x,
            height: motif.center.y - motif.source.center.y,
          ),
          rotation: .radians(motif.turn),
          scale: max(0, min(1.26, scale)),
          opacity: max(0, min(1, opacity)),
        )
        if let existing = result[motif.source.id] {
          if adj.scale * CGFloat(adj.opacity) < existing.scale * CGFloat(existing.opacity) {
            result[motif.source.id] = adj
          }
        } else {
          result[motif.source.id] = adj
        }
      }
    }

    return result
  }

  private func redistribute(_ motifs: inout [MovingMotif], reach: CGFloat, bounds: CGRect?) {
    let fieldBounds: CGRect
    if let bounds {
      fieldBounds = bounds.insetBy(dx: -reach * 3, dy: -reach * 3)
    } else {
      var minX = CGFloat.greatestFiniteMagnitude, minY = CGFloat.greatestFiniteMagnitude
      var maxX = -CGFloat.greatestFiniteMagnitude, maxY = -CGFloat.greatestFiniteMagnitude
      for m in motifs {
        minX = min(minX, m.center.x); maxX = max(maxX, m.center.x)
        minY = min(minY, m.center.y); maxY = max(maxY, m.center.y)
      }
      fieldBounds = CGRect(
        x: minX - reach,
        y: minY - reach,
        width: max(1, maxX - minX + 2 * reach),
        height: max(1, maxY - minY + 2 * reach),
      )
    }

    let preferredCell = max(max(16, reach / 4), max(fieldBounds.width, fieldBounds.height) / 48)
    for pass in 0..<3 {
      var grid = MultiCellSpatialGrid(
        tileSize: fieldBounds.size,
        preferredCellSize: preferredCell,
        edgeBehavior: .finite,
        expectedColliderCapacity: motifs.count,
      )
      var offsets = Array(repeating: CGSize.zero, count: motifs.count)
      var fits = Array(repeating: CGFloat(1), count: motifs.count)
      for index in motifs.indices where motifs[index].influence > 0 {
        let m = motifs[index]
        grid.insert(
          colliderIndex: index,
          position: CGPoint(x: m.center.x - fieldBounds.minX, y: m.center.y - fieldBounds.minY),
          paddedRadius: m.radius,
        )
      }
      for (index, motif) in motifs.enumerated() {
        let pt = CGPoint(x: motif.center.x - fieldBounds.minX, y: motif.center.y - fieldBounds.minY)
        grid.forEachNeighbor(around: pt, radius: motif.radius) { otherIndex in
          guard motif.influence == 0 || otherIndex < index else { return }

          let other = motifs[otherIndex]
          let dx = motif.center.x - other.center.x
          let dy = motif.center.y - other.center.y
          let contact = (motif.radius + other.radius) * 0.88
          guard dx * dx + dy * dy < contact * contact else { return }

          let original = hypot(
            motif.source.center.x - other.source.center.x,
            motif.source.center.y - other.source.center.y,
          )
          let space = min(original, contact)
          let dist = hypot(dx, dy)
          guard dist < space else { return }

          let correction = (space - dist) * 0.42 / max(dist, 0.01)
          offsets[index].width += dx * correction
          offsets[index].height += dy * correction
          offsets[otherIndex].width -= dx * correction
          offsets[otherIndex].height -= dy * correction
          fits[index] = min(fits[index], dist / space)
          fits[otherIndex] = min(fits[otherIndex], dist / space)
        }
      }
      for index in motifs.indices where motifs[index].influence > 0 {
        let inf = motifs[index].influence
        motifs[index].center.x += offsets[index].width * inf
        motifs[index].center.y += offsets[index].height * inf
        if pass == 2 {
          motifs[index].fit = 1 - (1 - fits[index]) * ease(inf * 2.5)
        }
      }
    }
  }

  @inline(__always)
  private func ease(_ value: CGFloat) -> CGFloat {
    let x = max(0, min(1, value))
    return x * x * (3 - 2 * x)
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

  /// Rectangles around what stays clear.
  var openBounds: [CGRect] {
    (contours.isEmpty ? [area] : contours).map { $0.insetBy(dx: -clearance, dy: -clearance) }
  }

  /// Distance to the edge of the area that is clear, which opens from its middle as the amount grows.
  func opening(_ point: CGPoint) -> CGFloat {
    sample(point).gap + (1 - strength) * min(area.width, area.height) / 2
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
