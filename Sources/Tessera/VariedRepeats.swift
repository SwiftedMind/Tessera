// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore
import TesseraPlacementEngines

public extension TesseraRenderer {
  /// The same pattern with a different arrangement in every repeat, for a picture of `size` points.
  ///
  /// The result covers several tiles and still repeats without a seam, so everything that draws a snapshot can draw it.
  /// `snapshot` stays the first of these tiles, including shapes moved by hand, unless its layout only fits together as
  /// a whole, like stars. Shapes of neighboring tiles keep their distance to each other, and layers follow the layers
  /// below them.
  ///
  /// Returns `nil` when every repeat has to look the same, as in a grid with a fixed order.
  func varyingRepeats(in snapshot: TesseraSnapshot, covering size: CGSize) async throws -> TesseraSnapshot? {
    guard snapshot.wrapsPlacements, snapshot.repeats == SIMD2(1, 1), size.width > 0, size.height > 0,
          snapshot.size.width > 0, snapshot.size.height > 0 else { return nil }

    let model = snapshot.renderModel
    let planner = MosaicPlacementPlanner(inputs: .init(
      pattern: pattern,
      mode: snapshot.mode,
      resolvedSize: snapshot.size,
      resolvedSeed: snapshot.requestKey.resolvedSeed,
      region: model.region,
      regionRendering: model.regionRendering,
      pinnedSymbols: model.baseDrawing.pinnedSymbols + (model.pinOverlay?.pinnedSymbols ?? []),
    ))
    return try await planner.varyRepeats(in: snapshot, covering: size)
  }
}

/// Several tiles side by side that repeat together.
struct RepeatBlock {
  let tile: CGSize
  let columns: Int
  let rows: Int

  var count: Int { columns * rows }
  var size: CGSize { CGSize(width: tile.width * CGFloat(columns), height: tile.height * CGFloat(rows)) }

  /// Covers `area` when that takes no more than `limit` tiles.
  ///
  /// Both sides are powers of two. Tiles that are two apart never touch, so an even number lets a quarter of them be
  /// planned at the same time.
  init(tile: CGSize, covering area: CGSize, limit: Int) {
    func power(_ value: CGFloat) -> Int {
      var count = 2
      while CGFloat(count) < value, count < 16 { count *= 2 }
      return count
    }
    var columns = power(area.width / tile.width), rows = power(area.height / tile.height)
    while columns * rows > max(4, limit) {
      if rows == 2 || (columns > 2 && CGFloat(columns) * tile.width >= CGFloat(rows) * tile.height) {
        columns /= 2
      } else {
        rows /= 2
      }
    }
    self.tile = tile
    self.columns = columns
    self.rows = rows
  }

  func origin(of index: Int) -> CGPoint {
    CGPoint(x: CGFloat(index % columns) * tile.width, y: CGFloat(index / columns) * tile.height)
  }

  func index(at point: CGPoint) -> Int {
    let point = ShapePlacementWrapping.wrappedPosition(point, in: size)
    return min(rows - 1, Int(point.y / tile.height)) * columns + min(columns - 1, Int(point.x / tile.width))
  }

  /// Which quarter of the tiles this one is planned with.
  func turn(of index: Int) -> Int { index % columns % 2 + index / columns % 2 * 2 }

  /// Things in the tile and around it that reach into it, measured from its corner. `items` are measured from theirs.
  func surroundings(
    of index: Int, items: [[ShapePlacementEngine.PinnedSymbolDescriptor]], reach: CGFloat, includesOwn: Bool,
  ) -> [ShapePlacementEngine.PinnedSymbolDescriptor] {
    let column = index % columns, row = index / columns
    var result: [ShapePlacementEngine.PinnedSymbolDescriptor] = []
    for down in -1...1 {
      for across in -1...1 where includesOwn || (across, down) != (0, 0) {
        let neighbor = (row + down + rows) % rows * columns + (column + across + columns) % columns
        for var item in items[neighbor] {
          item.position.x += CGFloat(across) * tile.width
          item.position.y += CGFloat(down) * tile.height
          item.repeats = false
          let distance = item.collisionShape.boundingRadius(atScale: abs(item.scale)) + reach
          if CGRect(origin: .zero, size: tile).insetBy(dx: -distance, dy: -distance).contains(item.position) {
            result.append(item)
          }
        }
      }
    }
    return result
  }
}

/// Repeats a tile's mask over a whole block.
private struct RepeatedPlacementMask: PlacementMask {
  let mask: any PlacementMask
  let block: RepeatBlock

  var filledFraction: Double { mask.filledFraction }
  func filledBounds() -> CGRect? { mask.filledBounds().map { _ in CGRect(origin: .zero, size: block.size) } }
  func contains(_ point: CGPoint) -> Bool {
    mask.contains(ShapePlacementWrapping.wrappedPosition(point, in: block.tile))
  }
}

