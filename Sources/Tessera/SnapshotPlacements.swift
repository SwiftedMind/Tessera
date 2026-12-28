// By Dennis Müller

import SwiftUI
import TesseraCore
import TesseraPlacementEngines

public extension TesseraSnapshot {
  /// One generated base placement, before edits and before the pattern's shared offset.
  struct BasePlacement: Sendable {
    public let symbolID: UUID
    public let originalSymbolID: UUID
    public let copyID: UUID?
    public let placedSymbolID: UUID
    public let center: CGPoint
    public let displayedCenter: CGPoint
    public let radius: CGFloat
    /// Generated orientation in radians and uniform scale, before manual edits.
    public let angle: Double
    public let scale: CGFloat
    /// Area of the scaled collider. Multiple parts may overlap.
    public let area: CGFloat
    /// Which copy of its motif this is, or `nil` in a layout without symmetry. A duplicate keeps its donor's value.
    public let symmetryCopy: SymmetryCopy?
    public let isEditable: Bool
  }

  struct PlacementEdit: Sendable {
    public var center: CGPoint
    public var rotation: Angle
    public var scale: CGFloat = 1
    public var tint: Color.Resolved?
    public init(center: CGPoint, rotation: Angle = .zero, tint: Color.Resolved? = nil) {
      self.center = center
      self.rotation = rotation
      self.tint = tint
    }
  }

  /// Builds the symbol views for each layer, including resolved variants, pins and mosaic clipping masks.
  /// A client can use them to prepare costly artwork before the first frame.
  @MainActor
  var symbolViews: [@MainActor () -> AnyView] {
    var views: [@MainActor () -> AnyView] = []
    func append(_ drawing: SnapshotLayerDrawing) {
      // Fit and live pictures can use more variants than the canvas shows in its first frame.
      for symbol in drawing.symbols where !symbol.isInstanceAware {
        views.append { AnyView(symbol.makeView()) }
      }
      for variant in drawing.variants {
        views.append { AnyView(variant.symbol.makeView(context: variant.context)) }
      }
      for pin in drawing.pinnedSymbols {
        views.append { AnyView(pin.makeView()) }
      }
    }

    append(renderModel.baseDrawing)
    for layer in renderModel.additionalLayers { append(layer.drawing) }
    for mosaic in renderModel.mosaics {
      append(mosaic.drawing)
      if mosaic.rendering.clipsToMask {
        let mask = mosaic.maskDefinition.symbol
        views.append { AnyView(mask.makeView()) }
      }
    }
    if let pins = renderModel.pinOverlay { append(pins) }
    return views
  }

  var baseOffset: CGSize { renderModel.baseOffset }
  var wrapsPlacements: Bool { renderModel.edgeBehavior == .seamlessWrapping }

  /// Indexed by a base hit's placementIndex. Never reuse indices across snapshots.
  var originalBasePlacements: [BasePlacement] {
    originalPlacements(inLayer: nil)
  }

  /// Returns editable placement metadata for the base layer (`layerID == nil`) or any additional pattern layer.
  func originalPlacements(inLayer layerID: UUID?) -> [BasePlacement] {
    let source: SnapshotLayerDrawing
    let displayed: SnapshotLayerDrawing
    if let layerID {
      guard let layer = renderModel.additionalLayers.first(where: { $0.id == layerID }) else { return [] }

      source = layer.drawing
      displayed = layer.drawing
    } else {
      source = renderModel.originalBaseDrawing ?? renderModel.baseDrawing
      displayed = renderModel.baseDrawing
    }
    let geometry = source.sourceSymbols.renderableLeafLookupByID.mapValues { symbol in
      let shape = symbol.collisionShape
      return (radius: shape.boundingRadius(), area: shape.footprintArea)
    }
    return source.placements.enumerated().map { index, placement in
      let scale = abs(placement.scale) * max(abs(placement.scaleX), abs(placement.scaleY))
      let shape = geometry[placement.renderSymbolId]
      let radius = (shape?.radius ?? 0) * scale
      let area = (shape?.area ?? 0) * placement.scale * placement.scale * abs(placement.scaleX * placement.scaleY)
      let dispPos = displayed.placements.indices.contains(index) ? displayed.placements[index].position : placement
        .position
      return BasePlacement(symbolID: placement.renderSymbolId,
                           originalSymbolID: layerID == nil ? (renderModel.baseStructure
                             .flatMap {
                               $0.generated.placements.indices.contains(index) ? $0.generated.placements[index]
                                 .renderSymbolId : nil
                             } ?? placement.renderSymbolId) : placement.renderSymbolId,
                           copyID: layerID == nil ? renderModel.baseStructure?.copies[index] : nil,
                           placedSymbolID: placement.symbolId,
                           center: placement.position,
                           displayedCenter: dispPos, radius: radius,
                           angle: placement.rotationRadians, scale: placement.scale, area: area,
                           symmetryCopy: placement.symmetryCopy,
                           isEditable: placement.clipRect == nil && placement.opacity > 0 && radius > 0)
    }
  }

