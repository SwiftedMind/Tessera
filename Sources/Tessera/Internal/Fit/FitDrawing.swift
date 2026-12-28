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
  func forEachTile(
    in model: SnapshotRenderModel,
    size: CGSize,
    covering area: CGRect? = nil,
    _ visit: (FitTile, SnapshotRenderEntry, CGPoint) -> Void,
  ) {
    let canvas = area ?? CGRect(origin: .zero, size: size)
    let wraps = ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: model.edgeBehavior, covering: canvas)
    for (layer, drawing, offset, _) in model.fitLayers {
      let tiles = tiles[layer] ?? [:]
      for (index, entry) in drawing.entries.enumerated() {
        guard let tile = tiles[index] else { continue }

        let center = switch entry {
        case let .generated(placement, _):
          CGPoint(x: placement.position.x + offset.width, y: placement.position.y + offset.height)
        case let .pinned(pin, _): pin.resolvedPosition(in: size)
        }
        for wrap in wraps {
          let point = CGPoint(x: center.x + wrap.x, y: center.y + wrap.y)
          if tile.bounds.offsetBy(dx: point.x, dy: point.y).intersects(canvas) {
            visit(tile, entry, point)
          }
        }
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
    var copies = [VectorScene.Copy]()
    forEachTile(in: model, size: size, covering: area) { tile, _, center in
      let bounds = tile.bounds
      let graphic = VectorGraphic(
        size: CGSize(
          width: 2 * max(abs(bounds.minX), abs(bounds.maxX)), height: 2 * max(abs(bounds.minY), abs(bounds.maxY)),
        ),
        elements: tile.pieces.map { piece in
          .shape(path: .init(cgPath: piece.path.cgPath), fill: isBlended ? piece.fill : .solid(piece.color))
        },
      )
      copies.append(VectorScene.Copy(
        motif: motif(graphic), position: center, rotation: 0, scaleX: 1, scaleY: 1, opacity: min(1, tile.opacity),
      ))
    }
    return copies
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
      fit.forEachTile(in: model, size: size) { tile, entry, center in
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
