// By Dennis Müller

import CoreGraphics
import SwiftUI
import TesseraCore
import TesseraPlacementEngines

/// One shape's tile, drawn below the artwork of every layer.
struct FitTile: Sendable {
  /// A filled outline, measured from the shape's center in the tile's directions.
  struct Piece: Sendable {
    var path: Path
    var color: VectorGraphic.RGBA
    /// What it is drawn with where it runs into a neighbor of another color.
    var blend: VectorGraphic.Paint?

    var fill: VectorGraphic.Paint { blend ?? .solid(color) }
  }

  /// Back to front.
  let pieces: [Piece]
  let bounds: CGRect
  let ink: VectorGraphic.RGBA
  let opacity: Double
  /// Farthest point from the shape's center.
  let radius: CGFloat
  /// Shared by a shape and its mirrored or turned copies.
  let set: Int?

  init(pieces: [Piece], ink: VectorGraphic.RGBA, opacity: Double, set: Int? = nil) {
    self.pieces = pieces
    self.ink = ink
    self.set = set
    self.opacity = opacity
    var extent = CGRect.null, reach: CGFloat = 0
    for piece in pieces {
      let box = piece.path.boundingRect
      extent = extent.union(box)
      reach = max(reach, hypot(max(abs(box.minX), abs(box.maxX)), max(abs(box.minY), abs(box.maxY))))
    }
    bounds = extent
    radius = reach
  }
}

/// The tiles Fit grows around a snapshot's shapes, and what it needs to grow them again when shapes move.
struct SnapshotFit: Sendable {
  enum Layer: Hashable, Sendable {
    case base
    case additional(UUID)
    case mosaic(UUID)
    case pins
  }

  var fit: PatternFit
  /// Measured once per shape, so moving a copy never draws artwork again.
  var shapes: [SnapshotRenderSymbolKey: FitShape]
  /// Tiles by layer and then by back-to-front position in it.
  private(set) var tiles: [Layer: [Int: FitTile]] = [:]
  /// Points a tile may reach from its ink.
  private(set) var growth: CGFloat = 0
  private var dots: FitField.Dots?
  /// Whether links may hang towards the bottom, which would break a reflected pattern.
  private var linksHang = false
  /// The color between panes of glass.
  private(set) var lead: VectorGraphic.RGBA?
  /// How the tile is divided, kept only between refits because it takes a few megabytes.
  private var field: FitField?
  /// Colors and reach chosen for the shapes at rest. Set while they move, or tiles would change all at once.
  private var atRest: (inks: FitInks, growth: CGFloat, dots: FitField.Dots?)?
  private var inks: FitInks?

  /// How much of the field's samples to measure. Growing tiles takes most of a frame, and at a quarter of the samples a
  /// few of the thinnest links differ at most.
  @TaskLocal static var detail: CGFloat = 1

  /// Whether tiles fill most of the space. A shape that disappears then hands its space over instead of fading there.
  var interlocks: Bool { fit.amount > 0.7 && fit.look != .connect }
}

extension SnapshotRenderModel {
  /// Every layer that takes part, back to front, with the offset its placements are drawn at.
  ///
  /// Layers that decorate other shapes, by filling them or sitting on them, share those shapes' tiles.
  var fitLayers: [(layer: SnapshotFit.Layer, drawing: SnapshotLayerDrawing, offset: CGSize, opacity: Double)] {
    var layers: [(layer: SnapshotFit.Layer, drawing: SnapshotLayerDrawing, offset: CGSize, opacity: Double)] = [
      (.base, baseDrawing, baseOffset, 1),
    ]
    layers += additionalLayers.filter { $0.clipMaskPath == nil && !$0.isAttachedToShapes }
      .map { (.additional($0.id), $0.drawing, $0.offset, $0.opacity) }
    layers += mosaics.map { (.mosaic($0.id), $0.drawing, $0.offset, 1) }
    if let pinOverlay { layers.append((.pins, pinOverlay, .zero, 1)) }
    return layers
  }
}

