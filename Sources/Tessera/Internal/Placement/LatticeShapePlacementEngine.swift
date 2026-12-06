// By Dennis Müller

import CoreGraphics
import Foundation

/// Deterministic placement engine for generalized 2D lattices, all 17 wallpaper symmetry groups,
/// discrete rotation/flip rules, quadtree multi-scale subdivisions, and 2D pattern matrices.
enum LatticeShapePlacementEngine {
  typealias PlacementSymbolDescriptor = ShapePlacementEngine.PlacementSymbolDescriptor
  typealias PinnedSymbolDescriptor = ShapePlacementEngine.PinnedSymbolDescriptor
  typealias PlacedSymbolDescriptor = ShapePlacementEngine.PlacedSymbolDescriptor
  typealias PlacedCollider = ShapePlacementEngine.PlacedCollider

  private struct LatticeSite {
    var position: CGPoint
    var baseRotationDegrees: Double
    var scaleMultiplier: Double
    var flipX: Bool
    var flipY: Bool
    var cellRow: Int
    var cellColumn: Int
    var subIndex: Int
  }

  private struct SymmetryTransform {
    var dx: Double
    var dy: Double
    var rotationDegrees: Double
    var flipX: Bool
    var flipY: Bool
  }

  /// Generates placed symbol descriptors for a generalized lattice configuration.
  static func placeSymbolDescriptors(
    in size: CGSize,
    symbolDescriptors: [PlacementSymbolDescriptor],
    pinnedSymbolDescriptors: [PinnedSymbolDescriptor],
    edgeBehavior: TesseraEdgeBehavior,
    configuration: PlacementModel.Lattice,
    region: TesseraResolvedPolygonRegion? = nil,
    alphaMask: (any PlacementMask)? = nil,
    placementBounds: CGRect? = nil,
    maskConstraintMode: ShapePlacementMaskConstraint.Mode = .sampledCollisionGeometry,
    diagnostics: ShapePlacementCollision.Diagnostics? = nil,
  ) -> [PlacedSymbolDescriptor] {
    guard size.width > 0, size.height > 0 else { return [] }
    guard symbolDescriptors.isEmpty == false else { return [] }

    let placementRect = resolvedPlacementRect(in: size, placementBounds: placementBounds)
    let resolvedGrid = resolveLatticeGrid(
      for: placementRect.size,
      geometry: configuration.geometry,
      sizing: configuration.sizing,
      edgeBehavior: edgeBehavior,
    )
    guard let totalCellCount = resolvedGrid.safeTotalCellCount, totalCellCount > 0 else { return [] }

    // 1. Collect all placement sites (respecting lattice geometry + optional quadtree subdivision).
    var sites: [LatticeSite] = []
    sites.reserveCapacity(totalCellCount * 2)
    collectSites(
      in: resolvedGrid,
      geometry: configuration.geometry,
      subdivision: configuration.subdivision,
      seed: configuration.seed,
      into: &sites,
    )
    guard sites.isEmpty == false else { return [] }

    // 2. Prepare symbol ordering helpers.
    let symbolCount = symbolDescriptors.count
    let shuffledIndices: [Int]? = configuration.symbolOrder == .shuffle
      ? GridSymbolAssignment.shuffledSymbolIndices(
        symbolCount: symbolCount,
        totalCellCount: sites.count,
        seed: configuration.seed,
      )
      : nil
    let cumulativeWeights: [Double] = configuration.symbolOrder == .randomWeightedPerCell
      ? GridSymbolAssignment.cumulativeWeights(for: symbolDescriptors)
      : []
    let totalWeight = cumulativeWeights.last ?? 0

    // 3. Hoist steering evaluators, polygon cache, wrap offsets, and pinned colliders.
    let scaleEvaluator = ShapePlacementSteering.evaluator(
      for: configuration.steering.scaleMultiplier,
      canvasSize: size,
      defaultValue: 1,
    )
    let rotationMultiplierEvaluator = ShapePlacementSteering.evaluator(
      for: configuration.steering.rotationMultiplier,
      canvasSize: size,
      defaultValue: 1,
    )
    let rotationOffsetEvaluator = ShapePlacementSteering.evaluator(
      for: configuration.steering.rotationOffsetDegrees,
      canvasSize: size,
      defaultValue: 0,
    )
    let opacityEvaluator = ShapePlacementSteering.evaluator(
      for: configuration.steering.opacityMultiplier,
      canvasSize: size,
      defaultValue: 1,
    )
    // Primary field used by `.alignToField` rotation rule.
    let alignmentFieldEvaluator = rotationOffsetEvaluator ?? scaleEvaluator ?? rotationMultiplierEvaluator ??
      opacityEvaluator

    let renderableLeaves = symbolDescriptors.flatMap(\.renderableLeafDescriptors)
    let polygonCache: [UUID: [CollisionPolygon]] = renderableLeaves.reduce(into: [:]) { cache, leaf in
      cache[leaf.id] = CollisionMath.polygons(for: leaf.collisionShape)
    }

    let pinnedColliders: [PlacedCollider] = pinnedSymbolDescriptors.map { pinned in
      let transform = CollisionTransform(
        position: pinned.position,
        rotation: CGFloat(pinned.rotationRadians),
        scale: pinned.scale,
      )
      let polygons = CollisionMath.polygons(for: pinned.collisionShape)
      return PlacedCollider(
        collisionShape: pinned.collisionShape,
        collisionTransform: transform,
        polygons: polygons,
        boundingRadius: pinned.collisionShape.boundingRadius(atScale: pinned.scale),
        minimumSpacing: 0,
      )
    }
    let wrapOffsets = ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: edgeBehavior)
    let maskContains = alphaMask.map { PlacementMaskContainment.containsFunction(for: $0) }
    let symmetryCopies = symmetryTransforms(
      for: configuration.symmetry,
      spread: configuration.symmetrySpread,
    )
    let symmetryScale = configuration.symmetry == .none ? 1.0 : configuration.symmetryScale

