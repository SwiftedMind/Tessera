// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore
import TesseraPlacementEngines

/// Plans all placement layers (base + mosaics) and assembles a render-ready snapshot.
struct MosaicPlacementPlanner {
  /// Immutable request inputs for one snapshot computation.
  struct Inputs {
    var pattern: Pattern
    var mode: Mode
    var resolvedSize: CGSize
    var resolvedSeed: UInt64
    var region: Region
    var regionRendering: RegionRendering
    var pinnedSymbols: [PinnedSymbol]
  }

  var inputs: Inputs

  typealias Layout = (base: [SnapshotPlacementDescriptor], layers: [SnapshotPatternLayer])

  /// Motions can rearrange the shapes in a fixed region without rebuilding its
  /// mask, drawing order, artwork variants or fingerprint for every step.
  struct FixedRegion: Sendable {
    private let planner: MosaicPlacementPlanner
    private let edgeBehavior: TesseraEdgeBehavior
    private let region: TesseraResolvedPolygonRegion?
    private let mask: (any PlacementMask)?

    init(_ snapshot: TesseraSnapshot, pattern: Pattern, pins: [PinnedSymbol]) {
      let model = snapshot.renderModel
      planner = MosaicPlacementPlanner(inputs: .init(
        pattern: pattern, mode: snapshot.mode, resolvedSize: snapshot.size,
        resolvedSeed: snapshot.requestKey.resolvedSeed,
        region: model.region, regionRendering: model.regionRendering, pinnedSymbols: pins,
      ))
      edgeBehavior = model.edgeBehavior
      region = model.resolvedRegion
      mask = planner.baseMask(globalMask: model.resolvedGlobalAlphaMask, mosaicMasks: model.mosaics.map(\.mask))
    }

    /// Only placement changes. All layers share the region and exclusions of the first frame.
    func layout(for pattern: Pattern) async throws -> Layout {
      var frame = planner
      frame.inputs.pattern = pattern
      let base = frame.placeBaseLayer(edgeBehavior: edgeBehavior, resolvedRegion: region, baseAllowedMask: mask)
      try Task.checkCancellation()
      let layers = try await frame.placeAdditionalLayers(
        edgeBehavior: edgeBehavior, resolvedRegion: region, baseAllowedMask: mask,
        baseSymbols: base.symbols, basePlacedDescriptors: base.rawPlacements,
      )
      return (base.placements, layers)
    }
  }

  /// Computes one deterministic snapshot from the provided planner inputs.
  @concurrent
  func makeSnapshot(
    adjustment: TesseraRenderer.PlacementAdjustment? = nil,
    measurements: TesseraRenderer.FitMeasurements.Use? = nil,
    preparingArtwork prepare: TesseraRenderer.ArtworkPreparation? = nil,
    onEvent: @Sendable (TesseraComputationEvent) -> Void,
  ) async throws -> TesseraSnapshot {
    let startedAt = ContinuousClock.now
    try Task.checkCancellation()
    let edgeBehavior = resolvedEdgeBehavior(mode: inputs.mode, region: inputs.region)
    let resolvedRegion = inputs.region.resolvedPolygon(in: inputs.resolvedSize)
    let resolvedGlobalAlphaMask: TesseraAlphaMask? = if inputs.region.isAlphaMask {
      await MainActor.run {
        inputs.region.resolvedAlphaMask(in: inputs.resolvedSize)
      }
    } else {
      nil
    }

    let maskPreparation = try await prepareMosaicAndBaseMasks(
      globalMask: resolvedGlobalAlphaMask,
      onEvent: onEvent,
    )

    onEvent(.placingMosaics(completed: 0, total: inputs.pattern.mosaics.count))
    let mosaicPlacements = try await placeMosaicLayers(
      placementMasks: maskPreparation.mosaicPlacementMasks,
      mosaicMasks: maskPreparation.mosaicMasks,
      maskPreparationDurations: maskPreparation.mosaicMaskPreparationDurations,
      edgeBehavior: edgeBehavior,
      resolvedRegion: resolvedRegion,
      onEvent: onEvent,
    )

    try Task.checkCancellation()
    onEvent(.placingBaseSymbols)
    let basePlacement = placeBaseLayer(
      edgeBehavior: edgeBehavior,
      resolvedRegion: resolvedRegion,
      baseAllowedMask: maskPreparation.baseAllowedMask,
    )
    try Task.checkCancellation()
    let requestKey = makeRequestKey()
    let fingerprint = TesseraFingerprint(
      rawValue: TesseraFingerprintBuilder.fingerprint(
        pattern: inputs.pattern,
        requestKey: requestKey,
      ),
    )
    // Pins share the base draw order for a single layer. Otherwise they sit above every layer.
    let separatePins = !inputs.pinnedSymbols.isEmpty && (!mosaicPlacements.layers.isEmpty ||
      inputs.pattern.additionalLayers.contains { layer in
        !layer.symbols.isEmpty ||
          !TesseraPlacementResolver.resolve(symbols: layer.symbols, placement: layer.placement).symbols.isEmpty
      })
    var snapshot = TesseraSnapshot(
      mode: inputs.mode,
      size: inputs.resolvedSize,
      fingerprint: fingerprint,
      requestKey: requestKey,
      renderModel: SnapshotRenderModel(
        edgeBehavior: edgeBehavior,
        region: inputs.region,
        regionRendering: inputs.regionRendering,
        baseDrawing: SnapshotLayerDrawing(
          symbols: basePlacement.symbols,
          placements: basePlacement.placements,
          pins: separatePins ? [] : inputs.pinnedSymbols,
          copiesPerSet: copiesPerSet(placement: inputs.pattern.placement, symmetry: inputs.pattern.symmetry),
        ),
        baseOffset: inputs.pattern.offset,
        baseBlendMode: inputs.pattern.blendMode,
        mosaics: mosaicPlacements.layers,
        pinOverlay: separatePins ? SnapshotLayerDrawing(symbols: [], placements: [], pins: inputs.pinnedSymbols) : nil,
        resolvedRegion: resolvedRegion,
        resolvedGlobalAlphaMask: resolvedGlobalAlphaMask,
        performanceDiagnostics: SnapshotPerformanceDiagnostics(
          baseLayer: basePlacement.diagnostics,
          mosaicLayers: mosaicPlacements.diagnostics,
        ),
      ),
    )
    // Clients use this diagnostic to decide whether another placement attempt is affordable.
    // Don't charge their own edits or the main-actor drawing of Fit masks to the solver.
    let initialPlanning = startedAt.duration(to: .now)
    var obstacles = basePlacement.rawPlacements
    if case let .base(edit) = adjustment {
      snapshot = edit(snapshot)
      if !inputs.pattern.additionalLayers.isEmpty {
        obstacles = Self.placedDescriptors(
          of: snapshot.renderModel.baseDrawing.placements, symbols: snapshot.renderModel.baseDrawing.sourceSymbols,
        )
      }
    }

    try Task.checkCancellation()
    let additionalStart = ContinuousClock.now
    snapshot.renderModel.additionalLayers = try await placeAdditionalLayers(
      edgeBehavior: edgeBehavior,
      resolvedRegion: resolvedRegion,
      baseAllowedMask: maskPreparation.baseAllowedMask,
      baseSymbols: snapshot.renderModel.baseDrawing.sourceSymbols,
      basePlacedDescriptors: obstacles,
    )
    let elapsed = (initialPlanning + additionalStart.duration(to: .now)).components
    snapshot.renderModel.performanceDiagnostics.computationDurationSeconds =
      Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    if case let .all(edit) = adjustment { snapshot = edit(snapshot) }
    try Task.checkCancellation()
    if let prepare {
      await prepare(snapshot)
      try Task.checkCancellation()
    }
    return try await snapshot.applyingFit(inputs.pattern.fit, measurements: measurements)
  }

  /// Re-plans additional layers against the edited base placements in `snapshot` (including manual moves,
  /// copies, substitutions, and transforms) so `.avoidPreviousLayers` layers avoid where Layer 1 shapes sit now.
  @concurrent
  func rebuildAdditionalLayers(in snapshot: TesseraSnapshot) async throws -> TesseraSnapshot {
    guard inputs.pattern.additionalLayers.isEmpty == false else { return snapshot }

    let edgeBehavior = resolvedEdgeBehavior(mode: inputs.mode, region: inputs.region)
    let resolvedRegion = inputs.region.resolvedPolygon(in: inputs.resolvedSize)
    let resolvedGlobalAlphaMask: TesseraAlphaMask? = if inputs.region.isAlphaMask {
      await MainActor.run {
        inputs.region.resolvedAlphaMask(in: inputs.resolvedSize)
      }
    } else {
      nil
    }
    let maskPreparation = try await prepareMosaicAndBaseMasks(
      globalMask: resolvedGlobalAlphaMask,
      onEvent: { _ in },
    )
    let editedBaseDescriptors = Self.placedDescriptors(
      of: snapshot.renderModel.baseDrawing.placements, symbols: snapshot.renderModel.baseDrawing.sourceSymbols,
    )
    try Task.checkCancellation()
    let rebuiltLayers = try await placeAdditionalLayers(
      edgeBehavior: edgeBehavior,
      resolvedRegion: resolvedRegion,
      baseAllowedMask: maskPreparation.baseAllowedMask,
      baseSymbols: snapshot.renderModel.baseDrawing.sourceSymbols,
      basePlacedDescriptors: editedBaseDescriptors,
    )
    var updated = snapshot
    updated.renderModel.additionalLayers = rebuiltLayers
    return try await updated.applyingFit(inputs.pattern.fit)
  }

