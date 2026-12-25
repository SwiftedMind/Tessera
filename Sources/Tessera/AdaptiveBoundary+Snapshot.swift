// By Dennis Müller

import SwiftUI
import TesseraCore
import TesseraPlacementEngines

public extension TesseraSnapshot {
  /// Reference spot in repeat coordinates, including the actual placement and layer transforms.
  var alignmentAnchor: CGPoint? {
    guard renderModel.edgeBehavior == .seamlessWrapping else { return nil }

    func anchor(_ drawing: SnapshotLayerDrawing, _ offset: CGSize) -> CGPoint? {
      guard drawing.hasConnectedArtwork else { return nil }

      for p in drawing.placements {
        guard case let .connected(point, _, _, _) = drawing.artwork[p.renderSymbolId] else { continue }

        return point.applying(CGAffineTransform(
          translationX: p.position.x + offset.width,
          y: p.position.y + offset.height,
        )
        .rotated(by: p.rotationRadians).scaledBy(x: p.scale * p.scaleX, y: p.scale * p.scaleY))
      }
      return nil
    }
    if let point = anchor(renderModel.baseDrawing, renderModel.baseOffset) { return point }
    for layer in renderModel.additionalLayers {
      if let point = anchor(layer.drawing, layer.offset) { return point }
    }
    return nil
  }

  var hasPatternLayers: Bool { !renderModel.additionalLayers.isEmpty }

  /// A lifted copy is identified by its base-layer placement. A layered
  /// composition needs a layer-qualified identifier before it can support lifting.
  var canLiftMotifs: Bool {
    !hasPatternLayers && renderModel.baseDrawing.artwork.values.contains {
      switch $0 {
      case .motif, .upright: true
      case .accent, .field, .connected: false
      }
    }
  }

  /// How many times its own size the largest copy is drawn. Pictures of symbols need this many pixels to stay sharp.
  var largestScale: CGFloat {
    renderModel.additionalLayers.reduce(renderModel.baseDrawing.largestScale) { max($0, $1.drawing.largestScale) }
  }

  var hasArtworkBorder: Bool {
    renderModel.baseDrawing.border != nil || renderModel.additionalLayers.contains { $0.drawing.border != nil }
  }

  /// Keep lettering and other directional subjects at the angle chosen in the editor.
  var uprightArtwork: Set<UUID> {
    renderModel.additionalLayers.reduce(into: renderModel.baseDrawing.upright) { $0.formUnion($1.drawing.upright) }
  }

  /// Only actually placed geometry counts. A menu choice may contain unused variants.
  var hasConnectedArtwork: Bool {
    renderModel.baseDrawing.hasConnectedArtwork ||
      renderModel.additionalLayers.contains { $0.drawing.hasConnectedArtwork }
  }

  /// A fixed field neither moves nor vetoes independent motifs or planners on other layers.
  var supportsMakeRoom: Bool {
    renderModel.baseDrawing.respondsToRoom ||
      renderModel.additionalLayers.contains { $0.drawing.respondsToRoom }
  }
}

extension TesseraComposition.Effect {
  /// Only the ordinary copies participate in the cached spacing solve. Keep the
  /// original key for this subset and never cache drawing closures or colors.
  func excluding(_ ids: Set<UUID>) -> Self {
    guard !ids.isEmpty else { return self }

    var filtered = Self(maximumDisplacement: maximumDisplacement) { copies in
      adjustments(copies.filter { $0.isPinned || !ids.contains($0.symbolID) })
    }
    filtered.roomKey = roomKey
    filtered.roomKey?.excluded = ids
    return filtered
  }
}

extension TesseraComposition {
  var protectedArea: TesseraBoundary? {
    guard let boundary, reservesBorder, let width = boundary.outline?.width else { return boundary }

    return TesseraBoundary(frameProgress: boundary.frameProgress) { boundary.distance($0) - width }
  }
}

extension SnapshotLayerDrawing {
  /// Perform the inexpensive topology pass only on visible copies. Adjacent copies
  /// sample the very same boundary in output points, even during direct manipulation.
  func transition(
    _ copy: TesseraOccurrence,
    origin: CGPoint,
    boundary: TesseraBoundary,
    styles: [SnapshotRenderSymbolKey: TesseraArtwork],
    pitch: CGFloat,
  ) -> TesseraTile.Drawing? {
    guard !copy.isPinned else { return nil }

    if case .accent = artwork[copy.symbolID], pitch > 0 {
      // Keep the entire footprint clear of the return bends and, for Frame, the extra rim.
      let reach = pitch * (0.85 + 1.05 * boundary.frameProgress) + hypot(copy.size.width, copy.size.height) / 2
      if boundary.distance(copy.center) < reach { return { _ in }}
      return nil
    }
    guard case let .connected(_, _, _, plan) = artwork[copy.symbolID] else { return nil }

    let extent = max(copy.size.width, copy.size.height)
    let distance = boundary.distance(copy.center)
    if distance > 3 * extent { return nil }
    if distance < -extent { return { _ in }}
    let tile = TesseraTile(copy, origin: origin, boundary: boundary)
    if let count = variantCounts[copy.symbolID], case let .generated(p, _) = entries[copy.id.placement] {
      let bucket = Self.variantBucket(for: p, variantCount: count)
      if case let .connected(_, _, _, resolved) = styles[.generatedVariant(copy.symbolID, bucket)] {
        return resolved(tile)
      }
    }
    return plan(tile)
  }
}