public extension TesseraSnapshot {
  /// Editing placements on this snapshot also rebuilds the surrounding Fit tiles.
  var hasFit: Bool { renderModel.fit != nil }

  /// The same shapes in the same places with different tiles, or `nil` for a snapshot made without Fit.
  ///
  /// Nothing is placed or measured again, so tiles can follow a slider. Render the pattern once the value settles,
  /// since a wider gap can move scattered shapes apart.
  func refitted(_ fit: PatternFit) -> Self? {
    guard renderModel.fit != nil else { return nil }

    var copy = self
    copy.renderModel.fit?.fit = fit
    copy.updateFit(isRefitting: true)
    return copy
  }
}

extension TesseraSnapshot {
  /// Measures the shapes and grows their tiles.
  @concurrent
  func applyingFit(_ fit: PatternFit?, measurements: TesseraRenderer.FitMeasurements.Use? = nil) async throws -> Self {
    var copy = self
    copy.renderModel.fit = nil
    guard let fit, fit.amount > 0 else { return copy }

    try Task.checkCancellation()
    let shapes = await FitShapes.measure(renderModel.fitLayers.map(\.drawing), measurements: measurements)
    try Task.checkCancellation()
    try await copy.growFit(SnapshotFit(fit: fit, shapes: shapes))
    if case let .canvas(store) = measurements { try await store.rememberCanvas(shapes) }
    return copy
  }

  /// Asynchronous placement can stop at any point. Publish tiles only after the whole field is ready.
  private mutating func growFit(_ fit: SnapshotFit) async throws {
    var resolved = fit
    let preparation = FitField.Preparation()
    await withTaskCancellationHandler {
      resolved.grow(around: renderModel, size: size, tileSize: tileSize, keepsField: false, preparation: preparation)
    } onCancel: {
      preparation.cancel()
    }
    try Task.checkCancellation()
    renderModel.fit = resolved
  }

  /// Grows the tiles again after shapes moved, turned or changed size, or around the same shapes for another fit.
  mutating func updateFit(isRefitting: Bool = false) {
    guard var fit = renderModel.fit else { return }

    fit.grow(around: renderModel, size: size, tileSize: tileSize, keepsField: isRefitting)
    renderModel.fit = fit
  }

  /// Grows the first tile's Fit around the shapes of all others, with the same colors and reach.
  mutating func spreadFit() async throws {
    guard var fit = renderModel.fit else { return }

    let added = await FitShapes.measure(renderModel.fitLayers.map(\.drawing), except: Set(fit.shapes.keys))
    try Task.checkCancellation()
    fit.shapes.merge(added) { known, _ in known }
    fit.holdStyle()
    try await growFit(fit)
  }
}

extension SnapshotFit {
  /// Keeps the current colors and reach from now on, however shapes move.
  mutating func holdStyle() {
    atRest = inks.map { ($0, growth, dots) }
  }

  init(fit: PatternFit, shapes: [SnapshotRenderSymbolKey: FitShape]) {
    self.fit = fit
    self.shapes = shapes
  }