    var placed: [PlacedSymbolDescriptor] = []
    placed.reserveCapacity(sites.count * symmetryCopies.count)
    var choiceSequenceState = ShapePlacementEngine.ChoiceSequenceState()

    // 4. Populate each lattice site (and expand wallpaper symmetry copies).
    for (siteIndex, site) in sites.enumerated() {
      if Task.isCancelled {
        return placed
      }

      let selectedSymbolIndex = resolvedSymbolIndex(
        order: configuration.symbolOrder,
        siteIndex: siteIndex,
        row: site.cellRow,
        column: site.cellColumn,
        rowCount: resolvedGrid.rowCount,
        columnCount: resolvedGrid.columnCount,
        symbolCount: symbolCount,
        shuffledIndices: shuffledIndices,
        cumulativeWeights: cumulativeWeights,
        totalWeight: totalWeight,
        seed: configuration.seed,
      )
      let selectedSymbol = symbolDescriptors[positiveModulo(selectedSymbolIndex, modulus: symbolCount)]

      let choiceSeed = GridSymbolAssignment.choiceSeed(
        baseSeed: configuration.seed,
        rowIndex: site.cellRow,
        columnIndex: site.cellColumn,
        cellIndex: siteIndex,
        symbolID: selectedSymbol.id,
        symbolChoiceSeed: selectedSymbol.choiceSeed,
      )
      var choiceRNG = SeededGenerator(seed: choiceSeed)
      var tentativeChoiceState = choiceSequenceState
      guard let renderSymbol = ShapePlacementEngine.resolveLeafSymbolDescriptor(
        from: selectedSymbol,
        randomGenerator: &choiceRNG,
        sequenceState: &tentativeChoiceState,
      ), let polygons = polygonCache[renderSymbol.id] else {
        continue
      }

      let phaseSymbolID = configuration.symbolPhases[renderSymbol.id] == nil
        ? selectedSymbol.id
        : renderSymbol.id
      let phaseOffset = symbolPhaseOffset(
        for: phaseSymbolID,
        symbolPhases: configuration.symbolPhases,
        cellSize: resolvedGrid.cellSize,
      )

      let cellRuleFlip = resolvedFlip(
        rule: configuration.flip,
        row: site.cellRow,
        column: site.cellColumn,
        siteIndex: siteIndex,
        seed: configuration.seed,
      )
      let siteCenterInCanvas = CGPoint(
        x: placementRect.origin.x + site.position.x + phaseOffset.width,
        y: placementRect.origin.y + site.position.y + phaseOffset.height,
      )
      let ruleRotationRadians = resolvedRotationRadians(
        rule: configuration.rotation,
        symbolRangeDegrees: renderSymbol.allowedRotationRangeDegrees,
        row: site.cellRow,
        column: site.cellColumn,
        siteIndex: siteIndex,
        position: siteCenterInCanvas,
        alignmentFieldEvaluator: alignmentFieldEvaluator,
        seed: configuration.seed,
      )
      let baseSiteRotationRadians = site.baseRotationDegrees * Double.pi / 180 + ruleRotationRadians

      var placedAnyCopyForSite = false

      for copy in symmetryCopies {
        diagnostics?.placementOuterAttempts += 1

        var position = CGPoint(
          x: siteCenterInCanvas.x + CGFloat(copy.dx) * resolvedGrid.cellSize.width * CGFloat(site.scaleMultiplier),
          y: siteCenterInCanvas.y + CGFloat(copy.dy) * resolvedGrid.cellSize.height * CGFloat(site.scaleMultiplier),
        )
        if edgeBehavior == .seamlessWrapping {
          position = ShapePlacementWrapping.wrappedPosition(position, in: size)
        }

        if let region, region.contains(position) == false {
          diagnostics?.placementFailures += 1
          continue
        }
        if let maskContains, maskContains(position) == false {
          diagnostics?.centerPointMaskRejects += 1
          diagnostics?.placementFailures += 1
          continue
        }

        let steeredScale = max(0, scaleEvaluator?.value(at: position) ?? 1)
        let baseScale = renderSymbol.resolvedScaleRange.lowerBound
        let finalScale = max(0, baseScale * site.scaleMultiplier * symmetryScale * steeredScale)

        let steeredRotMultiplier = max(0, rotationMultiplierEvaluator?.value(at: position) ?? 1)
        let steeredRotOffsetRadians = (rotationOffsetEvaluator?.value(at: position) ?? 0) * Double.pi / 180
        let copyRotationRadians = copy.rotationDegrees * Double.pi / 180
        let finalRotationRadians = baseSiteRotationRadians * steeredRotMultiplier +
          copyRotationRadians + steeredRotOffsetRadians

        let finalFlipX = (site.flipX != cellRuleFlip.flipX) != copy.flipX
        let finalFlipY = (site.flipY != cellRuleFlip.flipY) != copy.flipY
        let scaleX: CGFloat = finalFlipX ? -1 : 1
        let scaleY: CGFloat = finalFlipY ? -1 : 1
        let opacity = max(0, min(1, opacityEvaluator?.value(at: position) ?? 1))

        let candidateTransform = CollisionTransform(
          position: position,
          rotation: CGFloat(finalRotationRadians),
          scale: CGFloat(finalScale),
        )
        let candidateBasis = CollisionTransformBasis(transform: candidateTransform)
        let candidateRadius = renderSymbol.boundingRadius(atScale: candidateTransform.scale)

        if let alphaMask {
          let validation = ShapePlacementMaskConstraint.validationResult(
            alphaMask,
            collisionTransform: candidateTransform,
            transformBasis: candidateBasis,
            polygons: polygons,
            mode: maskConstraintMode,
            centerAlreadyValidated: true,
            boundingRadius: candidateRadius,
          )
          switch validation {
          case .accepted:
            break
          case .rejectedAtCenterPoint:
            diagnostics?.centerPointMaskRejects += 1
            diagnostics?.placementFailures += 1
            continue
          case .rejectedAtSampledGeometry:
            diagnostics?.sampledGeometryMaskRejects += 1
            diagnostics?.placementFailures += 1
            continue
          }
        }

        if pinnedColliders.isEmpty == false {
          let candidateCollision = ShapePlacementCollision.PlacementCandidate(
            collisionShape: renderSymbol.collisionShape,
            collisionTransform: candidateTransform,
            transformBasis: candidateBasis,
            polygons: polygons,
            boundingRadius: candidateRadius,
            minimumSpacing: 0,
          )
          var unusedGap = CGFloat.greatestFiniteMagnitude
          guard ShapePlacementCollision.isPlacementValidAgainstAll(
            candidate: candidateCollision,
            colliders: pinnedColliders,
            tileSize: size,
            edgeBehavior: edgeBehavior,
            wrapOffsets: wrapOffsets,
            trackMinimumSurfaceGap: false,
            minimumSurfaceGap: &unusedGap,
            diagnostics: diagnostics,
          ) else {
            diagnostics?.symbolCollisionRejects += 1
            diagnostics?.placementFailures += 1
            continue
          }
        }

        placedAnyCopyForSite = true
        diagnostics?.placementSuccesses += 1
        placed.append(
          PlacedSymbolDescriptor(
            symbolId: selectedSymbol.id,
            renderSymbolId: renderSymbol.id,
            zIndex: selectedSymbol.zIndex,
            sourceOrder: selectedSymbol.sourceOrder,
            position: position,
            rotationRadians: finalRotationRadians,
            scale: CGFloat(finalScale),
            scaleX: scaleX,
            scaleY: scaleY,
            opacity: opacity,
            clipRect: nil,
            collisionShape: renderSymbol.collisionShape,
          ),
        )
      }

      if placedAnyCopyForSite {
        choiceSequenceState = tentativeChoiceState
      }
    }

