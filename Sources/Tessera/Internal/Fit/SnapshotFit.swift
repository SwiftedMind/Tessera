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
    radius = pieces.reduce(0) { radius, piece in
      let box = piece.path.boundingRect
      return max(radius, hypot(max(abs(box.minX), abs(box.maxX)), max(abs(box.minY), abs(box.maxY))))
    }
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
  func applyingFit(_ fit: PatternFit?) async throws -> Self {
    var copy = self
    copy.renderModel.fit = nil
    guard let fit, fit.amount > 0 else { return copy }

    let shapes = await FitShapes.measure(renderModel.fitLayers.map(\.drawing))
    try Task.checkCancellation()
    copy.renderModel.fit = SnapshotFit(fit: fit, shapes: shapes)
    copy.updateFit()
    return copy
  }

  /// Grows the tiles again after shapes moved, turned or changed size, or around the same shapes for another fit.
  mutating func updateFit(isRefitting: Bool = false) {
    guard var fit = renderModel.fit else { return }

    fit.grow(around: renderModel, size: size, tileSize: tileSize, keepsField: isRefitting)
    renderModel.fit = fit
  }

  /// Grows the first tile's Fit around the shapes of all others, with the same colors and reach.
  mutating func spreadFit() async {
    guard var fit = renderModel.fit else { return }

    let added = await FitShapes.measure(renderModel.fitLayers.map(\.drawing), except: Set(fit.shapes.keys))
    fit.shapes.merge(added) { known, _ in known }
    fit.holdStyle()
    renderModel.fit = fit
    updateFit()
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
    let known = keepsField ? field.flatMap { $0.wraps || $0.margin >= fit.gap / 2 ? $0 : nil } : nil
    let current = known ?? FitField(
      placements: placements, size: size, wraps: model.edgeBehavior == .seamlessWrapping, margin: fit.gap / 2,
      samples: min(
        FitField.standardSamples * size.width * size.height / max(1, tileSize.width * tileSize.height),
        FitField.standardSamples * 12,
      ) * Self.detail,
    )
    field = keepsField ? current : nil
    guard let field = current else { return }

    growth = atRest?.growth ?? field.growth(filling: fit.amount)
    linksHang = model.fitLayers.allSatisfy { $0.drawing.copiesPerSet == 1 }
    if let atRest {
      dots = atRest.dots
    } else if fit.look == .dots {
      // Dots start in the most open spots and close in on the shapes from there.
      let start = field.growth(filling: max(0, 0.55 - fit.amount))
      let end = field.growth(filling: 0.98 - 0.36 * fit.amount)
      dots = FitField.Dots(spacing: fit.gap, start: start, end: end)
    }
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
    let pieces = pieces(in: field, inks: tileInks, size: tileSize)
    for (index, source) in sources.enumerated() {
      tiles[source.layer, default: [:]][source.entry] = FitTile(
        pieces: pieces[index], ink: tileInks[index], opacity: source.opacity, set: placements[index].set,
      )
    }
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
    return inks.indices.map { index in
      [
        outlines.leads?[index].flatMap { path in lead.map { FitTile.Piece(path: Path(path), color: $0) } },
        outlines.panes[index].map { FitTile.Piece(path: Path($0), color: inks[index]) },
      ].compactMap(\.self)
    }
  }

  /// Links between shapes of one color are a single piece. Others run from one color into the next.
  private func links(in field: FitField, inks: [VectorGraphic.RGBA], scale: CGFloat) -> [[FitTile.Piece]] {
    let halves = FitLinks(field, amount: fit.amount).halves(.init(
      link: fit.link, amount: fit.amount, width: max(0.5 * scale, fit.gap * scale), bend: fit.bend,
      softness: fit.softness, hangs: linksHang,
    ))
    let plain = inks.map { _ in CGMutablePath() }
    var pieces = inks.map { _ in [FitTile.Piece]() }
    for half in halves {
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

private enum FitShapes {
  /// What a shape is measured from. Only views have to be drawn on the main thread.
  private enum Artwork: @unchecked Sendable {
    case graphic(VectorGraphic)
    case picture(CGImage, CGSize)
  }

  @concurrent
  static func measure(
    _ drawings: [SnapshotLayerDrawing], except known: Set<SnapshotRenderSymbolKey> = [],
  ) async -> [SnapshotRenderSymbolKey: FitShape] {
    let artwork = await artwork(of: drawings, except: known)
    return await withTaskGroup(of: (SnapshotRenderSymbolKey, FitShape?).self) { group in
      for (key, artwork) in artwork {
        group.addTask {
          switch artwork {
          case let .graphic(graphic): (key, FitShape(graphic))
          case let .picture(image, size): (key, FitShape(image, size: size))
          }
        }
      }
      return await group.reduce(into: [:]) { $0[$1.0] = $1.1 }
    }
  }

  @MainActor
  private static func artwork(
    of drawings: [SnapshotLayerDrawing], except known: Set<SnapshotRenderSymbolKey>,
  ) async -> [SnapshotRenderSymbolKey: Artwork] {
    let clock = ContinuousClock()
    var lastBreak = clock.now

    func picture(_ view: some View) async -> Artwork? {
      if clock.now - lastBreak > .milliseconds(3) {
        try? await Task.sleep(for: .milliseconds(2))
        lastBreak = clock.now
      }
      guard !Task.isCancelled else { return nil }

      return ArtworkRecorder.picture(of: view, longestSide: FitShape.resolution * 1.3)
        .map { .picture($0.image, $0.size) }
    }
    var artwork: [SnapshotRenderSymbolKey: Artwork] = [:]
    for drawing in drawings {
      for symbol in drawing.symbols where !drawing.isField(symbol.id) && !known.contains(.generated(symbol.id)) {
        if Task.isCancelled { return [:] }
        if let graphic = symbol.resolvedVectorGraphic() {
          artwork[.generated(symbol.id)] = .graphic(graphic)
        } else if symbol.isInstanceAware {
          for variant in drawing.variants where variant.symbol.id == symbol.id && !known.contains(variant.id) {
            if Task.isCancelled { return [:] }
            artwork[variant.id] = await picture(symbol.makeView(context: variant.context))
          }
        } else {
          artwork[.generated(symbol.id)] = await picture(symbol.makeView())
        }
      }
      for pin in drawing.pinnedSymbols where !known.contains(.pinned(pin.id)) {
        if Task.isCancelled { return [:] }
        artwork[.pinned(pin.id)] = await picture(pin.makeView())
      }
    }
    return artwork
  }
}