  /// Edits placements in any layer (`layerID == nil` edits the base layer).
  func editingPlacements(_ edits: [Int: PlacementEdit], inLayer layerID: UUID?) -> Self {
    guard let layerID else { return editingBasePlacements(edits) }
    guard let layerIndex = renderModel.additionalLayers.firstIndex(where: { $0.id == layerID }) else { return self }

    var copy = self
    var drawing = copy.renderModel.additionalLayers[layerIndex].drawing
    for (index, edit) in edits where drawing.placements.indices.contains(index) {
      guard edit.center.x.isFinite, edit.center.y.isFinite, edit.rotation.radians.isFinite,
            drawing.placements[index].clipRect == nil else { continue }

      drawing.placements[index].position = wrapsPlacements
        ? ShapePlacementWrapping.wrappedPosition(edit.center, in: size) : edit.center
      drawing.placements[index].rotationRadians += edit.rotation.radians
      if edit.scale.isFinite, edit.scale > 0 { drawing.placements[index].scale *= edit.scale }
      drawing.placements[index].tint = edit.tint
    }
    if !edits.isEmpty {
      for i in drawing.entries.indices {
        guard case let .generated(_, index) = drawing.entries[i], edits[index] != nil else { continue }

        drawing.entries[i] = .generated(drawing.placements[index], placementSequence: index)
      }
    }
    copy.renderModel.additionalLayers[layerIndex].drawing = drawing
    if !edits.isEmpty { copy.updateFit() }
    return copy
  }

  /// Instantly recolors all `VectorGraphic`-backed symbols across all layers without re-running placement.
  func recoloring(palette: [VectorGraphic.InkRole: VectorGraphic.RGBA]) -> Self {
    guard !palette.isEmpty else { return self }

    func recolorSymbols(_ symbols: [Symbol]) -> [Symbol] {
      symbols.map { symbol in
        var updated = symbol
        if let graphic = symbol.staticVectorGraphic {
          updated.staticVectorGraphic = graphic.recolored(using: palette)
        }
        if let builder = symbol.vectorBuilder {
          updated.vectorBuilder = { ctx in builder(ctx).recolored(using: palette) }
        }
        if !symbol.choices.isEmpty {
          updated.choices = recolorSymbols(symbol.choices)
        }
        return updated
      }
    }
    func recolorDrawing(_ drawing: SnapshotLayerDrawing) -> SnapshotLayerDrawing {
      SnapshotLayerDrawing(
        symbols: recolorSymbols(drawing.sourceSymbols),
        placements: drawing.placements,
        pins: drawing.pinnedSymbols,
        copiesPerSet: drawing.copiesPerSet,
      )
    }
    var copy = self
    copy.renderModel.baseDrawing = recolorDrawing(copy.renderModel.baseDrawing)
    if let orig = copy.renderModel.originalBaseDrawing {
      copy.renderModel.originalBaseDrawing = recolorDrawing(orig)
    }
    for index in copy.renderModel.additionalLayers.indices {
      copy.renderModel.additionalLayers[index]
        .drawing = recolorDrawing(copy.renderModel.additionalLayers[index].drawing)
    }
    if var fit = copy.renderModel.fit {
      for symbol in copy.renderModel.fitLayers.flatMap(\.drawing.symbols) {
        if let graphic = symbol.resolvedVectorGraphic() { fit.shapes[.generated(symbol.id)] = FitShape(graphic) }
      }
      copy.renderModel.fit = fit
      copy.updateFit()
    }
    return copy
  }

  /// Reset the base to its generated placements and replay a whole edit, growing
  /// Fit once around the result. Return the supplied snapshot with placement
  /// changes applied. Intermediate layouts have no Fit tiles.
  func replayingBasePlacements(_ edit: (Self) -> Self) -> Self {
    var base = self
    base.renderModel.fit = nil
    var adjusted = edit(base.generatedBase)
    adjusted.renderModel.fit = renderModel.fit
    adjusted.updateFit()
    return adjusted
  }

