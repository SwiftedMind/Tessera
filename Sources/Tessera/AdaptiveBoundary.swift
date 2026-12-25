// By Dennis Müller

import SwiftUI

/// A destination owns the protected area. Distances are negative inside, in output points.
/// The same sampling function can describe a union, a rotated caption or an illustration's silhouette.
public struct TesseraBoundary: Sendable {
  /// A frame starts at the edge of the quiet area and grows outwards.
  public struct Outline: Sendable {
    public let path: Path
    public let width: CGFloat
    /// Size repeated ornaments against the full band even as it grows into view.
    public let fullWidth: CGFloat
    public init(path: Path, width: CGFloat, progress: CGFloat = 1) {
      self.path = path
      fullWidth = width
      self.width = width * progress
    }
  }

  public let outline: Outline?
  public let frameProgress: CGFloat
  public let distance: @Sendable (CGPoint) -> CGFloat

  public init(frameProgress: CGFloat = 0, outline: Outline? = nil, distance: @escaping @Sendable (CGPoint) -> CGFloat) {
    self.frameProgress = frameProgress
    self.outline = outline
    self.distance = distance
  }

  /// Keep the scalar values ready for the thousands of samples along a mesh.
  /// Outside a corner, the nearer straight edge already gives the exact distance.
  private struct RoundedBox: Sendable {
    let center: CGPoint
    let half: CGSize
    let radius: CGFloat

    init(_ rect: CGRect, _ radius: CGFloat) {
      center = CGPoint(x: rect.midX, y: rect.midY)
      half = CGSize(width: rect.width / 2, height: rect.height / 2)
      self.radius = max(0, min(radius, min(rect.width, rect.height) / 2))
    }

    func minimum(at point: CGPoint, current: CGFloat) -> CGFloat {
      let x = abs(point.x - center.x) - half.width
      guard x < current else { return current }

      let y = abs(point.y - center.y) - half.height
      guard y < current else { return current }

      if x <= -radius || y <= -radius { return max(x, y) }
      return min(current, hypot(x + radius, y + radius) - radius)
    }
  }

  /// Evaluate the union without invoking an escaping closure for each part.
  /// The axis-aligned box bounds the distance even inside overlapping areas.
  public static func roundedUnion(_ rects: [(rect: CGRect, radius: CGFloat)]) -> Self {
    let boxes = rects.map { RoundedBox($0.rect, $0.radius) }
    return Self { point in
      boxes.reduce(CGFloat.infinity) { $1.minimum(at: point, current: $0) }
    }
  }

  public static func rounded(
    _ rect: CGRect, radius: CGFloat, frameProgress: CGFloat = 0, outline: Outline? = nil,
  ) -> Self {
    let box = RoundedBox(rect, radius)
    return Self(frameProgress: frameProgress, outline: outline) { box.minimum(at: $0, current: .infinity) }
  }
}

/// Drawing commands use a 100 × 100 local square. Resolve colors and variant parameters once,
/// plan in output space, and leave the context and its SwiftUI symbols on the drawing side.
public struct TesseraTile: Sendable {
  public typealias Drawing = @Sendable (inout GraphicsContext) -> Void
  public let occurrence: TesseraOccurrence
  public let boundary: TesseraBoundary
  private let origin: CGPoint
  private let transform: CGAffineTransform

  init(_ copy: TesseraOccurrence, origin: CGPoint, boundary: TesseraBoundary) {
    self.origin = origin
    self.boundary = boundary
    occurrence = copy
    transform = CGAffineTransform(translationX: copy.center.x, y: copy.center.y)
      .rotated(by: copy.rotation.radians)
      .scaledBy(x: copy.size.width / (copy.isMirroredX ? -100 : 100),
                y: copy.size.height / (copy.isMirroredY ? -100 : 100))
      .translatedBy(x: -50, y: -50)
  }