  /// Finished placements the way the planner sees them, for planning more around them.
  static func placedDescriptors(
    of placements: [SnapshotPlacementDescriptor], symbols: [Symbol],
  ) -> [ShapePlacementEngine.PlacedSymbolDescriptor] {
    let leaves = symbols.renderableLeafLookupByID
    return placements.enumerated().compactMap { index, placement in
      guard placement.opacity > 0, let leaf = leaves[placement.renderSymbolId] else { return nil }

      return ShapePlacementEngine.PlacedSymbolDescriptor(
        symbolId: placement.symbolId,
        renderSymbolId: placement.renderSymbolId,
        zIndex: placement.zIndex,
        sourceOrder: index,
        position: placement.position,
        rotationRadians: placement.rotationRadians,
        scale: abs(placement.scale) * max(abs(placement.scaleX), abs(placement.scaleY)),
        scaleX: placement.scaleX,
        scaleY: placement.scaleY,
        opacity: placement.opacity,
        clipRect: placement.clipRect,
        collisionShape: leaf.collisionShape,
      )
    }
  }
}

extension MosaicPlacementPlanner {
  /// Internal test hook for regression coverage of occupancy estimation.
  static func testingEstimatedFilledFraction(
    in canvasSize: CGSize,
    bounds: CGRect,
    sampleGridSide: Int,
    contains: (CGPoint) -> Bool,
  ) -> Double {
    estimatedFilledFraction(
      in: canvasSize,
      bounds: bounds,
      sampleGridSide: sampleGridSide,
      contains: contains,
    )
  }
}

extension MosaicPlacementPlanner {
  /// Placement mask for one mosaic, optionally intersected with a global alpha mask region.
  struct MosaicPlacementMask: PlacementMask {
    var shapeMask: MosaicShapeMask
    var globalMask: TesseraAlphaMask?
    var cachedFilledFraction: Double
    var cachedFilledBounds: CGRect?

    init(shapeMask: MosaicShapeMask, globalMask: TesseraAlphaMask?) {
      self.shapeMask = shapeMask
      self.globalMask = globalMask

      let shapeBounds = shapeMask.filledBounds()
      if let globalMask {
        let globalBounds = globalMask.filledBounds()
        let intersection = shapeBounds.flatMap { shapeBounds in
          globalBounds?.intersection(shapeBounds)
        }
        if let intersection, intersection.isNull == false, intersection.isEmpty == false {
          cachedFilledBounds = intersection
          cachedFilledFraction = MosaicPlacementPlanner.estimatedFilledFraction(
            in: shapeMask.size,
            bounds: intersection,
            sampleGridSide: 56,
          ) { point in
            shapeMask.contains(point) && globalMask.contains(point)
          }
        } else {
          cachedFilledBounds = nil
          cachedFilledFraction = 0
        }
      } else {
        cachedFilledBounds = shapeBounds
        cachedFilledFraction = shapeMask.filledFraction
      }
    }

    func contains(_ point: CGPoint) -> Bool {
      guard shapeMask.contains(point) else { return false }

      if let globalMask {
        return globalMask.contains(point)
      }
      return true
    }

    var filledFraction: Double {
      cachedFilledFraction
    }

    func filledBounds() -> CGRect? {
      cachedFilledBounds
    }
  }

  /// Placement mask for the base layer (global region minus all mosaic areas).
  struct BaseAllowedPlacementMask: PlacementMask {
    struct ExcludedMosaic {
      var bounds: CGRect
      var mask: MosaicShapeMask
    }

    var canvasSize: CGSize
    var globalMask: TesseraAlphaMask?
    var excludedMosaics: [ExcludedMosaic]
    var cachedFilledFraction: Double
    var cachedFilledBounds: CGRect?

    init(canvasSize: CGSize, globalMask: TesseraAlphaMask?, mosaicMasks: [MosaicShapeMask]) {
      let localMosaicMasks = mosaicMasks
      let localExcludedMosaics = localMosaicMasks.compactMap { mosaicMask -> ExcludedMosaic? in
        guard let bounds = mosaicMask.filledBounds() else { return nil }

        return ExcludedMosaic(bounds: bounds, mask: mosaicMask)
      }
      let estimatedFraction = MosaicPlacementPlanner.estimatedFilledFraction(
        in: canvasSize,
        bounds: CGRect(origin: .zero, size: canvasSize),
        sampleGridSide: 96,
      ) { point in
        if let globalMask, globalMask.contains(point) == false {
          return false
        }
        for excludedMosaic in localExcludedMosaics {
          guard excludedMosaic.bounds.contains(point) else { continue }

          if excludedMosaic.mask.contains(point) {
            return false
          }
        }
        return true
      }

      self.canvasSize = canvasSize
      self.globalMask = globalMask
      excludedMosaics = localExcludedMosaics
      cachedFilledFraction = estimatedFraction
      if estimatedFraction <= 0 {
        cachedFilledBounds = nil
      } else {
        cachedFilledBounds = globalMask?.filledBounds() ?? CGRect(origin: .zero, size: canvasSize)
      }
    }

    func contains(_ point: CGPoint) -> Bool {
      guard point.x >= 0, point.x <= canvasSize.width, point.y >= 0, point.y <= canvasSize.height else {
        return false
      }

      if let globalMask, globalMask.contains(point) == false {
        return false
      }
      for excludedMosaic in excludedMosaics {
        guard excludedMosaic.bounds.contains(point) else { continue }

        if excludedMosaic.mask.contains(point) {
          return false
        }
      }
      return true
    }

    var filledFraction: Double {
      cachedFilledFraction
    }

    func filledBounds() -> CGRect? {
      cachedFilledBounds
    }
  }

  private func baseMask(globalMask: TesseraAlphaMask?, mosaicMasks: [MosaicShapeMask]) -> (any PlacementMask)? {
    guard !mosaicMasks.isEmpty else { return globalMask }

    return BaseAllowedPlacementMask(
      canvasSize: inputs.resolvedSize, globalMask: globalMask, mosaicMasks: mosaicMasks,
    )
  }

  @concurrent
  func prepareMosaicAndBaseMasks(
    globalMask: TesseraAlphaMask?,
    onEvent: @Sendable (TesseraComputationEvent) -> Void,
  ) async throws -> (
    mosaicMasks: [MosaicShapeMask],
    mosaicMaskPreparationDurations: [Double],
    mosaicPlacementMasks: [MosaicPlacementMask],
    baseAllowedMask: (any PlacementMask)?,
  ) {
    let mosaics = inputs.pattern.mosaics
    guard mosaics.isEmpty == false else {
      return (
        mosaicMasks: [],
        mosaicMaskPreparationDurations: [],
        mosaicPlacementMasks: [],
        baseAllowedMask: globalMask,
      )
    }

    onEvent(.preparingMasks(completed: 0, total: mosaics.count))
    let rawMasks = try await buildRawMosaicShapeMasks(
      mosaics: mosaics,
      onEvent: onEvent,
    )
    let mosaicMasks = rawMasks.map(\.mask)
    let mosaicPlacementMasks = mosaicMasks.map { mosaicMask in
      MosaicPlacementMask(
        shapeMask: mosaicMask,
        globalMask: globalMask,
      )
    }
    return (
      mosaicMasks: mosaicMasks,
      mosaicMaskPreparationDurations: rawMasks.map(\.durationSeconds),
      mosaicPlacementMasks: mosaicPlacementMasks,
      baseAllowedMask: baseMask(globalMask: globalMask, mosaicMasks: mosaicMasks),
    )
  }

  /// Builds raw shape masks in parallel before declaration-order overlap resolution.
  @concurrent
  func buildRawMosaicShapeMasks(
    mosaics: [Mosaic],
    onEvent: @Sendable (TesseraComputationEvent) -> Void,
  ) async throws -> [(mask: MosaicShapeMask, durationSeconds: Double)] {
    var rawMasks = [(mask: MosaicShapeMask, durationSeconds: Double)?](repeating: nil, count: mosaics.count)
    var completed = 0

    try await withThrowingTaskGroup(of: (Int, MosaicShapeMask, Double).self) { group in
      for (index, mosaic) in mosaics.enumerated() {
        group.addTask {
          try Task.checkCancellation()
          let startedAt = Date().timeIntervalSinceReferenceDate
          let mask = MosaicShapeMask(
            mosaicMask: mosaic.mask,
            canvasSize: inputs.resolvedSize,
          )
          return (
            index,
            mask,
            Date().timeIntervalSinceReferenceDate - startedAt,
          )
        }
      }

      for try await (index, rawMask, durationSeconds) in group {
        rawMasks[index] = (mask: rawMask, durationSeconds: durationSeconds)
        completed += 1
        onEvent(.preparingMasks(completed: completed, total: mosaics.count))
      }
    }

    let resolvedMasks = rawMasks.compactMap(\.self)
    guard resolvedMasks.count == mosaics.count else {
      throw CancellationError()
    }

    return resolvedMasks
  }

  /// Fast, coarse occupancy estimate used for symbol-count heuristics.
  static func estimatedFilledFraction(
    in canvasSize: CGSize,
    bounds: CGRect,
    sampleGridSide: Int,
    contains: (CGPoint) -> Bool,
  ) -> Double {
    guard canvasSize.width > 0, canvasSize.height > 0, bounds.isNull == false, bounds.isEmpty == false else { return 0 }

    let clampedBounds = bounds.intersection(CGRect(origin: .zero, size: canvasSize))
    guard clampedBounds.isNull == false, clampedBounds.isEmpty == false else { return 0 }

    let baseSide = max(sampleGridSide, 8)
    let refinedSides = [baseSide, baseSide * 2, baseSide * 4]
    let phaseOffsets: [CGFloat] = [0.5, 0.25, 0.75]
    var fractionInBounds = 0.0

    for (refinementIndex, side) in refinedSides.enumerated() {
      let phases = refinementIndex == 0 ? [phaseOffsets[0]] : phaseOffsets
      for phaseOffset in phases {
        let sampleCount = side * side
        var included = 0
        for row in 0..<side {
          let y = clampedBounds.minY + (CGFloat(row) + phaseOffset) / CGFloat(side) * clampedBounds.height
          for column in 0..<side {
            let x = clampedBounds.minX + (CGFloat(column) + phaseOffset) / CGFloat(side) * clampedBounds.width
            if contains(CGPoint(x: x, y: y)) {
              included += 1
            }
          }
        }
        let sampledFraction = Double(included) / Double(max(sampleCount, 1))
        fractionInBounds = max(fractionInBounds, sampledFraction)
        if fractionInBounds > 0 {
          break
        }
      }
      if fractionInBounds > 0 {
        break
      }
    }

    let boundsCoverage = Double(clampedBounds.width * clampedBounds.height) /
      Double(canvasSize.width * canvasSize.height)
    return max(0, min(1, fractionInBounds * boundsCoverage))
  }

