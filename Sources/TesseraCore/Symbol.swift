// By Dennis Müller

import CoreGraphics
import SwiftUI

/// Canonical Tessera 6.0 alias avoiding module/struct name shadowing in client apps.
public typealias TesseraMotifFootprint = MotifFootprint

/// High-level collision intent for symbols.
public enum Collider: Hashable, Sendable {
  /// Builds a conservative circular collider from a size hint.
  case automatic(size: CGSize)
  /// Uses an explicit collision shape.
  case shape(CollisionShape)
}

/// Named local attachment or negative-space opening published by a symbol for companion layers.
public struct SymbolAnchor: Hashable, Sendable {
  /// Logical role name (for example `"opening"`, `"center"`, `"tip"`, `"orbit"`).
  public var role: String
  /// Local position relative to the symbol's center, in symbol points.
  public var position: CGPoint
  /// Local orientation at this anchor.
  public var angle: Angle
  /// Maximum safe radius in symbol points for an attached companion.
  public var maxRadius: CGFloat

  public init(
    role: String = "opening",
    position: CGPoint = .zero,
    angle: Angle = .zero,
    maxRadius: CGFloat = 12,
  ) {
    self.role = role
    self.position = position
    self.angle = angle
    self.maxRadius = maxRadius.isFinite ? max(0, maxRadius) : 0
  }
}

/// Compact local convex-hull silhouette used for directional Make Room clearance.
///
/// Vertices are stored in normalized symbol space (`-0.5...0.5` along width and height) so
/// elongated motifs can tuck closely along their narrow edge against curved SDF contours.
public struct MotifFootprint: Hashable, Sendable {
  /// Normalized convex-hull vertices in `-0.5...0.5` coordinates.
  public var vertices: [CGPoint]

  public init(vertices: [CGPoint]) {
    self.vertices = vertices
  }

  /// Derives a footprint hull from a `CollisionShape` and reference visual size.
  public static func from(collisionShape: CollisionShape, referenceSize: CGSize) -> Self? {
    let w = max(referenceSize.width, 0.001)
    let h = max(referenceSize.height, 0.001)
    switch collisionShape {
    case let .circle(center, radius):
      guard radius > 0 else { return nil }

      let steps = 12
      let pts = (0..<steps).map { i -> CGPoint in
        let a = CGFloat(i) * (2 * .pi / CGFloat(steps))
        return CGPoint(x: (center.x + cos(a) * radius) / w, y: (center.y + sin(a) * radius) / h)
      }
      return Self(vertices: pts)
    case let .rectangle(center, size):
      guard size.width > 0, size.height > 0 else { return nil }

      let hw = size.width * 0.5, hh = size.height * 0.5
      return Self(vertices: [
        CGPoint(x: (center.x - hw) / w, y: (center.y - hh) / h),
        CGPoint(x: (center.x + hw) / w, y: (center.y - hh) / h),
        CGPoint(x: (center.x + hw) / w, y: (center.y + hh) / h),
        CGPoint(x: (center.x - hw) / w, y: (center.y + hh) / h),
      ])
    case .polygon, .polygons, .anchoredPolygon, .anchoredPolygons, .centeredPolygon, .centeredPolygons:
      let raw = CollisionMath.polygonPointSets(for: collisionShape).flatMap(\.self)
      guard raw.count >= 3 else { return nil }

      let normalized = raw.map { CGPoint(x: $0.x / w, y: $0.y / h) }
      return Self(vertices: convexHull(normalized))
    }
  }

  /// Directional extent (in output points) from a copy's center toward unit `direction`.
  public func supportRadius(
    size: CGSize,
    rotation: Angle,
    isMirroredX: Bool,
    isMirroredY: Bool,
    toward direction: CGPoint,
  ) -> CGFloat {
    guard !vertices.isEmpty else { return max(size.width, size.height) * 0.5 }

    let c = cos(rotation.radians), s = sin(rotation.radians)
    let lx = (c * direction.x + s * direction.y) * size.width * (isMirroredX ? -1 : 1)
    let ly = (c * direction.y - s * direction.x) * size.height * (isMirroredY ? -1 : 1)
    var best: CGFloat = 0
    for pt in vertices {
      best = max(best, pt.x * lx + pt.y * ly)
    }
    return best
  }