  /// Discard transforms, substitutions and copies before replaying a document.
  var generatedBase: Self {
    var copy = self
    copy.renderModel.baseDrawing = renderModel.baseStructure?.generated ?? renderModel
      .originalBaseDrawing ?? renderModel.baseDrawing
    let isUnchanged = renderModel.originalBaseDrawing == nil && renderModel.baseStructure == nil
    copy.renderModel.originalBaseDrawing = nil
    copy.renderModel.baseStructure = nil
    if !isUnchanged { copy.updateFit() }
    return copy
  }

  /// Make a new immutable set of sites once per structural edit. Replacements
  /// inherit the slot's reach, so substituting a large leaf for a dot is safe.
  /// Indices refer to the unmodified planner output.
  func arrangingBasePlacements(replacing: [Int: UUID],
                               duplicating: [(source: Int, id: UUID, center: CGPoint)]) -> Self {
    var result = generatedBase
    let generated = result.renderModel.baseDrawing
    let leaves = generated.sourceSymbols.renderableLeafLookupByID
    var placements = generated.placements
    func replace(_ i: Int, with id: UUID) {
      guard placements.indices.contains(i), placements[i].clipRect == nil,
            let old = leaves[placements[i].renderSymbolId], let new = leaves[id] else { return }

      let radius = new.collisionShape.boundingRadius()
      let previous = old.collisionShape.boundingRadius()
      guard radius.isFinite, previous.isFinite, radius > 0, previous > 0 else { return }

      placements[i].scale *= previous / radius
      placements[i].renderSymbolId = id
      placements[i].allowsMirroring = new.allowsMirroring
    }
    var ids: [Int: UUID] = [:]
    for item in duplicating where generated.placements.indices.contains(item.source) {
      var donor = generated.placements[item.source]
      guard donor.clipRect == nil, item.center.x.isFinite, item.center.y.isFinite else { continue }

      donor.position = item.center
      ids[placements.count] = item.id
      placements.append(donor)
    }
    for (index, id) in replacing { replace(index, with: id) }
    result.renderModel.baseStructure = (generated, ids)
    result.renderModel.baseDrawing = SnapshotLayerDrawing(
      symbols: generated.sourceSymbols,
      placements: placements,
      pins: generated.pinnedSymbols,
      copiesPerSet: generated.copiesPerSet,
    )
    result.updateFit()
    return result
  }

  /// Replace all edits relative to the generated layout. Keep the planner fingerprint,
  /// ordering, instance variants and hit geometry together, including on wrapped copies.
  func editingBasePlacements(_ edits: [Int: PlacementEdit]) -> Self {
    var copy = self
    var drawing = renderModel.originalBaseDrawing ?? renderModel.baseDrawing
    copy.renderModel.originalBaseDrawing = edits.isEmpty ? nil : drawing
    for (index, edit) in edits where drawing.placements.indices.contains(index) {
      guard edit.center.x.isFinite, edit.center.y.isFinite, edit.rotation.radians.isFinite,
            drawing.placements[index].clipRect == nil else { continue }

      drawing.placements[index].position = wrapsPlacements
        ? ShapePlacementWrapping.wrappedPosition(edit.center, in: size) : edit.center
      drawing.placements[index].rotationRadians += edit.rotation.radians
      if edit.scale.isFinite, edit.scale > 0 { drawing.placements[index].scale *= edit.scale }
      drawing.placements[index].tint = edit.tint
    }
    if !edits.isEmpty {
      for i in drawing.entries.indices {
        guard case let .generated(_, index) = drawing.entries[i], edits[index] != nil else { continue }

        drawing.entries[i] = .generated(drawing.placements[index], placementSequence: index)
      }
    }
    copy.renderModel.baseDrawing = drawing
    if !edits.isEmpty || renderModel.originalBaseDrawing != nil { copy.updateFit() }
    return copy
  }
}

extension VectorGraphic.RGBA {
  /// This color drawn through `GraphicsContext.applyPlacementTint`.
  func tinted(_ tint: Color.Resolved) -> Self {
    Self(
      red: min(1, red * 0.28 + Double(tint.red) * 0.72), green: min(1, green * 0.28 + Double(tint.green) * 0.72),
      blue: min(1, blue * 0.28 + Double(tint.blue) * 0.72), alpha: alpha,
    )
  }
}

extension GraphicsContext {
  /// Preserve some of the original shading and secondary detail in multicolor symbols.
  mutating func applyPlacementTint(_ tint: Color.Resolved) {
    var matrix = ColorMatrix()
    matrix.r1 = 0.28
    matrix.g2 = 0.28
    matrix.b3 = 0.28
    matrix.r4 = tint.red * 0.72
    matrix.g4 = tint.green * 0.72
    matrix.b4 = tint.blue * 0.72
    addFilter(.colorMatrix(matrix))
  }
}