  fileprivate mutating func grow(
    around model: SnapshotRenderModel, size: CGSize, tileSize: CGSize, keepsField: Bool,
    preparation: FitField.Preparation? = nil,
  ) {
    struct Source {
      var layer: Layer
      var entry: Int
      var opacity: Double
      var tint: Color.Resolved?
      var shape: Int
      var set: Int
      var neighborInTime: SnapshotPlacementDescriptor.NeighborInTime?
    }
    var sources: [Source] = []
    var placements: [FitField.Placement] = []
    var sets = 0
    for (layer, drawing, offset, opacity) in model.fitLayers where opacity > 0 {
      var known: [SIMD2<Int>: Int] = [:]
      for (index, entry) in drawing.entries.enumerated() {
        guard let shape = shapes[drawing.key(for: entry)] else { continue }

        switch entry {
        case let .generated(placement, _):
          guard placement.opacity > 0.02, !drawing.isField(placement.renderSymbolId) else { continue }

          let scaleX = placement.scale * placement.scaleX, scaleY = placement.scale * placement.scaleY
          guard scaleX != 0, scaleY != 0 else { continue }

          let set = (placement.tileNumber ?? placement.occurrenceIndex) / drawing.copiesPerSet
          var neighbor = placement.neighborInTime
          neighbor?.occurrenceIndex /= drawing.copiesPerSet
          sources.append(Source(
            layer: layer, entry: index, opacity: placement.opacity * opacity, tint: placement.tint,
            shape: placement.sourceOrder, set: set, neighborInTime: neighbor,
          ))
          let key = SIMD2(placement.sourceOrder, set)
          if known[key] == nil {
            known[key] = sets
            sets += 1
          }
          placements.append(FitField.Placement(
            shape: shape,
            center: CGPoint(x: placement.position.x + offset.width, y: placement.position.y + offset.height),
            rotation: placement.rotationRadians, scaleX: scaleX, scaleY: scaleY,
            clip: placement.clipRect?.offsetBy(dx: offset.width, dy: offset.height),
            set: drawing.copiesPerSet > 1 ? known[key] : nil,
          ))
        case let .pinned(pin, sourceOrder):
          guard pin.scale != 0 else { continue }

          sources.append(Source(layer: layer, entry: index, opacity: 1, shape: sourceOrder, set: 0))
          placements.append(FitField.Placement(
            shape: shape, center: pin.resolvedPosition(in: size), rotation: pin.rotation.radians,
            scaleX: pin.scale, scaleY: pin.scale,
          ))
        }
      }
    }
    tiles = [:]
    linksHang = model.fitLayers.allSatisfy { $0.drawing.copiesPerSet == 1 }
    let colors = zip(sources, placements).map { source, placement in placement.shape.colors.tinted(source.tint) }
    let areas = placements.map { Double($0.shape.area * abs($0.scaleX * $0.scaleY)) }
    let inks = atRest?.inks ?? FitInks(fit: fit, shapes: colors, areas: areas)
    self.inks = inks
    lead = fit.look == .glass ? inks.lead : nil
    let tileInks = zip(sources, colors).map { source, colors in
      let ink = inks.ink(for: colors, shape: source.shape, set: source.set)
      guard let neighbor = source.neighborInTime, let shape = shapes[.generated(neighbor.symbolId)] else { return ink }

      let other = shape.colors.tinted(neighbor.tint)
      return ink.mixed(
        with: inks.ink(for: other, shape: neighbor.sourceOrder, set: neighbor.occurrenceIndex), neighbor.share,
      )
    }
    guard let pieces = resolvePieces(placements, size: size, tileSize: tileSize,
                                     wraps: model.edgeBehavior == .seamlessWrapping, inks: tileInks,
                                     keepsField: keepsField, preparation: preparation),
      preparation?.isCancelled != true else { return }

    for (index, source) in sources.enumerated() {
      tiles[source.layer, default: [:]][source.entry] = FitTile(
        pieces: pieces[index], ink: tileInks[index], opacity: source.opacity, set: placements[index].set,
      )
    }
  }