  package static func convexHull(_ points: [CGPoint]) -> [CGPoint] {
    let sorted = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
    guard sorted.count >= 3 else { return sorted }

    func cross(_ o: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
      (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
    }
    var lower: [CGPoint] = []
    for p in sorted {
      while lower.count >= 2, cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
      lower.append(p)
    }
    var upper: [CGPoint] = []
    for p in sorted.reversed() {
      while upper.count >= 2, cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
      upper.append(p)
    }
    lower.removeLast()
    upper.removeLast()
    return lower + upper
  }
}

/// Determines how a choice symbol resolves one of its child symbols.
public enum TesseraSymbolChoiceStrategy: Hashable, Sendable {
  /// Picks a child using the child symbol's `weight` as relative probability.
  case weightedRandom
  /// Each child competes independently at a seeded site. Adjusting one weight preserves the
  /// ranking of all other children, provided the site and child order stay the same.
  case stableWeightedRandom
  /// Picks child symbols in deterministic order (`first`, `second`, ... then wrap).
  case sequence
  /// Picks child symbols using caller-provided indices (`indices[0]`, `indices[1]`, ... then wrap).
  case indexSequence([Int])
}

/// Public alias for symbol choice strategies.
public typealias SymbolChoiceStrategy = TesseraSymbolChoiceStrategy

/// Primary symbol API alias.
public typealias Symbol = TesseraSymbol

/// An existing, unmodified bitmap displayed centered at its natural size in points.
/// Supply the same pixels as a decorative resizable image in a fixed frame.
/// Keep effects, labels and other views in the regular symbol builder.
public struct TesseraSymbolImage: Sendable {
  public let image: CGImage
  public let size: CGSize
  public let opacity: Double

  public init(_ image: CGImage, size: CGSize, opacity: Double = 1) {
    self.image = image
    self.size = size
    self.opacity = opacity
  }
}

/// Describes a drawable symbol that can appear inside a tessera tile.
public struct TesseraSymbol: Identifiable, @unchecked Sendable {
  /// Stable identity for the symbol.
  public var id: UUID
  /// Relative probability of being selected during placement as a top-level symbol.
  public var weight: Double
  /// Draw order for generated symbols. Lower values render behind higher values.
  public var zIndex: Double
  /// Rotation range sampled for each placed instance.
  public var allowedRotationRange: ClosedRange<Angle>
  /// Optional per-symbol scale override.
  public var scaleRange: ClosedRange<Double>?
  /// Collision geometry used during overlap checks.
  public var collisionShape: CollisionShape
  /// Strategy used when `choices` contains child symbols.
  public var choiceStrategy: TesseraSymbolChoiceStrategy
  /// Optional seed salt mixed into choice resolution.
  public var choiceSeed: UInt64?
  /// Optional child symbols. When non-empty, one child is resolved for each accepted placement.
  public var choices: [TesseraSymbol]
  /// Maximum number of distinct rendered variants resolved when this symbol uses per-placement context.
  public var variantCount: Int
  /// Compositing blend mode for this symbol.
  public var blendMode: TesseraBlendMode = .normal
  /// Geometric behavior in a destination composition. Ignored during ordinary tile rendering.
  public var artwork: TesseraArtwork = .motif
  /// Optional directional convex-hull footprint for tight SDF Make Room clearance.
  public var footprint: MotifFootprint?
  /// Whether this leaf's artwork follows the layout's axis flips.
  public var allowsMirroring = true
  /// Optional local anchors / negative-space openings exposed to attached companion layers.
  public var anchors: [SymbolAnchor] = []

  package var variantArtwork: (@MainActor (SymbolPlacementContext) -> TesseraArtwork)?
  package var imageProvider: (@MainActor (SymbolPlacementContext, CGFloat) -> TesseraSymbolImage?)?

  /// Offer a ready image for snapshot views that request one. The second argument is
  /// the requested pixels per symbol point. Return nil to keep the normal view.
  /// Vector symbols always draw their own graphic for each placement.
  public func providingImage(
    _ image: @escaping @MainActor (SymbolPlacementContext, CGFloat) -> TesseraSymbolImage?,
  ) -> Self {
    var copy = self
    copy.imageProvider = image
    return copy
  }

  package var artworkNaturalSize: (@MainActor (SymbolPlacementContext) -> CGSize?)?
  package var artworkKey: (@MainActor (SymbolPlacementContext) -> any Hashable & Sendable)?