  /// Places symbols for each mosaic layer in parallel after effective masks are known.
  @concurrent
  func placeMosaicLayers(
    placementMasks: [MosaicPlacementMask],
    mosaicMasks: [MosaicShapeMask],
    maskPreparationDurations: [Double],
    edgeBehavior: TesseraEdgeBehavior,
    resolvedRegion: TesseraResolvedPolygonRegion?,
    onEvent: @Sendable (TesseraComputationEvent) -> Void,
  ) async throws -> (
    layers: [SnapshotMosaicLayer],
    diagnostics: [SnapshotPerformanceDiagnostics.Layer],
  ) {
    let mosaics = inputs.pattern.mosaics
    var layers = [SnapshotMosaicLayer?](repeating: nil, count: mosaics.count)
    var diagnosticsByIndex = [SnapshotPerformanceDiagnostics.Layer?](repeating: nil, count: mosaics.count)

    try await withThrowingTaskGroup(of: (Int, SnapshotMosaicLayer, SnapshotPerformanceDiagnostics.Layer)
      .self) { group in
        for (index, mosaic) in mosaics.enumerated() {
          group.addTask {
            try Task.checkCancellation()

            let derivedSeed = derivedMosaicSeed(baseSeed: inputs.resolvedSeed, index: index)
            let seededPlacement = apply(seed: derivedSeed, to: mosaic.placement)
            let resolved = TesseraPlacementResolver.resolve(
              symbols: mosaic.symbols,
              placement: seededPlacement,
            )
            guard resolved.symbols.isEmpty == false else {
              throw RenderError.invalidMosaicConfiguration
            }

            let symbolDescriptors = ShapePlacementEngine.makeSymbolDescriptors(
              from: resolved.symbols,
              placement: resolved.placement,
            )
            let maskConstraintMode = maskConstraintMode(for: mosaic.rendering)
            let placementMask = placementMasks[index]
            let gridPlacementBounds = gridPlacementBounds(
              for: resolved.placement,
              alphaMask: placementMask,
            )
            let placementDiagnostics = ShapePlacementCollision.Diagnostics()
            if isStructuredGridPlacement(resolved.placement), gridPlacementBounds == nil {
              let snapshotLayer = makeSnapshotMosaicLayer(
                mosaic: mosaic,
                symbols: resolved.symbols,
                placement: resolved.placement,
                placements: [],
                mask: mosaicMasks[index],
              )
              return (
                index,
                snapshotLayer,
                SnapshotPerformanceDiagnostics.Layer(
                  id: mosaic.id,
                  maskPreparationDurationSeconds: maskPreparationDurations[index],
                  placement: placementDiagnostics.summary(),
                ),
              )
            }
            let pinnedSymbolDescriptors = makePinnedSymbolDescriptors(
              for: inputs.resolvedSize,
              pinnedSymbols: inputs.pinnedSymbols,
              region: resolvedRegion,
              alphaMask: placementMask,
              maskConstraintMode: maskConstraintMode,
            )
            var generator = SeededGenerator(seed: seed(for: resolved.placement))
            let placed = ShapePlacementEngine.placeSymbolDescriptors(
              in: inputs.resolvedSize,
              symbolDescriptors: symbolDescriptors,
              pinnedSymbolDescriptors: pinnedSymbolDescriptors,
              edgeBehavior: edgeBehavior,
              placement: resolved.placement,
              region: resolvedRegion,
              alphaMask: placementMask,
              gridPlacementBounds: gridPlacementBounds,
              maskConstraintMode: maskConstraintMode,
              randomGenerator: &generator,
              diagnostics: placementDiagnostics,
            )

            let snapshotLayer = makeSnapshotMosaicLayer(
              mosaic: mosaic,
              symbols: resolved.symbols,
              placement: resolved.placement,
              placements: placed,
              mask: mosaicMasks[index],
            )
            return (
              index,
              snapshotLayer,
              SnapshotPerformanceDiagnostics.Layer(
                id: mosaic.id,
                maskPreparationDurationSeconds: maskPreparationDurations[index],
                placement: placementDiagnostics.summary(),
              ),
            )
          }
        }

        var completed = 0
        for try await (index, layer, diagnostics) in group {
          try Task.checkCancellation()
          layers[index] = layer
          diagnosticsByIndex[index] = diagnostics
          completed += 1
          onEvent(.placingMosaics(completed: completed, total: mosaics.count))
        }
      }

    return (
      layers: layers.compactMap(\.self),
      diagnostics: diagnosticsByIndex.compactMap(\.self),
    )
  }

  /// Converts placed descriptors into render-ready snapshot placements with per-occurrence context metadata.
  func makeSnapshotPlacements(
    from placements: [ShapePlacementEngine.PlacedSymbolDescriptor],
    symbols: [Symbol],
    placement: PlacementModel,
    layerSeed: UInt64,
    canvasSize: CGSize,
    repeatsFields: Bool = false,
  ) -> [SnapshotPlacementDescriptor] {
    let metadataBySymbolID = symbols.renderOrderMetadataBySymbolID
    let morphField: PlacementModel.SteeringField? = switch placement {
    case let .organic(organic):
      organic.steering.morphProgress
    case let .grid(grid):
      grid.steering.morphProgress
    case let .lattice(lattice):
      lattice.steering.morphProgress
    case let .path(path):
      path.steering.morphProgress
    case let .connectedTiles(connected):
      connected.steering.morphProgress
    }
    let colorField: PlacementModel.SteeringField? = switch placement {
    case let .organic(organic):
      organic.steering.colorProgress
    case let .grid(grid):
      grid.steering.colorProgress
    case let .lattice(lattice):
      lattice.steering.colorProgress
    case let .path(path):
      path.steering.colorProgress
    case let .connectedTiles(connected):
      connected.steering.colorProgress
    }
    let morphEvaluator = ShapePlacementSteering.evaluator(
      for: morphField,
      canvasSize: canvasSize,
      defaultValue: 0.5,
      repeats: repeatsFields,
    )
    let colorEvaluator = ShapePlacementSteering.evaluator(
      for: colorField,
      canvasSize: canvasSize,
      defaultValue: 0.5,
      repeats: repeatsFields,
    )
    let hasMorphField = morphEvaluator != nil
    let hasColorField = colorEvaluator != nil
    let leavesByID = symbols.renderableLeafLookupByID
    var occurrenceCountsByRenderSymbolID: [UUID: Int] = [:]

    let isGrid = if case .grid = placement { true } else { false }
    let snapshotPlacements: [SnapshotPlacementDescriptor] = placements.map { descriptor in
      let metadata = metadataBySymbolID[descriptor.symbolId]
      let count = occurrenceCountsByRenderSymbolID[descriptor.renderSymbolId, default: 0]
      occurrenceCountsByRenderSymbolID[descriptor.renderSymbolId] = count + 1
      let occurrenceIndex = descriptor.spotNumber ?? count

      var seedHasher = DeterministicHasher()
      seedHasher.combine(layerSeed)
      seedHasher.combine(descriptor.renderSymbolId)
      seedHasher.combine(occurrenceIndex)
      let instanceSeed = seedHasher.finalize()

      let rawMorph = morphEvaluator?.value(at: descriptor.position) ?? 0.5
      let clampedMorph = rawMorph.isFinite ? max(0, min(1, rawMorph)) : 0.5
      let rawColor = colorEvaluator?.value(at: descriptor.position) ?? 0.5
      let clampedColor = rawColor.isFinite ? max(0, min(1, rawColor)) : 0.5
      let leaf = leavesByID[descriptor.renderSymbolId]

      return SnapshotPlacementDescriptor(
        symbolId: descriptor.symbolId,
        renderSymbolId: descriptor.renderSymbolId,
        zIndex: metadata?.zIndex ?? 0,
        sourceOrder: metadata?.sourceOrder ?? Int.max,
        position: descriptor.position,
        rotationRadians: descriptor.rotationRadians,
        scale: descriptor.scale,
        scaleX: descriptor.scaleX,
        scaleY: descriptor.scaleY,
        allowsMirroring: leaf?.allowsMirroring ?? true,
        opacity: descriptor.opacity,
        clipRect: descriptor.clipRect,
        symmetryCopy: descriptor.symmetryCopy,
        occurrenceIndex: occurrenceIndex,
        isGridCell: isGrid,
        instanceSeed: instanceSeed,
        morphProgress: clampedMorph,
        hasMorphField: hasMorphField,
        colorProgress: clampedColor,
        hasColorField: hasColorField,
        blendMode: leaf?.blendMode ?? .normal,
      )
    }

    return ShapePlacementOrdering.normalized(
      snapshotPlacements,
      metadataBySymbolID: metadataBySymbolID,
    )
  }

  /// Creates a snapshot mosaic layer from resolved symbols and placed descriptors.
  func makeSnapshotMosaicLayer(
    mosaic: Mosaic,
    symbols: [Symbol],
    placement: PlacementModel,
    placements: [ShapePlacementEngine.PlacedSymbolDescriptor],
    mask: MosaicShapeMask,
  ) -> SnapshotMosaicLayer {
    let normalizedPlacements = makeSnapshotPlacements(
      from: placements,
      symbols: symbols,
      placement: placement,
      layerSeed: seed(for: placement),
      canvasSize: inputs.resolvedSize,
    )

    return SnapshotMosaicLayer(
      id: mosaic.id,
      drawing: SnapshotLayerDrawing(symbols: symbols, placements: normalizedPlacements),
      mask: mask,
      maskDefinition: mosaic.mask,
      rendering: mosaic.rendering,
      offset: mosaic.offset,
    )
  }