/// Keeps shapes away from the edge of a tile.
private struct InsetPlacementMask: PlacementMask {
  let mask: (any PlacementMask)?
  let area: CGRect

  // The shapes that stay at the edge count towards the density of the whole tile.
  var filledFraction: Double { mask?.filledFraction ?? 1 }
  func filledBounds() -> CGRect? {
    let bounds = mask.map { $0.filledBounds()?.intersection(area) ?? .null } ?? area
    return bounds.isEmpty ? nil : bounds
  }

  func contains(_ point: CGPoint) -> Bool { area.contains(point) && mask?.contains(point) != false }
}

extension MosaicPlacementPlanner {
  private typealias Obstacle = ShapePlacementEngine.PinnedSymbolDescriptor
  /// One layer's placements in every tile, measured from the tile's corner.
  private typealias Tiles = [[SnapshotPlacementDescriptor]]

  /// Shapes a block may hold. A dense pattern then repeats a little earlier instead of taking seconds to plan.
  private static let shapeLimit = 6000

  /// What it takes to arrange one layer again.
  private struct Layer {
    var symbols: [Symbol]
    /// With the seed of the original tile.
    var placement: PlacementModel
    var symmetry: LayerSymmetry
    /// The layer in the original tile, as it is drawn and as it was planned.
    var drawing: SnapshotLayerDrawing
    var generated: SnapshotLayerDrawing
    var isEdited: Bool
    var pins: [Obstacle]
    var mask: (any PlacementMask)?
    /// Earlier layers this one keeps clear of, by tile.
    var obstacles: [[Obstacle]]?
  }

  @concurrent
  func varyRepeats(in snapshot: TesseraSnapshot, covering area: CGSize) async throws -> TesseraSnapshot? {
    let model = snapshot.renderModel
    let masks = try await prepareMosaicAndBaseMasks(globalMask: nil, onEvent: { _ in })
    let mask = masks.baseAllowedMask
    let pins = makePinnedSymbolDescriptors(
      for: inputs.resolvedSize, pinnedSymbols: inputs.pinnedSymbols, region: nil, alphaMask: mask,
    )
    let base = TesseraPlacementResolver.resolve(
      symbols: inputs.pattern.symbols,
      placement: apply(seed: inputs.resolvedSeed, to: reservingFitGap(inputs.pattern.placement)),
    )

    let shapes = ([model.baseDrawing] + model.additionalLayers.map(\.drawing) + model.mosaics.map(\.drawing))
      .reduce(0) { $0 + $1.placements.count }
    var limit = Self.shapeLimit / max(1, shapes)
    for placement in [base.placement] + inputs.pattern.additionalLayers.map({ TesseraPlacementResolver.resolve(
      symbols: $0.symbols, placement: $0.placement,
    ).placement }) {
      if case let .lattice(lattice) = placement, case let .voronoi(cells, _, _) = lattice.geometry {
        limit = min(limit, 512 / max(1, cells))
      }
    }
    let block = RepeatBlock(tile: snapshot.size, covering: area, limit: limit)

    let baseTiles = try await vary(Layer(
      symbols: base.symbols, placement: base.placement, symmetry: inputs.pattern.symmetry, drawing: model.baseDrawing,
      generated: model.baseStructure?.generated ?? model.originalBaseDrawing ?? model.baseDrawing,
      isEdited: model.baseStructure != nil || model.originalBaseDrawing != nil, pins: pins, mask: mask,
    ), in: block)
    var isVaried = baseTiles != nil
    let drawing = blockDrawing(model.baseDrawing, tiles: baseTiles, in: block)

    // Everything drawn so far, by the layer it belongs to.
    var earlier = [(
      id: UUID?.none, drawing: drawing, tiles: baseTiles, original: model.baseDrawing, offset: inputs.pattern.offset,
    )]
    var layers: [SnapshotPatternLayer] = []
    for layer in inputs.pattern.additionalLayers {
      try Task.checkCancellation()
      guard var result = model.additionalLayers.first(where: { $0.id == layer.id }) else { continue }

      let resolved = TesseraPlacementResolver.resolve(symbols: layer.symbols, placement: applyFallbackSeed(
        derivedLayerSeed(baseSeed: inputs.resolvedSeed, layerID: layer.id), to: reservingFitGap(layer.placement),
      ))
      var tiles: Tiles?
      if case let .attachToAnchors(role) = layer.interaction {
        if earlier.contains(where: { $0.tiles != nil }) {
          tiles = attach(
            resolved.symbols, placement: resolved.placement, symmetry: layer.symmetry, role: role,
            to: earlier.map { ($0.id, $0.original, $0.tiles, $0.offset) }, original: result.drawing, in: block,
          )
        }
      } else {
        // A layer that keeps clear of others has to follow them, even when its own order is fixed.
        let avoids = layer.interaction == .avoidPreviousLayers
        let generated = generated(
          result.drawing, placement: resolved.placement, symmetry: layer.symmetry, mask: mask,
          pins: pins + (avoids ? earlier.flatMap { obstacles(from: $0.original, offset: $0.offset) } : []),
        )
        tiles = try await vary(Layer(
          symbols: resolved.symbols, placement: resolved.placement, symmetry: layer.symmetry, drawing: result.drawing,
          generated: generated, isEdited: !Self.isSame(result.drawing.placements, generated.placements), pins: pins,
          mask: mask, obstacles: avoids && earlier.contains { $0.tiles != nil }
            ? obstacles(from: earlier.map { ($0.drawing, $0.offset) }, in: block) : nil,
        ), in: block)
      }
      isVaried = isVaried || tiles != nil
      let original = result.drawing
      result.drawing = blockDrawing(original, tiles: tiles, in: block)
      if case let .clipToPreviousLayer(targetID) = layer.interaction,
         let target = targetID.flatMap({ id in earlier.first { $0.id == id } }) ?? earlier.last {
        let placements = Self.placedDescriptors(of: target.drawing.placements, symbols: target.drawing.sourceSymbols)
        result.clipMaskPath = await Self.buildCombinedClipPath(
          symbols: target.drawing.sourceSymbols,
          outlines: Self.inkOutlines(of: target.drawing.sourceSymbols, placements: placements),
          placements: placements, offset: target.offset, tileSize: block.size, edgeBehavior: .seamlessWrapping,
        )
      }
      earlier.append((layer.id, result.drawing, tiles, original, layer.offset))
      layers.append(result)
    }

    let mosaics = try await varyMosaics(model.mosaics, masks: masks, in: block)
    guard isVaried || mosaics.isVaried else { return nil }

    var varied = snapshot
    varied.size = block.size
    varied.mode = .tile(size: block.size)
    varied.repeats = SIMD2(block.columns, block.rows)
    varied.renderModel.baseDrawing = drawing
    varied.renderModel.originalBaseDrawing = nil
    varied.renderModel.baseStructure = nil
    varied.renderModel.additionalLayers = layers
    varied.renderModel.mosaics = mosaics.layers
    varied.renderModel.pinOverlay = model.pinOverlay.map { blockDrawing($0, tiles: nil, in: block) }
    // A copied pin looks like the one that is already measured.
    for pin in model.baseDrawing.pinnedSymbols + (model.pinOverlay?.pinnedSymbols ?? []) {
      guard let shape = model.fit?.shapes[.pinned(pin.id)] else { continue }

      for tile in 0..<block.count { varied.renderModel.fit?.shapes[.pinned(Self.id(pin.id, in: tile))] = shape }
    }
    try Task.checkCancellation()
    try await varied.spreadFit()
    return varied
  }

