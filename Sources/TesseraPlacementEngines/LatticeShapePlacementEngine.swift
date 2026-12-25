// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore

/// Deterministic placement engine for generalized 2D lattices, all 17 wallpaper symmetry groups,
/// discrete rotation/flip rules, quadtree multi-scale subdivisions, and 2D pattern matrices.
package enum LatticeShapePlacementEngine {
  package typealias PlacementSymbolDescriptor = ShapePlacementEngine.PlacementSymbolDescriptor
  package typealias PinnedSymbolDescriptor = ShapePlacementEngine.PinnedSymbolDescriptor
  package typealias PlacedSymbolDescriptor = ShapePlacementEngine.PlacedSymbolDescriptor
  package typealias PlacedCollider = ShapePlacementEngine.PlacedCollider

  private struct LatticeSite {
    package var position: CGPoint
    package var baseRotationDegrees: Double
    package var scaleMultiplier: Double
    package var flipX: Bool
    package var flipY: Bool
    package var cellRow: Int
    package var cellColumn: Int
    package var subIndex: Int
    /// The spot in a star layout. Its size and turn depend on the shape that goes there.
    package var star: StarLayout.Site?
  }

  /// Generates placed symbol descriptors for a generalized lattice configuration.
  package static func placeSymbolDescriptors(
    in size: CGSize,
    symbolDescriptors: [PlacementSymbolDescriptor],
    pinnedSymbolDescriptors: [PinnedSymbolDescriptor],
    edgeBehavior: TesseraEdgeBehavior,
    configuration: PlacementModel.Lattice,
    fieldSize: CGSize? = nil,
    region: TesseraResolvedPolygonRegion? = nil,
    alphaMask: (any PlacementMask)? = nil,
    placementBounds: CGRect? = nil,
    maskConstraintMode: ShapePlacementMaskConstraint.Mode = .sampledCollisionGeometry,
    diagnostics: ShapePlacementCollision.Diagnostics? = nil,
  ) -> [PlacedSymbolDescriptor] {
    guard size.width > 0, size.height > 0, symbolDescriptors.isEmpty == false else { return [] }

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
    sites.reserveCapacity(totalCellCount * configuration.geometry.sitesPerCell)
    var starLayout: StarLayout?
    if case let .star(star, shift) = configuration.geometry {
      starLayout = StarLayout(
        star, in: placementRect.size, edge: min(resolvedGrid.cellSize.width, resolvedGrid.cellSize.height),
        shift: shift, seed: configuration.seed, wraps: edgeBehavior == .seamlessWrapping, isLarge: fieldSize != nil,
      )
      sites = (starLayout?.sites ?? []).enumerated().map { index, site in
        LatticeSite(
          position: site.position, baseRotationDegrees: site.turn * 180 / .pi, scaleMultiplier: 1,
          flipX: false, flipY: false, cellRow: site.kind, cellColumn: site.star, subIndex: index, star: site,
        )
      }
    }
    collectSites(
      in: resolvedGrid,
      geometry: configuration.geometry,
      subdivision: configuration.subdivision,
      seed: configuration.seed,
      tiles: fieldSize.map {
        SIMD2(Int((size.width / $0.width).rounded()), Int((size.height / $0.height).rounded()))
      } ?? SIMD2(1, 1),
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
      canvasSize: fieldSize ?? size,
      defaultValue: 1,
      repeats: fieldSize != nil,
    )
    let rotationMultiplierEvaluator = ShapePlacementSteering.evaluator(
      for: configuration.steering.rotationMultiplier,
      canvasSize: fieldSize ?? size,
      defaultValue: 1,
      repeats: fieldSize != nil,
    )
    let rotationOffsetEvaluator = ShapePlacementSteering.evaluator(
      for: configuration.steering.rotationOffsetDegrees,
      canvasSize: fieldSize ?? size,
      defaultValue: 0,
      repeats: fieldSize != nil,
    )
    let opacityEvaluator = ShapePlacementSteering.evaluator(
      for: configuration.steering.opacityMultiplier,
      canvasSize: fieldSize ?? size,
      defaultValue: 1,
      repeats: fieldSize != nil,
    )
    // Primary field used by `.alignToField` rotation rule.
    let alignmentFieldEvaluator = rotationOffsetEvaluator ?? scaleEvaluator ?? rotationMultiplierEvaluator ??
      opacityEvaluator

    let renderableLeaves = symbolDescriptors.flatMap(\.renderableLeafDescriptors)
    let polygonCache: [UUID: [CollisionPolygon]] = renderableLeaves.reduce(into: [:]) { cache, leaf in
      cache[leaf.id] = CollisionMath.polygons(for: leaf.collisionShape)
    }

    // In a star layout every shape fills its spot as well as its outline allows.
    let outlines = polygonCache.mapValues { polygons in polygons.flatMap(\.points) }
    let largestSpan = outlines.values.map { outline in
      let box: CGRect = outline.boundingBox
      return max(box.width, box.height)
    }.max() ?? 0
    let starShapes: [(symbol: Int, id: UUID)?]?
    if case let .star(star, _) = configuration.geometry, configuration.symbolOrder == .spots {
      // A Mix has a shape for every kind of spot too, so its members are assigned one by one.
      let leaves = symbolDescriptors.enumerated().flatMap { index, symbol in
        symbol.renderableLeafDescriptors.map { (symbol: index, id: $0.id) }
      }
      let assignment = StarLayout.Assignment(outlines: leaves.map { outlines[$0.id] ?? [] }, star: star)
      starShapes = assignment.shapes(for: sites.compactMap(\.star)).map { $0.map { leaves[$0] } }
    } else {
      starShapes = nil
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
        repeats: pinned.repeats,
      )
    }
    let wrapOffsets = ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: edgeBehavior)
    let maskContains = alphaMask.map { PlacementMaskContainment.containsFunction(for: $0) }
    let symmetryCopies = configuration.symmetry.copies(
      spread: configuration.symmetrySpread,
      cellSize: resolvedGrid.cellSize,
      hasCenteredSites: configuration.geometry.hasCenteredSites,
    )
    let symmetryScale = configuration.symmetry == .none ? 1.0 : configuration.symmetryScale

    var placed: [PlacedSymbolDescriptor] = []
    placed.reserveCapacity(sites.count * symmetryCopies.count)
    var choiceSequenceState = ShapePlacementEngine.ChoiceSequenceState()
    // Cells repeat one another, so a set holds a motif's copies in every cell that draws it at the same size.
    struct SetKey: Hashable { var symbolID: UUID; var scale: Double }
    var symmetrySets: [SetKey: Int] = [:]

    // 4. Populate each lattice site (and expand wallpaper symmetry copies).
    for (siteIndex, site) in sites.enumerated() {
      if Task.isCancelled {
        return placed
      }

      let starLeaf = starShapes.flatMap { $0[site.subIndex] }
      // No shape suits the center of a star.
      if starShapes != nil, starLeaf == nil { continue }

      let selectedSymbolIndex = starLeaf?.symbol ?? resolvedSymbolIndex(
        order: configuration.symbolOrder,
        siteIndex: configuration.symbolOrder == .spots ? site.subIndex : siteIndex,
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
      let assignedLeaf = starLeaf.flatMap { leaf in renderableLeaves.first { $0.id == leaf.id } }
      guard let renderSymbol = assignedLeaf ?? ShapePlacementEngine.resolveLeafSymbolDescriptor(
        from: selectedSymbol,
        randomGenerator: &choiceRNG,
        sequenceState: &tentativeChoiceState,
      ), let polygons = polygonCache[renderSymbol.id] else {
        continue
      }

      var site = site
      if let spot = site.star, let starLayout, let outline = outlines[renderSymbol.id] {
        let box = outline.boundingBox
        let span = max(box.width, box.height), isWide = box.height < box.width * 0.75
        if span > 0 {
          let edge = min(starLayout.edge.width, starLayout.edge.height)
          let cell = min(resolvedGrid.cellSize.width, resolvedGrid.cellSize.height)
          // The spot sets the size. A shape that is smaller than the others only stays a little smaller.
          let family = pow(span / largestSpan, 0.35)
          site.scaleMultiplier = starLayout.room(for: spot.kind).scale(for: outline, isTurned: isWide)
            * edge * largestSpan * family / cell
        }
        if isWide, spot.kind > 0 { site.baseRotationDegrees += 90 }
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

      let setKey = SetKey(symbolID: renderSymbol.id, scale: site.scaleMultiplier)
      let symmetrySet = symmetrySets[setKey] ?? symmetrySets.count
      symmetrySets[setKey] = symmetrySet
      var placedAnyCopyForSite = false

      for (copyIndex, copy) in symmetryCopies.enumerated() {
        diagnostics?.placementOuterAttempts += 1

        var position = CGPoint(
          x: siteCenterInCanvas.x + copy.offset.x * CGFloat(site.scaleMultiplier),
          y: siteCenterInCanvas.y + copy.offset.y * CGFloat(site.scaleMultiplier),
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

        let steeredScale = max(0, scaleEvaluator?.transformValue(at: position, for: renderSymbol.id) ?? 1)
        let baseScale = renderSymbol.resolvedScaleRange.lowerBound
        let finalScale = max(0, baseScale * site.scaleMultiplier * symmetryScale * steeredScale)

        let steeredRotMultiplier = max(
          0,
          rotationMultiplierEvaluator?.transformValue(at: position, for: renderSymbol.id) ?? 1,
        )
        let steeredRotOffsetRadians = (rotationOffsetEvaluator?
          .transformValue(at: position, for: renderSymbol.id) ?? 0) * Double.pi / 180
        var finalRotationRadians = copy.operation.apply(
          toRotation: baseSiteRotationRadians * steeredRotMultiplier,
        ) + steeredRotOffsetRadians
        if let align = configuration.steering.alignToFlow, let flowEval = alignmentFieldEvaluator {
          let flowAngle = flowEval.gradientAngle(at: position) + align.offset.radians
          finalRotationRadians = finalRotationRadians * (1 - align.strength) + flowAngle * align.strength
        }

        let finalFlipX = (site.flipX != cellRuleFlip.flipX) != copy.operation.flipX
        let finalFlipY = (site.flipY != cellRuleFlip.flipY) != copy.operation.flipY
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
            symmetryCopy: symmetryCopies.count > 1
              ? SymmetryCopy(
                set: symmetrySet,
                surroundings: siteIndex * symmetryCopies.count + copyIndex,
                operation: copy.operation,
              )
              : nil,
            spotNumber: site.star?.spot.number,
            collisionShape: renderSymbol.collisionShape,
          ),
        )
      }

      if placedAnyCopyForSite {
        choiceSequenceState = tentativeChoiceState
      }
    }

    if symmetryCopies.count > 1, edgeBehavior == .seamlessWrapping {
      let repeats = repeatingSites(sites.map(\.position), placed: placed, copiesPerSite: symmetryCopies.count, in: size)
      for index in placed.indices {
        guard let copy = placed[index].symmetryCopy else { continue }

        let (site, operation) = copy.surroundings.quotientAndRemainder(dividingBy: symmetryCopies.count)
        placed[index].symmetryCopy = SymmetryCopy(
          set: copy.set,
          surroundings: repeats[site] * symmetryCopies.count + operation,
          operation: copy.operation,
        )
      }
    }
    return placed
  }

  /// For each site, the first site that sees the same layout around it.
  ///
  /// Two sites match when shifting the whole tile from one to the other changes nothing. Symbol orders and rules decide
  /// how far apart those are, so this compares what was placed.
  private static func repeatingSites(
    _ sites: [CGPoint],
    placed: [ShapePlacementEngine.PlacedSymbolDescriptor],
    copiesPerSite: Int,
    in size: CGSize,
  ) -> [Int] {
    struct Look: Hashable { var symbolID: UUID; var rotation, scale: Int; var flipX, flipY: Bool }
    struct Spot: Hashable { var x, y: Int }

    var looks = Array(repeating: [Look](), count: sites.count)
    for placement in placed {
      guard let copy = placement.symmetryCopy else { continue }

      looks[copy.surroundings / copiesPerSite].append(Look(
        symbolID: placement.renderSymbolId,
        rotation: Int((remainder(placement.rotationRadians, 2 * .pi) * 1000).rounded()),
        scale: Int((placement.scale * 1000).rounded()),
        flipX: placement.scaleX < 0,
        flipY: placement.scaleY < 0,
      ))
    }
    // Compare in tenths of a point, wrapped, with room for rounding either way.
    func spots(_ point: CGPoint) -> [Spot] {
      let columns = max(1, Int((size.width * 10).rounded())), rows = max(1, Int((size.height * 10).rounded()))
      let x = Int((point.x * 10).rounded(.down)), y = Int((point.y * 10).rounded(.down))
      return [(0, 0), (1, 0), (0, 1), (1, 1), (-1, 0), (0, -1), (-1, -1), (1, -1), (-1, 1)].map { dx, dy in
        Spot(x: (((x + dx) % columns) + columns) % columns, y: (((y + dy) % rows) + rows) % rows)
      }
    }
    var siteAt: [Spot: Int] = [:]
    for (index, point) in sites.enumerated() { siteAt[spots(point)[0]] = index }

    var first = Array(sites.indices)
    func root(_ index: Int) -> Int {
      var index = index
      while first[index] != index { index = first[index] }
      return index
    }
    for candidate in sites.indices.dropFirst() where root(candidate) != root(0) && looks[candidate] == looks[0] {
      let shift = CGSize(width: sites[candidate].x - sites[0].x, height: sites[candidate].y - sites[0].y)
      var targets: [Int] = []
      targets.reserveCapacity(sites.count)
      for (index, point) in sites.enumerated() {
        let moved = CGPoint(x: point.x + shift.width, y: point.y + shift.height)
        guard let target = spots(moved).lazy.compactMap({ siteAt[$0] }).first, looks[target] == looks[index]
        else { break }

        targets.append(target)
      }
      guard targets.count == sites.count else { continue }

      for (index, target) in targets.enumerated() {
        let a = root(index), b = root(target)
        if a != b { first[max(a, b)] = min(a, b) }
      }
    }
    return sites.indices.map(root)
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
        case .square, .diamond, .hexagonal, .herringbone, .rhythm, .cairoPentagonal,
             .kagome, .truncatedSquare, .snubSquare, .voronoi, .bsp, .star, .custom:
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
    tiles: SIMD2<Int> = SIMD2(1, 1),
    into output: inout [LatticeSite],
  ) {
    let cellW = grid.cellSize.width
    let cellH = grid.cellSize.height

    // Tile-wide global geometries (Toroidal Voronoi & Mondrian BSP) compute directly over the whole placement area.
    switch geometry {
    case let .voronoi(cellCount, relaxationIterations, vSeed):
      let tileSize = CGSize(width: cellW * CGFloat(grid.columnCount), height: cellH * CGFloat(grid.rowCount))
      let effectiveSeed = vSeed == 0 ? seed : vSeed
      let cells = LatticeGeometry.voronoiCells(
        in: tileSize,
        cellCount: cellCount,
        relaxationIterations: relaxationIterations,
        seed: effectiveSeed,
        tiles: tiles,
      )
      let avgSide = sqrt((tileSize.width * tileSize.height) / CGFloat(max(1, cells.count)))
      for (i, cell) in cells.enumerated() {
        let relScale = avgSide > 0 ? Double(cell.inscribedRadius * 2 / avgSide) : 1
        output.append(LatticeSite(
          position: CGPoint(x: grid.origin.x + cell.center.x, y: grid.origin.y + cell.center.y),
          baseRotationDegrees: 0,
          scaleMultiplier: max(0.35, min(1.6, relScale)),
          flipX: false,
          flipY: false,
          cellRow: i / max(1, grid.columnCount),
          cellColumn: i % max(1, grid.columnCount),
          subIndex: i,
        ))
      }
      return

    case let .bsp(minCellFraction, splitProbability, bSeed):
      let tileSize = CGSize(width: cellW * CGFloat(grid.columnCount), height: cellH * CGFloat(grid.rowCount))
      let effectiveSeed = bSeed == 0 ? seed : bSeed
      let rects = LatticeGeometry.bspRects(
        in: CGRect(origin: grid.origin, size: tileSize),
        minCellFraction: minCellFraction,
        splitProbability: splitProbability,
        seed: effectiveSeed,
      )
      let refSide = min(tileSize.width, tileSize.height) * 0.28
      for (i, rect) in rects.enumerated() {
        let relScale = refSide > 0 ? Double(min(rect.width, rect.height) / refSide) : 1
        output.append(LatticeSite(
          position: CGPoint(x: rect.midX, y: rect.midY),
          baseRotationDegrees: rect.width >= rect.height ? 0 : 90,
          scaleMultiplier: max(0.3, min(1.8, relScale)),
          flipX: false,
          flipY: false,
          cellRow: i,
          cellColumn: 0,
          subIndex: i,
        ))
      }
      return

    case .star:
      return

    default:
      break
    }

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

    case let .rhythm(rhythm, amount):
      rhythm.forEachSite(
        row: row,
        column: column,
        columns: grid.columnCount,
        rows: grid.rowCount,
        amount: amount,
        cellAspectRatio: w / max(h, 0.001),
      ) { index, x, y, angle, scale in
        output.append(LatticeSite(
          position: CGPoint(x: cellRect.midX + x * w, y: cellRect.midY + y * h),
          baseRotationDegrees: angle, scaleMultiplier: scaleMultiplier * scale,
          flipX: false, flipY: false, cellRow: row, cellColumn: column, subIndex: index,
        ))
      }

    case .cairoPentagonal:
      // 4 interlocking pentagonal sites per cell at 0°, 90°, 180°, 270°.
      let sites: [(Double, Double, Double)] = [
        (0.25, 0.18, 0), (0.82, 0.25, 90), (0.75, 0.82, 180), (0.18, 0.75, 270),
      ]
      for (idx, s) in sites.enumerated() {
        output.append(LatticeSite(
          position: CGPoint(x: cellRect.minX + w * s.0, y: cellRect.minY + h * s.1),
          baseRotationDegrees: s.2, scaleMultiplier: scaleMultiplier * 0.56,
          flipX: false, flipY: false, cellRow: row * 2 + idx / 2, cellColumn: column * 2 + idx % 2, subIndex: idx,
        ))
      }

    case .kagome:
      // Archimedean 3.6.3.6: 1 large hexagon center + 2 opposing triangle accents.
      output.append(LatticeSite(
        position: CGPoint(x: cellRect.midX, y: cellRect.midY),
        baseRotationDegrees: 0, scaleMultiplier: scaleMultiplier * 0.78,
        flipX: false, flipY: false, cellRow: row, cellColumn: column * 3, subIndex: 0,
      ))
      output.append(LatticeSite(
        position: CGPoint(x: cellRect.minX + w * 0.17, y: cellRect.minY + h * 0.25),
        baseRotationDegrees: 0, scaleMultiplier: scaleMultiplier * 0.42,
        flipX: false, flipY: false, cellRow: row, cellColumn: column * 3 + 1, subIndex: 1,
      ))
      output.append(LatticeSite(
        position: CGPoint(x: cellRect.minX + w * 0.83, y: cellRect.minY + h * 0.75),
        baseRotationDegrees: 180, scaleMultiplier: scaleMultiplier * 0.42,
        flipX: false, flipY: false, cellRow: row, cellColumn: column * 3 + 2, subIndex: 2,
      ))

    case .truncatedSquare:
      // Archimedean 4.8.8: primary octagon at center + rotated square accent at cell corner.
      output.append(LatticeSite(
        position: CGPoint(x: cellRect.midX, y: cellRect.midY),
        baseRotationDegrees: 0, scaleMultiplier: scaleMultiplier * 0.82,
        flipX: false, flipY: false, cellRow: row * 2, cellColumn: column, subIndex: 0,
      ))
      output.append(LatticeSite(
        position: CGPoint(x: cellRect.minX, y: cellRect.minY),
        baseRotationDegrees: 45, scaleMultiplier: scaleMultiplier * 0.44,
        flipX: false, flipY: false, cellRow: row * 2 + 1, cellColumn: column, subIndex: 1,
      ))

    case .snubSquare:
      // Archimedean 3.3.4.3.4: 2 tilted squares (+15°/-15°) + 4 surrounding triangle sites.
      let sites: [(Double, Double, Double, Double)] = [
        (0.25, 0.25, 15, 0.56), (0.75, 0.75, -15, 0.56),
        (0.75, 0.18, 0, 0.36), (0.82, 0.38, 180, 0.36),
        (0.25, 0.82, 180, 0.36), (0.18, 0.62, 0, 0.36),
      ]
      for (idx, s) in sites.enumerated() {
        output.append(LatticeSite(
          position: CGPoint(x: cellRect.minX + w * s.0, y: cellRect.minY + h * s.1),
          baseRotationDegrees: s.2, scaleMultiplier: scaleMultiplier * s.3,
          flipX: false, flipY: false, cellRow: row * 2 + idx / 3, cellColumn: column * 3 + idx % 3, subIndex: idx,
        ))
      }

    case .voronoi, .bsp, .star:
      break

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
    case .rowMajor, .spots:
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