  /// Places base-layer symbols in the global allowed area outside mosaic masks.
  func placeBaseLayer(
    edgeBehavior: TesseraEdgeBehavior,
    resolvedRegion: TesseraResolvedPolygonRegion?,
    baseAllowedMask: (any PlacementMask)?,
  ) -> (
    symbols: [Symbol],
    placements: [SnapshotPlacementDescriptor],
    rawPlacements: [ShapePlacementEngine.PlacedSymbolDescriptor],
    diagnostics: SnapshotPerformanceDiagnostics.Layer,
  ) {
    let seededPlacement = apply(seed: inputs.resolvedSeed, to: reservingFitGap(inputs.pattern.placement))
    let resolved = TesseraPlacementResolver.resolve(
      symbols: inputs.pattern.symbols,
      placement: seededPlacement,
    )
    let symbolDescriptors = ShapePlacementEngine.makeSymbolDescriptors(
      from: resolved.symbols,
      placement: resolved.placement,
    )
    let pinnedSymbolDescriptors = makePinnedSymbolDescriptors(
      for: inputs.resolvedSize,
      pinnedSymbols: inputs.pinnedSymbols,
      region: resolvedRegion,
      alphaMask: baseAllowedMask,
    )

    let request = BasePlacementRequest(
      size: inputs.resolvedSize,
      symbols: symbolDescriptors,
      pins: pinnedSymbolDescriptors,
      edgeBehavior: edgeBehavior,
      placement: resolved.placement,
      symmetry: inputs.pattern.symmetry,
      region: resolvedRegion,
      seed: seed(for: resolved.placement),
      recordsDiagnostics: true,
    )
    let (result, cache) = request.place(allowedBy: baseAllowedMask)

    let normalizedPlacements = makeSnapshotPlacements(
      from: result.placements,
      symbols: resolved.symbols,
      placement: resolved.placement,
      layerSeed: request.seed,
      canvasSize: inputs.resolvedSize,
    )

    return (
      symbols: resolved.symbols,
      placements: normalizedPlacements,
      rawPlacements: result.placements,
      diagnostics: SnapshotPerformanceDiagnostics.Layer(
        id: nil,
        maskPreparationDurationSeconds: nil,
        placement: result.diagnostics,
        placementCache: cache,
      ),
    )
  }

  /// Places composable additional layers in declaration order, optionally feeding earlier placements as obstacles.
  func placeAdditionalLayers(
    edgeBehavior: TesseraEdgeBehavior,
    resolvedRegion: TesseraResolvedPolygonRegion?,
    baseAllowedMask: (any PlacementMask)?,
    baseSymbols: [Symbol],
    basePlacedDescriptors: [ShapePlacementEngine.PlacedSymbolDescriptor],
  ) async throws -> [SnapshotPatternLayer] {
    guard inputs.pattern.additionalLayers.isEmpty == false else { return [] }

    let basePinned = makePinnedSymbolDescriptors(
      for: inputs.resolvedSize,
      pinnedSymbols: inputs.pinnedSymbols,
      region: resolvedRegion,
      alphaMask: baseAllowedMask,
    )
    var accumulatedObstacles: [ShapePlacementEngine.PinnedSymbolDescriptor] = basePlacedDescriptors.map { descriptor in
      ShapePlacementEngine.PinnedSymbolDescriptor(
        id: descriptor.renderSymbolId,
        position: offsetPosition(descriptor.position, by: inputs.pattern.offset, edgeBehavior: edgeBehavior),
        rotationRadians: descriptor.rotationRadians,
        scale: descriptor.scale,
        collisionShape: descriptor.drawnCollisionShape,
      )
    }

    var resolvedLayers: [SnapshotPatternLayer] = []
    resolvedLayers.reserveCapacity(inputs.pattern.additionalLayers.count)

    var previousLayers: [(
      id: UUID?,
      symbols: [Symbol],
      placements: [ShapePlacementEngine.PlacedSymbolDescriptor],
      offset: CGSize,
    )] = [
      // The resolved base also owns any symbols introduced by inline subgrids.
      (id: nil, symbols: baseSymbols, placements: basePlacedDescriptors, offset: inputs.pattern.offset),
    ]

    for layer in inputs.pattern.additionalLayers {
      try Task.checkCancellation()
      let fallbackSeed = derivedLayerSeed(baseSeed: inputs.resolvedSeed, layerID: layer.id)
      let seededPlacement = applyFallbackSeed(fallbackSeed, to: reservingFitGap(layer.placement))
      let resolved = TesseraPlacementResolver.resolve(
        symbols: layer.symbols,
        placement: seededPlacement,
      )
      guard resolved.symbols.isEmpty == false else { continue }

      let symbolDescriptors = ShapePlacementEngine.makeSymbolDescriptors(
        from: resolved.symbols,
        placement: resolved.placement,
      )
      var placed: [ShapePlacementEngine.PlacedSymbolDescriptor]
      var clipMaskPath: CGPath?

      switch layer.interaction {
      case .independent, .clipToPreviousLayer, .avoidPreviousLayers:
        // Earlier layers are obstacles at their edited positions, including offsets and reflected artwork.
        let pins = layer.interaction == .avoidPreviousLayers ? basePinned + accumulatedObstacles : basePinned
        let request = BasePlacementRequest(
          size: inputs.resolvedSize,
          symbols: symbolDescriptors,
          pins: pins,
          edgeBehavior: edgeBehavior,
          placement: resolved.placement,
          symmetry: layer.symmetry,
          region: resolvedRegion,
          seed: seed(for: resolved.placement),
          recordsDiagnostics: false,
        )
        placed = request.place(allowedBy: baseAllowedMask).0.placements
        if case let .clipToPreviousLayer(targetID) = layer.interaction {
          let target = targetID.flatMap { id in previousLayers.first(where: { $0.id == id }) } ?? previousLayers.last
          if let target {
            clipMaskPath = await Self.buildCombinedClipPath(
              symbols: target.symbols,
              outlines: Self.inkOutlines(of: target.symbols, placements: target.placements),
              placements: target.placements,
              offset: target.offset,
              tileSize: inputs.resolvedSize,
              edgeBehavior: edgeBehavior,
            )
          }
        }
      case let .attachToAnchors(role):
        placed = Self.placeAttachedToAnchors(
          symbolDescriptors: symbolDescriptors,
          role: role,
          upstreamLayers: previousLayers,
          tileSize: inputs.resolvedSize,
          edgeBehavior: edgeBehavior,
          seed: seed(for: resolved.placement),
        )
        placed = LayerSymmetryEngine.expand(
          placements: placed,
          symmetry: layer.symmetry,
          tileSize: inputs.resolvedSize,
        )
      }

      previousLayers.append((id: layer.id, symbols: resolved.symbols, placements: placed, offset: layer.offset))
      accumulatedObstacles.append(contentsOf: placed.map { descriptor in
        ShapePlacementEngine.PinnedSymbolDescriptor(
          id: descriptor.renderSymbolId,
          position: offsetPosition(descriptor.position, by: layer.offset, edgeBehavior: edgeBehavior),
          rotationRadians: descriptor.rotationRadians,
          scale: descriptor.scale,
          collisionShape: descriptor.drawnCollisionShape,
        )
      })

      let normalizedPlacements = makeSnapshotPlacements(
        from: placed,
        symbols: resolved.symbols,
        placement: resolved.placement,
        layerSeed: seed(for: resolved.placement),
        canvasSize: inputs.resolvedSize,
      )

      resolvedLayers.append(
        SnapshotPatternLayer(
          id: layer.id,
          drawing: SnapshotLayerDrawing(
            symbols: resolved.symbols,
            placements: normalizedPlacements,
            copiesPerSet: copiesPerSet(placement: layer.placement, symmetry: layer.symmetry),
          ),
          offset: layer.offset,
          opacity: layer.opacity,
          zIndex: layer.zIndex,
          blendMode: layer.blendMode,
          clipMaskPath: clipMaskPath,
          isAttachedToShapes: { if case .attachToAnchors = layer.interaction { true } else { false } }(),
        ),
      )
    }

    return resolvedLayers
  }

  /// How many placements in a row a symmetry turns out as one set. Tiling repeats the same set in every cell.
  func copiesPerSet(placement: TesseraPlacement, symmetry: LayerSymmetry) -> Int {
    if case let .lattice(lattice) = placement, lattice.symmetry != .none { return .max }
    return LayerSymmetryOrbit(symmetry: symmetry, tileSize: inputs.resolvedSize)?.count ?? 1
  }