  // MARK: - One layer

  /// The layer's shapes in every tile, or `nil` when all of them have to look like the original.
  private func vary(_ layer: Layer, in block: RepeatBlock) async throws -> Tiles? {
    guard !layer.symbols.isEmpty else { return nil }

    let descriptors = ShapePlacementEngine.makeSymbolDescriptors(from: layer.symbols, placement: layer.placement)
    let tiles: Tiles?
    if let enlarged = Self.enlarged(layer.placement, by: block) {
      guard !layer.isEdited, !layer.symmetry.isEnabled else { return nil }

      tiles = arrangeWhole(layer, placement: enlarged, descriptors: descriptors, in: block)
    } else if case let .organic(options) = layer.placement {
      tiles = layer.symmetry.isEnabled
        ? try await scatterSets(layer, options: options, descriptors: descriptors, in: block)
        : try await scatter(layer, options: options, descriptors: descriptors, in: block)
    } else {
      tiles = try await rearrange(layer, descriptors: descriptors, in: block)
    }
    try Task.checkCancellation()
    return tiles
  }

  private func seed(_ seed: UInt64, for tile: Int, in block: RepeatBlock) -> UInt64 {
    var hasher = DeterministicHasher()
    hasher.combine(seed)
    // Counts by row and column, so that a larger picture keeps the tiles a smaller one has.
    hasher.combine(tile % block.columns)
    hasher.combine(tile / block.columns)
    let hashed = hasher.finalize()
    return hashed == 0 ? 0x9E37_79B9_7F4A_7C15 : hashed
  }

  /// Finishes the placements planned for one tile.
  private func finish(
    _ placed: [ShapePlacementEngine.PlacedSymbolDescriptor], of layer: Layer, placement: PlacementModel,
    in block: RepeatBlock,
  ) -> [SnapshotPlacementDescriptor] {
    makeSnapshotPlacements(
      from: placed, symbols: layer.symbols, placement: placement, layerSeed: seed(for: placement),
      canvasSize: block.tile,
    )
  }