  /// Share a drawing across Fit measurements and animated journeys. Return a small, immutable
  /// description of everything that determines the view's size and pixels, including its
  /// colors and any placement inputs it uses. Tessera also checks the symbol ID and variant.
  ///
  /// Leave this unset for views whose drawing can change independently of those inputs.
  /// Vector symbols are measured directly and do not use this key.
  ///
  /// If the view has a fixed layout, `naturalSize` can supply its exact unpadded SwiftUI size
  /// in points for new recordings. Include this size in the key. Return `nil` for automatic measurement.
  public func cachingArtwork(
    naturalSize: (@MainActor (SymbolPlacementContext) -> CGSize?)? = nil,
    by key: @escaping @MainActor (SymbolPlacementContext) -> some Hashable & Sendable,
  ) -> Self {
    var copy = self
    copy.artworkNaturalSize = naturalSize
    copy.artworkKey = { key($0) }
    return copy
  }

  /// Optional pure-Sendable vector Scene IR (Phase 5) for unquantized rendering & native SVG/PDF export.
  package var vectorBuilder: (@Sendable (SymbolPlacementContext) -> VectorGraphic)?
  /// Cached static vector graphic when non-parametric.
  package var staticVectorGraphic: VectorGraphic?

  /// Whether this symbol is backed by a pure vector Scene IR.
  public var hasVectorGraphic: Bool {
    staticVectorGraphic != nil || vectorBuilder != nil
  }

  /// Resolves the vector graphic for a given instance context, if vector-backed.
  public func resolvedVectorGraphic(for context: SymbolPlacementContext = .init()) -> VectorGraphic? {
    if let vectorBuilder { return vectorBuilder(context) }
    return staticVectorGraphic
  }

  /// Opt into destination-aware adaptive artwork behavior.
  public func adapting(
    as artwork: TesseraArtwork,
    variants: (@MainActor (SymbolPlacementContext) -> TesseraArtwork)? = nil,
  ) -> Self {
    var copy = self
    copy.artwork = artwork
    if case .connected = artwork { copy.variantArtwork = variants } else { copy.variantArtwork = nil }
    return copy
  }

  /// Attaches a directional convex-hull footprint for tight SDF Make Room clearance.
  public func withFootprint(_ footprint: MotifFootprint?) -> Self {
    var copy = self
    copy.footprint = footprint
    return copy
  }

  /// Attaches local anchors/openings for companion layers.
  public func withAnchors(_ anchors: [SymbolAnchor]) -> Self {
    var copy = self
    copy.anchors = anchors
    return copy
  }

  /// Preserve the reading direction of words, numbers, or logos in a mirrored
  /// layout. The site, scale and rotation still follow the pattern. Apply this
  /// to a drawable leaf and give it a reflection-symmetric collision envelope.
  public func allowsMirroring(_ enabled: Bool) -> Self {
    var copy = self
    copy.allowsMirroring = enabled
    return copy
  }

  /// Sets the symbol-level compositing blend mode.
  public func blendMode(_ mode: TesseraBlendMode) -> Self {
    var copy = self
    copy.blendMode = mode
    return copy
  }

  private let builder: () -> AnyView
  private let contextualBuilder: ((SymbolPlacementContext) -> AnyView)?

  /// Creates a symbol with an explicit collision shape.
  public init(
    id: UUID = UUID(),
    weight: Double = 1,
    zIndex: Double = 0,
    allowedRotationRange: ClosedRange<Angle> = Angle.fullCircle,
    scaleRange: ClosedRange<Double>? = nil,
    collisionShape: CollisionShape,
    blendMode: TesseraBlendMode = .normal,
    @ViewBuilder content: @escaping () -> some View,
  ) {
    self.id = id
    self.weight = weight
    self.zIndex = zIndex
    self.allowedRotationRange = allowedRotationRange
    self.scaleRange = scaleRange
    self.collisionShape = collisionShape
    self.blendMode = blendMode
    choiceStrategy = .weightedRandom
    choiceSeed = nil
    choices = []
    variantCount = 1
    builder = { AnyView(content()) }
    contextualBuilder = nil
  }