  /// Places companion symbols onto matching local anchors/openings published by upstream layers.
  static func placeAttachedToAnchors(
    symbolDescriptors: [ShapePlacementEngine.PlacementSymbolDescriptor],
    role: String?,
    upstreamLayers: [(
      id: UUID?,
      symbols: [Symbol],
      placements: [ShapePlacementEngine.PlacedSymbolDescriptor],
      offset: CGSize,
    )],
    tileSize: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
    seed: UInt64,
  ) -> [ShapePlacementEngine.PlacedSymbolDescriptor] {
    guard !symbolDescriptors.isEmpty else { return [] }

    var placed: [ShapePlacementEngine.PlacedSymbolDescriptor] = []
    var choiceState = ShapePlacementEngine.ChoiceSequenceState()
    var counter = 0

    for upstream in upstreamLayers {
      let leavesByID = upstream.symbols.renderableLeafLookupByID
      for host in upstream.placements {
        guard let hostLeaf = leavesByID[host.renderSymbolId], !hostLeaf.anchors.isEmpty else { continue }

        let matching = hostLeaf.anchors.filter { role == nil || $0.role == role }
        guard !matching.isEmpty else { continue }

        let c = CGFloat(cos(host.rotationRadians)), s = CGFloat(sin(host.rotationRadians))
        let sx = host.scale * host.scaleX, sy = host.scale * host.scaleY

        for anchor in matching {
          let selected = symbolDescriptors[counter % symbolDescriptors.count]
          var rng = SeededGenerator(seed: seed &+ UInt64(counter) &* 0x9E37_79B9_7F4A_7C15)
          counter += 1
          guard let leaf = ShapePlacementEngine.resolveLeafSymbolDescriptor(
            from: selected,
            randomGenerator: &rng,
            sequenceState: &choiceState,
          ) else { continue }

          let lx = anchor.position.x * sx, ly = anchor.position.y * sy
          var pos = CGPoint(
            x: host.position.x + upstream.offset.width + lx * c - ly * s,
            y: host.position.y + upstream.offset.height + lx * s + ly * c,
          )
          if edgeBehavior == .seamlessWrapping {
            pos = ShapePlacementWrapping.wrappedPosition(pos, in: tileSize)
          }

          let companionRadius = max(0.001, leaf.unscaledBoundingRadius)
          let maxWorldRadius = anchor.maxRadius * abs(host.scale)
          let fittedScale = maxWorldRadius > 0 ? min(
            CGFloat(leaf.resolvedScaleRange.upperBound),
            maxWorldRadius / companionRadius,
          ) : CGFloat(leaf.resolvedScaleRange.lowerBound)

          placed.append(ShapePlacementEngine.PlacedSymbolDescriptor(
            symbolId: selected.id,
            renderSymbolId: leaf.id,
            zIndex: selected.zIndex,
            sourceOrder: selected.sourceOrder,
            position: pos,
            rotationRadians: host.rotationRadians + anchor.angle.radians,
            scale: max(0.05, fittedScale),
            scaleX: 1,
            scaleY: 1,
            opacity: host.opacity,
            clipRect: nil,
            collisionShape: leaf.collisionShape,
          ))
        }
      }
    }
    return placed
  }

  private struct OutlineKey: Hashable {
    var symbolID: UUID
    var isMirrored: Bool
  }

  /// The ink of every symbol `placements` draws, for clipping another layer to it.
  @MainActor
  static func inkOutlines(
    of symbols: [Symbol],
    placements: [ShapePlacementEngine.PlacedSymbolDescriptor],
  ) -> [UUID: VectorGraphic.VectorPath] {
    let used = Set(placements.map(\.renderSymbolId))
    return symbols.renderableLeafLookupByID.filter { used.contains($0.key) }.compactMapValues { symbol in
      (symbol.resolvedVectorGraphic()?.inkOutline() ?? ArtworkRecorder.outline(of: symbol.makeView()))
        .map(VectorGraphic.VectorPath.init(cgPath:))
    }
  }

  /// Builds a combined toroidal `CGPath` silhouette of an upstream layer for `.clipToPreviousLayer`.
  ///
  /// Symbols without an outline, such as photos, use their collision shape.
  static func buildCombinedClipPath(
    symbols: [Symbol],
    outlines: [UUID: VectorGraphic.VectorPath],
    placements: [ShapePlacementEngine.PlacedSymbolDescriptor],
    offset: CGSize,
    tileSize: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
  ) -> CGPath? {
    guard !placements.isEmpty else { return nil }

    let leavesByID = symbols.renderableLeafLookupByID
    let wrapOffsets = ShapePlacementWrapping.wrapOffsets(for: tileSize, edgeBehavior: edgeBehavior)
    let tile = CGRect(origin: .zero, size: tileSize)
    let combined = CGMutablePath()
    var localPaths: [OutlineKey: CGPath] = [:]

    // Mirroring reverses a path's direction, which would punch a hole where two copies overlap. Undo it up front.
    func localPath(for leaf: Symbol, isMirrored: Bool) -> CGPath {
      let key = OutlineKey(symbolID: leaf.id, isMirrored: isMirrored)
      if let cached = localPaths[key] { return cached }

      let outline = outlines[leaf.id]?.makeCGPath() ?? leaf.collisionShape.outline
      var mirror = CGAffineTransform(scaleX: -1, y: 1)
      let path = isMirrored
        ? (outline.copy(using: &mirror) ?? outline).normalized(using: .winding) : outline
      localPaths[key] = path
      return path
    }

    for placement in placements where placement.opacity > 0 {
      guard let leaf = leavesByID[placement.renderSymbolId] else { continue }

      let isMirrored = placement.scaleX * placement.scaleY < 0
      let path = localPath(for: leaf, isMirrored: isMirrored)
      for wrap in wrapOffsets {
        let transform = CGAffineTransform(
          translationX: placement.position.x + offset.width + wrap.x,
          y: placement.position.y + offset.height + wrap.y,
        )
        .rotated(by: placement.rotationRadians)
        .scaledBy(x: placement.scale * placement.scaleX * (isMirrored ? -1 : 1), y: placement.scale * placement.scaleY)
        guard path.boundingBoxOfPath.applying(transform).intersects(tile) else { continue }

        combined.addPath(path, transform: transform)
      }
    }
    return combined.isEmpty ? nil : combined
  }

  func derivedLayerSeed(baseSeed: UInt64, layerID: UUID) -> UInt64 {
    var hasher = DeterministicHasher()
    hasher.combine(baseSeed)
    hasher.combine(layerID)
    let hashed = hasher.finalize()
    return hashed == 0 ? 0x94D0_49BB_1331_11EB : hashed
  }

  func offsetPosition(_ position: CGPoint, by offset: CGSize, edgeBehavior: TesseraEdgeBehavior) -> CGPoint {
    guard offset != .zero else { return position }

    let x = position.x + offset.width
    let y = position.y + offset.height
    switch edgeBehavior {
    case .seamlessWrapping:
      let w = max(1, inputs.resolvedSize.width)
      let h = max(1, inputs.resolvedSize.height)
      let wx = x.truncatingRemainder(dividingBy: w)
      let wy = y.truncatingRemainder(dividingBy: h)
      return CGPoint(x: wx < 0 ? wx + w : wx, y: wy < 0 ? wy + h : wy)
    case .finite:
      return CGPoint(x: x, y: y)
    }
  }

  /// Builds fingerprint input data for the current computation request.
  func makeRequestKey() -> SnapshotRequestKey {
    SnapshotRequestKey.make(
      mode: inputs.mode,
      resolvedSeed: inputs.resolvedSeed,
      region: inputs.region,
      regionRendering: inputs.regionRendering,
      pinnedSymbols: inputs.pinnedSymbols,
    )
  }

  /// Converts pinned symbols into placement-engine descriptors with region/mask filtering.
  func makePinnedSymbolDescriptors(
    for canvasSize: CGSize,
    pinnedSymbols: [PinnedSymbol],
    region: TesseraResolvedPolygonRegion?,
    alphaMask: (any PlacementMask)?,
    maskConstraintMode: ShapePlacementMaskConstraint.Mode = .sampledCollisionGeometry,
  ) -> [ShapePlacementEngine.PinnedSymbolDescriptor] {
    pinnedSymbols.compactMap { pinnedSymbol in
      let position = pinnedSymbol.resolvedPosition(in: canvasSize)
      let radius = pinnedSymbol.collisionShape.boundingRadius(atScale: pinnedSymbol.scale)
      if let region {
        let expandedBounds = region.bounds.insetBy(dx: -radius, dy: -radius)
        if expandedBounds.contains(position) == false {
          return nil
        }
      }

      if let alphaMask {
        let collisionTransform = CollisionTransform(
          position: position,
          rotation: CGFloat(pinnedSymbol.rotation.radians),
          scale: pinnedSymbol.scale,
        )
        let polygons = CollisionMath.polygons(for: pinnedSymbol.collisionShape)
        if ShapePlacementMaskConstraint.isPlacementInsideMask(
          alphaMask,
          collisionTransform: collisionTransform,
          polygons: polygons,
          mode: maskConstraintMode,
        ) == false {
          return nil
        }
      }

      return ShapePlacementEngine.PinnedSymbolDescriptor(
        id: pinnedSymbol.id,
        position: position,
        rotationRadians: pinnedSymbol.rotation.radians,
        scale: pinnedSymbol.scale,
        collisionShape: pinnedSymbol.collisionShape,
      )
    }
  }

  /// Resolves the effective edge behavior for the request mode and region.
  func resolvedEdgeBehavior(mode: Mode, region: Region) -> TesseraEdgeBehavior {
    let edgeBehavior: TesseraEdgeBehavior = switch mode {
    case let .canvas(_, edgeBehavior):
      edgeBehavior
    case .tile, .tiled:
      .seamlessWrapping
    }

    switch region {
    case .rectangle:
      return edgeBehavior
    case .polygon, .alphaMask:
      return .finite
    }
  }

  /// Resolves placement mask constraints from the mosaic rendering mode.
  func maskConstraintMode(for rendering: MosaicRendering) -> ShapePlacementMaskConstraint.Mode {
    switch rendering {
    case .contained:
      .sampledCollisionGeometry
    case .clipped:
      .centerPoint
    case .unclipped:
      .centerPoint
    }
  }

  /// Resolves canvas-space bounds for grid or lattice placement inside a mosaic mask.
  func gridPlacementBounds(
    for placement: PlacementModel,
    alphaMask: (any PlacementMask)?,
  ) -> CGRect? {
    guard isStructuredGridPlacement(placement) else { return nil }

    return alphaMask?.filledBounds()
  }

  func isStructuredGridPlacement(_ placement: PlacementModel) -> Bool {
    switch placement {
    case .grid, .lattice, .connectedTiles:
      true
    case .organic, .path:
      false
    }
  }

  /// Keeps shapes at least as far apart as the space between their tiles, which would otherwise pinch the artwork.
  func reservingFitGap(_ placement: TesseraPlacement) -> TesseraPlacement {
    guard case var .organic(options) = placement, let fit = inputs.pattern.fit, fit.amount > 0,
          fit.look.needsRoomBetweenShapes
    else { return placement }

    options.minimumSpacing = max(options.minimumSpacing, fit.gap)
    return .organic(options)
  }