  /// Only a new snapshot can share its finished outlines. Links depend on neighboring colors,
  /// and ongoing edits can use a partial field or a growth limit held from the start of a gesture.
  private mutating func resolvePieces(
    _ placements: [FitField.Placement], size: CGSize, tileSize: CGSize, wraps: Bool,
    inks: [VectorGraphic.RGBA], keepsField: Bool, preparation: FitField.Preparation?,
  ) -> [[FitTile.Piece]]? {
    let samples = min(
      FitField.standardSamples * size.width * size.height / max(1, tileSize.width * tileSize.height),
      FitField.standardSamples * 12,
    ) * Self.detail
    let key = preparation != nil && atRest == nil && fit.look != .connect
      ? FitOutlines.Key(placements, size: size, tileSize: tileSize, wraps: wraps, samples: samples, fit: fit)
      : nil
    if let key, let known = FitOutlines.cache[key], fit.look != .glass || known.paths.leads != nil {
      growth = known.growth
      dots = known.dots
      return painted(known.paths, inks: inks)
    }

    let known = keepsField ? field.flatMap { $0.wraps || $0.margin >= fit.gap / 2 ? $0 : nil } : nil
    let current = known ?? FitField(placements: placements, size: size, wraps: wraps,
                                    margin: fit.gap / 2, samples: samples, preparation: preparation)
    field = keepsField ? current : nil
    guard let field = current, !field.isCancelled else { return nil }

    growth = atRest?.growth ?? field.growth(filling: fit.amount)
    if let atRest {
      dots = atRest.dots
    } else if fit.look == .dots {
      // Dots start in the most open spots and close in on the shapes from there.
      let start = field.growth(filling: max(0, 0.55 - fit.amount))
      let end = field.growth(filling: 0.98 - 0.36 * fit.amount)
      dots = FitField.Dots(spacing: fit.gap, start: start, end: end)
    }
    guard let key else { return pieces(in: field, inks: inks, size: tileSize) }

    let outlines = outlines(in: field, of: nil, size: tileSize, scale: 1, origin: .zero)
    // Cancelled workers can leave empty slots. Only a complete set may be shared or painted.
    guard !field.isCancelled else { return nil }

    let paths = FitOutlines.Paths(outlines)
    FitOutlines(paths: paths, growth: growth, dots: dots).store(for: key)
    return painted(paths, inks: inks)
  }

  /// What every tile is made of, back to front. `size` is one repeat's. `scale` is how much larger the field is.
  /// `origin` is
  /// where the snapshot's corner lies in it, and `chosen` leaves out the other tiles.
  func pieces(
    in field: FitField, inks: [VectorGraphic.RGBA], of chosen: [Bool]? = nil, size: CGSize, scale: CGFloat = 1,
    origin: CGPoint = .zero,
  ) -> [[FitTile.Piece]] {
    if fit.look == .connect { return links(in: field, inks: inks, scale: scale) }

    let outlines = outlines(in: field, of: chosen, size: size, scale: scale, origin: origin)
    return painted(FitOutlines.Paths(outlines), inks: inks)
  }

  private func painted(_ outlines: FitOutlines.Paths, inks: [VectorGraphic.RGBA]) -> [[FitTile.Piece]] {
    inks.indices.map { index in
      [
        outlines.leads?[index].flatMap { path in lead.map { FitTile.Piece(path: path, color: $0) } },
        outlines.panes[index].map { FitTile.Piece(path: $0, color: inks[index]) },
      ].compactMap(\.self)
    }
  }

  /// Links between shapes of one color are a single piece. Others run from one color into the next.
  private func links(in field: FitField, inks: [VectorGraphic.RGBA], scale: CGFloat) -> [[FitTile.Piece]] {
    let halves = FitLinks(field, amount: fit.amount).halves(.init(
      link: fit.link, amount: fit.amount, width: max(0.5 * scale, fit.gap * scale), bend: fit.bend,
      softness: fit.softness, hangs: linksHang,
    ))
    guard !field.isCancelled else { return [] }

    let plain = inks.map { _ in CGMutablePath() }
    var pieces = inks.map { _ in [FitTile.Piece]() }
    for index in halves.indices {
      if index.isMultiple(of: 64), field.isCancelled { return [] }

      let half = halves[index]
      let ink = inks[half.shape], other = inks[half.neighbor]
      guard ink.difference(to: other) > 0.01 else {
        plain[half.shape].addPath(half.path)
        continue
      }

      pieces[half.shape].append(.init(path: Path(half.path), color: ink, blend: .linearGradient(
        stops: (0...4).map { step in
          let share = Double(step) / 4
          // Eases into the shape's own color.
          return .init(color: ink.blended(with: other, 0.5 * (1 - share) * (1 - share)), location: share)
        },
        start: half.middle, end: half.end,
      )))
    }
    for (index, path) in plain.enumerated() where !path.isEmpty {
      pieces[index].insert(.init(path: Path(path), color: inks[index]), at: 0)
    }
    return pieces
  }