  /// Layouts whose cells have to match across tiles are planned as one large tile.
  private static func enlarged(_ placement: PlacementModel, by block: RepeatBlock) -> PlacementModel? {
    switch placement {
    case var .lattice(options):
      switch options.geometry {
      // Every tile starts with its own number of cells.
      case .star, .voronoi: break
      default: return nil
      }
      if case let .count(columns, rows) = options.sizing {
        options.sizing = .count(columns: columns * block.columns, rows: rows * block.rows)
      }
      return .lattice(options)
    case var .connectedTiles(options):
      options.columns *= block.columns
      options.rows *= block.rows
      return .connectedTiles(options)
    case .organic, .grid, .path:
      return nil
    }
  }

  private func arrangeWhole(
    _ layer: Layer, placement: PlacementModel, descriptors: [ShapePlacementEngine.PlacementSymbolDescriptor],
    in block: RepeatBlock,
  ) -> Tiles {
    func spread(_ items: [Obstacle], from tile: Int) -> [Obstacle] {
      let origin = block.origin(of: tile)
      return items.map { item in
        var item = item
        item.position.x += origin.x
        item.position.y += origin.y
        return item
      }
    }
    var pins = (0..<block.count).flatMap { spread(layer.pins, from: $0) }
    if let obstacles = layer.obstacles { pins += obstacles.indices.flatMap { spread(obstacles[$0], from: $0) } }
    var generator = SeededGenerator(seed: seed(for: placement))
    let placed = ShapePlacementEngine.placeSymbolDescriptors(
      in: block.size, symbolDescriptors: descriptors, pinnedSymbolDescriptors: pins, edgeBehavior: .seamlessWrapping,
      placement: placement, fieldSize: block.tile,
      alphaMask: layer.mask.map { RepeatedPlacementMask(mask: $0, block: block) }, randomGenerator: &generator,
    )
    let placements = makeSnapshotPlacements(
      from: placed, symbols: layer.symbols, placement: placement, layerSeed: seed(for: placement),
      canvasSize: block.tile, repeatsFields: true,
    )
    var tiles = Tiles(repeating: [], count: block.count)
    for var placement in placements {
      let tile = block.index(at: placement.position), origin = block.origin(of: tile)
      placement.position.x -= origin.x
      placement.position.y -= origin.y
      placement.clipRect = placement.clipRect?.offsetBy(dx: -origin.x, dy: -origin.y)
      tiles[tile].append(placement)
    }
    return tiles
  }

  /// Grids and tilings keep their places. Whatever they leave to chance falls differently in every tile.
  private func rearrange(
    _ layer: Layer, descriptors: [ShapePlacementEngine.PlacementSymbolDescriptor], in block: RepeatBlock,
  ) async throws -> Tiles? {
    var tiles = try await eachTile(1..<block.count) { tile in
      let seed = seed(seed(for: layer.placement), for: tile, in: block)
      let placement = Self.reseeded(layer.placement, with: seed)
      let around = layer.obstacles.map {
        block.surroundings(of: tile, items: $0, reach: block.tile.width / 2, includesOwn: true)
      } ?? []
      var generator = SeededGenerator(seed: seed)
      let placed = ShapePlacementEngine.placeSymbolDescriptors(
        in: block.tile, symbolDescriptors: descriptors, pinnedSymbolDescriptors: layer.pins + around,
        edgeBehavior: .seamlessWrapping, placement: placement, symmetry: layer.symmetry, alphaMask: layer.mask,
        randomGenerator: &generator,
      )
      return finish(placed, of: layer, placement: placement, in: block)
    }
    guard tiles.values.contains(where: { !Self.isSame($0, layer.generated.placements) }) else { return nil }

    tiles[0] = clearing(layer.drawing.placements, of: layer, tile: 0, in: block)
    return number((0..<block.count).map { tiles[$0] ?? [] }, copiesPerSet: layer.drawing.copiesPerSet)
  }

