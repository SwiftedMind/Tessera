// By Dennis Müller

import os
import SwiftUI

/// Draws the tiles of a composition, below the artwork of every layer.
///
/// Tiles keep their outlines while shapes stay where they are. Where an effect moves shapes, tiles grow again around
/// their new places, and around the area that was cleared.
struct CompositionFitCanvasView: View {
  let composition: TesseraComposition
  let fit: SnapshotFit
  let rendersAsynchronously: Bool
  let geometry: LayerGeometry

  private struct Layer: Identifiable {
    let id: SnapshotFit.Layer
    let drawing: SnapshotLayerDrawing
    let composition: TesseraComposition
    let cache: TesseraComposition.GeometryCache
  }

  var body: some View {
    let layers = composition.snapshot.renderModel.fitLayers.map { layer, drawing, offset, _ in
      Layer(
        id: layer, drawing: drawing,
        composition: (layer == .base ? composition : composition.layer(layer, drawing, offset: offset))
          .resolvingArtwork(),
        cache: geometry[layer],
      )
    }
    let _ = layers.map(\.cache.signal.revision)
    let regrowth = geometry.regrowth

    Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: rendersAsynchronously) { context, _ in
      var copies: [FitRegrowth.Copy] = []
      for layer in layers {
        var sizes: [SnapshotRenderSymbolKey: CGSize] = [:]
        let keys = layer.drawing.entries.map(layer.drawing.key)
        for key in Set(keys) { sizes[key] = context.resolveSymbol(id: key)?.size }
        layer.composition.forEachCopy(
          sizes: keys.map { sizes[$0] }, cache: layer.cache, asynchronous: rendersAsynchronously,
        ) { copy in
          // Artwork that reroutes around an area has left its tile.
          guard copy.transition == nil, let tile = layer.composition.tiles[copy.index] else { return }

          copies.append(FitRegrowth.Copy(copy, tile: tile, key: keys[copy.index], in: layer.composition))
        }
      }

      if copies.contains(where: \.hasMoved) {
        let tiles = regrowth.tiles(
          around: copies, fit: fit, composition: composition,
          samples: FitField.standardSamples / (rendersAsynchronously ? 3 : 1),
        )
        for (copy, tile) in zip(copies, tiles) where copy.isVisible {
          var layer = context
          layer.opacity *= copy.tileFade
          layer.translateBy(x: copy.center.x, y: copy.center.y)
          tile.draw(in: &layer)
        }
      } else {
        for copy in copies where copy.isVisible {
          var layer = context
          layer.opacity *= copy.fade
          layer.translateBy(x: copy.center.x, y: copy.center.y)
          layer.scaleBy(x: composition.scale, y: composition.scale)
          copy.tile.draw(in: &layer)
        }
      }
    } symbols: {
      ForEach(layers) { layer in
        ForEach(layer.drawing.symbols.filter { !$0.isInstanceAware }) { symbol in
          symbol.makeView().tag(SnapshotRenderSymbolKey.generated(symbol.id))
        }
        ForEach(layer.drawing.variants) { variant in
          variant.symbol.makeView(context: variant.context).tag(variant.id)
        }
        ForEach(layer.drawing.pinnedSymbols) { pin in
          pin.makeView().tag(SnapshotRenderSymbolKey.pinned(pin.id))
        }
      }
    }
    .frame(width: composition.size.width, height: composition.size.height)
    .clipped()
  }
}

/// Grows tiles around shapes that moved, and keeps the result until they move again.
final class FitRegrowth: Sendable {
  /// A shape in the frame and the tile it has in the source snapshot.
  struct Copy {
    let tile: FitTile
    let key: SnapshotRenderSymbolKey
    let center: CGPoint
    let rotation: Angle
    let scaleX: CGFloat
    let scaleY: CGFloat
    let clip: CGRect?
    /// What an effect leaves of the shape's opacity.
    let fade: Double
    let hasMoved: Bool
    let isVisible: Bool
    /// Tiles that fill most of the space stay solid while their shape disappears, and hand their space over instead.
    let tileFade: Double
    let handicap: CGFloat