  /// Every tile's outline, and the lead around it for glass.
  private func outlines(
    in field: FitField, of chosen: [Bool]?, size: CGSize, scale: CGFloat, origin: CGPoint,
  ) -> (panes: [CGPath?], leads: [CGPath?]?) {
    let gap = fit.gap * scale, growth = growth * scale
    let hairline = max(field.step.width, field.step.height) / 2
    if fit.look == .dots, let dots {
      return (field.dots(dots, size: size, scale: scale, origin: origin), nil)
    }
    if fit.look == .lines {
      return (
        field.outlines([.init(
          inset: -hairline,
          growth: growth + gap / 2,
          line: max(0.5 * scale, gap),
          rounding: gap * 1.6,
        )], of: chosen)[0],
        nil,
      )
    }
    if fit.look == .echo {
      // The first ring starts a gap away from the ink, so the smallest amounts already show some of it.
      let band = max(1.5 * scale, gap)
      return (field.outlines([.init(inset: -hairline, growth: growth + band, band: band)], of: chosen)[0], nil)
    }
    var bounds = [FitField.Bounds(inset: gap / 2, growth: growth, rounding: gap * 1.4)]
    // Neighbors share the lead between them, so each brings half of it.
    if fit.look == .glass { bounds.append(.init(inset: -hairline, growth: growth + gap / 2)) }
    let outlines = field.outlines(bounds, of: chosen)
    return (outlines[0], fit.look == .glass ? outlines[1] : nil)
  }
}

private extension [FitShape.Share] {
  /// The same colors after `GraphicsContext.applyPlacementTint`.
  func tinted(_ tint: Color.Resolved?) -> Self {
    guard let tint else { return self }

    return map { share in
      var share = share
      share.color = share.color.tinted(tint)
      return share
    }
  }
}

public extension TesseraRenderer {
  /// A bounded set of SwiftUI measurements for a series of related preview requests.
  ///
  /// Share one instance among previews with the same drawing environment. Only symbols
  /// that supply a key with cachingArtwork(by:) participate. Omit this argument for final
  /// artwork to measure the views as they draw now, independently of any earlier preview.
  @MainActor
  final class FitMeasurements {
    /// A canvas can keep unchanged measurements from its previous drawing. It never
    /// borrows from a preview. Both share their results with subsequent previews.
    public enum Use: Sendable {
      case reuse(FitMeasurements)
      case canvas(FitMeasurements)

      fileprivate var store: FitMeasurements {
        switch self {
        case let .reuse(store), let .canvas(store): store
        }
      }
    }

    fileprivate final class Entry {
      let shape: FitShape
      init(_ shape: FitShape) { self.shape = shape.forPreview }
    }

    fileprivate let entries = NSCache<AnyObject, Entry>()
    /// Two visible canvases and an incoming replacement can overlap. Keep only
    /// weak references, so a dropped frame can't evict the canvas still on screen.
    fileprivate var canvases: [[SnapshotRenderSymbolKey: FitShape.Candidate]] = []

    /// Keep the previous canvas available to cards and the next edit if growth is interrupted.
    fileprivate func rememberCanvas(_ shapes: [SnapshotRenderSymbolKey: FitShape]) throws {
      try Task.checkCancellation()
      let candidates = shapes.compactMapValues { shape in
        shape.canvasMeasurement.map { FitShape.Candidate(canvas: $0) }
      }
      guard !candidates.isEmpty else { return }

      canvases.removeAll { !$0.values.contains { $0.canvas != nil } }
      canvases.insert(candidates, at: 0)
      if canvases.count > 3 { canvases.removeLast() }
    }

    fileprivate let beforePreviewBatch: (@MainActor @Sendable () async -> Void)?

    /// Let a client schedule short batches of preview recordings alongside its other
    /// main-actor drawing. Cache hits, canvas measurements and independent renders never wait here.
    public init(beforePreviewBatch: (@MainActor @Sendable () async -> Void)? = nil) {
      self.beforePreviewBatch = beforePreviewBatch
      entries.countLimit = 128
      entries.totalCostLimit = 16 * 1024 * 1024
    }
  }
}