  /// Fills tile after tile, with the shapes of finished neighbors in the way.
  private func scatter(
    _ layer: Layer, options: PlacementModel.Organic, descriptors: [ShapePlacementEngine.PlacementSymbolDescriptor],
    in block: RepeatBlock,
  ) async throws -> Tiles? {
    let (radius, spacing) = OrganicShapePlacementEngine.reach(of: descriptors, configuration: options)
    // Shapes this large would touch the ones two tiles away.
    guard 2 * radius + spacing <= min(block.tile.width, block.tile.height) else { return nil }

    let reach = radius + spacing
    let original = clearing(layer.drawing.placements, of: layer, tile: 0, in: block)
    var tiles = Tiles(repeating: [], count: block.count)
    var finished = [[Obstacle]](repeating: [], count: block.count)
    tiles[0] = original
    finished[0] = obstacles(from: original, symbols: layer.symbols)
    let pins = [[Obstacle]](repeating: layer.pins, count: block.count)
    for turn in 0..<4 {
      let neighbors = finished
      let placed = try await eachTile((1..<block.count).filter { block.turn(of: $0) == turn }) { tile in
        let seed = seed(options.seed, for: tile, in: block)
        var options = options
        options.seed = seed
        var generator = SeededGenerator(seed: seed)
        let around = block.surroundings(of: tile, items: neighbors, reach: reach, includesOwn: false)
          + block.surroundings(of: tile, items: pins, reach: reach, includesOwn: true)
          + (layer.obstacles.map { block.surroundings(of: tile, items: $0, reach: reach, includesOwn: true) } ?? [])
        let placed = ShapePlacementEngine.placeSymbolDescriptors(
          in: block.tile, symbolDescriptors: descriptors, pinnedSymbolDescriptors: around, edgeBehavior: .finite,
          placement: .organic(options), alphaMask: layer.mask, randomGenerator: &generator,
        )
        return finish(placed, of: layer, placement: .organic(options), in: block)
      }
      for (tile, placements) in placed {
        tiles[tile] = placements
        finished[tile] = obstacles(from: placements, symbols: layer.symbols)
      }
    }
    return tiles.dropFirst().contains { !$0.isEmpty } ? number(tiles, copiesPerSet: 1) : nil
  }

  /// Symmetric sets reach from one edge of the tile to the other. The ones that touch an edge stay the same in every
  /// tile and hold them together. New sets fill the space between them.
  private func scatterSets(
    _ layer: Layer, options: PlacementModel.Organic, descriptors: [ShapePlacementEngine.PlacementSymbolDescriptor],
    in block: RepeatBlock,
  ) async throws -> Tiles? {
    let leaves = layer.symbols.renderableLeafLookupByID
    let (_, spacing) = OrganicShapePlacementEngine.reach(of: descriptors, configuration: options)
    let inside = CGRect(origin: .zero, size: block.tile).insetBy(dx: spacing / 2, dy: spacing / 2)
    let placements = layer.drawing.placements
    func touchesEdge(_ placement: SnapshotPlacementDescriptor) -> Bool {
      guard let leaf = leaves[placement.renderSymbolId] else { return true }

      let radius = leaf.collisionShape.boundingRadius(
        atScale: abs(placement.scale) * max(abs(placement.scaleX), abs(placement.scaleY)),
      )
      return !inside.insetBy(dx: min(radius, inside.width / 2), dy: min(radius, inside.height / 2))
        .contains(placement.position)
    }
    let sets = Set(placements.filter(touchesEdge).compactMap(\.symmetryCopy?.set))
    let border = placements.filter { $0.symmetryCopy.map { sets.contains($0.set) } ?? touchesEdge($0) }
    guard border.count < placements.count else { return nil }

    let nextSet = (placements.compactMap(\.symmetryCopy?.set).max() ?? 0) + 1
    let copiesPerSet = layer.drawing.copiesPerSet
    let nextNumber = Self.next(after: placements, copiesPerSet: copiesPerSet)
    var tiles = try await eachTile(1..<block.count) { tile in
      let kept = clearing(border, of: layer, tile: tile, in: block)
      let seed = seed(options.seed, for: tile, in: block)
      var options = options
      options.seed = seed
      var generator = SeededGenerator(seed: seed)
      let around = layer.obstacles.map {
        block.surroundings(of: tile, items: $0, reach: block.tile.width / 2, includesOwn: true)
      } ?? []
      let placed = ShapePlacementEngine.placeSymbolDescriptors(
        in: block.tile, symbolDescriptors: descriptors,
        pinnedSymbolDescriptors: layer.pins + around + obstacles(from: kept, symbols: layer.symbols, repeats: true),
        edgeBehavior: .seamlessWrapping, placement: .organic(options), symmetry: layer.symmetry,
        alphaMask: InsetPlacementMask(mask: layer.mask, area: inside), randomGenerator: &generator,
      )
      return kept + finish(placed, of: layer, placement: .organic(options), in: block).map { placement in
        var placement = placement
        placement.occurrenceIndex += nextNumber
        placement.symmetryCopy?.set += nextSet
        return placement
      }
    }
    guard tiles.values.contains(where: { $0.count > border.count }) else { return nil }

    tiles[0] = clearing(placements, of: layer, tile: 0, in: block)
    return number((0..<block.count).map { tiles[$0] ?? [] }, copiesPerSet: copiesPerSet)
  }

