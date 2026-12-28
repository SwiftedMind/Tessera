// By Dennis Müller

import CoreGraphics
import TesseraCore
import TesseraPlacementEngines

/// The exact inputs to a layer's solver, after resolving the seed, Fit spacing and collision shapes.
/// Only raw geometry survives a change of artwork. Each snapshot still binds its own symbols and edits.
struct BasePlacementRequest: Hashable, Sendable {
  let size: CGSize
  let symbols: [ShapePlacementEngine.PlacementSymbolDescriptor]
  let pins: [ShapePlacementEngine.PinnedSymbolDescriptor]
  let edgeBehavior: TesseraEdgeBehavior
  let placement: PlacementModel
  let symmetry: LayerSymmetry
  let region: TesseraResolvedPolygonRegion?
  let seed: UInt64
  /// Only the base reports collision counts. An additional layer's uncounted result can't provide those.
  let recordsDiagnostics: Bool

  struct Result: Sendable {
    let placements: [ShapePlacementEngine.PlacedSymbolDescriptor]
    let diagnostics: ShapePlacementCollision.Diagnostics.Summary
  }

  private static let cache = GeometryCache<Self, Result>(bytes: 4 * 1024 * 1024, count: 16)

  func place(allowedBy mask: (any PlacementMask)?) -> (Result, SnapshotPerformanceDiagnostics.PlacementCache) {
    let reusable = mask == nil && canReuse
    if reusable, let result = Self.cache[self] { return (result, .hit) }

    let diagnostics = ShapePlacementCollision.Diagnostics()
    var generator = SeededGenerator(seed: seed)
    let placements = ShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: symbols,
      pinnedSymbolDescriptors: pins,
      edgeBehavior: edgeBehavior,
      placement: placement,
      symmetry: symmetry,
      region: region,
      alphaMask: mask,
      randomGenerator: &generator,
      diagnostics: recordsDiagnostics ? diagnostics : nil,
    )
    let result = Result(placements: placements, diagnostics: diagnostics.summary())
    // The solver can stop with a partial list when its task is cancelled.
    if reusable, !Task.isCancelled {
      let bytes = inputBytes + placements.count * MemoryLayout<ShapePlacementEngine.PlacedSymbolDescriptor>.stride
      Self.cache.store(result, for: self, bytes: bytes)
    }
    return (result, reusable ? .miss : .bypassed)
  }

  private var canReuse: Bool {
    guard case let .organic(configuration) = placement else { return false }

    let steering = configuration.steering
    let fields = [steering.minimumSpacingMultiplier, steering.scaleMultiplier, steering.rotationMultiplier,
                  steering.rotationOffsetDegrees, steering.opacityMultiplier, steering.morphProgress,
                  steering.colorProgress]
    return fields.allSatisfy { $0?.shape.canReuse ?? true } &&
      steering.speciesWeightBias.values.allSatisfy(\.shape.canReuse)
  }

  /// Placed copies share their collision arrays with the source descriptors. Count those arrays once.
  private var inputBytes: Int {
    func bytes(_ symbol: ShapePlacementEngine.PlacementSymbolDescriptor) -> Int {
      var cost = MemoryLayout.size(ofValue: symbol) + (symbol.renderDescriptor?.collisionShape.polygonBytes ?? 0)
      if case let .indexSequence(indices) = symbol.choiceStrategy { cost += indices.count * MemoryLayout<Int>.stride }
      for choice in symbol.choices { cost += bytes(choice) }
      return cost
    }

    var cost = (region?.points.count ?? 0) * MemoryLayout<CGPoint>.stride
    for symbol in symbols { cost += bytes(symbol) }
    for pin in pins { cost += MemoryLayout.size(ofValue: pin) + pin.collisionShape.polygonBytes }
    return cost
  }
}

private extension PlacementModel.SteeringField.Shape {
  /// Image and distance fields can compare equal by a sampled or caller-supplied ID alone.
  var canReuse: Bool {
    switch self {
    case .imageLuminance, .distanceTo: false
    case let .combined(a, b, _): a.canReuse && b.canReuse
    case .linear, .radial, .wave, .checker, .seamlessNoise, .curlNoise, .vortex: true
    }
  }
}

private extension CollisionShape {
  var polygonBytes: Int {
    switch self {
    case .circle, .rectangle: 0
    case let .polygon(points), let .centeredPolygon(points), let .anchoredPolygon(points, _, _):
      points.count * MemoryLayout<CGPoint>.stride
    case let .polygons(sets), let .centeredPolygons(sets), let .anchoredPolygons(sets, _, _):
      sets.reduce(0) { $0 + MemoryLayout<[CGPoint]>.stride + $1.count * MemoryLayout<CGPoint>.stride }
    }
  }
}