  /// Conservative local clearance for a circular part, including a nonuniform placement.
  public func gap(_ x: CGFloat, _ y: CGFloat) -> CGFloat {
    let p = CGPoint(x: x, y: y).applying(transform)
    return boundary.distance(p) * 100 / max(0.0001, max(occurrence.size.width, occurrence.size.height))
  }

  /// A staggered repeat owns the parts intersecting its cell, including neighbors' exposed edges.
  public func sites(columns: Int, rows: Int, staggered: Bool, radius: CGFloat,
                    origin: CGPoint = .zero) -> [CGPoint] {
    filteredSites(columns: columns, rows: rows, staggered: staggered, radius: radius, origin: origin).visible
  }

  /// nil keeps the original symbol when the boundary removed no sites.
  public func changedSites(columns: Int, rows: Int, staggered: Bool, radius: CGFloat,
                           origin: CGPoint = .zero) -> [CGPoint]? {
    let result = filteredSites(columns: columns, rows: rows, staggered: staggered, radius: radius, origin: origin)
    return result.changed ? result.visible : nil
  }

  private func filteredSites(columns: Int, rows: Int, staggered: Bool, radius: CGFloat,
                             origin: CGPoint) -> (visible: [CGPoint], changed: Bool) {
    guard columns > 0, rows > 0, radius.isFinite, radius > 0, radius <= 200 else { return ([], false) }

    var changed = false

    let dx = 100 / CGFloat(columns), dy = 100 / CGFloat(rows)
    var sites: [CGPoint] = []
    let extraRows = Int(ceil(radius / dy))
    let extraColumns = Int(ceil(radius / dx))
    for row in -extraRows...rows + extraRows {
      let y = origin.y + CGFloat(row) * dy
      guard y + radius > 0, y - radius < 100 else { continue }

      let shift = staggered && !row.isMultiple(of: 2) ? dx * 0.5 : 0
      for column in -extraColumns...columns + extraColumns {
        let x = origin.x + CGFloat(column) * dx + shift
        if x + radius > 0, x - radius < 100 {
          guard gap(x, y) >= radius else { changed = true; continue }

          sites.append(CGPoint(x: x, y: y))
        }
      }
    }
    return (sites, changed)
  }

  /// A routed cell has zero, two or four edge crossings. Adjacent cells share vertex
  /// samples. Four crossings preserve the authored turn, two make a return or a straight.
  public enum Segment: Sendable {
    case turn(corner: Int)
    case straight(vertical: Bool)

    /// Paths start at an edge and extend slightly past it for antialiased joins.
    public func path(side: CGFloat, offset: CGFloat, chamfered: Bool = false) -> Path {
      var path = Path()
      let r = side / 2 + offset
      switch self {
      case let .turn(corner):
        let center = CGPoint(x: corner == 1 || corner == 2 ? side : 0, y: corner >= 2 ? side : 0)
        let angle = Double(corner) * .pi / 2
        if chamfered {
          path.move(to: CGPoint(x: center.x + r * cos(angle), y: center.y + r * sin(angle)))
          path.addLine(to: CGPoint(x: center.x - r * sin(angle), y: center.y + r * cos(angle)))
          return path
        }
        path.addArc(center: center, radius: r, startAngle: .radians(angle - 0.009),
                    endAngle: .radians(angle + .pi / 2 + 0.009), clockwise: false)
      case let .straight(vertical):
        path.move(to: vertical ? CGPoint(x: r, y: -side * 0.004) : CGPoint(x: -side * 0.004, y: r))
        path.addLine(to: vertical ? CGPoint(x: r, y: side * 1.004) : CGPoint(x: side * 1.004, y: r))
      }
      return path
    }
  }

  public struct Route: Sendable {
    public let origin: CGPoint
    public let segment: Segment
    /// Retain the order of parallel lanes when the bend changes direction.
    public let reversed: Bool
  }