  /// Puts decorations on the shapes of every tile.
  private func attach(
    _ symbols: [Symbol], placement: PlacementModel, symmetry: LayerSymmetry, role: String?,
    to hosts: [(id: UUID?, original: SnapshotLayerDrawing, tiles: Tiles?, offset: CGSize)],
    original: SnapshotLayerDrawing, in block: RepeatBlock,
  ) -> Tiles {
    let descriptors = ShapePlacementEngine.makeSymbolDescriptors(from: symbols, placement: placement)
    return number((0..<block.count).map { tile in
      if tile == 0 { return original.placements }

      let seed = seed(seed(for: placement), for: tile, in: block)
      let placed = LayerSymmetryEngine.expand(
        placements: Self.placeAttachedToAnchors(
          symbolDescriptors: descriptors, role: role,
          upstreamLayers: hosts.map { host in
            let symbols = host.original.sourceSymbols, placements = host.tiles?[tile] ?? host.original.placements
            return (host.id, symbols, Self.placedDescriptors(of: placements, symbols: symbols), host.offset)
          },
          tileSize: block.tile, edgeBehavior: .finite, seed: seed,
        ),
        symmetry: symmetry, tileSize: block.tile,
      )
      return makeSnapshotPlacements(
        from: placed, symbols: symbols, placement: placement, layerSeed: seed, canvasSize: block.tile,
      )
    }, copiesPerSet: original.copiesPerSet)
  }

  /// Plans the contents of every mosaic again. Its outline stays where it is in each tile.
  private func varyMosaics(
    _ mosaics: [SnapshotMosaicLayer],
    masks: (
      mosaicMasks: [MosaicShapeMask], mosaicMaskPreparationDurations: [Double],
      mosaicPlacementMasks: [MosaicPlacementMask], baseAllowedMask: (any PlacementMask)?,
    ),
    in block: RepeatBlock,
  ) async throws -> (layers: [SnapshotMosaicLayer], isVaried: Bool) {
    guard !mosaics.isEmpty else { return ([], false) }

    let variants = try await eachTile(1..<block.count) { tile in
      var planner = self
      planner.inputs.resolvedSeed = seed(inputs.resolvedSeed, for: tile, in: block)
      return try await planner.placeMosaicLayers(
        placementMasks: masks.mosaicPlacementMasks, mosaicMasks: masks.mosaicMasks,
        maskPreparationDurations: masks.mosaicMaskPreparationDurations, edgeBehavior: .seamlessWrapping,
        resolvedRegion: nil, onEvent: { _ in },
      ).layers.map(\.placements)
    }
    var isVaried = false
    var layers: [SnapshotMosaicLayer] = []
    for (index, mosaic) in mosaics.enumerated() {
      let original = mosaic.placements
      let tiles = [original] + (1..<block.count).map { variants[$0]?[index] ?? original }
      isVaried = isVaried || tiles.contains { !Self.isSame($0, original) }
      let numbered = number(tiles, copiesPerSet: mosaic.drawing.copiesPerSet)
      if mosaic.rendering == .clipped {
        // Every outline cuts its own contents.
        for tile in numbered.indices {
          let origin = block.origin(of: tile)
          var only = Tiles(repeating: [], count: block.count)
          only[tile] = numbered[tile]
          var outline = mosaic.maskDefinition
          let position = outline.position.resolvedPoint(in: block.tile)
          outline.position = .absolute(CGPoint(x: position.x + origin.x, y: position.y + origin.y))
          layers.append(SnapshotMosaicLayer(
            id: Self.id(mosaic.id, in: tile), drawing: blockDrawing(mosaic.drawing, tiles: only, in: block),
            mask: mosaic.mask, maskDefinition: outline, rendering: .clipped, offset: mosaic.offset,
          ))
        }
      } else {
        layers.append(SnapshotMosaicLayer(
          id: mosaic.id, drawing: blockDrawing(mosaic.drawing, tiles: numbered, in: block), mask: mosaic.mask,
          maskDefinition: mosaic.maskDefinition, rendering: .unclipped, offset: mosaic.offset,
        ))
      }
    }
    return (layers, isVaried)
  }

  // MARK: - Helpers

  /// What a layer looked like before shapes were moved by hand. Scatter never needs to know.
  private func generated(
    _ drawing: SnapshotLayerDrawing, placement: PlacementModel, symmetry: LayerSymmetry,
    mask: (any PlacementMask)?, pins: [Obstacle],
  ) -> SnapshotLayerDrawing {
    if case .organic = placement { return drawing }

    let symbols = drawing.sourceSymbols
    var generator = SeededGenerator(seed: seed(for: placement))
    let placed = ShapePlacementEngine.placeSymbolDescriptors(
      in: inputs.resolvedSize, symbolDescriptors: ShapePlacementEngine.makeSymbolDescriptors(
        from: symbols, placement: placement,
      ),
      pinnedSymbolDescriptors: pins, edgeBehavior: .seamlessWrapping, placement: placement, symmetry: symmetry,
      alphaMask: mask, randomGenerator: &generator,
    )
    return SnapshotLayerDrawing(
      symbols: symbols, placements: makeSnapshotPlacements(
        from: placed, symbols: symbols, placement: placement, layerSeed: seed(for: placement),
        canvasSize: inputs.resolvedSize,
      ), copiesPerSet: drawing.copiesPerSet,
    )
  }