  /// Applies a deterministic seed to public placement options.
  func apply(seed: UInt64, to placement: TesseraPlacement) -> TesseraPlacement {
    switch placement {
    case var .organic(options):
      options.seed = seed
      return .organic(options)
    case var .grid(options):
      options.seed = seed
      return .grid(options)
    case var .lattice(options):
      options.seed = seed
      return .lattice(options)
    case var .path(options):
      options.seed = seed
      return .path(options)
    case var .connectedTiles(options):
      options.seed = seed
      return .connectedTiles(options)
    }
  }

  /// Preserves explicit non-zero layer seeds while filling unset seeds from stable layer identity.
  func applyFallbackSeed(_ seed: UInt64, to placement: TesseraPlacement) -> TesseraPlacement {
    switch placement {
    case var .organic(options):
      if options.seed == 0 { options.seed = seed }
      return .organic(options)
    case var .grid(options):
      if options.seed == 0 { options.seed = seed }
      return .grid(options)
    case var .lattice(options):
      if options.seed == 0 { options.seed = seed }
      return .lattice(options)
    case var .path(options):
      if options.seed == 0 { options.seed = seed }
      return .path(options)
    case var .connectedTiles(options):
      if options.seed == 0 { options.seed = seed }
      return .connectedTiles(options)
    }
  }

  /// Reads the deterministic seed from an engine placement model.
  func seed(for placement: PlacementModel) -> UInt64 {
    switch placement {
    case let .organic(organicPlacement):
      organicPlacement.seed
    case let .grid(gridPlacement):
      gridPlacement.seed
    case let .lattice(latticePlacement):
      latticePlacement.seed
    case let .path(pathPlacement):
      pathPlacement.seed
    case let .connectedTiles(connectedPlacement):
      connectedPlacement.seed
    }
  }

  /// Derives per-mosaic seeds from the root request seed.
  func derivedMosaicSeed(baseSeed: UInt64, index: Int) -> UInt64 {
    var seed = baseSeed ^ 0xD6E8_FEB8_6659_FD93
    seed ^= UInt64(truncatingIfNeeded: index) &* 0xA076_1D64_78BD_642F
    seed ^= seed >> 29
    return seed
  }
}

extension MosaicPlacementPlanner.MosaicPlacementMask: ShapePlacementMaskOptimizing {
  func shapePlacementMaskValidationResult(
    collisionTransform: CollisionTransform,
    transformBasis: CollisionTransformBasis,
    polygons: [CollisionPolygon],
    mode: ShapePlacementMaskConstraint.Mode,
    centerAlreadyValidated: Bool,
    boundingRadius: CGFloat,
  ) -> ShapePlacementMaskConstraint.ValidationResult {
    let shapeValidation = shapeMask.shapePlacementMaskValidationResult(
      collisionTransform: collisionTransform,
      transformBasis: transformBasis,
      polygons: polygons,
      mode: mode,
      centerAlreadyValidated: centerAlreadyValidated,
      boundingRadius: boundingRadius,
    )
    guard shapeValidation == .accepted else { return shapeValidation }
    guard let globalMask else { return .accepted }

    return ShapePlacementMaskConstraint.validationResult(
      globalMask,
      collisionTransform: collisionTransform,
      transformBasis: transformBasis,
      polygons: polygons,
      mode: mode,
      centerAlreadyValidated: centerAlreadyValidated,
      boundingRadius: boundingRadius,
    )
  }
}

/// Builds deterministic fingerprints for strict snapshot compatibility checks.
enum TesseraFingerprintBuilder {
  static func fingerprint(
    pattern: Pattern,
    requestKey: SnapshotRequestKey,
  ) -> UInt64 {
    var hasher = DeterministicHasher()
    combine(pattern: pattern, into: &hasher)
    combine(requestKey: requestKey, into: &hasher)
    return hasher.finalize()
  }

  private static func combine(pattern: Pattern, into hasher: inout DeterministicHasher) {
    hasher.combine(pattern.offset)
    hasher.combine(pattern.blendMode.rawValue)
    hasher.combine(pattern.symmetry.group.rawValue)
    hasher.combine(pattern.symmetry.columns)
    hasher.combine(pattern.symmetry.rows)
    if let fit = pattern.fit {
      hasher.combine(fit.look.rawValue)
      hasher.combine(fit.amount)
      hasher.combine(fit.gap)
      hasher.combineSequence(fit.inks + [fit.ground]) { hasher, ink in
        for part in [ink.red, ink.green, ink.blue, ink.alpha] { hasher.combine(part) }
      }
    }
    hasher.combineSequence(pattern.symbols) { hasher, symbol in
      combine(symbol: symbol, into: &hasher)
    }
    combine(placement: pattern.placement, into: &hasher)
    hasher.combineSequence(pattern.mosaics) { hasher, mosaic in
      combine(mosaic: mosaic, into: &hasher)
    }
    hasher.combineSequence(pattern.additionalLayers) { hasher, layer in
      hasher.combine(layer.id)
      hasher.combine(layer.offset)
      hasher.combine(layer.opacity)
      hasher.combine(layer.zIndex)
      hasher.combine(layer.blendMode.rawValue)
      hasher.combine(layer.symmetry.group.rawValue)
      hasher.combine(layer.symmetry.columns)
      hasher.combine(layer.symmetry.rows)
      switch layer.interaction {
      case .independent: hasher.combine(0)
      case .avoidPreviousLayers: hasher.combine(1)
      case let .attachToAnchors(role):
        hasher.combine(2)
        hasher.combine(role ?? "")
      case let .clipToPreviousLayer(layerID):
        hasher.combine(3)
        if let layerID { hasher.combine(layerID) }
      }
      hasher.combineSequence(layer.symbols) { hasher, symbol in
        combine(symbol: symbol, into: &hasher)
      }
      combine(placement: layer.placement, into: &hasher)
    }
  }

  private static func combine(requestKey: SnapshotRequestKey, into hasher: inout DeterministicHasher) {
    combine(mode: requestKey.mode, into: &hasher)
    hasher.combine(requestKey.resolvedSeed)
    combine(region: requestKey.region, into: &hasher)
    hasher.combine(requestKey.regionRendering == .clipped)
    hasher.combineSequence(requestKey.pinnedSymbolKeys) { hasher, key in
      hasher.combine(key.id)
      hasher.combine(key.positionKind == .absolute)
      hasher.combine(key.absoluteX)
      hasher.combine(key.absoluteY)
      hasher.combine(key.unitPointX)
      hasher.combine(key.unitPointY)
      hasher.combine(key.offsetWidth)
      hasher.combine(key.offsetHeight)
      hasher.combine(key.zIndex)
      hasher.combine(key.rotationRadians)
      hasher.combine(key.scale)
      combine(collisionShape: key.collisionShape, into: &hasher)
    }
  }

  private static func combine(mosaic: Mosaic, into hasher: inout DeterministicHasher) {
    hasher.combine(mosaic.id)
    hasher.combine(mosaic.offset)
    combine(mosaicRendering: mosaic.rendering, into: &hasher)
    combine(mask: mosaic.mask, into: &hasher)
    hasher.combineSequence(mosaic.symbols) { hasher, symbol in
      combine(symbol: symbol, into: &hasher)
    }
    combine(placement: mosaic.placement, into: &hasher)
  }

  private static func combine(mosaicRendering: MosaicRendering, into hasher: inout DeterministicHasher) {
    switch mosaicRendering {
    case .contained:
      hasher.combine(0)
    case .clipped:
      hasher.combine(1)
    case .unclipped:
      hasher.combine(2)
    }
  }

  private static func combine(mask: MosaicMask, into hasher: inout DeterministicHasher) {
    hasher.combine(mask.id)
    combine(symbol: mask.symbol, into: &hasher)
    switch mask.position {
    case let .absolute(point):
      hasher.combine(0)
      hasher.combine(point)
    case let .relative(unitPoint, offset):
      hasher.combine(1)
      hasher.combine(unitPoint)
      hasher.combine(offset)
    }
    hasher.combine(mask.rotation.radians)
    hasher.combine(mask.scale)
  }

  private static func combine(symbol: Symbol, into hasher: inout DeterministicHasher) {
    hasher.combine(symbol.id)
    hasher.combine(symbol.weight)
    hasher.combine(symbol.zIndex)
    hasher.combine(symbol.allowedRotationRange.lowerBound.radians)
    hasher.combine(symbol.allowedRotationRange.upperBound.radians)
    if let scaleRange = symbol.scaleRange {
      hasher.combine(1)
      hasher.combine(scaleRange.lowerBound)
      hasher.combine(scaleRange.upperBound)
    } else {
      hasher.combine(0)
    }
    combine(collisionShape: symbol.collisionShape, into: &hasher)
    combine(choiceStrategy: symbol.choiceStrategy, into: &hasher)
    if let choiceSeed = symbol.choiceSeed {
      hasher.combine(1)
      hasher.combine(choiceSeed)
    } else {
      hasher.combine(0)
    }
    hasher.combineSequence(symbol.choices) { hasher, child in
      combine(symbol: child, into: &hasher)
    }
    hasher.combine(symbol.isInstanceAware)
    hasher.combine(symbol.variantCount)
    hasher.combine(symbol.allowsMirroring)
  }

  private static func combine(choiceStrategy: TesseraSymbolChoiceStrategy, into hasher: inout DeterministicHasher) {
    switch choiceStrategy {
    case .stableWeightedRandom:
      hasher.combine(3)
    case .weightedRandom:
      hasher.combine(0)
    case .sequence:
      hasher.combine(1)
    case let .indexSequence(indices):
      hasher.combine(2)
      hasher.combineSequence(indices) { hasher, index in
        hasher.combine(index)
      }
    }
  }

