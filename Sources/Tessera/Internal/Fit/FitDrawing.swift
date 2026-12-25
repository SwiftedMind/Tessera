// By Dennis Müller

import SwiftUI
import TesseraCore
import TesseraPlacementEngines

extension FitTile {
  /// Draws around the shape's center at the context's origin.
  func draw(in context: inout GraphicsContext) {
    context.opacity *= opacity
    for piece in pieces { context.fill(piece.path, with: VectorGraphic.shading(for: piece.fill)) }
  }
}

extension SnapshotFit {
  /// A tile and where its shape is, for every copy that can reach into `area`, or into one repeat.
  func placedTiles(
    in model: SnapshotRenderModel,
    size: CGSize,
    covering area: CGRect? = nil,
  ) -> [(tile: FitTile, entry: SnapshotRenderEntry, center: CGPoint)] {
    let canvas = area ?? CGRect(origin: .zero, size: size)
    let wraps = ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: model.edgeBehavior, covering: canvas)
    return model.fitLayers.flatMap { layer, drawing, offset, _ in
      let tiles = tiles[layer] ?? [:]
      return drawing.entries.enumerated().flatMap { index, entry in
        guard let tile = tiles[index] else { return [(tile: FitTile, entry: SnapshotRenderEntry, center: CGPoint)]() }

        let center = switch entry {
        case let .generated(placement, _):
          CGPoint(x: placement.position.x + offset.width, y: placement.position.y + offset.height)
        case let .pinned(pin, _): pin.resolvedPosition(in: size)
        }
        let bounds = tile.pieces.reduce(CGRect.null) { $0.union($1.path.boundingRect) }
        return wraps.map { CGPoint(x: center.x + $0.x, y: center.y + $0.y) }
          .filter { bounds.offsetBy(dx: $0.x, dy: $0.y).intersects(canvas) }
          .map { (tile, entry, $0) }
      }
    }
  }

  /// Every tile as vector artwork. Tiles stay still while shapes move inside them.
  @MainActor
  func copies(
    in model: SnapshotRenderModel,
    size: CGSize,
    covering area: CGRect,
    isBlended: Bool,
    motif: (VectorGraphic) -> Int,
  ) -> [VectorScene.Copy] {
    placedTiles(in: model, size: size, covering: area).map { tile, _, center in
      let bounds = tile.pieces.reduce(CGRect.null) { $0.union($1.path.boundingRect) }
      let graphic = VectorGraphic(
        size: CGSize(
          width: 2 * max(abs(bounds.minX), abs(bounds.maxX)), height: 2 * max(abs(bounds.minY), abs(bounds.maxY)),
        ),
        elements: tile.pieces.map { piece in
          .shape(path: .init(cgPath: piece.path.cgPath), fill: isBlended ? piece.fill : .solid(piece.color))
        },
      )
      return VectorScene.Copy(
        motif: motif(graphic), position: center, rotation: 0, scaleX: 1, scaleY: 1, opacity: min(1, tile.opacity),
      )
    }
  }
}

/// Draws the tiles of a whole snapshot.
struct SnapshotFitCanvasView: View {
  let fit: SnapshotFit
  let model: SnapshotRenderModel
  let size: CGSize
  var clipPath: Path?
  var rendersAsynchronously: Bool
  var symbolEmphasis: SnapshotSymbolEmphasis?

  var body: some View {
    Canvas(opaque: false, colorMode: .nonLinear, rendersAsynchronously: rendersAsynchronously) { context, _ in
      if let clipPath { context.clip(to: clipPath) }
      for (tile, entry, center) in fit.placedTiles(in: model, size: size) {
        var layer = context
        layer.translateBy(x: center.x, y: center.y)
        if let symbolEmphasis {
          let emphasis = switch entry {
          case let .generated(placement, _):
            symbolEmphasis.opacity(placedSymbolID: placement.symbolId, drawnSymbolID: placement.renderSymbolId)
          case let .pinned(pin, _): symbolEmphasis.opacity(placedSymbolID: pin.id, drawnSymbolID: pin.id)
          }
          layer.opacity *= emphasis
        }
        tile.draw(in: &layer)
      }
    }
    .frame(width: size.width, height: size.height)
    .clipped()
  }
}