  /// Creates an instance-aware symbol whose rendered view can vary across placements.
  public init(
    id: UUID = UUID(),
    weight: Double = 1,
    zIndex: Double = 0,
    allowedRotationRange: ClosedRange<Angle> = Angle.fullCircle,
    scaleRange: ClosedRange<Double>? = nil,
    collisionShape: CollisionShape,
    variantCount: Int = 16,
    blendMode: TesseraBlendMode = .normal,
    @ViewBuilder content: @escaping (SymbolPlacementContext) -> some View,
  ) {
    self.id = id
    self.weight = weight
    self.zIndex = zIndex
    self.allowedRotationRange = allowedRotationRange
    self.scaleRange = scaleRange
    self.collisionShape = collisionShape
    self.blendMode = blendMode
    choiceStrategy = .weightedRandom
    choiceSeed = nil
    choices = []
    self.variantCount = max(1, min(64, variantCount))
    builder = { AnyView(content(SymbolPlacementContext())) }
    contextualBuilder = { context in AnyView(content(context)) }
  }

  /// Convenience initializer that derives a circular collision shape from an approximate size.
  public init(
    id: UUID = UUID(),
    weight: Double = 1,
    zIndex: Double = 0,
    allowedRotationRange: ClosedRange<Angle> = Angle.fullCircle,
    scaleRange: ClosedRange<Double>? = nil,
    approximateSize: CGSize = CGSize(width: 30, height: 30),
    blendMode: TesseraBlendMode = .normal,
    @ViewBuilder content: @escaping () -> some View,
  ) {
    let radius = hypot(approximateSize.width, approximateSize.height) / 2
    self.init(
      id: id,
      weight: weight,
      zIndex: zIndex,
      allowedRotationRange: allowedRotationRange,
      scaleRange: scaleRange,
      collisionShape: .circle(center: .zero, radius: radius),
      blendMode: blendMode,
      content: content,
    )
  }

  /// Creates a choice symbol that resolves one child symbol per accepted placement.
  public init(
    id: UUID = UUID(),
    weight: Double = 1,
    zIndex: Double = 0,
    choiceStrategy: TesseraSymbolChoiceStrategy = .weightedRandom,
    choiceSeed: UInt64? = nil,
    choices: [TesseraSymbol],
  ) {
    self.id = id
    self.weight = weight
    self.zIndex = zIndex
    allowedRotationRange = Angle.fullCircle
    scaleRange = nil
    collisionShape = .circle(center: .zero, radius: 0)
    self.choiceStrategy = choiceStrategy
    self.choiceSeed = choiceSeed
    self.choices = choices
    variantCount = 1
    builder = { AnyView(EmptyView()) }
    contextualBuilder = nil
  }

  /// Creates a pure-vector symbol backed by `VectorGraphic` (supports zero-quantization rendering,
  /// auto-derived collision geometry, native `<defs>`/`<use>` SVG, direct PDF, and ink-plate export).
  public static func vector(
    id: UUID = UUID(),
    weight: Double = 1,
    zIndex: Double = 0,
    rotation: ClosedRange<Angle> = .zero...(.zero),
    scale: ClosedRange<Double>? = nil,
    collider: Collider? = nil,
    blendMode: TesseraBlendMode = .normal,
    graphic: VectorGraphic,
  ) -> Self {
    let resolvedCollision: CollisionShape = switch collider {
    case let .shape(shape):
      shape
    case let .automatic(size):
      .circle(center: .zero, radius: hypot(size.width, size.height) / 2)
    case nil:
      graphic.derivedCollisionShape()
    }
    var symbol = Self(
      id: id,
      weight: weight,
      zIndex: zIndex,
      allowedRotationRange: rotation,
      scaleRange: scale,
      collisionShape: resolvedCollision,
      blendMode: blendMode,
    ) {
      VectorGraphicView(graphic: graphic)
    }
    symbol.staticVectorGraphic = graphic
    symbol.anchors = graphic.anchors
    symbol.footprint = graphic.derivedFootprint()
    return symbol
  }

  /// Creates a continuous parametric vector symbol evaluated per placement without variant-bucket quantization.
  public static func parametric(
    id: UUID = UUID(),
    weight: Double = 1,
    zIndex: Double = 0,
    rotation: ClosedRange<Angle> = .zero...(.zero),
    scale: ClosedRange<Double>? = nil,
    collider: Collider? = nil,
    blendMode: TesseraBlendMode = .normal,
    build: @escaping @Sendable (SymbolPlacementContext) -> VectorGraphic,
  ) -> Self {
    let sample = build(SymbolPlacementContext())
    let resolvedCollision: CollisionShape = switch collider {
    case let .shape(shape):
      shape
    case let .automatic(size):
      .circle(center: .zero, radius: hypot(size.width, size.height) / 2)
    case nil:
      sample.derivedCollisionShape()
    }
    var symbol = Self(
      id: id,
      weight: weight,
      zIndex: zIndex,
      allowedRotationRange: rotation,
      scaleRange: scale,
      collisionShape: resolvedCollision,
      variantCount: 1,
      blendMode: blendMode,
    ) { context in
      VectorGraphicView(graphic: build(context))
    }
    symbol.vectorBuilder = build
    symbol.anchors = sample.anchors
    symbol.footprint = sample.derivedFootprint()
    return symbol
  }