  public func routes(divisions: Int, halfWidth: CGFloat, flipped: (Int, Int) -> Bool) -> [Route] {
    guard divisions > 0 else { return [] }

    let side = 100 / CGFloat(divisions)
    let reach = hypot(0.5, 0.5 + halfWidth)
    var vertices = [Bool]()
    for row in 0...divisions {
      for column in 0...divisions {
        let clearance = gap(CGFloat(column) * side, CGFloat(row) * side) / side - reach
        // Odd divisions must alternate *across* cells as well. Choose a common
        // origin before panning, including for mirrored and quarter-turned cells.
        let checker: Bool
        if divisions.isMultiple(of: 2) {
          checker = !(row + column).isMultiple(of: 2)
        } else {
          let point = CGPoint(x: CGFloat(column) * side, y: CGFloat(row) * side).applying(transform)
          let pitch = max(0.0001, occurrence.size.width / CGFloat(divisions))
          let index = floor((point.x - origin.x) / pitch + 0.001) + floor((point.y - origin.y) / pitch + 0.001)
          checker = index.truncatingRemainder(dividingBy: 2) != 0
        }
        vertices.append(clearance > 0 && (checker || clearance < 1.05 * boundary.frameProgress))
      }
    }
    var result: [Route] = []
    for row in 0..<divisions {
      for column in 0..<divisions {
        let p = row * (divisions + 1) + column
        let bits = [vertices[p], vertices[p + 1], vertices[p + divisions + 2], vertices[p + divisions + 1]]
        let origin = CGPoint(x: CGFloat(column) * side, y: CGFloat(row) * side)
        func turn(_ k: Int) { result.append(Route(origin: origin, segment: .turn(corner: k), reversed: bits[k])) }
        let ports = (0..<4).filter { bits[$0] != bits[($0 + 1) % 4] }
        if ports.count == 4 {
          let first = flipped(column, row) ? 1 : 0
          turn(first)
          turn(first + 2)
        } else if ports.count == 2 {
          if ports[1] - ports[0] == 2 {
            result.append(Route(origin: origin, segment: .straight(vertical: ports[0] == 0), reversed: bits[0]))
          } else {
            turn(ports[1] - ports[0] == 3 ? 0 : ports[1])
          }
        }
      }
    }
    return result
  }
}

/// Opt in by construction, independently of the destination. Fields remain unbroken.
/// A planner can return nil to reuse the resolved original away from the boundary.
public enum TesseraArtwork: Sendable {
  case motif
  case upright
  /// A detail positioned in a gap in a connected repeat. It must not drift onto a rerouted strand.
  case accent
  case field
  public typealias Border = @Sendable (inout GraphicsContext, TesseraBoundary.Outline) -> Void
  /// Position in symbol points, measured from its center, to place at the
  /// lower midpoint of a quiet area. It is only consulted on explicit alignment.
  case connected(
    anchor: CGPoint = .zero,
    pitch: CGFloat = 0,
    border: Border? = nil,
    @Sendable (TesseraTile) -> TesseraTile.Drawing?,
  )
}

public extension TesseraSnapshot {
  /// Reference spot in repeat coordinates, including the actual placement and layer transforms.
  var alignmentAnchor: CGPoint? {
    guard renderModel.edgeBehavior == .seamlessWrapping else { return nil }

    func anchor(_ drawing: SnapshotLayerDrawing, _ offset: CGSize) -> CGPoint? {
      guard drawing.hasConnectedArtwork else { return nil }

      for p in drawing.placements {
        guard case let .connected(point, _, _, _) = drawing.artwork[p.renderSymbolId] else { continue }

        return point.applying(CGAffineTransform(
          translationX: p.position.x + offset.width,
          y: p.position.y + offset.height,
        )
        .rotated(by: p.rotationRadians).scaledBy(x: p.scale * p.scaleX, y: p.scale * p.scaleY))
      }
      return nil
    }
    if let point = anchor(renderModel.baseDrawing, renderModel.baseOffset) { return point }
    for layer in renderModel.additionalLayers {
      if let point = anchor(layer.drawing, layer.offset) { return point }
    }
    return nil
  }

  var hasPatternLayers: Bool { !renderModel.additionalLayers.isEmpty }