    return placed
  }

  // MARK: - Grid Resolution & Site Generation

  private static func resolveLatticeGrid(
    for size: CGSize,
    geometry: LatticeGeometry,
    sizing: PlacementModel.Grid.Sizing,
    edgeBehavior: TesseraEdgeBehavior,
  ) -> ShapePlacementEngine.ResolvedGrid {
    switch sizing {
    case let .count(columns, rows):
      var colCount = max(1, columns)
      var rowCount = max(1, rows)

      if edgeBehavior == .seamlessWrapping {
        switch geometry {
        case let .brick(shift):
          let period = seamlessPeriod(forShift: shift)
          if period > 1, rowCount.isMultiple(of: period) == false {
            rowCount = ((rowCount + period - 1) / period) * period
          }
        case let .halfDrop(shift):
          let period = seamlessPeriod(forShift: shift)
          if period > 1, colCount.isMultiple(of: period) == false {
            colCount = ((colCount + period - 1) / period) * period
          }
        case .triangular, .basketweave:
          if rowCount.isMultiple(of: 2) == false {
            rowCount += 1
          }
          if geometry == .basketweave, colCount.isMultiple(of: 2) == false {
            colCount += 1
          }
        case .square, .diamond, .hexagonal, .herringbone, .custom:
          break
        }
      }

      let cellSize = CGSize(
        width: size.width / CGFloat(colCount),
        height: size.height / CGFloat(rowCount),
      )
      return ShapePlacementEngine.ResolvedGrid(
        sizingSource: .count,
        columnRange: 0..<colCount,
        rowRange: 0..<rowCount,
        cellSize: cellSize,
        origin: .zero,
      )

    case let .fixed(cellSize, origin):
      let config = PlacementModel.Grid(sizing: .fixed(cellSize: cellSize, origin: origin))
      return GridShapePlacementEngine.resolveGrid(
        for: size,
        configuration: config,
        edgeBehavior: edgeBehavior,
      )
    }
  }

  private static func seamlessPeriod(forShift shift: Double) -> Int {
    guard shift.isFinite else { return 1 }

    let fractional = abs(shift - floor(shift))
    guard fractional > 1e-4 else { return 1 }

    for denominator in 2...6 {
      let scaled = fractional * Double(denominator)
      if abs(scaled - scaled.rounded()) < 1e-3 {
        return denominator
      }
    }
    return 2
  }

  private static func collectSites(
    in grid: ShapePlacementEngine.ResolvedGrid,
    geometry: LatticeGeometry,
    subdivision: LatticeSubdivision,
    seed: UInt64,
    into output: inout [LatticeSite],
  ) {
    let cellW = grid.cellSize.width
    let cellH = grid.cellSize.height

    for visibleRow in 0..<grid.rowCount {
      let row = grid.absoluteRowIndex(forVisibleRowIndex: visibleRow)
      let rowY = grid.y(forLatticeRow: row)

      for visibleCol in 0..<grid.columnCount {
        let col = grid.absoluteColumnIndex(forVisibleColumnIndex: visibleCol)
        let colX = grid.x(forLatticeColumn: col)

        switch subdivision {
        case .none:
          appendGeometrySites(
            geometry: geometry,
            cellRect: CGRect(x: colX, y: rowY, width: cellW, height: cellH),
            row: row,
            column: col,
            scaleMultiplier: 1,
            grid: grid,
            into: &output,
          )

        case let .quadtree(probability, maxDepth, scaleSymbols):
          let clampedProb = probability.isFinite ? max(0, min(1, probability)) : 0
          let clampedDepth = max(1, min(4, maxDepth))
          collectQuadtreeSites(
            geometry: geometry,
            cellRect: CGRect(x: colX, y: rowY, width: cellW, height: cellH),
            row: row,
            column: col,
            depth: 0,
            maxDepth: clampedDepth,
            quadPath: 0,
            probability: clampedProb,
            scaleSymbols: scaleSymbols,
            seed: seed,
            grid: grid,
            into: &output,
          )
        }
      }
    }
  }

  private static func collectQuadtreeSites(
    geometry: LatticeGeometry,
    cellRect: CGRect,
    row: Int,
    column: Int,
    depth: Int,
    maxDepth: Int,
    quadPath: Int,
    probability: Double,
    scaleSymbols: Bool,
    seed: UInt64,
    grid: ShapePlacementEngine.ResolvedGrid,
    into output: inout [LatticeSite],
  ) {
    let shouldSplit: Bool
    if depth < maxDepth, probability > 0 {
      var rng = SeededGenerator(
        seed: cellHash(seed: seed ^ 0x517C_C1B7_2722_0A95, row: row, col: column, extra: depth * 1024 + quadPath),
      )
      shouldSplit = Double.random(in: 0..<1, using: &rng) < probability
    } else {
      shouldSplit = false
    }

    if shouldSplit {
      let halfW = cellRect.width * 0.5
      let halfH = cellRect.height * 0.5
      let children = [
        CGRect(x: cellRect.minX, y: cellRect.minY, width: halfW, height: halfH),
        CGRect(x: cellRect.minX + halfW, y: cellRect.minY, width: halfW, height: halfH),
        CGRect(x: cellRect.minX, y: cellRect.minY + halfH, width: halfW, height: halfH),
        CGRect(x: cellRect.minX + halfW, y: cellRect.minY + halfH, width: halfW, height: halfH),
      ]
      for (quadIndex, childRect) in children.enumerated() {
        collectQuadtreeSites(
          geometry: geometry,
          cellRect: childRect,
          row: row * 2 + (quadIndex / 2),
          column: column * 2 + (quadIndex % 2),
          depth: depth + 1,
          maxDepth: maxDepth,
          quadPath: quadPath * 4 + quadIndex + 1,
          probability: probability,
          scaleSymbols: scaleSymbols,
          seed: seed,
          grid: grid,
          into: &output,
        )
      }
      return
    }

    let scaleMultiplier = scaleSymbols ? pow(0.5, Double(depth)) : 1.0
    appendGeometrySites(
      geometry: geometry,
      cellRect: cellRect,
      row: row,
      column: column,
      scaleMultiplier: scaleMultiplier,
      grid: grid,
      into: &output,
    )
  }

  private static func appendGeometrySites(
    geometry: LatticeGeometry,
    cellRect: CGRect,
    row: Int,
    column: Int,
    scaleMultiplier: Double,
    grid: ShapePlacementEngine.ResolvedGrid,
    into output: inout [LatticeSite],
  ) {
    let w = cellRect.width
    let h = cellRect.height

    switch geometry {
    case .square:
      output.append(
        LatticeSite(
          position: CGPoint(x: cellRect.midX, y: cellRect.midY),
          baseRotationDegrees: 0,
          scaleMultiplier: scaleMultiplier,
          flipX: false,
          flipY: false,
          cellRow: row,
          cellColumn: column,
          subIndex: 0,
        ),
      )

    case let .brick(shift):
      let safeShift = shift.isFinite ? shift : 0.5
      let period = seamlessPeriod(forShift: safeShift)
      let rowPhase = period > 1 ? Double(positiveModulo(row, modulus: period)) : Double(row)
      let shiftX = CGFloat(rowPhase * safeShift) * w
      output.append(
        LatticeSite(
          position: CGPoint(x: cellRect.midX + shiftX, y: cellRect.midY),
          baseRotationDegrees: 0,
          scaleMultiplier: scaleMultiplier,
          flipX: false,
          flipY: false,
          cellRow: row,
          cellColumn: column,
          subIndex: 0,
        ),
      )

    case let .halfDrop(shift):
      let safeShift = shift.isFinite ? shift : 0.5
      let period = seamlessPeriod(forShift: safeShift)
      let colPhase = period > 1 ? Double(positiveModulo(column, modulus: period)) : Double(column)
      let shiftY = CGFloat(colPhase * safeShift) * h
      output.append(
        LatticeSite(
          position: CGPoint(x: cellRect.midX, y: cellRect.midY + shiftY),
          baseRotationDegrees: 0,
          scaleMultiplier: scaleMultiplier,
          flipX: false,
          flipY: false,
          cellRow: row,
          cellColumn: column,
          subIndex: 0,
        ),
      )

    case .diamond, .hexagonal:
      // Centered 2-site rectangular basis: exact hexagonal packing when aspect = sqrt(3) : 1,
      // and exact 45° rhombic/diamond grid on square cells — seamlessly tiles on any (cols, rows).
      output.append(
        LatticeSite(
          position: CGPoint(x: cellRect.minX + w * 0.25, y: cellRect.minY + h * 0.25),
          baseRotationDegrees: 0,
          scaleMultiplier: scaleMultiplier,
          flipX: false,
          flipY: false,
          cellRow: row * 2,
          cellColumn: column,
          subIndex: 0,
        ),
      )
      output.append(
        LatticeSite(
          position: CGPoint(x: cellRect.minX + w * 0.75, y: cellRect.minY + h * 0.75),
          baseRotationDegrees: 0,
          scaleMultiplier: scaleMultiplier,
          flipX: false,
          flipY: false,
          cellRow: row * 2 + 1,
          cellColumn: column,
          subIndex: 1,
        ),
      )

    case .triangular:
      let rowOffsetX: CGFloat = row.isMultiple(of: 2) ? 0 : w * 0.5
      // Upright triangle
      output.append(
        LatticeSite(
          position: CGPoint(x: cellRect.minX + w * 0.25 + rowOffsetX, y: cellRect.minY + h * 0.58),
          baseRotationDegrees: 0,
          scaleMultiplier: scaleMultiplier,
          flipX: false,
          flipY: false,
          cellRow: row,
          cellColumn: column * 2,
          subIndex: 0,
        ),
      )
      // Inverted triangle
      output.append(
        LatticeSite(
          position: CGPoint(x: cellRect.minX + w * 0.75 + rowOffsetX, y: cellRect.minY + h * 0.42),
          baseRotationDegrees: 180,
          scaleMultiplier: scaleMultiplier,
          flipX: false,
          flipY: false,
          cellRow: row,
          cellColumn: column * 2 + 1,
          subIndex: 1,
        ),
      )

    case .herringbone:
      // Stepped interlocking pair: horizontal (0°) + vertical (90°)
      output.append(
        LatticeSite(
          position: CGPoint(x: cellRect.minX + w * 0.25, y: cellRect.minY + h * 0.25),
          baseRotationDegrees: 0,
          scaleMultiplier: scaleMultiplier,
          flipX: false,
          flipY: false,
          cellRow: row,
          cellColumn: column * 2,
          subIndex: 0,
        ),
      )
      output.append(
        LatticeSite(
          position: CGPoint(x: cellRect.minX + w * 0.75, y: cellRect.minY + h * 0.75),
          baseRotationDegrees: 90,
          scaleMultiplier: scaleMultiplier,
          flipX: false,
          flipY: false,
          cellRow: row,
          cellColumn: column * 2 + 1,
          subIndex: 1,
        ),
      )

    case .basketweave:
      let isHorizontalBlock = (row + column).isMultiple(of: 2)
      if isHorizontalBlock {
        output.append(
          LatticeSite(
            position: CGPoint(x: cellRect.midX, y: cellRect.minY + h * 0.25),
            baseRotationDegrees: 0,
            scaleMultiplier: scaleMultiplier,
            flipX: false,
            flipY: false,
            cellRow: row * 2,
            cellColumn: column,
            subIndex: 0,
          ),
        )
        output.append(
          LatticeSite(
            position: CGPoint(x: cellRect.midX, y: cellRect.minY + h * 0.75),
            baseRotationDegrees: 0,
            scaleMultiplier: scaleMultiplier,
            flipX: false,
            flipY: false,
            cellRow: row * 2 + 1,
            cellColumn: column,
            subIndex: 1,
          ),
        )
      } else {
        output.append(
          LatticeSite(
            position: CGPoint(x: cellRect.minX + w * 0.25, y: cellRect.midY),
            baseRotationDegrees: 90,
            scaleMultiplier: scaleMultiplier,
            flipX: false,
            flipY: false,
            cellRow: row,
            cellColumn: column * 2,
            subIndex: 0,
          ),
        )
        output.append(
          LatticeSite(
            position: CGPoint(x: cellRect.minX + w * 0.75, y: cellRect.midY),
            baseRotationDegrees: 90,
            scaleMultiplier: scaleMultiplier,
            flipX: false,
            flipY: false,
            cellRow: row,
            cellColumn: column * 2 + 1,
            subIndex: 1,
          ),
        )
      }

    case let .custom(basisU, basisV):
      let uX = basisU.dx.isFinite ? basisU.dx : 1
      let uY = basisU.dy.isFinite ? basisU.dy : 0
      let vX = basisV.dx.isFinite ? basisV.dx : 0
      let vY = basisV.dy.isFinite ? basisV.dy : 1
      let pos = CGPoint(
        x: grid.origin.x + (CGFloat(column) * uX + CGFloat(row) * vX + 0.5) * grid.cellSize.width,
        y: grid.origin.y + (CGFloat(column) * uY + CGFloat(row) * vY + 0.5) * grid.cellSize.height,
      )
      output.append(
        LatticeSite(
          position: pos,
          baseRotationDegrees: 0,
          scaleMultiplier: scaleMultiplier,
          flipX: false,
          flipY: false,
          cellRow: row,
          cellColumn: column,
          subIndex: 0,
        ),
      )
    }
  }

  // MARK: - 17 Wallpaper Symmetry Groups

  private static func symmetryTransforms(
    for symmetry: WallpaperSymmetry,
    spread s: Double,
  ) -> [SymmetryTransform] {
    switch symmetry {
    case .none:
      return [.init(dx: 0, dy: 0, rotationDegrees: 0, flipX: false, flipY: false)]

    case .halfTurn:
      return [
        .init(dx: -s, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: s, rotationDegrees: 180, flipX: false, flipY: false),
      ]

    case .mirrorX:
      return [
        .init(dx: -s, dy: 0, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: 0, rotationDegrees: 0, flipX: true, flipY: false),
      ]

    case .mirrorY:
      return [
        .init(dx: 0, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: 0, dy: s, rotationDegrees: 0, flipX: false, flipY: true),
      ]

    case .glideX:
      return [
        .init(dx: -s, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: s, rotationDegrees: 0, flipX: false, flipY: true),
      ]

    case .glideY:
      return [
        .init(dx: -s, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: s, rotationDegrees: 0, flipX: true, flipY: false),
      ]

    case .centeredMirror:
      return [
        .init(dx: -s * 0.7, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s * 0.7, dy: -s, rotationDegrees: 0, flipX: true, flipY: false),
        .init(dx: 0.5 - s * 0.7, dy: s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: -0.5 + s * 0.7, dy: s, rotationDegrees: 0, flipX: true, flipY: false),
      ]

    case .mirrorXY:
      return [
        .init(dx: -s, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: -s, rotationDegrees: 0, flipX: true, flipY: false),
        .init(dx: -s, dy: s, rotationDegrees: 0, flipX: false, flipY: true),
        .init(dx: s, dy: s, rotationDegrees: 0, flipX: true, flipY: true),
      ]

    case .mirrorGlide:
      return [
        .init(dx: -s, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: -s, rotationDegrees: 0, flipX: true, flipY: false),
        .init(dx: -s, dy: s, rotationDegrees: 180, flipX: true, flipY: false),
        .init(dx: s, dy: s, rotationDegrees: 180, flipX: false, flipY: false),
      ]

    case .doubleGlide:
      return [
        .init(dx: -s, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: s, rotationDegrees: 180, flipX: false, flipY: false),
        .init(dx: s, dy: -s, rotationDegrees: 0, flipX: true, flipY: false),
        .init(dx: -s, dy: s, rotationDegrees: 0, flipX: false, flipY: true),
      ]

    case .centeredMirrorXY:
      let inner = s * 0.65
      return [
        .init(dx: -inner, dy: -inner, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: inner, dy: -inner, rotationDegrees: 0, flipX: true, flipY: false),
        .init(dx: -inner, dy: inner, rotationDegrees: 0, flipX: false, flipY: true),
        .init(dx: inner, dy: inner, rotationDegrees: 0, flipX: true, flipY: true),
        .init(dx: 0.5 - inner, dy: 0.5 - inner, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: 0.5 + inner, dy: 0.5 - inner, rotationDegrees: 0, flipX: true, flipY: false),
        .init(dx: 0.5 - inner, dy: 0.5 + inner, rotationDegrees: 0, flipX: false, flipY: true),
        .init(dx: 0.5 + inner, dy: 0.5 + inner, rotationDegrees: 0, flipX: true, flipY: true),
      ]

    case .pinwheel4:
      return (0..<4).map { k in
        let angleDeg = Double(k) * 90
        let rad = angleDeg * Double.pi / 180
        return SymmetryTransform(
          dx: cos(rad) * s,
          dy: sin(rad) * s,
          rotationDegrees: angleDeg,
          flipX: false,
          flipY: false,
        )
      }

    case .kaleidoscope4:
      var transforms: [SymmetryTransform] = []
      transforms.reserveCapacity(8)
      for k in 0..<4 {
        let baseDeg = Double(k) * 90
        let a1 = (baseDeg + 22.5) * Double.pi / 180
        let a2 = (baseDeg - 22.5) * Double.pi / 180
        transforms.append(.init(dx: cos(a1) * s, dy: sin(a1) * s, rotationDegrees: baseDeg, flipX: false, flipY: false))
        transforms.append(.init(dx: cos(a2) * s, dy: sin(a2) * s, rotationDegrees: baseDeg, flipX: true, flipY: false))
      }
      return transforms

    case .pinwheelMirror4:
      var transforms: [SymmetryTransform] = []
      transforms.reserveCapacity(8)
      let inner = s * 0.7
      for k in 0..<4 {
        let angleDeg = Double(k) * 90
        let rad = angleDeg * Double.pi / 180
        transforms.append(.init(
          dx: cos(rad) * inner,
          dy: sin(rad) * inner,
          rotationDegrees: angleDeg,
          flipX: false,
          flipY: false,
        ))
        transforms.append(.init(
          dx: 0.5 + cos(rad) * inner,
          dy: 0.5 + sin(rad) * inner,
          rotationDegrees: angleDeg,
          flipX: true,
          flipY: false,
        ))
      }
      return transforms

    case .triad3:
      return (0..<3).map { k in
        let angleDeg = Double(k) * 120
        let rad = angleDeg * Double.pi / 180
        return SymmetryTransform(
          dx: cos(rad) * s,
          dy: sin(rad) * s,
          rotationDegrees: angleDeg,
          flipX: false,
          flipY: false,
        )
      }

    case .triadMirror3:
      var transforms: [SymmetryTransform] = []
      transforms.reserveCapacity(6)
      for k in 0..<3 {
        let baseDeg = Double(k) * 120
        let a1 = (baseDeg + 25) * Double.pi / 180
        let a2 = (baseDeg - 25) * Double.pi / 180
        transforms.append(.init(dx: cos(a1) * s, dy: sin(a1) * s, rotationDegrees: baseDeg, flipX: false, flipY: false))
        transforms.append(.init(dx: cos(a2) * s, dy: sin(a2) * s, rotationDegrees: baseDeg, flipX: true, flipY: false))
      }
      return transforms

    case .triadGlide3:
      var transforms: [SymmetryTransform] = []
      transforms.reserveCapacity(6)
      for k in 0..<3 {
        let baseDeg = Double(k) * 120
        let a1 = baseDeg * Double.pi / 180
        let a2 = (baseDeg + 60) * Double.pi / 180
        transforms.append(.init(dx: cos(a1) * s, dy: sin(a1) * s, rotationDegrees: baseDeg, flipX: false, flipY: false))
        transforms.append(.init(
          dx: cos(a2) * s,
          dy: sin(a2) * s,
          rotationDegrees: baseDeg + 60,
          flipX: true,
          flipY: false,
        ))
      }
      return transforms

    case .hex6:
      return (0..<6).map { k in
        let angleDeg = Double(k) * 60
        let rad = angleDeg * Double.pi / 180
        return SymmetryTransform(
          dx: cos(rad) * s,
          dy: sin(rad) * s,
          rotationDegrees: angleDeg,
          flipX: false,
          flipY: false,
        )
      }

    case .hexKaleidoscope6:
      var transforms: [SymmetryTransform] = []
      transforms.reserveCapacity(12)
      for k in 0..<6 {
        let baseDeg = Double(k) * 60
        let a1 = (baseDeg + 15) * Double.pi / 180
        let a2 = (baseDeg - 15) * Double.pi / 180
        transforms.append(.init(dx: cos(a1) * s, dy: sin(a1) * s, rotationDegrees: baseDeg, flipX: false, flipY: false))
        transforms.append(.init(dx: cos(a2) * s, dy: sin(a2) * s, rotationDegrees: baseDeg, flipX: true, flipY: false))
      }
      return transforms
    }
  }

  // MARK: - Rule Evaluation Helpers

  private static func resolvedSymbolIndex(
    order: LatticeSymbolOrder,
    siteIndex: Int,
    row: Int,
    column: Int,
    rowCount: Int,
    columnCount: Int,
    symbolCount: Int,
    shuffledIndices: [Int]?,
    cumulativeWeights: [Double],
    totalWeight: Double,
    seed: UInt64,
  ) -> Int {
    switch order {
    case .rowMajor:
      return siteIndex
    case .columnMajor:
      return column * max(1, rowCount) + row
    case .diagonal:
      return row + column
    case .checkerboard:
      return positiveModulo(row + column, modulus: 2)
    case .snake:
      let colMod = positiveModulo(column, modulus: max(1, columnCount))
      let snakeCol = row.isMultiple(of: 2) ? colMod : (max(1, columnCount) - 1 - colMod)
      return row * max(1, columnCount) + snakeCol
    case .shuffle:
      return shuffledIndices?[siteIndex] ?? siteIndex
    case .randomWeightedPerCell:
      var rng = SeededGenerator(seed: cellHash(seed: seed, row: row, col: column, extra: siteIndex))
      return GridSymbolAssignment.randomWeightedSymbolIndex(
        symbolCount: symbolCount,
        cumulativeWeights: cumulativeWeights,
        totalWeight: totalWeight,
        randomGenerator: &rng,
      )
    case let .matrix(rows):
      guard rows.isEmpty == false else { return siteIndex }

      let matrixRow = rows[positiveModulo(row, modulus: rows.count)]
      guard matrixRow.isEmpty == false else { return siteIndex }

      return matrixRow[positiveModulo(column, modulus: matrixRow.count)]
    }
  }

  private static func resolvedRotationRadians(
    rule: LatticeRotationRule,
    symbolRangeDegrees: ClosedRange<Double>,
    row: Int,
    column: Int,
    siteIndex: Int,
    position: CGPoint,
    alignmentFieldEvaluator: ShapePlacementSteering.Evaluator?,
    seed: UInt64,
  ) -> Double {
    switch rule {
    case .symbolDefault:
      let lower = symbolRangeDegrees.lowerBound
      let upper = symbolRangeDegrees.upperBound
      guard upper > lower else { return lower * Double.pi / 180 }

      var rng = SeededGenerator(seed: cellHash(
        seed: seed ^ 0xD6E8_FEB8_6659_FD93,
        row: row,
        col: column,
        extra: siteIndex,
      ))
      return Double.random(in: lower...upper, using: &rng) * Double.pi / 180

    case let .fixed(angle):
      return angle.radians

    case let .discrete(angles):
      guard angles.isEmpty == false else { return 0 }

      var rng = SeededGenerator(seed: cellHash(
        seed: seed ^ 0xA076_1D64_78BD_642F,
        row: row,
        col: column,
        extra: siteIndex,
      ))
      let index = Int.random(in: 0..<angles.count, using: &rng)
      return angles[index].radians

    case let .stepped(step):
      return Double(siteIndex) * step.radians

    case let .checkerboard(even, odd):
      return (row + column).isMultiple(of: 2) ? even.radians : odd.radians

    case let .rowAlternating(even, odd):
      return row.isMultiple(of: 2) ? even.radians : odd.radians

    case let .columnAlternating(even, odd):
      return column.isMultiple(of: 2) ? even.radians : odd.radians

    case let .alignToField(offset):
      let fieldAngle = alignmentFieldEvaluator?.gradientAngle(at: position) ?? 0
      return fieldAngle + offset.radians
    }
  }

  private static func resolvedFlip(
    rule: LatticeFlipRule,
    row: Int,
    column: Int,
    siteIndex: Int,
    seed: UInt64,
  ) -> (flipX: Bool, flipY: Bool) {
    switch rule {
    case .none:
      return (false, false)
    case .alternateColumns:
      return (column.isMultiple(of: 2) == false, false)
    case .alternateRows:
      return (false, row.isMultiple(of: 2) == false)
    case .checkerboard:
      return (column.isMultiple(of: 2) == false, row.isMultiple(of: 2) == false)
    case let .random(horizontal, vertical):
      var rng = SeededGenerator(seed: cellHash(
        seed: seed ^ 0xE703_7ED1_A0B4_28DB,
        row: row,
        col: column,
        extra: siteIndex,
      ))
      let flipX = horizontal ? Bool.random(using: &rng) : false
      let flipY = vertical ? Bool.random(using: &rng) : false
      return (flipX, flipY)
    }
  }

  private static func resolvedPlacementRect(
    in canvasSize: CGSize,
    placementBounds: CGRect?,
  ) -> CGRect {
    let canvasBounds = CGRect(origin: .zero, size: canvasSize)
    guard let placementBounds else { return canvasBounds }

    let clamped = placementBounds.standardized.intersection(canvasBounds)
    guard clamped.isNull == false, clamped.isEmpty == false else { return canvasBounds }

    return clamped
  }

  private static func symbolPhaseOffset(
    for symbolID: UUID,
    symbolPhases: [UUID: PlacementModel.Grid.SymbolPhase],
    cellSize: CGSize,
  ) -> CGSize {
    guard let phase = symbolPhases[symbolID] else { return .zero }

    let x = phase.x.isFinite ? phase.x : 0
    let y = phase.y.isFinite ? phase.y : 0
    return CGSize(width: CGFloat(x) * cellSize.width, height: CGFloat(y) * cellSize.height)
  }

  private static func cellHash(seed: UInt64, row: Int, col: Int, extra: Int) -> UInt64 {
    var h = seed
    h ^= UInt64(bitPattern: Int64(row)) &* 0x9E37_79B9_7F4A_7C15
    h ^= UInt64(bitPattern: Int64(col)) &* 0xBF58_476D_1CE4_E5B9
    h ^= UInt64(bitPattern: Int64(extra)) &* 0x94D0_49BB_1331_11EB
    h ^= h >> 29
    return h
  }

  private static func positiveModulo(_ value: Int, modulus: Int) -> Int {
    guard modulus > 0 else { return 0 }

    let remainder = value % modulus
    return remainder >= 0 ? remainder : remainder + modulus
  }
}