  /// Whether the same shapes lie in the same places.
  private static func isSame(_ first: [SnapshotPlacementDescriptor], _ second: [SnapshotPlacementDescriptor]) -> Bool {
    first.count == second.count && zip(first, second).allSatisfy {
      $0.renderSymbolId == $1.renderSymbolId && $0.position == $1.position && $0.scale == $1.scale
        && $0.rotationRadians == $1.rotationRadians && $0.scaleX == $1.scaleX && $0.scaleY == $1.scaleY
        && $0.tint == $1.tint
    }
  }

  /// Runs `plan` for several tiles at the same time.
  private func eachTile<Result: Sendable>(
    _ tiles: some Sequence<Int>, _ plan: @escaping @Sendable (Int) async throws -> Result,
  ) async throws -> [Int: Result] {
    try await withThrowingTaskGroup(of: (Int, Result).self) { group in
      for tile in tiles {
        group.addTask {
          try Task.checkCancellation()
          return try await (tile, plan(tile))
        }
      }
      return try await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
    }
  }

  private static func reseeded(_ placement: PlacementModel, with seed: UInt64) -> PlacementModel {
    func mixed(_ own: UInt64) -> UInt64 { own == 0 ? 0 : max(1, own ^ seed) }
    switch placement {
    case var .organic(options):
      options.seed = seed
      return .organic(options)
    case var .grid(options):
      options.seed = seed
      options.subgrids = options.subgrids.map { subgrid in
        var subgrid = subgrid
        subgrid.seed = subgrid.seed.map(mixed)
        if let own = subgrid.grid?.seed { subgrid.grid?.seed = mixed(own) }
        return subgrid
      }
      return .grid(options)
    case var .lattice(options):
      options.seed = seed
      if case let .bsp(fraction, probability, own) = options.geometry {
        options.geometry = .bsp(minCellFraction: fraction, splitProbability: probability, seed: mixed(own))
      }
      return .lattice(options)
    case var .path(options):
      options.seed = seed
      return .path(options)
    case var .connectedTiles(options):
      options.seed = seed
      return .connectedTiles(options)
    }
  }

  private func obstacles(
    from placements: [SnapshotPlacementDescriptor], symbols: [Symbol], repeats: Bool = false,
  ) -> [Obstacle] {
    Self.placedDescriptors(of: placements, symbols: symbols).map { placement in
      Obstacle(
        id: placement.renderSymbolId, position: placement.position, rotationRadians: placement.rotationRadians,
        scale: placement.scale, collisionShape: placement.drawnCollisionShape, repeats: repeats,
      )
    }
  }

  /// The shapes of a layer that every tile repeats.
  private func obstacles(from drawing: SnapshotLayerDrawing, offset: CGSize) -> [Obstacle] {
    obstacles(from: drawing.placements, symbols: drawing.sourceSymbols, repeats: true).map { obstacle in
      var obstacle = obstacle
      obstacle.position = offsetPosition(obstacle.position, by: offset, edgeBehavior: .seamlessWrapping)
      return obstacle
    }
  }

  /// All shapes of finished layers, sorted by the tile they lie in.
  private func obstacles(
    from layers: [(drawing: SnapshotLayerDrawing, offset: CGSize)], in block: RepeatBlock,
  ) -> [[Obstacle]] {
    var tiles = [[Obstacle]](repeating: [], count: block.count)
    for (drawing, offset) in layers {
      for var obstacle in obstacles(from: drawing.placements, symbols: drawing.sourceSymbols) {
        let position = ShapePlacementWrapping.wrappedPosition(
          CGPoint(x: obstacle.position.x + offset.width, y: obstacle.position.y + offset.height), in: block.size,
        )
        let tile = block.index(at: position), origin = block.origin(of: tile)
        obstacle.position = CGPoint(x: position.x - origin.x, y: position.y - origin.y)
        tiles[tile].append(obstacle)
      }
    }
    return tiles
  }