  private static func combine(mode: Mode, into hasher: inout DeterministicHasher) {
    switch mode {
    case let .tile(size):
      hasher.combine(0)
      hasher.combine(size)
    case let .tiled(tileSize):
      hasher.combine(1)
      hasher.combine(tileSize)
    case let .canvas(size, edgeBehavior):
      hasher.combine(2)
      if let size {
        hasher.combine(1)
        hasher.combine(size)
      } else {
        hasher.combine(0)
      }
      hasher.combine(edgeBehavior == .finite)
    }
  }

  private static func combine(placement: TesseraPlacement, into hasher: inout DeterministicHasher) {
    switch placement {
    case let .organic(organic):
      hasher.combine(0)
      hasher.combine(organic.seed)
      hasher.combine(organic.minimumSpacing)
      hasher.combine(organic.density)
      hasher.combine(organic.baseScaleRange.lowerBound)
      hasher.combine(organic.baseScaleRange.upperBound)
      hasher.combine(organic.maximumSymbolCount)
      combine(organicFillStrategy: organic.fillStrategy, into: &hasher)
      hasher.combine(organic.relaxationIterations)
      combine(steeringField: organic.steering.minimumSpacingMultiplier, into: &hasher)
      combine(steeringField: organic.steering.scaleMultiplier, into: &hasher)
      combine(steeringField: organic.steering.rotationMultiplier, into: &hasher)
      combine(steeringField: organic.steering.rotationOffsetDegrees, into: &hasher)
      combine(steeringField: organic.steering.opacityMultiplier, into: &hasher)
      combine(steeringField: organic.steering.morphProgress, into: &hasher)
      combine(steeringField: organic.steering.colorProgress, into: &hasher)
      if let align = organic.steering.alignToFlow {
        hasher.combine(1)
        hasher.combine(align.strength)
        hasher.combine(align.offset.radians)
      }
      for key in organic.steering.speciesWeightBias.keys.sorted(by: { $0.uuidString < $1.uuidString }) {
        hasher.combine(key)
        combine(steeringField: organic.steering.speciesWeightBias[key], into: &hasher)
      }
      hasher.combine(organic.showsCollisionOverlay)
    case let .grid(grid):
      hasher.combine(1)
      combine(gridSizing: grid.sizing, into: &hasher)
      combine(gridOffsetStrategy: grid.offsetStrategy, into: &hasher)
      combine(gridSymbolOrder: grid.symbolOrder, into: &hasher)
      hasher.combine(grid.seed)
      hasher.combineSequence(grid.symbolPhases.keys.sorted(by: { $0.uuidString < $1.uuidString })) { hasher, symbolID in
        hasher.combine(symbolID)
        if let phase = grid.symbolPhases[symbolID] {
          hasher.combine(phase.x)
          hasher.combine(phase.y)
        }
      }
      combine(gridSteering: grid.steering, into: &hasher)
      hasher.combine(grid.showsGridOverlay)
      hasher.combineSequence(grid.subgrids) { hasher, subgrid in
        hasher.combine(subgrid.origin.row)
        hasher.combine(subgrid.origin.column)
        hasher.combine(subgrid.span.rows)
        hasher.combine(subgrid.span.columns)
        hasher.combine(subgrid.clipsToBounds)
        hasher.combineSequence(subgrid.resolvedSymbolIDs) { hasher, symbolID in
          hasher.combine(symbolID)
        }
        if let localGrid = subgrid.grid {
          hasher.combine(1)
          combine(gridSizing: localGrid.sizing, into: &hasher)
          combine(gridOffsetStrategy: localGrid.offsetStrategy, into: &hasher)
          combine(gridSymbolOrder: localGrid.symbolOrder, into: &hasher)
          if let seed = localGrid.seed {
            hasher.combine(1)
            hasher.combine(seed)
          } else {
            hasher.combine(0)
          }
        } else {
          hasher.combine(0)
          combine(gridSymbolOrder: subgrid.symbolOrder, into: &hasher)
          if let seed = subgrid.seed {
            hasher.combine(1)
            hasher.combine(seed)
          } else {
            hasher.combine(0)
          }
        }
      }
    case let .lattice(lattice):
      hasher.combine(2)
      combine(latticeGeometry: lattice.geometry, into: &hasher)
      combine(gridSizing: lattice.sizing, into: &hasher)
      hasher.combine(lattice.symmetry.rawValue)
      hasher.combine(lattice.symmetrySpread)
      hasher.combine(lattice.symmetryScale)
      combine(latticeRotation: lattice.rotation, into: &hasher)
      combine(latticeFlip: lattice.flip, into: &hasher)
      combine(latticeSymbolOrder: lattice.symbolOrder, into: &hasher)
      combine(latticeSubdivision: lattice.subdivision, into: &hasher)
      hasher.combine(lattice.seed)
      hasher.combineSequence(lattice.symbolPhases.keys.sorted(by: { $0.uuidString < $1.uuidString })) { hasher, id in
        hasher.combine(id)
        if let phase = lattice.symbolPhases[id] {
          hasher.combine(phase.x)
          hasher.combine(phase.y)
        }
      }
      combine(steeringField: lattice.steering.scaleMultiplier, into: &hasher)
      combine(steeringField: lattice.steering.rotationMultiplier, into: &hasher)
      combine(steeringField: lattice.steering.rotationOffsetDegrees, into: &hasher)
      combine(steeringField: lattice.steering.opacityMultiplier, into: &hasher)
      combine(steeringField: lattice.steering.morphProgress, into: &hasher)
      combine(steeringField: lattice.steering.colorProgress, into: &hasher)
      if let align = lattice.steering.alignToFlow {
        hasher.combine(1)
        hasher.combine(align.strength)
        hasher.combine(align.offset.radians)
      }
    case let .path(path):
      hasher.combine(3)
      hasher.combine(path.seed)
      hasher.combine(path.samplesPerCurve)
      hasher.combine(path.alternatingSides)
      hasher.combine(path.lateralOffset)
      hasher.combine(path.alignTangent)
      hasher.combine(path.tangentAngleOffset.radians)
      combine(steeringField: path.steering.scaleMultiplier, into: &hasher)
      combine(steeringField: path.steering.opacityMultiplier, into: &hasher)
      combine(steeringField: path.steering.morphProgress, into: &hasher)
      combine(steeringField: path.steering.colorProgress, into: &hasher)
    case let .connectedTiles(connected):
      hasher.combine(4)
      hasher.combine(connected.columns)
      hasher.combine(connected.rows)
      hasher.combine(connected.seed)
      hasher.combineSequence(connected.rules) { hasher, rule in
        hasher.combine(rule.symbolID)
        hasher.combine(rule.north)
        hasher.combine(rule.east)
        hasher.combine(rule.south)
        hasher.combine(rule.west)
        hasher.combine(rule.allowRotations)
        hasher.combine(rule.weight)
      }
    }
  }

  private static func combine(latticeGeometry: LatticeGeometry, into hasher: inout DeterministicHasher) {
    switch latticeGeometry {
    case .square:
      hasher.combine(0)
    case let .brick(shift):
      hasher.combine(1)
      hasher.combine(shift)
    case let .halfDrop(shift):
      hasher.combine(2)
      hasher.combine(shift)
    case .diamond:
      hasher.combine(3)
    case .hexagonal:
      hasher.combine(4)
    case .triangular:
      hasher.combine(5)
    case .herringbone:
      hasher.combine(6)
    case .basketweave:
      hasher.combine(7)
    case let .rhythm(rhythm, amount):
      hasher.combine(9)
      hasher.combine(rhythm.rawValue)
      hasher.combine(amount)
    case .cairoPentagonal:
      hasher.combine(10)
    case .kagome:
      hasher.combine(11)
    case .truncatedSquare:
      hasher.combine(12)
    case .snubSquare:
      hasher.combine(13)
    case let .voronoi(cellCount, relaxation, vSeed):
      hasher.combine(14)
      hasher.combine(cellCount)
      hasher.combine(relaxation)
      hasher.combine(vSeed)
    case let .bsp(minFraction, splitProb, bSeed):
      hasher.combine(15)
      hasher.combine(minFraction)
      hasher.combine(splitProb)
      hasher.combine(bSeed)
    case let .star(star, shift):
      hasher.combine(16)
      hasher.combine(star.rawValue)
      hasher.combine(shift)
    case let .custom(basisU, basisV):
      hasher.combine(8)
      hasher.combine(basisU.dx)
      hasher.combine(basisU.dy)
      hasher.combine(basisV.dx)
      hasher.combine(basisV.dy)
    }
  }

  private static func combine(latticeRotation: LatticeRotationRule, into hasher: inout DeterministicHasher) {
    switch latticeRotation {
    case .symbolDefault:
      hasher.combine(0)
    case let .fixed(angle):
      hasher.combine(1)
      hasher.combine(angle.radians)
    case let .discrete(angles):
      hasher.combine(2)
      hasher.combineSequence(angles) { hasher, angle in
        hasher.combine(angle.radians)
      }
    case let .stepped(step):
      hasher.combine(3)
      hasher.combine(step.radians)
    case let .checkerboard(even, odd):
      hasher.combine(4)
      hasher.combine(even.radians)
      hasher.combine(odd.radians)
    case let .rowAlternating(even, odd):
      hasher.combine(5)
      hasher.combine(even.radians)
      hasher.combine(odd.radians)
    case let .columnAlternating(even, odd):
      hasher.combine(6)
      hasher.combine(even.radians)
      hasher.combine(odd.radians)
    case let .alignToField(offset):
      hasher.combine(7)
      hasher.combine(offset.radians)
    }
  }

  private static func combine(latticeFlip: LatticeFlipRule, into hasher: inout DeterministicHasher) {
    switch latticeFlip {
    case .none:
      hasher.combine(0)
    case .alternateColumns:
      hasher.combine(1)
    case .alternateRows:
      hasher.combine(2)
    case .checkerboard:
      hasher.combine(3)
    case let .random(horizontal, vertical):
      hasher.combine(4)
      hasher.combine(horizontal)
      hasher.combine(vertical)
    }
  }