    init(
      _ copy: TesseraComposition.PlacedCopy, tile: FitTile, key: SnapshotRenderSymbolKey,
      in composition: TesseraComposition,
    ) {
      self.tile = tile
      self.key = key
      center = copy.center
      rotation = copy.rotation
      (scaleX, scaleY) = (copy.scaleX, copy.scaleY)
      fade = copy.adjustment.opacity
      isVisible = copy.isVisible
      let change = copy.adjustment
      hasMoved = change.translation != .zero || change.rotation != .zero || change.scale < 1
      let presence = max(0, min(1, change.scale * change.opacity / 0.6))
      if let fit = composition.snapshot.renderModel.fit, fit.interlocks {
        // With open space around tiles, the last of one dissolves. Without it, neighbors close over it.
        tileFade = fit.fit.amount < 1 ? min(1, presence / 0.5) : 1
        // Enough to give up the whole tile, so it closes exactly when the shape is gone.
        handicap = (1 - presence) * min(copy.radius * 2, fit.growth * composition.scale)
      } else {
        tileFade = fade
        handicap = 0
      }
      let model = composition.snapshot.renderModel
      clip = if case let .generated(placement, _) = model.baseDrawing.entries[copy.index],
                let rect = placement.clipRect {
        CGRect(
          x: composition.origin.x + (rect.minX + model.baseOffset.width) * composition.scale + copy.travel.width,
          y: composition.origin.y + (rect.minY + model.baseOffset.height) * composition.scale + copy.travel.height,
          width: rect.width * composition.scale, height: rect.height * composition.scale,
        )
      } else {
        nil
      }
    }
  }

  /// Everything the outlines depend on.
  private struct Key: Equatable {
    struct Place: Equatable {
      let key: SnapshotRenderSymbolKey
      let center: CGPoint
      let rotation: Angle
      let scale: CGSize
      let handicap: CGFloat
    }

    let snapshot: TesseraFingerprint
    let fit: PatternFit
    let room: TesseraComposition.Effect.RoomKey?
    let size: CGSize
    let samples: CGFloat
    let places: [Place]
  }

  private let latest = OSAllocatedUnfairLock<(key: Key, tiles: [FitTile])?>(uncheckedState: nil)

  func tiles(
    around copies: [Copy], fit: SnapshotFit, composition: TesseraComposition, samples: CGFloat,
  ) -> [FitTile] {
    let key = Key(
      snapshot: composition.snapshot.fingerprint, fit: fit.fit, room: composition.effect?.roomKey,
      size: composition.size, samples: samples,
      places: copies.map {
        .init(
          key: $0.key, center: $0.center, rotation: $0.rotation, scale: CGSize(width: $0.scaleX, height: $0.scaleY),
          handicap: $0.handicap,
        )
      },
    )
    if let latest = latest.withLockUnchecked({ $0 }), latest.key == key { return latest.tiles }

    var indices: [Int] = []
    var placements: [FitField.Placement] = []
    for (index, copy) in copies.enumerated() where copy.scaleX != 0 && copy.scaleY != 0 {
      guard let shape = fit.shapes[copy.key] else { continue }

      indices.append(index)
      placements.append(FitField.Placement(
        shape: shape, center: copy.center, rotation: copy.rotation.radians, scaleX: copy.scaleX, scaleY: copy.scaleY,
        clip: copy.clip, handicap: copy.handicap,
      ))
    }
    if let opening = composition.effect?.roomKey?.opening, let shape = FitShape(
      bounds: opening.bounds, distance: opening.distance,
    ) {
      placements.append(FitField.Placement(
        shape: shape, center: CGPoint(x: opening.bounds.midX, y: opening.bounds.midY), rotation: 0, scaleX: 1,
        scaleY: 1, weight: 40,
      ))
    }

    var panes = [CGPath?](repeating: nil, count: copies.count), leads = panes
    if let field = FitField(
      placements: placements, size: composition.size, wraps: false, margin: fit.fit.gap * composition.scale / 2,
      samples: samples,
    ) {
      let outlines = fit.outlines(
        in: field, size: composition.snapshot.size, scale: composition.scale, origin: composition.origin,
      )
      for (index, copy) in indices.enumerated() {
        panes[copy] = outlines.panes[index]
        leads[copy] = outlines.leads?[index]
      }
    }
    let tiles = copies.enumerated().map { index, copy in
      FitTile(
        pane: panes[index].map { Path($0) }, lead: leads[index].map { Path($0) }, ink: copy.tile.ink, leadInk: fit.lead,
        opacity: copy.tile.opacity,
      )
    }
    latest.withLockUnchecked { $0 = (key, tiles) }
    return tiles
  }
}