  /// Leaves out shapes that something new next to the tile now runs into, together with their mirrored copies.
  private func clearing(
    _ placements: [SnapshotPlacementDescriptor], of layer: Layer, tile: Int, in block: RepeatBlock,
  ) -> [SnapshotPlacementDescriptor] {
    guard let obstacles = layer.obstacles else { return placements }

    let around = block.surroundings(of: tile, items: obstacles, reach: block.tile.width / 2, includesOwn: tile != 0)
      .map { pin in
        ShapePlacementEngine.PlacedCollider(
          collisionShape: pin.collisionShape,
          collisionTransform: CollisionTransform(
            position: pin.position, rotation: CGFloat(pin.rotationRadians), scale: pin.scale,
          ),
          polygons: CollisionMath.polygons(for: pin.collisionShape),
          boundingRadius: pin.collisionShape.boundingRadius(atScale: pin.scale), minimumSpacing: 0,
        )
      }
    let leaves = layer.symbols.renderableLeafLookupByID
    func isClear(_ placement: SnapshotPlacementDescriptor) -> Bool {
      guard let leaf = leaves[placement.renderSymbolId] else { return true }

      let shape = leaf.collisionShape.flipped(horizontally: placement.scaleX < 0, vertically: placement.scaleY < 0)
      let scale = abs(placement.scale) * max(abs(placement.scaleX), abs(placement.scaleY))
      var gap = CGFloat.greatestFiniteMagnitude
      return ShapePlacementCollision.isPlacementValidAgainstAll(
        candidate: .init(
          collisionShape: shape,
          collisionTransform: CollisionTransform(
            position: placement.position, rotation: CGFloat(placement.rotationRadians), scale: scale,
          ),
          polygons: CollisionMath.polygons(for: shape), boundingRadius: shape.boundingRadius(atScale: scale),
          minimumSpacing: 0,
        ),
        colliders: around, tileSize: block.tile, edgeBehavior: .finite, wrapOffsets: [.zero],
        trackMinimumSurfaceGap: false, minimumSurfaceGap: &gap,
      )
    }
    var blocked = IndexSet(), blockedSets = Set<Int>()
    for (index, placement) in placements.enumerated() where !isClear(placement) {
      blocked.insert(index)
      if let set = placement.symmetryCopy?.set { blockedSets.insert(set) }
    }
    return placements.enumerated().filter { index, placement in
      !blocked.contains(index) && placement.symmetryCopy.map { !blockedSets.contains($0.set) } != false
    }.map(\.element)
  }

  private static func next(after placements: some Sequence<SnapshotPlacementDescriptor>, copiesPerSet: Int) -> Int {
    let next = (placements.map(\.occurrenceIndex).max() ?? -1) + 1
    // Copies of one motif are counted in a row, and all of them share the color of their tile.
    return copiesPerSet == .max ? next : (next + copiesPerSet - 1) / copiesPerSet * copiesPerSet
  }

  /// Counts on from tile to tile, so that no two shapes pass for the same one or for its mirror image.
  private func number(_ tiles: Tiles, copiesPerSet: Int) -> Tiles {
    let step = Self.next(after: tiles.joined(), copiesPerSet: copiesPerSet)
    let sets = (tiles.joined().compactMap(\.symmetryCopy?.set).max() ?? 0) + 1
    return tiles.enumerated().map { tile, placements in
      placements.map { placement in
        var placement = placement
        placement.occurrenceIndex += tile * step
        placement.symmetryCopy?.set += tile * sets
        return placement
      }
    }
  }

  /// Puts all tiles next to each other. Without `tiles`, each one is a copy of the original.
  private func blockDrawing(
    _ original: SnapshotLayerDrawing, tiles: Tiles?, in block: RepeatBlock,
  ) -> SnapshotLayerDrawing {
    let tiles = tiles ?? number(
      Tiles(repeating: original.placements, count: block.count), copiesPerSet: original.copiesPerSet,
    )
    var placements: [(order: (Double, Int, Int, Int), placement: SnapshotPlacementDescriptor)] = []
    for (tile, contents) in tiles.enumerated() {
      let origin = block.origin(of: tile)
      for (index, var placement) in contents.enumerated() {
        placement.position = ShapePlacementWrapping.wrappedPosition(
          CGPoint(x: placement.position.x + origin.x, y: placement.position.y + origin.y), in: block.size,
        )
        placement.clipRect = placement.clipRect?.offsetBy(dx: origin.x, dy: origin.y)
        // Shapes that overlap lie on top of each other in the same order as before.
        placements.append(((placement.zIndex, placement.sourceOrder, index, tile), placement))
      }
    }
    placements.sort { $0.order < $1.order }
    let pins = (0..<block.count).flatMap { tile in
      let origin = block.origin(of: tile)
      return original.pinnedSymbols.map { pin in
        var copy = pin
        let position = pin.resolvedPosition(in: block.tile)
        copy.id = Self.id(pin.id, in: tile)
        copy.position = .absolute(CGPoint(x: position.x + origin.x, y: position.y + origin.y))
        return copy
      }
    }
    return SnapshotLayerDrawing(
      symbols: original.sourceSymbols, placements: placements.map(\.placement), pins: pins,
      copiesPerSet: original.copiesPerSet, variantsLike: original.placements,
    )
  }

  /// A stable identity for a copy in another tile.
  private static func id(_ id: UUID, in tile: Int) -> UUID {
    guard tile > 0 else { return id }

    var hasher = DeterministicHasher()
    hasher.combine(id)
    hasher.combine(tile)
    let high = hasher.finalize()
    hasher.combine(1)
    return withUnsafeBytes(of: (high, hasher.finalize())) { UUID(uuid: $0.load(as: uuid_t.self)) }
  }
}