  private static func combine(latticeSymbolOrder: LatticeSymbolOrder, into hasher: inout DeterministicHasher) {
    switch latticeSymbolOrder {
    case .rowMajor:
      hasher.combine(0)
    case .columnMajor:
      hasher.combine(1)
    case .diagonal:
      hasher.combine(2)
    case .checkerboard:
      hasher.combine(3)
    case .snake:
      hasher.combine(4)
    case .shuffle:
      hasher.combine(5)
    case .randomWeightedPerCell:
      hasher.combine(6)
    case .spots:
      hasher.combine(8)
    case let .matrix(rows):
      hasher.combine(7)
      hasher.combineSequence(rows) { hasher, row in
        hasher.combineSequence(row) { hasher, value in
          hasher.combine(value)
        }
      }
    }
  }

  private static func combine(latticeSubdivision: LatticeSubdivision, into hasher: inout DeterministicHasher) {
    switch latticeSubdivision {
    case .none:
      hasher.combine(0)
    case let .quadtree(probability, maxDepth, scaleSymbols):
      hasher.combine(1)
      hasher.combine(probability)
      hasher.combine(maxDepth)
      hasher.combine(scaleSymbols)
    }
  }

  private static func combine(
    organicFillStrategy: PlacementModel.OrganicFillStrategy,
    into hasher: inout DeterministicHasher,
  ) {
    switch organicFillStrategy {
    case .rejection:
      hasher.combine(0)
    case .dense:
      hasher.combine(1)
    case .blueNoise:
      hasher.combine(2)
    }
  }

  private static func combine(gridSizing: PlacementModel.Grid.Sizing, into hasher: inout DeterministicHasher) {
    switch gridSizing {
    case let .count(columns, rows):
      hasher.combine(0)
      hasher.combine(columns)
      hasher.combine(rows)
    case let .fixed(cellSize, origin):
      hasher.combine(1)
      hasher.combine(cellSize)
      hasher.combine(origin)
    }
  }

  private static func combine(
    gridOffsetStrategy: PlacementModel.GridOffsetStrategy,
    into hasher: inout DeterministicHasher,
  ) {
    switch gridOffsetStrategy {
    case .none:
      hasher.combine(0)
    case let .rowShift(fraction):
      hasher.combine(1)
      hasher.combine(fraction)
    case let .columnShift(fraction):
      hasher.combine(2)
      hasher.combine(fraction)
    case let .checkerShift(fraction):
      hasher.combine(3)
      hasher.combine(fraction)
    }
  }

  private static func combine(
    gridSymbolOrder: PlacementModel.GridSymbolOrder,
    into hasher: inout DeterministicHasher,
  ) {
    switch gridSymbolOrder {
    case .rowMajor:
      hasher.combine(0)
    case .columnMajor:
      hasher.combine(1)
    case .randomWeightedPerCell:
      hasher.combine(2)
    case .shuffle:
      hasher.combine(3)
    case .diagonal:
      hasher.combine(4)
    case .snake:
      hasher.combine(5)
    }
  }

  private static func combine(
    gridSteering: PlacementModel.GridSteering,
    into hasher: inout DeterministicHasher,
  ) {
    combine(steeringField: gridSteering.scaleMultiplier, into: &hasher)
    combine(steeringField: gridSteering.rotationMultiplier, into: &hasher)
    combine(steeringField: gridSteering.rotationOffsetDegrees, into: &hasher)
    combine(steeringField: gridSteering.opacityMultiplier, into: &hasher)
    combine(steeringField: gridSteering.morphProgress, into: &hasher)
    combine(steeringField: gridSteering.colorProgress, into: &hasher)
    if let align = gridSteering.alignToFlow {
      hasher.combine(1)
      hasher.combine(align.strength)
      hasher.combine(align.offset.radians)
    }
  }

  private static func combine(
    steeringField: PlacementModel.SteeringField?,
    into hasher: inout DeterministicHasher,
  ) {
    guard let steeringField else {
      hasher.combine(0)
      return
    }

    hasher.combine(1)
    if let ids = steeringField.transformSymbolIDs {
      hasher.combine(ids.count)
      for id in ids.sorted(by: { $0.uuidString < $1.uuidString }) { hasher.combine(id) }
    }
    hasher.combine(steeringField.values.lowerBound)
    hasher.combine(steeringField.values.upperBound)
    switch steeringField.shape {
    case let .linear(from, to):
      hasher.combine(0)
      hasher.combine(from.x)
      hasher.combine(from.y)
      hasher.combine(to.x)
      hasher.combine(to.y)
    case let .radial(center, radius):
      hasher.combine(1)
      hasher.combine(center.x)
      hasher.combine(center.y)
      switch radius {
      case .autoFarthestCorner:
        hasher.combine(0)
      case let .shortestSideFraction(fraction):
        hasher.combine(1)
        hasher.combine(fraction)
      }
    case let .wave(frequencyX, frequencyY, phase):
      hasher.combine(2)
      hasher.combine(frequencyX)
      hasher.combine(frequencyY)
      hasher.combine(phase)
    case let .checker(columns, rows):
      hasher.combine(3)
      hasher.combine(columns)
      hasher.combine(rows)
    case let .seamlessNoise(frequency, seed, octaves):
      hasher.combine(4)
      hasher.combine(frequency)
      hasher.combine(seed)
      hasher.combine(octaves)
    case let .curlNoise(frequency, seed, octaves, phase):
      hasher.combine(5)
      hasher.combine(frequency)
      hasher.combine(seed)
      hasher.combine(octaves)
      hasher.combine(phase)
    case let .vortex(center, strength, falloff):
      hasher.combine(6)
      hasher.combine(center.x)
      hasher.combine(center.y)
      hasher.combine(strength)
      hasher.combine(falloff)
    case let .distanceTo(boundary, range):
      hasher.combine(7)
      hasher.combine(boundary.hashValue)
      hasher.combine(range)
    case let .imageLuminance(field):
      hasher.combine(8)
      hasher.combine(field.cacheKey)
      hasher.combine(field.invert)
    case let .combined(lhs, rhs, op):
      hasher.combine(9)
      combine(steeringField: PlacementModel.SteeringField(values: 0...1, shape: lhs), into: &hasher)
      combine(steeringField: PlacementModel.SteeringField(values: 0...1, shape: rhs), into: &hasher)
      hasher.combine(op.hashValue)
    }
    switch steeringField.easing {
    case .linear:
      hasher.combine(0)
    case .smoothStep:
      hasher.combine(1)
    case .easeIn:
      hasher.combine(2)
    case .easeOut:
      hasher.combine(3)
    case .easeInOut:
      hasher.combine(4)
    }
  }

  private static func combine(region: Region, into hasher: inout DeterministicHasher) {
    switch region {
    case .rectangle:
      hasher.combine(0)
    case let .polygon(points, mapping, padding):
      hasher.combine(1)
      hasher.combineSequence(points) { hasher, point in
        hasher.combine(point)
      }
      combine(mapping: mapping, into: &hasher)
      hasher.combine(padding)
    case let .alphaMask(mask):
      hasher.combine(2)
      hasher.combine(mask.cacheKey.deterministicFingerprintComponent)
      combine(mapping: mask.mapping, into: &hasher)
      hasher.combine(mask.padding)
      hasher.combine(mask.pixelScale)
      hasher.combine(mask.alphaThreshold)
      hasher.combine(mask.sampling == .nearest)
      hasher.combine(mask.invert)
    }
  }

  private static func combine(mapping: TesseraPolygonMapping, into hasher: inout DeterministicHasher) {
    switch mapping {
    case .canvasCoordinates:
      hasher.combine(0)
    case let .fit(mode, alignment):
      hasher.combine(1)
      switch mode {
      case .aspectFit:
        hasher.combine(0)
      case .aspectFill:
        hasher.combine(1)
      case .stretch:
        hasher.combine(2)
      }
      hasher.combine(alignment)
    }
  }

  private static func combine(collisionShape: CollisionShape, into hasher: inout DeterministicHasher) {
    switch collisionShape {
    case let .circle(center, radius):
      hasher.combine(0)
      hasher.combine(center)
      hasher.combine(radius)
    case let .rectangle(center, size):
      hasher.combine(1)
      hasher.combine(center)
      hasher.combine(size)
    case let .polygon(points):
      hasher.combine(2)
      hasher.combineSequence(points) { hasher, point in
        hasher.combine(point)
      }
    case let .polygons(pointSets):
      hasher.combine(3)
      hasher.combineSequence(pointSets) { hasher, pointSet in
        hasher.combineSequence(pointSet) { hasher, point in
          hasher.combine(point)
        }
      }
    case let .anchoredPolygon(points, anchor, size):
      hasher.combine(4)
      hasher.combine(anchor)
      hasher.combine(size)
      hasher.combineSequence(points) { hasher, point in
        hasher.combine(point)
      }
    case let .anchoredPolygons(pointSets, anchor, size):
      hasher.combine(5)
      hasher.combine(anchor)
      hasher.combine(size)
      hasher.combineSequence(pointSets) { hasher, pointSet in
        hasher.combineSequence(pointSet) { hasher, point in
          hasher.combine(point)
        }
      }
    case let .centeredPolygon(points):
      hasher.combine(6)
      hasher.combineSequence(points) { hasher, point in
        hasher.combine(point)
      }
    case let .centeredPolygons(pointSets):
      hasher.combine(7)
      hasher.combineSequence(pointSets) { hasher, pointSet in
        hasher.combineSequence(pointSet) { hasher, point in
          hasher.combine(point)
        }
      }
    }
  }
}

private extension CollisionShape {
  var outline: CGPath {
    let path = CGMutablePath()
    switch self {
    case let .circle(center, radius):
      path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    case let .rectangle(center, size):
      path.addRect(CGRect(
        x: center.x - size.width * 0.5, y: center.y - size.height * 0.5, width: size.width, height: size.height,
      ))
    default:
      for polygon in CollisionMath.polygonPointSets(for: self) where polygon.count >= 3 {
        path.addLines(between: polygon)
        path.closeSubpath()
      }
    }
    return path
  }
}