  /// A lifted copy is identified by its base-layer placement. A layered
  /// composition needs a layer-qualified identifier before it can support lifting.
  var canLiftMotifs: Bool {
    !hasPatternLayers && renderModel.baseDrawing.artwork.values.contains {
      switch $0 {
      case .motif, .upright: true
      case .accent, .field, .connected: false
      }
    }
  }

  /// How many times its own size the largest copy is drawn. Pictures of symbols need this many pixels to stay sharp.
  var largestScale: CGFloat {
    renderModel.additionalLayers.reduce(renderModel.baseDrawing.largestScale) { max($0, $1.drawing.largestScale) }
  }

  var hasArtworkBorder: Bool {
    renderModel.baseDrawing.border != nil || renderModel.additionalLayers.contains { $0.drawing.border != nil }
  }

  /// Keep lettering and other directional subjects at the angle chosen in the editor.
  var uprightArtwork: Set<UUID> {
    renderModel.additionalLayers.reduce(into: renderModel.baseDrawing.upright) { $0.formUnion($1.drawing.upright) }
  }

  /// Only actually placed geometry counts. A menu choice may contain unused variants.
  var hasConnectedArtwork: Bool {
    renderModel.baseDrawing.hasConnectedArtwork ||
      renderModel.additionalLayers.contains { $0.drawing.hasConnectedArtwork }
  }

  /// A fixed field neither moves nor vetoes independent motifs or planners on other layers.
  var supportsMakeRoom: Bool {
    renderModel.baseDrawing.respondsToRoom ||
      renderModel.additionalLayers.contains { $0.drawing.respondsToRoom }
  }
}

extension TesseraComposition.Effect {
  /// Only the ordinary copies participate in the cached spacing solve. Keep the
  /// original key for this subset and never cache drawing closures or colors.
  func excluding(_ ids: Set<UUID>) -> Self {
    guard !ids.isEmpty else { return self }

    var filtered = Self(maximumDisplacement: maximumDisplacement) { copies in
      adjustments(copies.filter { $0.isPinned || !ids.contains($0.symbolID) })
    }
    filtered.roomKey = roomKey
    filtered.roomKey?.excluded = ids
    return filtered
  }
}

extension TesseraComposition {
  var protectedArea: TesseraBoundary? {
    guard let boundary, reservesBorder, let width = boundary.outline?.width else { return boundary }

    return TesseraBoundary(frameProgress: boundary.frameProgress) { boundary.distance($0) - width }
  }
}

extension SnapshotLayerDrawing {
  /// Perform the inexpensive topology pass only on visible copies. Adjacent copies
  /// sample the very same boundary in output points, even during direct manipulation.
  func transition(
    _ copy: TesseraOccurrence,
    origin: CGPoint,
    boundary: TesseraBoundary,
    styles: [SnapshotRenderSymbolKey: TesseraArtwork],
    pitch: CGFloat,
  ) -> TesseraTile.Drawing? {
    guard !copy.isPinned else { return nil }

    if case .accent = artwork[copy.symbolID], pitch > 0 {
      // Keep the entire footprint clear of the return bends and, for Frame, the extra rim.
      let reach = pitch * (0.85 + 1.05 * boundary.frameProgress) + hypot(copy.size.width, copy.size.height) / 2
      if boundary.distance(copy.center) < reach { return { _ in }}
      return nil
    }
    guard case let .connected(_, _, _, plan) = artwork[copy.symbolID] else { return nil }

    let extent = max(copy.size.width, copy.size.height)
    let distance = boundary.distance(copy.center)
    if distance > 3 * extent { return nil }
    if distance < -extent { return { _ in }}
    let tile = TesseraTile(copy, origin: origin, boundary: boundary)
    if let count = variantCounts[copy.symbolID], case let .generated(p, _) = entries[copy.id.placement] {
      let bucket = Self.variantBucket(for: p, variantCount: count)
      if case let .connected(_, _, _, resolved) = styles[.generatedVariant(copy.symbolID, bucket)] {
        return resolved(tile)
      }
    }
    return plan(tile)
  }
}
