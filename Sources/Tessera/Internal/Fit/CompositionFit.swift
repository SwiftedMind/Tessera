// By Dennis Müller

import os
import SwiftUI
import TesseraCore
import TesseraPlacementEngines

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
      var room: TesseraComposition.Effect.RoomKey?
      for layer in layers {
        var sizes: [SnapshotRenderSymbolKey: CGSize] = [:]
        let keys = layer.drawing.entries.map(layer.drawing.key)
        for key in Set(keys) { sizes[key] = context.resolveSymbol(id: key)?.size }
        let solved = layer.composition.forEachCopy(
          sizes: keys.map { sizes[$0] }, cache: layer.cache, asynchronous: rendersAsynchronously,
        ) { copy in
          // Artwork that reroutes around an area has left its tile.
          guard copy.transition == nil, let tile = layer.composition.tiles[copy.index] else { return }

          copies.append(FitRegrowth.Copy(copy, tile: tile, key: keys[copy.index], in: layer.composition))
        }
        room = room ?? solved
      }

      if copies.contains(where: \.hasMoved) {
        let tiles = regrowth.tiles(
          around: copies, room: room, fit: fit, composition: composition,
          samples: samples(isDragging: room?.isDragging == true),
        )
        for (copy, tile) in zip(copies, tiles) where copy.isVisible {
          var layer = context
          layer.opacity *= copy.tileFade
          layer.translateBy(x: copy.center.x, y: copy.center.y)
          if let tile {
            tile.draw(in: &layer)
          } else {
            layer.scaleBy(x: composition.scale, y: composition.scale)
            copy.tile.draw(in: &layer)
          }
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

  /// Thin lines need several samples each, and a frame shows many repeats. A drag trades some of them for speed.
  private func samples(isDragging: Bool) -> CGFloat {
    guard rendersAsynchronously else { return 2_500_000 }

    return isDragging ? 240_000 : 600_000
  }
}

/// Grows tiles around shapes that moved, and keeps the result until they move again.
final class FitRegrowth: Sendable {
  /// A shape in the frame and the tile it has in the source snapshot.
  struct Copy {
    let tile: FitTile
    let key: SnapshotRenderSymbolKey
    let center: CGPoint
    /// Where it is without an effect.
    let home: CGPoint
    let rotation: Angle
    let scaleX: CGFloat
    let scaleY: CGFloat
    let clip: CGRect?
    /// What an effect leaves of the shape's opacity.
    let fade: Double
    let hasMoved: Bool
    let isVisible: Bool
    /// Whether it left the frame entirely, so neighbors take its space.
    let isGone: Bool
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
      home = CGPoint(x: center.x - change.translation.width, y: center.y - change.translation.height)
      isGone = change.scale <= 0 || change.opacity <= 0
      hasMoved = isGone || change.translation != .zero || change.rotation != .zero || change.scale < 1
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

  private let latest = OSAllocatedUnfairLock<(key: Key, tiles: [FitTile?])?>(uncheckedState: nil)

  /// New tiles for every copy that needs one. The others keep the tile they have, because nothing near them changed.
  func tiles(
    around copies: [Copy], room: TesseraComposition.Effect.RoomKey?, fit: SnapshotFit,
    composition: TesseraComposition, samples: CGFloat,
  ) -> [FitTile?] {
    let key = Key(
      snapshot: composition.snapshot.fingerprint, fit: fit.fit, room: room, size: composition.size, samples: samples,
      places: copies.map {
        .init(
          key: $0.key, center: $0.center, rotation: $0.rotation, scale: CGSize(width: $0.scaleX, height: $0.scaleY),
          handicap: $0.handicap,
        )
      },
    )
    if let latest = latest.withLockUnchecked({ $0 }), latest.key == key { return latest.tiles }

    let opening = room?.opening, scale = composition.scale
    let frame = CGRect(origin: .zero, size: composition.size)
    let farthest = copies.reduce(0) { max($0, $1.tile.radius) } * scale
    // A tile can only change where a shape was, where it went, and where the opening is. Links depend on neighbors of
    // neighbors too, and are quick to find again.
    let gap = fit.fit.gap * scale
    let margin = gap * 1.5 + 4 * (composition.size.width * composition.size.height / samples).squareRoot()
    var changed = FitArea(frame), area = changed
    for bounds in opening?.bounds ?? [] {
      changed.insert(bounds)
      area.insert(bounds)
    }
    for copy in copies where copy.hasMoved || copy.handicap > 0 {
      let radius = copy.tile.radius * scale
      changed.insert(around: copy.home, radius: radius)
      area.insert(around: copy.home, radius: radius + margin)
      if !copy.isGone {
        let radius = farthest + (fit.shapes[copy.key]?.radius ?? 0) * max(abs(copy.scaleX), abs(copy.scaleY))
        changed.insert(around: copy.center, radius: radius)
        area.insert(around: copy.center, radius: radius + margin)
      }
    }
    var indices: [Int] = [], isChosen: [Bool] = []
    var placements: [FitField.Placement] = []
    for (index, copy) in copies.enumerated() where !copy.isGone && copy.scaleX != 0 && copy.scaleY != 0 {
      guard let shape = fit.shapes[copy.key] else { continue }

      let radius = copy.tile.radius * scale
      let changes = fit.fit.look == .connect || copy.hasMoved || copy.handicap > 0 || changed.touches(
        around: copy.center,
        radius: radius,
      )
      if changes { area.insert(around: copy.center, radius: radius + margin) }
      indices.append(index)
      isChosen.append(changes)
      placements.append(FitField.Placement(
        shape: shape, center: copy.center, rotation: copy.rotation.radians, scaleX: copy.scaleX, scaleY: copy.scaleY,
        clip: copy.clip, handicap: copy.handicap,
        // A shape that moved is no longer like its copies.
        set: copy.hasMoved || copy.handicap > 0 ? nil : copy.tile.set,
      ))
    }

    var tiles = [FitTile?](repeating: nil, count: copies.count)
    let field = FitField(
      placements: placements, size: composition.size, wraps: false, margin: gap / 2, samples: samples,
      opening: opening, in: fit.fit.look == .connect ? nil : area,
    )
    let pieces = field.map {
      fit.pieces(
        in: $0, inks: indices.map { copies[$0].tile.ink }, of: isChosen, size: composition.snapshot.tileSize,
        scale: scale,
        origin: composition.origin,
      )
    }
    for (place, index) in indices.enumerated() where isChosen[place] {
      let tile = copies[index].tile
      tiles[index] = FitTile(pieces: pieces?[place] ?? [], ink: tile.ink, opacity: tile.opacity)
    }
    let result = tiles
    latest.withLockUnchecked { $0 = (key, result) }
    return result
  }
}

/// A part of a frame, in coarse cells.
struct FitArea {
  private static let side = 48
  private let frame: CGRect
  private var cells = [Bool](repeating: false, count: side * side)

  init(_ frame: CGRect) { self.frame = frame }

  /// The cells a rectangle covers, counting everything past the frame's edge as part of the outermost cells.
  private func range(_ rect: CGRect) -> (columns: ClosedRange<Int>, rows: ClosedRange<Int>) {
    func cells(_ first: CGFloat, _ last: CGFloat, _ start: CGFloat, _ length: CGFloat) -> ClosedRange<Int> {
      func cell(_ value: CGFloat) -> Int {
        Int(max(0, min(CGFloat(Self.side - 1), (value - start) / length * CGFloat(Self.side))))
      }
      return cell(first)...max(cell(first), cell(last))
    }
    return (
      cells(rect.minX, rect.maxX, frame.minX, frame.width), cells(rect.minY, rect.maxY, frame.minY, frame.height),
    )
  }

  mutating func insert(_ rect: CGRect) {
    let (columns, rows) = range(rect)
    for row in rows {
      for column in columns { cells[row * Self.side + column] = true }
    }
  }

  func touches(_ rect: CGRect) -> Bool {
    let (columns, rows) = range(rect)
    return rows.contains { row in columns.contains { cells[row * Self.side + $0] } }
  }

  mutating func insert(around center: CGPoint, radius: CGFloat) { insert(Self.square(center, radius)) }
  func touches(around center: CGPoint, radius: CGFloat) -> Bool { touches(Self.square(center, radius)) }

  private static func square(_ center: CGPoint, _ radius: CGFloat) -> CGRect {
    CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)
  }
}
