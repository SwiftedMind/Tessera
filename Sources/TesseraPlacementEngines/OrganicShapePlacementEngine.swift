// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore

/// Places symbols using organic rejection sampling with spatial hashing.
package enum OrganicShapePlacementEngine {
  package typealias PlacementSymbolDescriptor = ShapePlacementEngine.PlacementSymbolDescriptor
  package typealias PinnedSymbolDescriptor = ShapePlacementEngine.PinnedSymbolDescriptor
  package typealias PlacedSymbolDescriptor = ShapePlacementEngine.PlacedSymbolDescriptor
  package typealias PlacedCollider = ShapePlacementEngine.PlacedCollider

  private struct DensePlacementCandidate {
    package var descriptor: PlacedSymbolDescriptor
    package var collisionTransform: CollisionTransform
    package var transformBasis: CollisionTransformBasis
    package var polygons: [CollisionPolygon]
    package var boundingRadius: CGFloat
    package var minimumSpacing: CGFloat
    package var choiceSequenceState: ShapePlacementEngine.ChoiceSequenceState
    package var score: Double
  }

  private enum DenseFillTuning {
    package static let stronglyLargerPhaseEnd = 0.12
    package static let largerPhaseEnd = 0.28
    package static let smallerPhaseStart = 0.50
    package static let stronglySmallerPhaseStart = 0.72
    package static let fillerRecoveryProgressFloor = stronglySmallerPhaseStart

    package static let recoveryAttemptMinimum = 32
    package static let recoveryAttemptMaximum = 240
    package static let recoveryAttemptTargetDivisor = 2

    // Targeted advancing-front + clearance-guided sampling needs far fewer attempts per symbol
    // than blind dart-throwing while achieving higher packing density.
    package static let standardEarlyAttempts = 18
    package static let standardMiddleAttempts = 20
    package static let standardLateAttempts = 24
    package static let standardFinalAttempts = 28
    package static let rescueEarlyAttempts = 26
    package static let rescueMiddleAttempts = 30
    package static let rescueFinalAttempts = 36
    package static let earlyAcceptValidCountEarly = 7
    package static let earlyAcceptValidCountLate = 4
  }

  /// Generates placed symbol descriptors using the organic placement configuration.
  ///
  /// - Parameters:
  ///   - size: The size of the tile to populate with symbols.
  ///   - symbolDescriptors: The available symbols with resolved collision metadata.
  ///   - pinnedSymbolDescriptors: Symbols that must be placed at fixed positions before sampling.
  ///   - edgeBehavior: The edge behavior to apply when testing collisions.
  ///   - configuration: The organic placement configuration.
  ///   - symmetry: Wallpaper symmetry of the layer. Every accepted symbol brings its whole set of copies, and symbols
  ///     and spacing shrink together when they are too large for the symmetric region.
  ///   - region: Optional polygon region in tile space used to constrain placement.
  ///   - alphaMask: Optional alpha mask used to constrain placement.
  ///   - maskConstraintMode: How strictly the alpha mask constrains collision geometry.
  ///   - randomGenerator: The random number generator that drives placement.
  ///   - diagnostics: Optional collision diagnostics for profiling.
  /// - Returns: The placed symbol descriptors for the tile.
  package static func placeSymbolDescriptors(
    in size: CGSize,
    symbolDescriptors: [PlacementSymbolDescriptor],
    pinnedSymbolDescriptors: [PinnedSymbolDescriptor],
    edgeBehavior: TesseraEdgeBehavior,
    configuration: PlacementModel.Organic,
    symmetry: LayerSymmetry = .none,
    region: TesseraResolvedPolygonRegion? = nil,
    alphaMask: (any PlacementMask)? = nil,
    maskConstraintMode: ShapePlacementMaskConstraint.Mode = .sampledCollisionGeometry,
    randomGenerator: inout some RandomNumberGenerator,
    diagnostics: ShapePlacementCollision.Diagnostics? = nil,
  ) -> [PlacedSymbolDescriptor] {
    let orbit = LayerSymmetryOrbit(symmetry: symmetry, tileSize: size)
    // Copies wrap around the tile, so their collisions have to as well.
    let edgeBehavior = orbit == nil ? edgeBehavior : .seamlessWrapping
    let maximumSpacingMultiplier = max(
      0,
      ShapePlacementSteering.maximumValue(
        for: configuration.steering.minimumSpacingMultiplier,
        defaultValue: 1,
      ),
    )
    let maximumScaleMultiplier = max(
      0,
      ShapePlacementSteering.maximumValue(
        for: configuration.steering.scaleMultiplier,
        defaultValue: 1,
      ),
    )
    let symmetryFit = orbit.map { orbit in
      symmetryFit(
        maximumClearance: orbit.maximumClearance,
        maximumRadius: maximumBoundingRadius(
          for: symbolDescriptors,
          maximumScaleMultiplier: CGFloat(maximumScaleMultiplier),
        ),
        maximumSpacing: CGFloat(max(0, configuration.minimumSpacing) * maximumSpacingMultiplier),
      )
    } ?? 1
    let symbolDescriptors = symmetryFit < 1 ? symbolDescriptors.map { $0.scaled(by: symmetryFit) } : symbolDescriptors
    let baseMinimumSpacing = CGFloat(max(0, configuration.minimumSpacing) * symmetryFit)
    let maximumMinimumSpacing = baseMinimumSpacing * CGFloat(maximumSpacingMultiplier)
    let clampedDensity = max(0, min(1, configuration.density))
    let maximumCount = max(0, configuration.maximumSymbolCount)

    let tileArea = Double(size.width * size.height)
    let regionArea = region.map { Double($0.area) } ?? tileArea
    let resolvedMaskFilledFraction = alphaMask?.filledFraction ?? 1
    let maskArea = alphaMask.map { _ in resolvedMaskFilledFraction * tileArea } ?? tileArea
    let constrainedArea = min(regionArea, maskArea)
    let approximateSymbolArea = max(Double(maximumMinimumSpacing * maximumMinimumSpacing), 1)
    let estimatedCount = Int(constrainedArea / approximateSymbolArea * clampedDensity)
    let targetCount = min(max(0, estimatedCount), maximumCount)
    let copiesPerPlacement = orbit?.count ?? 1
    // Shapes of the repeats next to this one take room, but not the place of a shape in it.
    let pinnedCount = pinnedSymbolDescriptors.count { pin in
      pin.repeats || CGRect(origin: .zero, size: size).contains(pin.position)
    }
    let remainingCopyCount = min(max(0, targetCount - pinnedCount), maximumCount)
    // Counts placement decisions. With symmetry, each one adds a full set, and at least one set stays visible.
    let remainingTargetCount = remainingCopyCount > 0 ? max(1, remainingCopyCount / copiesPerPlacement) : 0

    let wrapOffsets = ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: edgeBehavior)
    let minimumSpacingMultiplierEvaluator = ShapePlacementSteering.evaluator(
      for: configuration.steering.minimumSpacingMultiplier,
      canvasSize: size,
      defaultValue: 1,
    )
    let scaleMultiplierEvaluator = ShapePlacementSteering.evaluator(
      for: configuration.steering.scaleMultiplier,
      canvasSize: size,
      defaultValue: 1,
    )
    let rotationMultiplierEvaluator = ShapePlacementSteering.evaluator(
      for: configuration.steering.rotationMultiplier,
      canvasSize: size,
      defaultValue: 1,
    )
    let rotationOffsetDegreesEvaluator = ShapePlacementSteering.evaluator(
      for: configuration.steering.rotationOffsetDegrees,
      canvasSize: size,
      defaultValue: 0,
    )
    let opacityMultiplierEvaluator = ShapePlacementSteering.evaluator(
      for: configuration.steering.opacityMultiplier,
      canvasSize: size,
      defaultValue: 1,
    )
    let flowAlignmentEvaluator = rotationOffsetDegreesEvaluator ?? scaleMultiplierEvaluator ??
      rotationMultiplierEvaluator ?? opacityMultiplierEvaluator
    let speciesBiasEvaluators: [UUID: ShapePlacementSteering.Evaluator] = configuration.steering.speciesWeightBias
      .reduce(into: [:]) { acc, pair in
        if let eval = ShapePlacementSteering.evaluator(for: pair.value, canvasSize: size, defaultValue: 1) {
          acc[pair.key] = eval
        }
      }
    let regionPointSampler = region.flatMap { RegionPointSampler(region: $0) }
    let sparseMaskPointSampler = alphaMask.flatMap { alphaMask -> SparseMaskPointSampler? in
      guard let discreteMask = alphaMask as? any DiscretePlacementMask else { return nil }

      return SparseMaskPointSampler(
        mask: discreteMask,
        filledFraction: resolvedMaskFilledFraction,
      )
    }
    let maskContains = alphaMask.map { PlacementMaskContainment.containsFunction(for: $0) }

    let fixedColliders: [PlacedCollider] = pinnedSymbolDescriptors.map { pinnedSymbol in
      let collisionTransform = CollisionTransform(
        position: pinnedSymbol.position,
        rotation: CGFloat(pinnedSymbol.rotationRadians),
        scale: pinnedSymbol.scale,
      )
      return PlacedCollider(
        collisionShape: pinnedSymbol.collisionShape,
        collisionTransform: collisionTransform,
        polygons: CollisionMath.polygons(for: pinnedSymbol.collisionShape),
        boundingRadius: pinnedSymbol.collisionShape.boundingRadius(atScale: collisionTransform.scale),
        minimumSpacing: 0,
        repeats: pinnedSymbol.repeats,
      )
    }

    let maximumGeneratedBoundingRadius = maximumBoundingRadius(
      for: symbolDescriptors,
      maximumScaleMultiplier: CGFloat(maximumScaleMultiplier),
    )
    let symbolBoundingRadiusByID = symbolDescriptors.reduce(into: [UUID: CGFloat]()) { radiiByID, symbol in
      radiiByID[symbol.id] = preferredBoundingRadius(
        for: symbol,
        maximumScaleMultiplier: CGFloat(maximumScaleMultiplier),
      )
    }
    let minimumKnownSymbolRadius = symbolBoundingRadiusByID.values.min() ?? 0
    let maximumKnownSymbolRadius = symbolBoundingRadiusByID.values.max() ?? minimumKnownSymbolRadius

    // Never let large pinned symbols inflate the spatial hash cell size — test pinned colliders separately.
    let maximumInteractionDistance = maximumGeneratedBoundingRadius * 2 + maximumMinimumSpacing
    let renderableLeafDescriptors = symbolDescriptors.flatMap(\.renderableLeafDescriptors)
    let polygonCache: [UUID: [CollisionPolygon]] = renderableLeafDescriptors.reduce(into: [:]) { cache, symbol in
      cache[symbol.id] = CollisionMath.polygons(for: symbol.collisionShape)
    }
    let collisionAreaByID: [UUID: CGFloat] = renderableLeafDescriptors.reduce(into: [:]) { cache, symbol in
      guard let polygons = polygonCache[symbol.id] else { return }

      cache[symbol.id] = collisionAreaEstimate(
        for: symbol.collisionShape,
        polygons: polygons,
        scale: 1,
      )
    }
    let unscaledInradiusByID: [UUID: CGFloat] = renderableLeafDescriptors.reduce(into: [:]) { cache, symbol in
      cache[symbol.id] = OrganicClearanceField.conservativeInradius(
        for: symbol.collisionShape,
        scale: 1,
      )
    }
    let minimumPossibleInradius: CGFloat = renderableLeafDescriptors
      .map { leaf in
        let minScale = CGFloat(max(0, leaf.resolvedScaleRange.lowerBound))
        return (unscaledInradiusByID[leaf.id] ?? 0) * minScale
      }
      .min() ?? 0

    // Size the multi-cell spatial grid to the median symbol diameter so small fillers check ~2-6 neighbors
    // instead of querying a huge fraction of the canvas when mixed with large hero shapes.
    let sortedRadii = symbolBoundingRadiusByID.values.sorted()
    let medianRadius = sortedRadii.isEmpty ? maximumGeneratedBoundingRadius : sortedRadii[sortedRadii.count / 2]
    let preferredCellSize = max(medianRadius * 2 + baseMinimumSpacing, 12)

    // Estimate realistic physical capacity for dense-fill phase progression so phase transitions
    // (large -> neutral -> small fillers) do not stall when `minimumSpacing` is small.
    let denseProgressDenominator = estimatedDenseProgressDenominator(
      constrainedArea: constrainedArea / Double(copiesPerPlacement),
      symbolDescriptors: symbolDescriptors,
      collisionAreaByID: collisionAreaByID,
      baseMinimumSpacing: baseMinimumSpacing,
      remainingTargetCount: remainingTargetCount,
    )

    var generatedColliders: [PlacedCollider] = []
    generatedColliders.reserveCapacity(remainingTargetCount * copiesPerPlacement)

    var spatialGrid = MultiCellSpatialGrid(
      tileSize: size,
      preferredCellSize: preferredCellSize,
      edgeBehavior: edgeBehavior,
      expectedColliderCapacity: remainingTargetCount * copiesPerPlacement,
    )

    // Build a coarse clearance/distance field whenever packing densely, using blue-noise, or constrained by a
    // mask/region.
    let usesClearanceField = configuration.fillStrategy != .rejection ||
      orbit != nil ||
      region != nil ||
      alphaMask != nil ||
      pinnedCount > 0
    var clearanceField: OrganicClearanceField? = if usesClearanceField, size.width > 0, size.height > 0 {
      OrganicClearanceField(
        tileSize: size,
        edgeBehavior: edgeBehavior,
        region: region,
        alphaMask: alphaMask,
        maskContains: maskContains,
        maskConstraintMode: maskConstraintMode,
        pinnedColliders: fixedColliders,
        maximumClearance: orbit.map { orbit in { orbit.clearance(at: $0) } },
        // Copies of a point are the same place, unless a region or mask lets only some of them through.
        isWorthSampling: region == nil && alphaMask == nil ? orbit
          .map { orbit in { orbit.representsItsCopies($0) } } : nil,
        minimumLiveClearance: minimumPossibleInradius,
        maximumTrackableRadius: max(maximumGeneratedBoundingRadius + maximumMinimumSpacing, 16),
      )
    } else {
      nil
    }

    var placedDescriptors: [PlacedSymbolDescriptor] = []
    placedDescriptors.reserveCapacity(remainingTargetCount)
    var choiceSequenceState = ShapePlacementEngine.ChoiceSequenceState()
    var saturationStopState = SaturationStopState(remainingTargetCount: remainingTargetCount)

    diagnostics?.placementOuterAttempts = 0
    diagnostics?.placementSuccesses = 0
    diagnostics?.placementSuccessesUsingRescue = 0
    diagnostics?.placementFailures = 0
    diagnostics?.terminatedForSaturation = false

    let maximumPlacementAttemptCount = maximumPlacementAttemptCount(
      fillStrategy: configuration.fillStrategy,
      targetCount: remainingTargetCount,
      placesSymmetricSets: orbit != nil,
    )
    let isDenseFill = configuration.fillStrategy == .dense
    let isBlueNoise = configuration.fillStrategy == .blueNoise
    let usesAdvancingFront = isDenseFill || isBlueNoise
    // Active frontier indices for Bridson/advancing-front annulus sampling.
    var activeFrontierIndices: [Int] = []
    activeFrontierIndices.reserveCapacity(remainingTargetCount)
    var placementAttemptIndex = 0
    // A symmetric tile holds few decisions, so chance alone could leave out whole symbols. Each gets a turn first.
    let cast = orbit == nil ? [] : cast(from: symbolDescriptors, areas: collisionAreaByID)
    var openingCast = openingCast(from: cast, limit: denseProgressDenominator)
    // Medium symbols need patience once the largest ones sit. Few take part, so this costs next to nothing.
    let openingAttemptLimit = 40
    var openingAttemptCount = 0
    // Space only shrinks. A symbol that keeps missing hands its turns to those that still fit, so small ones fill the
    // tile however rarely the pattern picks them.
    var fittingCast = cast
    var missCounts: [UUID: Int] = [:]
    let missLimit = 12
    var mirroredPolygonCache: [MirroredPolygonKey: [CollisionPolygon]] = [:]

    // Adds an accepted symbol, with its symmetric copies, to everything later candidates are tested against.
    func record(_ collider: PlacedCollider, renderSymbolID: UUID, unscaledInradius: CGFloat) {
      if usesAdvancingFront {
        activeFrontierIndices.append(generatedColliders.count)
      }
      let colliders = orbit.map { orbit in
        symmetricColliders(
          of: ShapePlacementCollision.PlacementCandidate(
            collisionShape: collider.collisionShape,
            collisionTransform: collider.collisionTransform,
            polygons: collider.polygons,
            boundingRadius: collider.boundingRadius,
            minimumSpacing: collider.minimumSpacing,
          ),
          orbit: orbit,
          polygonCache: &mirroredPolygonCache,
          renderSymbolID: renderSymbolID,
        )
      } ?? [collider]
      for collider in colliders {
        spatialGrid.insert(
          colliderIndex: generatedColliders.count,
          position: collider.collisionTransform.position,
          paddedRadius: abs(collider.boundingRadius) + collider.minimumSpacing,
        )
        generatedColliders.append(collider)
        clearanceField?.recordPlacement(
          center: collider.collisionTransform.position,
          inradius: unscaledInradius * collider.collisionTransform.scale,
          minimumSpacing: collider.minimumSpacing,
          influenceMargin: maximumGeneratedBoundingRadius + maximumMinimumSpacing,
        )
      }
    }

    while placementAttemptIndex < maximumPlacementAttemptCount,
          placedDescriptors.count < remainingTargetCount {
      if Task.isCancelled {
        return placedDescriptors
      }

      let usesDenseFillerRecovery = isDenseFill &&
        placementAttemptIndex >= remainingTargetCount
      let progressDenominator = (isDenseFill || isBlueNoise) ? denseProgressDenominator : remainingTargetCount
      let symbolSelectionMode = symbolSelectionMode(
        fillStrategy: configuration.fillStrategy,
        placedCount: placedDescriptors.count,
        targetCount: progressDenominator,
        saturationStopState: saturationStopState,
        usesFillerRecovery: usesDenseFillerRecovery,
      )
      let placedProgress = placementProgress(
        placedCount: placedDescriptors.count,
        targetCount: progressDenominator,
      )
      let placementSearchProgress = usesDenseFillerRecovery ?
        max(placedProgress, DenseFillTuning.fillerRecoveryProgressFloor) :
        placedProgress

      let castMember = openingCast.last
      guard var selectedSymbol = castMember?.symbol ?? pickSymbol(
        from: symbolDescriptors,
        symbolBoundingRadiusByID: symbolBoundingRadiusByID,
        minimumRadius: minimumKnownSymbolRadius,
        maximumRadius: maximumKnownSymbolRadius,
        selectionMode: symbolSelectionMode,
        using: &randomGenerator,
      ) else { break }

      let choiceSeed = organicChoiceSeed(
        baseSeed: configuration.seed,
        placementAttemptIndex: placementAttemptIndex,
        symbolID: selectedSymbol.id,
        symbolChoiceSeed: selectedSymbol.choiceSeed,
      )
      var choiceRandomGenerator = SeededGenerator(seed: choiceSeed)
      var tentativeChoiceSequenceState = choiceSequenceState
      var didPlaceSymbol = false
      var didUseRescueSearch = false
      var pickedLeaf = castMember?.leaf ?? ShapePlacementEngine.resolveLeafSymbolDescriptor(
        from: selectedSymbol,
        randomGenerator: &choiceRandomGenerator,
        sequenceState: &tentativeChoiceSequenceState,
      )
      if castMember == nil, let leaf = pickedLeaf, missCounts[leaf.id, default: 0] >= missLimit,
         let other = fittingCast.randomElement(using: &randomGenerator) {
        (selectedSymbol, pickedLeaf) = other
      }
      if let selectedRenderSymbol = pickedLeaf, let selectedPolygons = polygonCache[selectedRenderSymbol.id] {
        let shouldUseRescueSearch = saturationStopState.shouldUseCandidateRescue || usesDenseFillerRecovery
        didUseRescueSearch = shouldUseRescueSearch
        let attemptPolicy = CandidateAttemptPolicy.make(
          for: selectedRenderSymbol,
          fillStrategy: configuration.fillStrategy,
          usesRescueSearch: shouldUseRescueSearch,
          placedProgress: placementSearchProgress,
          using: &randomGenerator,
        )
        let selectedCollisionArea: CGFloat? = if isDenseFill {
          collisionAreaByID[selectedRenderSymbol.id] ?? collisionAreaEstimate(
            for: selectedRenderSymbol.collisionShape,
            polygons: selectedPolygons,
            scale: 1,
          )
        } else {
          nil
        }
        let selectedUnscaledInradius = unscaledInradiusByID[selectedRenderSymbol.id] ?? 0
        var bestDenseCandidate: DensePlacementCandidate?
        var validDenseCandidateCount = 0

        // Pick one anchor from the active advancing-front queue for annulus probes in dense/blueNoise modes.
        var frontierAnchorIndex: Int?
        if usesAdvancingFront, activeFrontierIndices.isEmpty == false {
          let frontierSlot = Int.random(in: 0..<activeFrontierIndices.count, using: &randomGenerator)
          frontierAnchorIndex = activeFrontierIndices[frontierSlot]
        }

        for attemptIndex in 0..<attemptPolicy.maximumAttempts {
          if Task.isCancelled {
            return placedDescriptors
          }

          let candidateBaseParameters = attemptPolicy.baseParameters(
            for: attemptIndex,
            using: &randomGenerator,
          )
          let candidateEstRadius = selectedRenderSymbol.boundingRadius(
            atScale: CGFloat(candidateBaseParameters.scale),
          )
          let candidateEstInradius = selectedUnscaledInradius * CGFloat(candidateBaseParameters.scale)

          let position: CGPoint? = if usesAdvancingFront,
                                      let anchorIndex = frontierAnchorIndex,
                                      attemptIndex.isMultiple(of: 2) == false {
            // Advancing-front / Bridson annulus probe right next to an already-placed symbol.
            sampleAdvancingFrontPosition(
              around: generatedColliders[anchorIndex],
              candidateRadius: candidateEstRadius,
              baseMinimumSpacing: baseMinimumSpacing,
              tightness: isBlueNoise ? 0.55 : 0.30,
              tileSize: size,
              edgeBehavior: edgeBehavior,
              region: region,
              alphaMaskContains: maskContains,
              diagnostics: diagnostics,
              using: &randomGenerator,
            )
          } else {
            samplePosition(
              in: size,
              region: region,
              regionPointSampler: regionPointSampler,
              alphaMaskContains: maskContains,
              sparseMaskPointSampler: sparseMaskPointSampler,
              clearanceField: &clearanceField,
              requiredInradius: candidateEstInradius,
              preferLargestGap: castMember == nil && (isDenseFill || saturationStopState.shouldPreferOpenCells),
              diagnostics: diagnostics,
              using: &randomGenerator,
            )
          }

          guard let position else { continue }

          let spacingMultiplier = max(
            0,
            minimumSpacingMultiplierEvaluator?.value(at: position) ?? 1,
          )
          let candidateMinimumSpacing = baseMinimumSpacing * CGFloat(spacingMultiplier)
          let scaleMultiplier = max(
            0,
            scaleMultiplierEvaluator?.transformValue(at: position, for: selectedRenderSymbol.id) ?? 1,
          )
          var scale = max(0, candidateBaseParameters.scale * scaleMultiplier)

          // In dense mode during late/rescue stages, if the clearance pocket is slightly tighter than the
          // sampled scale, fit the scale down within the symbol's allowed range so small gaps fill cleanly.
          if isDenseFill,
             let field = clearanceField,
             selectedUnscaledInradius > 0 {
            let localClearance = CGFloat(field.clearanceAt(position))
            let minAllowedScale = max(0, selectedRenderSymbol.resolvedScaleRange.lowerBound) * scaleMultiplier
            let requiredAtScale = selectedUnscaledInradius * CGFloat(scale)
            if localClearance > 0, requiredAtScale > localClearance + CGFloat(field.cellHalfDiagonal) {
              let fittedScale =
                Double((localClearance + CGFloat(field.cellHalfDiagonal) * 0.5) / selectedUnscaledInradius)
              if fittedScale >= minAllowedScale, fittedScale < scale {
                scale = fittedScale
              }
            }
          }

          let rotationMultiplier = max(
            0,
            rotationMultiplierEvaluator?.transformValue(at: position, for: selectedRenderSymbol.id) ?? 1,
          )
          let rotationOffsetDegrees = rotationOffsetDegreesEvaluator?.transformValue(
            at: position,
            for: selectedRenderSymbol.id,
          ) ?? 0
          let rotationOffsetRadians = rotationOffsetDegrees * Double.pi / 180
          var rotationRadians = candidateBaseParameters.rotationRadians * rotationMultiplier + rotationOffsetRadians
          if let align = configuration.steering.alignToFlow, let flowEval = flowAlignmentEvaluator {
            let flowAngle = flowEval.gradientAngle(at: position) + align.offset.radians
            rotationRadians = rotationRadians * (1 - align.strength) + flowAngle * align.strength
          }
          let candidateOpacity = max(0, min(1, opacityMultiplierEvaluator?.value(at: position) ?? 1))

          // Spatial species weight bias: softly reject candidates outside their preferred region.
          if !speciesBiasEvaluators.isEmpty,
             let biasEval = speciesBiasEvaluators[selectedRenderSymbol.id] ?? speciesBiasEvaluators[selectedSymbol.id] {
            let acceptProb = max(0, min(1, biasEval.value(at: position)))
            if acceptProb < 0.999, Double.random(in: 0..<1, using: &randomGenerator) > acceptProb {
              continue
            }
          }

          let candidateTransform = CollisionTransform(
            position: position,
            rotation: CGFloat(rotationRadians),
            scale: CGFloat(scale),
          )
          let candidateBasis = CollisionTransformBasis(transform: candidateTransform)
          let candidateCollisionShape = selectedRenderSymbol.collisionShape
          let candidateBoundingRadius = selectedRenderSymbol.boundingRadius(atScale: candidateTransform.scale)
          let candidateCollision = ShapePlacementCollision.PlacementCandidate(
            collisionShape: candidateCollisionShape,
            collisionTransform: candidateTransform,
            transformBasis: candidateBasis,
            polygons: selectedPolygons,
            boundingRadius: candidateBoundingRadius,
            minimumSpacing: candidateMinimumSpacing,
          )

          if let alphaMask {
            // Skip expensive per-vertex mask sampling when the precomputed EDT proves the shape is well inside.
            let isProvenInside = maskConstraintMode == .sampledCollisionGeometry &&
              (clearanceField?.isGuaranteedInsideMask(at: position, boundingRadius: candidateBoundingRadius) ?? false)
            if isProvenInside == false {
              let maskValidation = ShapePlacementMaskConstraint.validationResult(
                alphaMask,
                collisionTransform: candidateTransform,
                transformBasis: candidateBasis,
                polygons: selectedPolygons,
                mode: maskConstraintMode,
                centerAlreadyValidated: true,
                boundingRadius: candidateBoundingRadius,
              )
              switch maskValidation {
              case .accepted:
                break
              case .rejectedAtCenterPoint:
                diagnostics?.centerPointMaskRejects += 1
                continue
              case .rejectedAtSampledGeometry:
                diagnostics?.sampledGeometryMaskRejects += 1
                continue
              }
            }
          }

          var minimumSurfaceGap = CGFloat.greatestFiniteMagnitude
          if fixedColliders.isEmpty == false {
            guard ShapePlacementCollision.isPlacementValidAgainstAll(
              candidate: candidateCollision,
              colliders: fixedColliders,
              tileSize: size,
              edgeBehavior: edgeBehavior,
              wrapOffsets: wrapOffsets,
              trackMinimumSurfaceGap: isDenseFill,
              minimumSurfaceGap: &minimumSurfaceGap,
              diagnostics: diagnostics,
            ) else {
              diagnostics?.symbolCollisionRejects += 1
              continue
            }
          }

          let queryRadius = abs(candidateBoundingRadius) + candidateMinimumSpacing
          guard spatialGrid.isPlacementValid(
            candidate: candidateCollision,
            queryRadius: queryRadius,
            allColliders: generatedColliders,
            tileSize: size,
            wrapOffsets: wrapOffsets,
            trackMinimumSurfaceGap: isDenseFill,
            minimumSurfaceGap: &minimumSurfaceGap,
            diagnostics: diagnostics,
          ) else {
            diagnostics?.symbolCollisionRejects += 1
            if orbit != nil { clearanceField?.recordMiss(at: position, inradius: candidateEstInradius) }
            continue
          }

          if let orbit {
            let copies = symmetricColliders(
              of: candidateCollision,
              orbit: orbit,
              polygonCache: &mirroredPolygonCache,
              renderSymbolID: selectedRenderSymbol.id,
            )
            guard symmetricSetIsValid(
              copies,
              copiesToCheck: orbit.copiesToCheck,
              spatialGrid: &spatialGrid,
              generatedColliders: generatedColliders,
              fixedColliders: fixedColliders,
              tileSize: size,
              wrapOffsets: wrapOffsets,
              trackMinimumSurfaceGap: isDenseFill,
              minimumSurfaceGap: &minimumSurfaceGap,
              diagnostics: diagnostics,
            ) else {
              diagnostics?.symbolCollisionRejects += 1
              clearanceField?.recordMiss(at: position, inradius: candidateEstInradius)
              continue
            }
          }

          if isDenseFill {
            guard let selectedCollisionArea else { continue }

            validDenseCandidateCount += 1
            let score = denseCandidateScore(
              candidateScale: candidateTransform.scale,
              unscaledCollisionArea: selectedCollisionArea,
              minimumSurfaceGap: minimumSurfaceGap,
              maximumInteractionDistance: maximumInteractionDistance,
              placedProgress: placementSearchProgress,
              selectionMode: symbolSelectionMode,
            )
            if let currentBestDenseCandidate = bestDenseCandidate,
               score <= currentBestDenseCandidate.score {
              // No improvement over current best.
            } else {
              let candidate = PlacedSymbolDescriptor(
                symbolId: selectedSymbol.id,
                renderSymbolId: selectedRenderSymbol.id,
                zIndex: selectedSymbol.zIndex,
                sourceOrder: selectedSymbol.sourceOrder,
                position: position,
                rotationRadians: rotationRadians,
                scale: CGFloat(scale),
                opacity: candidateOpacity,
                clipRect: nil,
                collisionShape: candidateCollisionShape,
              )
              bestDenseCandidate = DensePlacementCandidate(
                descriptor: candidate,
                collisionTransform: candidateTransform,
                transformBasis: candidateBasis,
                polygons: selectedPolygons,
                boundingRadius: candidateBoundingRadius,
                minimumSpacing: candidateMinimumSpacing,
                choiceSequenceState: tentativeChoiceSequenceState,
                score: score,
              )
            }

            // The snuggest place for the first symbol is always the one beside its own reflection. Any place that fits
            // gives every seed a character of its own.
            if orbit != nil, placedDescriptors.isEmpty { break }

            // Early accept once we have sampled several valid candidates and found a snug placement.
            let requiredValidCount = placementSearchProgress < DenseFillTuning.largerPhaseEnd
              ? DenseFillTuning.earlyAcceptValidCountEarly
              : DenseFillTuning.earlyAcceptValidCountLate
            let isSnugContact = generatedColliders.isEmpty ||
              minimumSurfaceGap <= max(candidateBoundingRadius * 0.25, baseMinimumSpacing * 1.25 + 2)
            if validDenseCandidateCount >= requiredValidCount, isSnugContact {
              break
            }
            continue
          }

          let candidate = PlacedSymbolDescriptor(
            symbolId: selectedSymbol.id,
            renderSymbolId: selectedRenderSymbol.id,
            zIndex: selectedSymbol.zIndex,
            sourceOrder: selectedSymbol.sourceOrder,
            position: position,
            rotationRadians: rotationRadians,
            scale: CGFloat(scale),
            opacity: candidateOpacity,
            clipRect: nil,
            collisionShape: candidateCollisionShape,
          )
          let collider = PlacedCollider(
            collisionShape: candidateCollisionShape,
            collisionTransform: candidateTransform,
            polygons: selectedPolygons,
            boundingRadius: candidateBoundingRadius,
            minimumSpacing: candidateMinimumSpacing,
            worldGeometry: CollisionMath.prepareWorldGeometry(
              for: candidateCollisionShape,
              basis: candidateBasis,
              polygons: selectedPolygons,
            ),
          )

          choiceSequenceState = tentativeChoiceSequenceState
          placedDescriptors.append(candidate)

          record(collider, renderSymbolID: selectedRenderSymbol.id, unscaledInradius: selectedUnscaledInradius)

          didPlaceSymbol = true
          break
        }

        if let bestDenseCandidate {
          choiceSequenceState = bestDenseCandidate.choiceSequenceState
          placedDescriptors.append(bestDenseCandidate.descriptor)

          let collider = PlacedCollider(
            collisionShape: bestDenseCandidate.descriptor.collisionShape,
            collisionTransform: bestDenseCandidate.collisionTransform,
            polygons: bestDenseCandidate.polygons,
            boundingRadius: bestDenseCandidate.boundingRadius,
            minimumSpacing: bestDenseCandidate.minimumSpacing,
            worldGeometry: CollisionMath.prepareWorldGeometry(
              for: bestDenseCandidate.descriptor.collisionShape,
              basis: bestDenseCandidate.transformBasis,
              polygons: bestDenseCandidate.polygons,
            ),
          )
          record(collider, renderSymbolID: selectedRenderSymbol.id, unscaledInradius: selectedUnscaledInradius)

          didPlaceSymbol = true
        } else if usesAdvancingFront, let failedAnchor = frontierAnchorIndex, activeFrontierIndices.count > 1,
                  // Retire frontier anchors that no longer yield valid neighbors so we stay on active growth edges.
                  let slot = activeFrontierIndices.firstIndex(of: failedAnchor) {
          let lastSlot = activeFrontierIndices.count - 1
          if slot != lastSlot {
            activeFrontierIndices[slot] = activeFrontierIndices[lastSlot]
          }
          activeFrontierIndices.removeLast()
        }
      }

      if orbit != nil, castMember == nil, let pickedLeaf {
        missCounts[pickedLeaf.id] = didPlaceSymbol ? 0 : missCounts[pickedLeaf.id, default: 0] + 1
        if missCounts[pickedLeaf.id] == missLimit {
          fittingCast.removeAll { $0.leaf.id == pickedLeaf.id }
          if fittingCast.isEmpty { break }
        }
      }
      if castMember != nil {
        openingAttemptCount += 1
        if didPlaceSymbol || openingAttemptCount == openingAttemptLimit {
          openingCast.removeLast()
          openingAttemptCount = 0
        }
      }
      if didPlaceSymbol {
        diagnostics?.placementSuccesses += 1
        if didUseRescueSearch {
          diagnostics?.placementSuccessesUsingRescue += 1
        }
      } else {
        diagnostics?.placementFailures += 1
      }
      let reachedSaturationLimit = saturationStopState.recordAttempt(didPlaceSymbol: didPlaceSymbol)
      diagnostics?.placementOuterAttempts = saturationStopState.outerAttempts
      placementAttemptIndex += 1

      if reachedSaturationLimit, orbit == nil {
        diagnostics?.terminatedForSaturation = true
        break
      }
      if let field = clearanceField,
         field.hasOpenCells == false,
         didPlaceSymbol == false,
         region == nil,
         saturationStopState.outerAttempts >= 32 {
        diagnostics?.terminatedForSaturation = true
        break
      }
    }

    if let orbit {
      // Relaxation moves symbols one by one, which would pull the sets apart.
      return placedDescriptors.enumerated().flatMap { set, placement in
        orbit.copies(of: placement.position).filter { copy in
          (region?.contains(copy.position) ?? true) && (maskContains?(copy.position) ?? true)
        }
        .map { placement.copied(to: $0, set: set, stretch: orbit.stretch) }
      }
    }

    let effectiveRelaxationIterations = configuration.relaxationIterations > 0
      ? configuration.relaxationIterations
      : (isBlueNoise ? 3 : 0)
    if effectiveRelaxationIterations > 0, placedDescriptors.count > 1 {
      relaxPlacements(
        descriptors: &placedDescriptors,
        colliders: &generatedColliders,
        fixedColliders: fixedColliders,
        tileSize: size,
        edgeBehavior: edgeBehavior,
        wrapOffsets: wrapOffsets,
        region: region,
        alphaMask: alphaMask,
        maskContains: maskContains,
        maskConstraintMode: maskConstraintMode,
        iterations: effectiveRelaxationIterations,
      )
    }

    return placedDescriptors
  }

  private typealias CastMember = (symbol: PlacementSymbolDescriptor, leaf: PlacementSymbolDescriptor.RenderDescriptor)

  /// Every symbol that can appear, including the members of choices, with the largest last.
  private static func cast(from symbols: [PlacementSymbolDescriptor], areas: [UUID: CGFloat]) -> [CastMember] {
    func leaves(of symbol: PlacementSymbolDescriptor) -> [PlacementSymbolDescriptor.RenderDescriptor] {
      guard symbol.weight.isFinite, symbol.weight > 0 else { return [] }

      return symbol.renderDescriptor.map { [$0] } ?? symbol.choices.flatMap(leaves)
    }
    func area(_ leaf: PlacementSymbolDescriptor.RenderDescriptor) -> CGFloat {
      areas[leaf.id, default: 0] * pow(CGFloat(leaf.resolvedScaleRange.upperBound), 2)
    }
    return symbols.flatMap { symbol in leaves(of: symbol).map { (symbol: symbol, leaf: $0) } }
      .sorted { area($0.leaf) < area($1.leaf) }
  }

  /// The members that get a turn first. When there are more than `limit`, an even selection across all sizes stands in.
  private static func openingCast(from cast: [CastMember], limit: Int) -> [CastMember] {
    guard cast.count > limit, limit > 0 else { return cast }

    return (1...limit).map { cast[$0 * cast.count / limit - 1] }
  }

  private struct MirroredPolygonKey: Hashable {
    var renderSymbolID: UUID
    var flipX: Bool
    var flipY: Bool
  }

  /// Scale that lets the largest symbol fit its symmetric region with some freedom left to move.
  private static func symmetryFit(
    maximumClearance: CGFloat,
    maximumRadius: CGFloat,
    maximumSpacing: CGFloat,
  ) -> Double {
    let needed = maximumRadius + maximumSpacing / 2
    guard needed > 0 else { return 1 }

    return min(1, Double(maximumClearance * 0.72 / needed))
  }

  /// The candidate's collider followed by those of its symmetric copies.
  private static func symmetricColliders(
    of candidate: ShapePlacementCollision.PlacementCandidate,
    orbit: LayerSymmetryOrbit,
    polygonCache: inout [MirroredPolygonKey: [CollisionPolygon]],
    renderSymbolID: UUID,
  ) -> [PlacedCollider] {
    orbit.copies(of: candidate.collisionTransform.position).map { copy in
      let operation = copy.operation
      let shape = candidate.collisionShape.flipped(horizontally: operation.flipX, vertically: operation.flipY)
      let key = MirroredPolygonKey(renderSymbolID: renderSymbolID, flipX: operation.flipX, flipY: operation.flipY)
      let polygons = polygonCache[key] ?? CollisionMath.polygons(for: shape)
      polygonCache[key] = polygons
      return PlacedCollider(
        collisionShape: shape,
        collisionTransform: CollisionTransform(
          position: copy.position,
          rotation: CGFloat(operation.apply(toRotation: Double(candidate.collisionTransform.rotation))),
          scale: candidate.collisionTransform.scale,
        ),
        polygons: polygons,
        boundingRadius: candidate.boundingRadius,
        minimumSpacing: candidate.minimumSpacing,
      )
    }
  }

  /// Checks a set of copies against itself, earlier symbols and pinned symbols.
  ///
  /// The first copy has already been checked against the grid and the pins.
  private static func symmetricSetIsValid(
    _ copies: [PlacedCollider],
    copiesToCheck: Int,
    spatialGrid: inout MultiCellSpatialGrid,
    generatedColliders: [PlacedCollider],
    fixedColliders: [PlacedCollider],
    tileSize: CGSize,
    wrapOffsets: [CGPoint],
    trackMinimumSurfaceGap: Bool,
    minimumSurfaceGap: inout CGFloat,
    diagnostics: ShapePlacementCollision.Diagnostics?,
  ) -> Bool {
    for (index, copy) in copies.enumerated() {
      let needsFullCheck = index < copiesToCheck
      guard needsFullCheck || fixedColliders.isEmpty == false else { return true }

      let candidate = ShapePlacementCollision.PlacementCandidate(
        collisionShape: copy.collisionShape,
        collisionTransform: copy.collisionTransform,
        polygons: copy.polygons,
        boundingRadius: copy.boundingRadius,
        minimumSpacing: copy.minimumSpacing,
      )
      func clears(_ colliders: [PlacedCollider], _ gap: inout CGFloat) -> Bool {
        ShapePlacementCollision.isPlacementValidAgainstAll(
          candidate: candidate,
          colliders: colliders,
          tileSize: tileSize,
          edgeBehavior: .seamlessWrapping,
          wrapOffsets: wrapOffsets,
          trackMinimumSurfaceGap: trackMinimumSurfaceGap,
          minimumSurfaceGap: &gap,
          diagnostics: diagnostics,
        )
      }

      if needsFullCheck {
        guard clears(Array(copies[(index + 1)...]), &minimumSurfaceGap) else { return false }
      }
      guard index > 0 else { continue }
      guard clears(fixedColliders, &minimumSurfaceGap) else { return false }
      guard needsFullCheck else { continue }
      guard clears(Array(copies[..<index]), &minimumSurfaceGap),
            spatialGrid.isPlacementValid(
              candidate: candidate,
              queryRadius: abs(copy.boundingRadius) + copy.minimumSpacing,
              allColliders: generatedColliders,
              tileSize: tileSize,
              wrapOffsets: wrapOffsets,
              trackMinimumSurfaceGap: trackMinimumSurfaceGap,
              minimumSurfaceGap: &minimumSurfaceGap,
              diagnostics: diagnostics,
            ) else { return false }
    }
    return true
  }

  /// Samples a candidate position directly on the contact annulus around an already-placed symbol
  /// (Bridson / advancing-front packing).
  private static func sampleAdvancingFrontPosition(
    around anchor: PlacedCollider,
    candidateRadius: CGFloat,
    baseMinimumSpacing: CGFloat,
    tightness: CGFloat,
    tileSize: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
    region: TesseraResolvedPolygonRegion?,
    alphaMaskContains: ((CGPoint) -> Bool)?,
    diagnostics: ShapePlacementCollision.Diagnostics?,
    using randomGenerator: inout some RandomNumberGenerator,
  ) -> CGPoint? {
    let minDistance = abs(anchor.boundingRadius) + abs(candidateRadius) + max(anchor.minimumSpacing, baseMinimumSpacing)
    let radialJitter = max(abs(candidateRadius) * tightness, baseMinimumSpacing * 0.5 + 2)
    let distance = minDistance + CGFloat.random(in: 0...radialJitter, using: &randomGenerator)
    let angle = CGFloat.random(in: 0..<(2 * .pi), using: &randomGenerator)

    var candidate = CGPoint(
      x: anchor.collisionTransform.position.x + cos(angle) * distance,
      y: anchor.collisionTransform.position.y + sin(angle) * distance,
    )

    switch edgeBehavior {
    case .finite:
      guard candidate.x >= 0, candidate.x < tileSize.width,
            candidate.y >= 0, candidate.y < tileSize.height
      else { return nil }

    case .seamlessWrapping:
      candidate = ShapePlacementWrapping.wrappedPosition(candidate, in: tileSize)
    }

    if let region, region.contains(candidate) == false {
      return nil
    }
    if let alphaMaskContains, alphaMaskContains(candidate) == false {
      diagnostics?.centerPointMaskRejects += 1
      return nil
    }

    return candidate
  }

  /// Post-placement toroidal force-based relaxation (Lloyd-like repulsion) that smooths spacing
  /// and eliminates accidental clumps while strictly preserving zero overlaps and mask bounds.
  private static func relaxPlacements(
    descriptors: inout [PlacedSymbolDescriptor],
    colliders: inout [PlacedCollider],
    fixedColliders: [PlacedCollider],
    tileSize: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
    wrapOffsets: [CGPoint],
    region: TesseraResolvedPolygonRegion?,
    alphaMask: (any PlacementMask)?,
    maskContains: ((CGPoint) -> Bool)?,
    maskConstraintMode: ShapePlacementMaskConstraint.Mode,
    iterations: Int,
  ) {
    guard descriptors.count > 1, iterations > 0 else { return }

    let maxRadius = colliders.map(\.boundingRadius).max() ?? 10
    let maxSpacing = colliders.map(\.minimumSpacing).max() ?? 0
    let interactionRange = max(maxRadius * 2.5 + maxSpacing * 1.5, 16)
    let preferredCell = max(interactionRange * 0.5, 12)

    for iteration in 0..<iterations {
      if Task.isCancelled {
        return
      }

      var grid = MultiCellSpatialGrid(
        tileSize: tileSize,
        preferredCellSize: preferredCell,
        edgeBehavior: edgeBehavior,
        expectedColliderCapacity: colliders.count,
      )
      for idx in colliders.indices {
        grid.insert(
          colliderIndex: idx,
          position: colliders[idx].collisionTransform.position,
          paddedRadius: abs(colliders[idx].boundingRadius) + colliders[idx].minimumSpacing,
        )
      }

      let damping = CGFloat(0.32 * (1.0 - Double(iteration) / Double(iterations + 1)))

      for idx in colliders.indices {
        let current = colliders[idx]
        let pos = current.collisionTransform.position
        var forceX: CGFloat = 0
        var forceY: CGFloat = 0

        let searchRadius = abs(current.boundingRadius) + maxRadius + maxSpacing + interactionRange * 0.6
        grid.forEachNeighbor(around: pos, radius: searchRadius) { neighborIdx in
          guard neighborIdx != idx else { return }

          let neighbor = colliders[neighborIdx]
          var dx = pos.x - neighbor.collisionTransform.position.x
          var dy = pos.y - neighbor.collisionTransform.position.y
          if edgeBehavior == .seamlessWrapping {
            if tileSize.width > 0 {
              dx -= (dx / tileSize.width).rounded() * tileSize.width
            }
            if tileSize.height > 0 {
              dy -= (dy / tileSize.height).rounded() * tileSize.height
            }
          }
          let distSq = dx * dx + dy * dy
          guard distSq > 1e-4 else { return }

          let idealDist = (abs(current.boundingRadius) + abs(neighbor.boundingRadius) +
            max(current.minimumSpacing, neighbor.minimumSpacing)) * 1.85
          guard distSq < idealDist * idealDist else { return }

          let dist = distSq.squareRoot()
          let weight = (idealDist - dist) / idealDist
          forceX += (dx / dist) * weight * idealDist * 0.25
          forceY += (dy / dist) * weight * idealDist * 0.25
        }

        // Also repel gently from pinned obstacles.
        for fixed in fixedColliders {
          var dx = pos.x - fixed.collisionTransform.position.x
          var dy = pos.y - fixed.collisionTransform.position.y
          if edgeBehavior == .seamlessWrapping, fixed.repeats {
            if tileSize.width > 0 {
              dx -= (dx / tileSize.width).rounded() * tileSize.width
            }
            if tileSize.height > 0 {
              dy -= (dy / tileSize.height).rounded() * tileSize.height
            }
          }
          let distSq = dx * dx + dy * dy
          let idealDist = (abs(current.boundingRadius) + abs(fixed.boundingRadius) + current.minimumSpacing) * 1.5
          guard distSq > 1e-4, distSq < idealDist * idealDist else { continue }

          let dist = distSq.squareRoot()
          let weight = (idealDist - dist) / idealDist
          forceX += (dx / dist) * weight * idealDist * 0.2
          forceY += (dy / dist) * weight * idealDist * 0.2
        }

        let stepLength = hypot(forceX, forceY)
        guard stepLength > 0.25 else { continue }

        let maxStep = max(abs(current.boundingRadius) * 0.45, 4)
        let clampedScale = min(stepLength * damping, maxStep) / stepLength
        var proposed = CGPoint(
          x: pos.x + forceX * clampedScale,
          y: pos.y + forceY * clampedScale,
        )
        switch edgeBehavior {
        case .finite:
          guard proposed.x >= 0, proposed.x < tileSize.width,
                proposed.y >= 0, proposed.y < tileSize.height
          else { continue }

        case .seamlessWrapping:
          proposed = ShapePlacementWrapping.wrappedPosition(proposed, in: tileSize)
        }

        if let region, region.contains(proposed) == false {
          continue
        }
        if let maskContains, maskContains(proposed) == false {
          continue
        }

        let proposedTransform = CollisionTransform(
          position: proposed,
          rotation: current.collisionTransform.rotation,
          scale: current.collisionTransform.scale,
        )
        let proposedBasis = CollisionTransformBasis(transform: proposedTransform)
        if let alphaMask {
          let result = ShapePlacementMaskConstraint.validationResult(
            alphaMask,
            collisionTransform: proposedTransform,
            transformBasis: proposedBasis,
            polygons: current.polygons,
            mode: maskConstraintMode,
            centerAlreadyValidated: true,
            boundingRadius: current.boundingRadius,
          )
          guard result == .accepted else { continue }
        }

        let candidate = ShapePlacementCollision.PlacementCandidate(
          collisionShape: current.collisionShape,
          collisionTransform: proposedTransform,
          transformBasis: proposedBasis,
          polygons: current.polygons,
          boundingRadius: current.boundingRadius,
          minimumSpacing: current.minimumSpacing,
        )
        var unusedGap = CGFloat.greatestFiniteMagnitude
        if fixedColliders.isEmpty == false {
          guard ShapePlacementCollision.isPlacementValidAgainstAll(
            candidate: candidate,
            colliders: fixedColliders,
            tileSize: tileSize,
            edgeBehavior: edgeBehavior,
            wrapOffsets: wrapOffsets,
            trackMinimumSurfaceGap: false,
            minimumSurfaceGap: &unusedGap,
            diagnostics: nil,
          ) else { continue }
        }

        var isOverlapFree = true
        let preparedCandidate = ShapePlacementCollision.PreparedCandidate(candidate: candidate)
        let minTileHalf = min(tileSize.width, tileSize.height) * 0.5
        let absCandRadius = abs(current.boundingRadius)
        let queryR = absCandRadius + current.minimumSpacing + maxRadius + maxSpacing
        grid.forEachNeighbor(around: proposed, radius: queryR) { neighborIdx in
          guard isOverlapFree, neighborIdx != idx else { return }

          if ShapePlacementCollision.checkPreparedCandidate(
            preparedCandidate,
            candidateAbsBoundingRadius: absCandRadius,
            against: colliders[neighborIdx],
            tileSize: tileSize,
            minimumTileHalfDimension: minTileHalf,
            edgeBehavior: edgeBehavior,
            wrapOffsets: wrapOffsets,
            trackMinimumSurfaceGap: false,
            minimumSurfaceGap: &unusedGap,
            diagnostics: nil,
          ) == false {
            isOverlapFree = false
          }
        }
        guard isOverlapFree else { continue }

        descriptors[idx].position = proposed
        colliders[idx] = PlacedCollider(
          collisionShape: current.collisionShape,
          collisionTransform: proposedTransform,
          polygons: current.polygons,
          boundingRadius: current.boundingRadius,
          minimumSpacing: current.minimumSpacing,
          worldGeometry: CollisionMath.prepareWorldGeometry(
            for: current.collisionShape,
            basis: proposedBasis,
            polygons: current.polygons,
          ),
        )
      }
    }
  }

  private static func organicChoiceSeed(
    baseSeed: UInt64,
    placementAttemptIndex: Int,
    symbolID: UUID,
    symbolChoiceSeed: UInt64?,
  ) -> UInt64 {
    let bytes = symbolID.uuid
    let upper = UInt64(bytes.0) << 56 | UInt64(bytes.1) << 48 | UInt64(bytes.2) << 40 | UInt64(bytes.3) << 32 |
      UInt64(bytes.4) << 24 | UInt64(bytes.5) << 16 | UInt64(bytes.6) << 8 | UInt64(bytes.7)
    let lower = UInt64(bytes.8) << 56 | UInt64(bytes.9) << 48 | UInt64(bytes.10) << 40 | UInt64(bytes.11) << 32 |
      UInt64(bytes.12) << 24 | UInt64(bytes.13) << 16 | UInt64(bytes.14) << 8 | UInt64(bytes.15)

    var seed = baseSeed &* 0xA076_1D64_78BD_642F
    seed ^= UInt64(truncatingIfNeeded: placementAttemptIndex) &* 0x94D0_49BB_1331_11EB
    seed ^= upper
    seed ^= lower &* 0xE703_7ED1_A0B4_28DB
    if let symbolChoiceSeed {
      seed ^= symbolChoiceSeed &* 0xD1B5_4A32_D192_ED03
    }
    seed ^= seed >> 31
    return seed
  }

  private static func maximumPlacementAttemptCount(
    fillStrategy: PlacementModel.OrganicFillStrategy,
    targetCount: Int,
    placesSymmetricSets: Bool,
  ) -> Int {
    if placesSymmetricSets, targetCount > 0 {
      return targetCount + DenseFillTuning.recoveryAttemptMaximum
    }
    guard fillStrategy == .dense, targetCount > 0 else { return targetCount }

    let recoveryAttemptCount = min(
      max(DenseFillTuning.recoveryAttemptMinimum, targetCount / DenseFillTuning.recoveryAttemptTargetDivisor),
      DenseFillTuning.recoveryAttemptMaximum,
    )
    return targetCount + recoveryAttemptCount
  }

  private static func estimatedDenseProgressDenominator(
    constrainedArea: Double,
    symbolDescriptors: [PlacementSymbolDescriptor],
    collisionAreaByID: [UUID: CGFloat],
    baseMinimumSpacing: CGFloat,
    remainingTargetCount: Int,
  ) -> Int {
    guard remainingTargetCount > 0, constrainedArea > 0 else { return remainingTargetCount }

    var weightedAreaSum = 0.0
    var totalWeight = 0.0
    for symbol in symbolDescriptors {
      let weight = symbol.weight.isFinite ? max(0, symbol.weight) : 0
      guard weight > 0 else { continue }

      let leaves = symbol.renderableLeafDescriptors
      guard leaves.isEmpty == false else { continue }

      var leafAreaSum = 0.0
      for leaf in leaves {
        let midScale = (max(0, leaf.resolvedScaleRange.lowerBound) + max(0, leaf.resolvedScaleRange.upperBound)) * 0.5
        let baseArea = Double(collisionAreaByID[leaf.id] ?? 0) * midScale * midScale
        let radius = Double(leaf.boundingRadius(atScale: CGFloat(midScale)))
        let spacingHalo = Double(baseMinimumSpacing) * 0.5
        let effectiveFootprint = max(
          baseArea + Double.pi * spacingHalo * (2 * radius + spacingHalo),
          Double.pi * (radius + spacingHalo) * (radius + spacingHalo) * 0.65,
        )
        leafAreaSum += max(effectiveFootprint, 1)
      }
      weightedAreaSum += weight * (leafAreaSum / Double(leaves.count))
      totalWeight += weight
    }

    guard totalWeight > 0, weightedAreaSum > 0 else { return remainingTargetCount }

    let meanEffectiveArea = weightedAreaSum / totalWeight
    // Approximate maximum random-packing area efficiency (~0.62) so progress reaches ~1.0 near saturation.
    let physicalCapacity = max(1, Int((constrainedArea * 0.62) / meanEffectiveArea))
    return min(remainingTargetCount, physicalCapacity)
  }

  private static func denseCandidateScore(
    candidateScale: CGFloat,
    unscaledCollisionArea: CGFloat,
    minimumSurfaceGap: CGFloat,
    maximumInteractionDistance: CGFloat,
    placedProgress: Double,
    selectionMode: SymbolSelectionMode,
  ) -> Double {
    let area = unscaledCollisionArea * candidateScale * candidateScale
    let contact: Double = if minimumSurfaceGap.isFinite {
      1 / (1 + Double(minimumSurfaceGap / max(maximumInteractionDistance, 1)))
    } else {
      0
    }
    let normalizedProgress = min(1, max(0, placedProgress))
    let areaExponent: Double = switch selectionMode {
    case .stronglyPrefersSmallerSymbols:
      0.35
    case .prefersSmallerSymbols:
      0.5
    case .defaultWeights:
      0.7
    case .prefersLargerSymbols:
      0.9
    case .stronglyPrefersLargerSymbols:
      1
    }
    let areaScore = pow(max(Double(area), 1), areaExponent)
    let contactMultiplier = 0.25 + normalizedProgress * 0.9
    return areaScore * (1 + contact * contactMultiplier)
  }

  private static func collisionAreaEstimate(
    for collisionShape: CollisionShape,
    polygons: [CollisionPolygon],
    scale: CGFloat,
  ) -> CGFloat {
    let scaleArea = scale * scale
    switch collisionShape {
    case let .circle(_, radius):
      return .pi * radius * radius * scaleArea
    case let .rectangle(_, size):
      return abs(size.width * size.height) * scaleArea
    default:
      let polygonArea = polygons.reduce(CGFloat(0)) { total, polygon in
        total + abs(signedArea(of: polygon.points))
      }
      if polygonArea > 0 {
        return polygonArea * scaleArea
      }

      let radius = collisionShape.boundingRadius(atScale: scale)
      return .pi * radius * radius
    }
  }

  private static func signedArea(of points: [CGPoint]) -> CGFloat {
    guard points.count >= 3 else { return 0 }

    var area: CGFloat = 0
    for index in points.indices {
      let pointA = points[index]
      let pointB = points[(index + 1) % points.count]
      area += pointA.x * pointB.y - pointB.x * pointA.y
    }

    return area / 2
  }

  private struct SaturationStopState {
    private let windowSize = 128
    private let minimumAttemptsBeforeEarlyStop = 128
    private let missStreakLimit: Int
    private let zeroSuccessWindowLimit = 2
    private let openCellMissStreakThreshold = 4
    private let rescueMissStreakThreshold = 8
    private let rescueWindowMinimumSamples = 16
    private let rescueWindowMinimumSuccessRate = 0.35

    private var consecutiveMisses = 0
    private var windowOutcomes: [Bool]
    private var windowOutcomeCount = 0
    private var windowInsertIndex = 0
    private var windowSuccessCount = 0
    private var consecutiveZeroSuccessWindows = 0

    package var outerAttempts = 0
    package var shouldPreferOpenCells: Bool {
      consecutiveMisses >= openCellMissStreakThreshold || consecutiveZeroSuccessWindows > 0
    }

    package var shouldUseCandidateRescue: Bool {
      consecutiveMisses >= rescueMissStreakThreshold || isRecentSuccessRateLow || consecutiveZeroSuccessWindows > 0
    }

    package init(remainingTargetCount: Int) {
      missStreakLimit = min(512, max(128, remainingTargetCount / 10))
      windowOutcomes = Array(repeating: false, count: windowSize)
    }

    package mutating func recordAttempt(didPlaceSymbol: Bool) -> Bool {
      outerAttempts += 1

      if didPlaceSymbol {
        consecutiveMisses = 0
      } else {
        consecutiveMisses += 1
      }

      if windowOutcomeCount < windowSize {
        windowOutcomeCount += 1
      } else if windowOutcomes[windowInsertIndex] {
        windowSuccessCount -= 1
      }

      windowOutcomes[windowInsertIndex] = didPlaceSymbol
      if didPlaceSymbol {
        windowSuccessCount += 1
      }
      windowInsertIndex = (windowInsertIndex + 1) % windowSize

      if windowOutcomeCount == windowSize {
        if windowSuccessCount == 0 {
          consecutiveZeroSuccessWindows += 1
        } else {
          consecutiveZeroSuccessWindows = 0
        }
      }

      guard outerAttempts >= minimumAttemptsBeforeEarlyStop else { return false }

      return consecutiveMisses >= missStreakLimit || consecutiveZeroSuccessWindows >= zeroSuccessWindowLimit
    }

    private var isRecentSuccessRateLow: Bool {
      guard windowOutcomeCount >= rescueWindowMinimumSamples else { return false }

      let successRate = Double(windowSuccessCount) / Double(windowOutcomeCount)
      return successRate <= rescueWindowMinimumSuccessRate
    }
  }

  private struct CandidateAttemptPolicy {
    struct BaseParameters {
      var scale: Double
      var rotationRadians: Double
    }

    private let stableAttemptCount = 20
    private let rotationRescueAttemptCount = 6

    package let maximumAttempts: Int
    package let baseScale: Double
    package let baseRotationRadians: Double
    package let scaleRange: ClosedRange<Double>
    package let rotationRangeDegrees: ClosedRange<Double>

    package static func make(
      for renderSymbol: PlacementSymbolDescriptor.RenderDescriptor,
      fillStrategy: PlacementModel.OrganicFillStrategy,
      usesRescueSearch: Bool,
      placedProgress: Double,
      using randomGenerator: inout some RandomNumberGenerator,
    ) -> Self {
      let canRescueRotation = renderSymbol.allowedRotationRangeDegrees.lowerBound !=
        renderSymbol.allowedRotationRangeDegrees.upperBound
      let canRescueScale = renderSymbol.resolvedScaleRange.lowerBound != renderSymbol.resolvedScaleRange.upperBound
      let usesRescueSearch = usesRescueSearch && (canRescueRotation || canRescueScale)
      let maximumAttempts = switch fillStrategy {
      case .rejection:
        usesRescueSearch ? 32 : 20
      case .dense:
        denseAttemptCount(placedProgress: placedProgress, usesRescueSearch: usesRescueSearch)
      case .blueNoise:
        usesRescueSearch ? 24 : 16
      }
      return Self(
        maximumAttempts: maximumAttempts,
        baseScale: Double.random(in: renderSymbol.resolvedScaleRange, using: &randomGenerator),
        baseRotationRadians: randomAngleRadians(
          in: renderSymbol.allowedRotationRangeDegrees,
          using: &randomGenerator,
        ),
        scaleRange: renderSymbol.resolvedScaleRange,
        rotationRangeDegrees: renderSymbol.allowedRotationRangeDegrees,
      )
    }

    private static func denseAttemptCount(
      placedProgress: Double,
      usesRescueSearch: Bool,
    ) -> Int {
      let progress = min(1, max(0, placedProgress))
      if usesRescueSearch {
        if progress < DenseFillTuning.smallerPhaseStart {
          return DenseFillTuning.rescueEarlyAttempts
        }
        if progress < DenseFillTuning.stronglySmallerPhaseStart {
          return DenseFillTuning.rescueMiddleAttempts
        }
        return DenseFillTuning.rescueFinalAttempts
      }

      if progress < DenseFillTuning.largerPhaseEnd {
        return DenseFillTuning.standardEarlyAttempts
      }
      if progress < DenseFillTuning.smallerPhaseStart {
        return DenseFillTuning.standardMiddleAttempts
      }
      if progress < DenseFillTuning.stronglySmallerPhaseStart {
        return DenseFillTuning.standardLateAttempts
      }
      return DenseFillTuning.standardFinalAttempts
    }

    package func baseParameters(
      for attemptIndex: Int,
      using randomGenerator: inout some RandomNumberGenerator,
    ) -> BaseParameters {
      let resolvedStableAttemptCount = min(stableAttemptCount, maximumAttempts)
      // Keep the original sample stable first, then widen rotation and scale
      // exploration only after the symbol has already struggled to fit.
      if attemptIndex < resolvedStableAttemptCount {
        return BaseParameters(
          scale: baseScale,
          rotationRadians: baseRotationRadians,
        )
      }

      let rescueAttemptIndex = attemptIndex - resolvedStableAttemptCount
      let resolvedRotationRescueAttemptCount = min(
        rotationRescueAttemptCount,
        max(0, maximumAttempts - resolvedStableAttemptCount),
      )
      let rescueRotationRadians = randomAngleRadians(
        in: rotationRangeDegrees,
        using: &randomGenerator,
      )
      if rescueAttemptIndex < resolvedRotationRescueAttemptCount {
        return BaseParameters(
          scale: baseScale,
          rotationRadians: rescueRotationRadians,
        )
      }

      return BaseParameters(
        scale: rescueScale(
          for: rescueAttemptIndex - resolvedRotationRescueAttemptCount,
          using: &randomGenerator,
        ),
        rotationRadians: rescueRotationRadians,
      )
    }

    private func rescueScale(
      for attemptIndex: Int,
      using randomGenerator: inout some RandomNumberGenerator,
    ) -> Double {
      let lowerBound = max(0, scaleRange.lowerBound)
      let upperBound = max(lowerBound, max(0, scaleRange.upperBound))
      guard upperBound > lowerBound else { return lowerBound }

      let rescueScaleAttemptCount = max(1, maximumAttempts - stableAttemptCount - rotationRescueAttemptCount)
      if attemptIndex >= rescueScaleAttemptCount - 1 {
        return lowerBound
      }

      let progress = Double(attemptIndex + 1) / Double(rescueScaleAttemptCount)
      let sampledUnit = Double.random(in: 0...1, using: &randomGenerator)
      let lowerBiasedUnit = pow(sampledUnit, 1 + progress * 2)
      return lowerBound + (upperBound - lowerBound) * lowerBiasedUnit
    }
  }

  /// The farthest a symbol can keep others from its center.
  package static func reach(of symbols: [PlacementSymbolDescriptor], configuration: PlacementModel.Organic)
    -> (radius: CGFloat, spacing: CGFloat) {
    let steering = configuration.steering
    let scale = ShapePlacementSteering.maximumValue(for: steering.scaleMultiplier, defaultValue: 1)
    let spacing = ShapePlacementSteering.maximumValue(for: steering.minimumSpacingMultiplier, defaultValue: 1)
    return (
      maximumBoundingRadius(for: symbols, maximumScaleMultiplier: CGFloat(max(0, scale))),
      CGFloat(max(0, configuration.minimumSpacing) * max(0, spacing)),
    )
  }

  private static func maximumBoundingRadius(
    for symbols: [PlacementSymbolDescriptor],
    maximumScaleMultiplier: CGFloat,
  ) -> CGFloat {
    var maximumRadius: CGFloat = 0
    for symbol in symbols.flatMap(\.renderableLeafDescriptors) {
      let maximumScale = max(0, symbol.resolvedScaleRange.upperBound) * Double(maximumScaleMultiplier)
      let radius = symbol.collisionShape.boundingRadius(atScale: CGFloat(maximumScale))
      maximumRadius = max(maximumRadius, radius)
    }
    return maximumRadius
  }

  private static func preferredBoundingRadius(
    for symbol: PlacementSymbolDescriptor,
    maximumScaleMultiplier: CGFloat,
  ) -> CGFloat {
    var maximumRadius: CGFloat = 0
    for renderSymbol in symbol.renderableLeafDescriptors {
      let maximumScale = max(0, renderSymbol.resolvedScaleRange.upperBound) * Double(maximumScaleMultiplier)
      let radius = renderSymbol.collisionShape.boundingRadius(atScale: CGFloat(maximumScale))
      maximumRadius = max(maximumRadius, radius)
    }
    return maximumRadius
  }

  private enum SymbolSelectionMode {
    case defaultWeights
    case prefersLargerSymbols
    case stronglyPrefersLargerSymbols
    case prefersSmallerSymbols
    case stronglyPrefersSmallerSymbols

    package var biasRange: ClosedRange<Double> {
      switch self {
      case .defaultWeights:
        1...1
      case .prefersLargerSymbols:
        1...2
      case .stronglyPrefersLargerSymbols:
        1...3
      case .prefersSmallerSymbols:
        1...2
      case .stronglyPrefersSmallerSymbols:
        1...3
      }
    }
  }

  private static func symbolSelectionMode(
    fillStrategy: PlacementModel.OrganicFillStrategy,
    placedCount: Int,
    targetCount: Int,
    saturationStopState: SaturationStopState,
    usesFillerRecovery: Bool = false,
  ) -> SymbolSelectionMode {
    if usesFillerRecovery {
      return .stronglyPrefersSmallerSymbols
    }
    if saturationStopState.shouldUseCandidateRescue {
      return .stronglyPrefersSmallerSymbols
    }
    if saturationStopState.shouldPreferOpenCells {
      return .prefersSmallerSymbols
    }

    guard fillStrategy == .dense, targetCount > 0 else { return .defaultWeights }

    let progress = Double(placedCount) / Double(targetCount)
    if progress >= DenseFillTuning.stronglySmallerPhaseStart {
      return .stronglyPrefersSmallerSymbols
    }
    if progress >= DenseFillTuning.smallerPhaseStart {
      return .prefersSmallerSymbols
    }
    if progress < DenseFillTuning.stronglyLargerPhaseEnd {
      return .stronglyPrefersLargerSymbols
    }
    if progress < DenseFillTuning.largerPhaseEnd {
      return .prefersLargerSymbols
    }

    return .defaultWeights
  }

  private static func placementProgress(
    placedCount: Int,
    targetCount: Int,
  ) -> Double {
    guard targetCount > 0 else { return 1 }

    return min(1, max(0, Double(placedCount) / Double(targetCount)))
  }

  private static func pickSymbol(
    from symbols: [PlacementSymbolDescriptor],
    symbolBoundingRadiusByID: [UUID: CGFloat],
    minimumRadius: CGFloat,
    maximumRadius: CGFloat,
    selectionMode: SymbolSelectionMode,
    using randomGenerator: inout some RandomNumberGenerator,
  ) -> PlacementSymbolDescriptor? {
    // Weighted pick to preserve caller-defined symbol frequencies.
    guard symbols.isEmpty == false else { return nil }

    var totalWeight = 0.0
    for symbol in symbols {
      let selectionWeight = effectiveSelectionWeight(
        for: symbol,
        symbolBoundingRadiusByID: symbolBoundingRadiusByID,
        minimumRadius: minimumRadius,
        maximumRadius: maximumRadius,
        selectionMode: selectionMode,
      )
      if selectionWeight.isFinite {
        totalWeight += max(0, selectionWeight)
      }
    }

    guard totalWeight > 0 else { return symbols.randomElement(using: &randomGenerator) }

    let randomValue = Double.random(in: 0..<totalWeight, using: &randomGenerator)
    var accumulator = 0.0

    for symbol in symbols {
      let selectionWeight = effectiveSelectionWeight(
        for: symbol,
        symbolBoundingRadiusByID: symbolBoundingRadiusByID,
        minimumRadius: minimumRadius,
        maximumRadius: maximumRadius,
        selectionMode: selectionMode,
      )
      if selectionWeight.isFinite {
        accumulator += max(0, selectionWeight)
      }
      if randomValue < accumulator {
        return symbol
      }
    }

    return symbols.last
  }

  private static func effectiveSelectionWeight(
    for symbol: PlacementSymbolDescriptor,
    symbolBoundingRadiusByID: [UUID: CGFloat],
    minimumRadius: CGFloat,
    maximumRadius: CGFloat,
    selectionMode: SymbolSelectionMode,
  ) -> Double {
    let baseWeight = max(0, symbol.weight)
    guard baseWeight > 0 else { return 0 }
    guard selectionMode != .defaultWeights else { return baseWeight }

    let radius = symbolBoundingRadiusByID[symbol.id] ?? maximumRadius
    let radiusSpan = maximumRadius - minimumRadius
    let normalizedRadius = radiusSpan > 0 ? (radius - minimumRadius) / radiusSpan : 1
    let sizeScore = switch selectionMode {
    case .defaultWeights:
      CGFloat(0)
    case .prefersLargerSymbols, .stronglyPrefersLargerSymbols:
      min(1, max(0, normalizedRadius))
    case .prefersSmallerSymbols, .stronglyPrefersSmallerSymbols:
      1 - min(1, max(0, normalizedRadius))
    }
    let biasRange = selectionMode.biasRange
    let biasFactor = biasRange.lowerBound + (biasRange.upperBound - biasRange.lowerBound) * Double(sizeScore)
    return baseWeight * biasFactor
  }

  private static func samplePosition(
    in size: CGSize,
    region: TesseraResolvedPolygonRegion?,
    regionPointSampler: RegionPointSampler?,
    alphaMaskContains: ((CGPoint) -> Bool)?,
    sparseMaskPointSampler: SparseMaskPointSampler?,
    clearanceField: inout OrganicClearanceField?,
    requiredInradius: CGFloat,
    preferLargestGap: Bool,
    diagnostics: ShapePlacementCollision.Diagnostics?,
    using randomGenerator: inout some RandomNumberGenerator,
  ) -> CGPoint? {
    guard size.width > 0, size.height > 0 else { return nil }

    if let sparseMaskPointSampler {
      let maximumAttempts = 12
      for _ in 0..<maximumAttempts {
        guard let point = sparseMaskPointSampler.sample(using: &randomGenerator) else { break }

        if let region, region.contains(point) == false {
          continue
        }
        if let alphaMaskContains, alphaMaskContains(point) == false {
          diagnostics?.centerPointMaskRejects += 1
          continue
        }
        return point
      }
      return nil
    }

    if clearanceField != nil, let sampled = clearanceField?.sampleOpenPoint(
      requiredInradius: requiredInradius,
      preferLargestGap: preferLargestGap,
      tournamentSize: preferLargestGap ? 4 : 1,
      using: &randomGenerator,
    ) {
      let point = sampled.point
      if let region, region.contains(point) == false {
        return nil
      }
      if let alphaMaskContains, alphaMaskContains(point) == false {
        diagnostics?.centerPointMaskRejects += 1
        return nil
      }
      return point
    }

    guard let point = randomPoint(
      in: size,
      region: region,
      regionPointSampler: regionPointSampler,
      using: &randomGenerator,
    ) else { return nil }

    if let alphaMaskContains, alphaMaskContains(point) == false {
      diagnostics?.centerPointMaskRejects += 1
      return nil
    }

    return point
  }

  private static func randomPoint(
    in size: CGSize,
    region: TesseraResolvedPolygonRegion?,
    regionPointSampler: RegionPointSampler?,
    using randomGenerator: inout some RandomNumberGenerator,
  ) -> CGPoint? {
    guard size.width > 0, size.height > 0 else { return nil }
    guard let region else {
      return CGPoint(
        x: CGFloat.random(in: 0..<size.width, using: &randomGenerator),
        y: CGFloat.random(in: 0..<size.height, using: &randomGenerator),
      )
    }

    if let regionPointSampler {
      return regionPointSampler.sample(using: &randomGenerator)
    }

    let bounds = region.samplingBounds
    guard bounds.isNull == false, bounds.isEmpty == false else { return nil }

    let minimumAttempts = 12

    for _ in 0..<minimumAttempts {
      let point = CGPoint(
        x: CGFloat.random(in: bounds.minX..<bounds.maxX, using: &randomGenerator),
        y: CGFloat.random(in: bounds.minY..<bounds.maxY, using: &randomGenerator),
      )

      if region.contains(point) {
        return point
      }
    }

    return nil
  }

  private struct SparseMaskPointSampler {
    var pointSize: CGSize
    var pixelsWide: Int
    var pixelsHigh: Int
    var acceptedPixelIndices: [Int]

    init?(
      mask: any DiscretePlacementMask,
      filledFraction: Double,
      maximumFilledFraction: Double = 0.35,
      minimumAcceptedPixelCount: Int = 32,
    ) {
      guard mask.sampling == .nearest, filledFraction > 0, filledFraction <= maximumFilledFraction else { return nil }

      var acceptedPixelIndices: [Int] = []
      acceptedPixelIndices.reserveCapacity(
        max(minimumAcceptedPixelCount, max(mask.rasterPixelsWide * mask.rasterPixelsHigh, 1) / 10),
      )

      mask.forEachRasterSample { index, value in
        let visible = value >= mask.thresholdByte
        let included = mask.invert ? !visible : visible
        if included {
          acceptedPixelIndices.append(index)
        }
      }

      guard acceptedPixelIndices.count >= minimumAcceptedPixelCount else { return nil }

      pointSize = mask.rasterSize
      pixelsWide = mask.rasterPixelsWide
      pixelsHigh = mask.rasterPixelsHigh
      self.acceptedPixelIndices = acceptedPixelIndices
    }

    func sample(
      using randomGenerator: inout some RandomNumberGenerator,
    ) -> CGPoint? {
      guard acceptedPixelIndices.isEmpty == false, pixelsWide > 0, pixelsHigh > 0 else { return nil }

      let sampleIndex = Int.random(in: 0..<acceptedPixelIndices.count, using: &randomGenerator)
      let pixelIndex = acceptedPixelIndices[sampleIndex]
      let pixelX = pixelIndex % pixelsWide
      let pixelY = pixelIndex / pixelsWide

      let jitterX = CGFloat.random(in: 0..<1, using: &randomGenerator)
      let jitterY = CGFloat.random(in: 0..<1, using: &randomGenerator)

      let x = (CGFloat(pixelX) + jitterX) / CGFloat(pixelsWide) * pointSize.width
      let y = (CGFloat(pixelY) + jitterY) / CGFloat(pixelsHigh) * pointSize.height
      return CGPoint(x: x, y: y)
    }
  }

  private struct RegionPointSampler {
    private struct Triangle {
      var a: CGPoint
      var b: CGPoint
      var c: CGPoint
      var area: Double
    }

    private let triangles: [Triangle]
    private let cumulativeAreas: [Double]
    private let totalArea: Double

    package init?(region: TesseraResolvedPolygonRegion) {
      let points = region.points
      guard points.count >= 3, let triangles = Self.triangulate(points), triangles.isEmpty == false else {
        return nil
      }

      var cumulativeAreas: [Double] = []
      cumulativeAreas.reserveCapacity(triangles.count)

      var runningArea = 0.0
      for triangle in triangles {
        runningArea += triangle.area
        cumulativeAreas.append(runningArea)
      }

      guard runningArea > Self.epsilon else { return nil }

      self.triangles = triangles
      self.cumulativeAreas = cumulativeAreas
      totalArea = runningArea
    }

    func sample(
      using randomGenerator: inout some RandomNumberGenerator,
    ) -> CGPoint? {
      guard triangles.isEmpty == false, totalArea > Self.epsilon else { return nil }

      let randomValue = Double.random(in: 0..<totalArea, using: &randomGenerator)
      let triangleIndex = triangleIndex(for: randomValue)
      let triangle = triangles[triangleIndex]

      // Uniform random sample inside a triangle using barycentric coordinates.
      let r1 = sqrt(Double.random(in: 0...1, using: &randomGenerator))
      let r2 = Double.random(in: 0...1, using: &randomGenerator)
      let weightA = 1 - r1
      let weightB = r1 * (1 - r2)
      let weightC = r1 * r2

      return CGPoint(
        x: triangle.a.x * weightA + triangle.b.x * weightB + triangle.c.x * weightC,
        y: triangle.a.y * weightA + triangle.b.y * weightB + triangle.c.y * weightC,
      )
    }

    private func triangleIndex(for value: Double) -> Int {
      var lowerBound = 0
      var upperBound = cumulativeAreas.count - 1

      while lowerBound < upperBound {
        let mid = (lowerBound + upperBound) / 2
        if value < cumulativeAreas[mid] {
          upperBound = mid
        } else {
          lowerBound = mid + 1
        }
      }

      return lowerBound
    }

    private static let epsilon = 0.000_001

    private static func triangulate(_ points: [CGPoint]) -> [Triangle]? {
      guard points.count >= 3 else { return nil }

      var remainingPoints = points
      var triangles: [Triangle] = []
      let isCounterClockwise = OrganicShapePlacementEngine.signedArea(of: remainingPoints) > 0
      let maximumIterations = remainingPoints.count * remainingPoints.count
      var iteration = 0

      while remainingPoints.count > 3, iteration < maximumIterations {
        iteration += 1
        var didFindEar = false
        let count = remainingPoints.count

        for index in 0..<count {
          let previousIndex = (index - 1 + count) % count
          let nextIndex = (index + 1) % count

          let previousPoint = remainingPoints[previousIndex]
          let currentPoint = remainingPoints[index]
          let nextPoint = remainingPoints[nextIndex]

          guard isConvexVertex(
            previousPoint,
            currentPoint,
            nextPoint,
            isCounterClockwise: isCounterClockwise,
          ) else { continue }

          let trianglePoints = [previousPoint, currentPoint, nextPoint]
          if triangleContainsAnyPoint(
            trianglePoints,
            in: remainingPoints,
            excludingIndices: [previousIndex, index, nextIndex],
            isCounterClockwise: isCounterClockwise,
          ) {
            continue
          }

          if let triangle = makeTriangle(from: trianglePoints) {
            triangles.append(triangle)
          }
          remainingPoints.remove(at: index)
          didFindEar = true
          break
        }

        if didFindEar == false {
          return nil
        }
      }

      if remainingPoints.count == 3, let triangle = makeTriangle(from: remainingPoints) {
        triangles.append(triangle)
      }

      return triangles.isEmpty ? nil : triangles
    }

    private static func makeTriangle(from points: [CGPoint]) -> Triangle? {
      guard points.count == 3 else { return nil }

      let area = abs(OrganicShapePlacementEngine.signedArea(of: points))
      guard area > epsilon else { return nil }

      return Triangle(
        a: points[0],
        b: points[1],
        c: points[2],
        area: Double(area),
      )
    }

    private static func isConvexVertex(
      _ previousPoint: CGPoint,
      _ currentPoint: CGPoint,
      _ nextPoint: CGPoint,
      isCounterClockwise: Bool,
    ) -> Bool {
      let cross = cornerCross(previous: previousPoint, current: currentPoint, next: nextPoint)
      guard abs(cross) > epsilon else { return false }

      return isCounterClockwise ? cross > 0 : cross < 0
    }

    private static func triangleContainsAnyPoint(
      _ triangle: [CGPoint],
      in points: [CGPoint],
      excludingIndices: [Int],
      isCounterClockwise: Bool,
    ) -> Bool {
      let excludedSet = Set(excludingIndices)

      for (index, point) in points.enumerated() where excludedSet.contains(index) == false {
        if pointIsInsideTriangle(
          point,
          triangle: triangle,
          isCounterClockwise: isCounterClockwise,
        ) {
          return true
        }
      }

      return false
    }

    private static func pointIsInsideTriangle(
      _ point: CGPoint,
      triangle: [CGPoint],
      isCounterClockwise: Bool,
    ) -> Bool {
      guard triangle.count == 3 else { return false }

      let pointA = triangle[0]
      let pointB = triangle[1]
      let pointC = triangle[2]

      let cross1 = crossProduct(pointA, pointB, point)
      let cross2 = crossProduct(pointB, pointC, point)
      let cross3 = crossProduct(pointC, pointA, point)

      if isCounterClockwise {
        return cross1 >= -epsilon && cross2 >= -epsilon && cross3 >= -epsilon
      }

      return cross1 <= epsilon && cross2 <= epsilon && cross3 <= epsilon
    }

    private static func cornerCross(
      previous: CGPoint,
      current: CGPoint,
      next: CGPoint,
    ) -> CGFloat {
      let vectorA = CGPoint(x: current.x - previous.x, y: current.y - previous.y)
      let vectorB = CGPoint(x: next.x - current.x, y: next.y - current.y)
      return vectorA.x * vectorB.y - vectorA.y * vectorB.x
    }

    private static func crossProduct(
      _ pointA: CGPoint,
      _ pointB: CGPoint,
      _ pointC: CGPoint,
    ) -> CGFloat {
      let vectorA = CGPoint(x: pointB.x - pointA.x, y: pointB.y - pointA.y)
      let vectorB = CGPoint(x: pointC.x - pointA.x, y: pointC.y - pointA.y)
      return vectorA.x * vectorB.y - vectorA.y * vectorB.x
    }
  }

  private static func randomAngleRadians(
    in rangeDegrees: ClosedRange<Double>,
    using randomGenerator: inout some RandomNumberGenerator,
  ) -> Double {
    let lower = rangeDegrees.lowerBound
    let upper = rangeDegrees.upperBound
    guard upper > lower else {
      return lower * Double.pi / 180
    }

    let degrees = Double.random(in: lower...upper, using: &randomGenerator)
    return degrees * Double.pi / 180
  }
}