/// SwiftUI views are opaque and can read state. Never reuse their drawings on the strength
/// of a symbol ID alone. Only an explicit value describing the rendered variant opts in.
struct SnapshotArtworkKey: Hashable {
  let symbol: SnapshotRenderSymbolKey
  let artworkType: ObjectIdentifier
  let artwork: AnyHashable

  init(symbol: SnapshotRenderSymbolKey, artwork: any Hashable & Sendable) {
    self.symbol = symbol
    // AnyHashable can bridge two different input types to the same value.
    artworkType = ObjectIdentifier(type(of: artwork))
    self.artwork = AnyHashable(artwork)
  }

  func matches(_ value: any Hashable & Sendable) -> Bool {
    artworkType == ObjectIdentifier(type(of: value)) && artwork == AnyHashable(value)
  }
}

private enum FitShapes {
  /// What a shape is measured from. Only views have to be drawn on the main thread.
  private enum Artwork: @unchecked Sendable {
    case graphic(VectorGraphic)
    case picture(CGImage, CGSize, FitShape.Candidate?)
  }

  private typealias Key = SnapshotArtworkKey
  private typealias Source = (symbol: SnapshotRenderSymbolKey, artwork: Artwork)
  private typealias Measurement = (symbol: SnapshotRenderSymbolKey, shape: FitShape?)
  private enum Recording {
    case ready(Source?)
    case needsTurn
  }