  package var isInstanceAware: Bool {
    contextualBuilder != nil && variantCount > 1 && !hasVectorGraphic
  }

  package func makeView() -> some View {
    builder()
  }

  package func makeView(context: SymbolPlacementContext) -> some View {
    contextualBuilder?(context) ?? builder()
  }
}

public extension Symbol {
  /// Creates a renderable symbol with concise naming.
  init(
    id: UUID = UUID(),
    weight: Double = 1,
    zIndex: Double = 0,
    rotation: ClosedRange<Angle> = .zero...(.zero),
    scale: ClosedRange<Double>? = nil,
    collider: Collider,
    blendMode: TesseraBlendMode = .normal,
    @ViewBuilder content: @escaping () -> some View,
  ) {
    switch collider {
    case let .shape(shape):
      self.init(
        id: id,
        weight: weight,
        zIndex: zIndex,
        allowedRotationRange: rotation,
        scaleRange: scale,
        collisionShape: shape,
        blendMode: blendMode,
        content: content,
      )
    case let .automatic(size):
      self.init(
        id: id,
        weight: weight,
        zIndex: zIndex,
        allowedRotationRange: rotation,
        scaleRange: scale,
        approximateSize: size,
        blendMode: blendMode,
        content: content,
      )
    }
  }

  /// Creates an instance-aware symbol whose rendered content responds to each placement's context.
  init(
    id: UUID = UUID(),
    weight: Double = 1,
    zIndex: Double = 0,
    rotation: ClosedRange<Angle> = .zero...(.zero),
    scale: ClosedRange<Double>? = nil,
    collider: Collider,
    variantCount: Int = 16,
    blendMode: TesseraBlendMode = .normal,
    @ViewBuilder content: @escaping (SymbolPlacementContext) -> some View,
  ) {
    let resolvedCollisionShape: CollisionShape = switch collider {
    case let .shape(shape):
      shape
    case let .automatic(size):
      .circle(center: .zero, radius: hypot(size.width, size.height) / 2)
    }
    self.init(
      id: id,
      weight: weight,
      zIndex: zIndex,
      allowedRotationRange: rotation,
      scaleRange: scale,
      collisionShape: resolvedCollisionShape,
      variantCount: variantCount,
      blendMode: blendMode,
      content: content,
    )
  }

  /// Alias for `allowedRotationRange`.
  var rotation: ClosedRange<Angle> {
    get { allowedRotationRange }
    set { allowedRotationRange = newValue }
  }

  /// Alias for `scaleRange`.
  var scale: ClosedRange<Double>? {
    get { scaleRange }
    set { scaleRange = newValue }
  }

  /// Collision representation.
  var collider: Collider {
    get { .shape(collisionShape) }
    set {
      switch newValue {
      case let .shape(shape):
        collisionShape = shape
      case let .automatic(size):
        let radius = hypot(size.width, size.height) / 2
        collisionShape = .circle(center: .zero, radius: radius)
      }
    }
  }
}

package extension TesseraSymbol {
  var isChoiceSymbol: Bool {
    choices.isEmpty == false
  }

  var renderableLeafSymbols: [TesseraSymbol] {
    guard choices.isEmpty == false else { return [self] }

    return choices.flatMap(\.renderableLeafSymbols)
  }
}

package extension Collection<TesseraSymbol> {
  var uniqueRenderableLeafSymbols: [TesseraSymbol] {
    var seen: Set<UUID> = []
    var result: [TesseraSymbol] = []
    for symbol in self {
      for leafSymbol in symbol.renderableLeafSymbols where seen.insert(leafSymbol.id).inserted {
        result.append(leafSymbol)
      }
    }
    return result
  }

  var renderableLeafLookupByID: [UUID: TesseraSymbol] {
    Dictionary(uniqueKeysWithValues: uniqueRenderableLeafSymbols.map { ($0.id, $0) })
  }
}

public extension Angle {
  /// The full 0°…360° range.
  static var fullCircle: ClosedRange<Angle> { .degrees(0)...(.degrees(360)) }
}