  @MainActor
  static func measure(
    _ drawings: [SnapshotLayerDrawing], except known: Set<SnapshotRenderSymbolKey> = [],
    measurements: TesseraRenderer.FitMeasurements.Use? = nil,
  ) async -> [SnapshotRenderSymbolKey: FitShape] {
    var shapes: [SnapshotRenderSymbolKey: FitShape] = [:]
    var keys: [SnapshotRenderSymbolKey: Key] = [:]
    var requests: [@MainActor () -> Recording] = []
    var budget = FitShape.CanvasBudget()
    let beforeRecording: (@MainActor @Sendable () async -> Void)? = if case let .reuse(store) = measurements {
      store.beforePreviewBatch
    } else { nil }
    var canRecord = beforeRecording == nil

    // Keep the key and its drawing in the same main actor turn.
    @MainActor
    func picture(
      _ symbol: SnapshotRenderSymbolKey, key: @autoclosure () -> (any Hashable & Sendable)?,
      naturalSize: @autoclosure () -> CGSize?, _ view: () -> some View,
    ) -> Recording {
      let longestSide = FitShape.pictureSide
      let picture: (image: CGImage, size: CGSize)?
      var candidate: FitShape.Candidate?
      if let measurements, let key = key() {
        let index = Key(symbol: symbol, artwork: key)
        if case .reuse = measurements, let match = measurements.store.entries.object(forKey: index as AnyObject) {
          shapes[symbol] = match.shape
          return .ready(nil)
        }
        // The latest matching symbol can suggest a silhouette, but only a
        // complete artwork key proves the colors and geometry are unchanged.
        for drawing in measurements.store.canvases {
          guard let canvas = drawing[symbol]?.canvas else { continue }

          if candidate == nil { candidate = .init(canvas: canvas) }
          guard index.matches(canvas.artwork) else { continue }

          switch measurements {
          case .reuse: shapes[symbol] = canvas.shape
          case .canvas: shapes[symbol] = canvas.carriedForward(within: &budget)
          }
          return .ready(nil)
        }
        guard canRecord else { return .needsTurn }

        keys[symbol] = index
        switch measurements {
        case .reuse:
          picture = ArtworkRecorder.previewPicture(of: view(), longestSide: longestSide)
        case .canvas:
          picture = ArtworkRecorder.picture(of: view(), naturalSize: naturalSize(), longestSide: longestSide)
          // Reserve in drawing order so the same variants keep their grids on the next edit.
          if let picture, budget.reserve(picture.image, size: picture.size) {
            candidate = .init(canvas: candidate?.canvas, refresh: key)
          }
        }
      } else {
        guard canRecord else { return .needsTurn }

        picture = ArtworkRecorder.picture(of: view(), longestSide: longestSide)
      }
      return .ready(picture.map { (symbol, .picture($0.image, $0.size, candidate)) })
    }

    // Fit resolves one measurement per drawing key, even when several layers
    // place the same symbol. Record it and reserve its budget just once.
    var queued = known
    for drawing in drawings {
      for symbol in drawing.symbols where !drawing.isField(symbol.id) && !queued.contains(.generated(symbol.id)) {
        if Task.isCancelled { return [:] }
        if let graphic = symbol.resolvedVectorGraphic() {
          queued.insert(.generated(symbol.id))
          requests.append { .ready((.generated(symbol.id), .graphic(graphic))) }
        } else if symbol.isInstanceAware {
          for variant in drawing.variants where variant.symbol.id == symbol.id && queued.insert(variant.id).inserted {
            requests.append {
              picture(variant.id, key: symbol.artworkKey?(variant.context),
                      naturalSize: symbol.artworkNaturalSize?(variant.context)) {
                symbol.makeView(context: variant.context)
              }
            }
          }
        } else {
          queued.insert(.generated(symbol.id))
          requests.append {
            picture(.generated(symbol.id), key: symbol.artworkKey?(.init()),
                    naturalSize: symbol.artworkNaturalSize?(.init())) { symbol.makeView() }
          }
        }
      }
      for pin in drawing.pinnedSymbols where queued.insert(.pinned(pin.id)).inserted {
        requests.append {
          picture(.pinned(pin.id), key: pin.artworkKey?(), naturalSize: pin.artworkNaturalSize?()) { pin.makeView() }
        }
      }
    }

    // Only the SwiftUI recordings run on the main actor. Limit their time per visit,
    // including the cost of discovering whether a drawing is already cached.
    guard !requests.isEmpty else { return [:] }

    var index = 0
    let fresh = await measureBatches {
      canRecord = beforeRecording == nil
      var start = ContinuousClock.now
      var batch: [Source] = []
      while !Task.isCancelled, index < requests.count {
        switch requests[index]() {
        case .needsTurn:
          // Wait only on a miss. Revisit the same request after the suspension so we
          // recheck both the key and any measurement another preview just finished.
          await beforeRecording?()
          canRecord = true
          start = .now
          continue
        case let .ready(source):
          if let source { batch.append(source) }
        }
        index += 1
        if batch.count == 4 || start.duration(to: .now) >= .milliseconds(3) { break }
      }
      return (batch, index < requests.count)
    }
    guard !Task.isCancelled else { return [:] }

    for (symbol, shape) in fresh {
      shapes[symbol] = shape
      if let measurements, let key = keys[symbol] {
        measurements.store.entries.setObject(.init(shape), forKey: key as AnyObject, cost: shape.sampleBytes)
      }
    }
    return shapes
  }

  /// Drain completed measurements on a worker. Resuming the main actor to collect each
  /// result can cost a display interval per variant while an earlier print is animating.
  @concurrent
  private static func measureBatches(
    draw: @MainActor () async -> (batch: [Source], hasMore: Bool),
  ) async -> [SnapshotRenderSymbolKey: FitShape] {
    await withTaskGroup(of: Measurement.self) { group in
      var shapes: [SnapshotRenderSymbolKey: FitShape] = [:]
      var active = 0

      func collect() async {
        if let (symbol, shape) = await group.next() {
          active -= 1
          if let shape { shapes[symbol] = shape }
        }
      }

      while !Task.isCancelled {
        let (batch, hasMore) = await draw()
        for (symbol, artwork) in batch {
          if active == 4 { await collect() }
          if group.addTaskUnlessCancelled(operation: {
            guard !Task.isCancelled else { return (symbol, nil) }

            return switch artwork {
            case let .graphic(graphic): (symbol, FitShape(graphic))
            case let .picture(image, size, candidate): (symbol, FitShape(image, size: size, candidate: candidate))
            }
          }) {
            active += 1
          }
        }
        if !hasMore { break }
      }
      while active > 0 { await collect() }
      return shapes
    }
  }
}
