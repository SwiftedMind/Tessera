// By Dennis Müller

import SwiftUI

/// One whole copy of a resolved symbol, before the output is cropped.
/// Coordinates and distances are in output points, independent of raster scale.
public struct TesseraOccurrence: Identifiable, Sendable {
  /// Stable within the source snapshot, including when the origin moves by a whole period.
  public struct ID: Hashable, Codable, Sendable {
    /// Back-to-front draw index in the source tile, including pins.
    public let placement: Int
    public let column: Int
    public let row: Int
  }

  public let id: ID
  public let symbolID: UUID
  /// Original position in tile points before framing or effects, including the layer offset.
  public let tilePosition: CGPoint
  public let isMirroredX: Bool
  public let isMirroredY: Bool
  public let opacity: Double
  public let center: CGPoint
  /// Measured view size after source and framing scale, before rotation.
  public let size: CGSize
  public let rotation: Angle
  /// Pinned symbols participate in spacing but ignore adjustments.
  public let isPinned: Bool
  /// Optional layer identifier (`nil` for the base layer) enabling multi-layer lifting & editing.
  public let layerID: UUID?
  /// Optional directional convex-hull footprint for tight SDF Make Room clearance.
  public let footprint: MotifFootprint?
  /// What a symbol that changes across placements was drawn with here, or `nil` when every copy looks the same.
  public let variant: SymbolPlacementContext?
  /// Fraction of a complete repeat occupied by axis-aligned symbol bounds, including overlaps.
  let alignedCoverage: CGFloat

  /// A transform about the motif's center, followed by translation in output space.
  public struct Adjustment: Sendable {
    public var translation: CGSize
    public var rotation: Angle
    /// Uniform multiplier in 0...1. Zero hides this copy.
    public var scale: CGFloat

    /// Multiplies the source opacity. Fade a copy without breaking a continuous grid.
    public var opacity: Double

    public init(translation: CGSize = .zero, rotation: Angle = .zero, scale: CGFloat = 1, opacity: Double = 1) {
      self.translation = translation
      self.rotation = rotation
      self.scale = scale
      self.opacity = opacity
    }
  }
}

/// A finite crop of a single or repeating snapshot. The source tile and its hit testing remain unchanged.
public struct TesseraComposition: Sendable {
  public enum Error: Swift.Error {
    case unsupportedSnapshot
    case invalidGeometry
    /// The frame would enumerate more than one million placements before accounting for symbol bleed.
    case excessiveRepetition
  }

  /// A deterministic batch adjustment, evaluated after SwiftUI resolves the actual symbol sizes.
  public struct Effect: Sendable {
    // Only built-in effects have a value identity. Custom closures always run synchronously.
    var roomKey: RoomKey?
    public let maximumDisplacement: CGFloat
    /// Evaluate this effect within a custom batch, for example after excluding lifted copies.
    public let adjustments: @Sendable ([TesseraOccurrence]) -> [TesseraOccurrence.ID: TesseraOccurrence.Adjustment]

    /// Include enough overscan for any copy that could enter the frame. Omitted IDs stay unchanged.
    /// The closure may run more than once. Capture immutable values for repeatable preview and export.
    public init(
      maximumDisplacement: CGFloat,
      adjustments: @escaping @Sendable ([TesseraOccurrence]) -> [TesseraOccurrence.ID: TesseraOccurrence.Adjustment],
    ) {
      self.maximumDisplacement = maximumDisplacement
      self.adjustments = adjustments
    }
  }

  public let snapshot: TesseraSnapshot
  public let size: CGSize
  public let scale: CGFloat
  /// Position of tile (0, 0) in output points. Keep this unwrapped while dragging.
  public let origin: CGPoint
  public private(set) var effect: Effect?
  /// Additional layers use their own occurrence namespace. A base-only hit map must never be
  /// updated by a sibling's effect.
  public var additionalLayerEffect: Effect?
  public var boundary: TesseraBoundary?
  let reservesBorder: Bool
  let pitch: CGFloat
  var drawsBorder = false
  var variants: [SnapshotRenderSymbolKey: TesseraArtwork] = [:]
  /// This layer's tiles, by back-to-front position.
  private(set) var tiles: [Int: FitTile] = [:]

  @MainActor func resolvingArtwork() -> Self {
    let drawing = snapshot.renderModel.baseDrawing
    guard boundary != nil, let adaptations = drawing.adaptations else { return self }

    var result = self
    result.variants = adaptations.resolve(drawing.variants)
    return result
  }

  public var includesPatternLayers: Bool { !snapshot.renderModel.additionalLayers.isEmpty }
  /// Keep whole copies by their final center in output points, including pinned copies.
  /// This runs after spacing, so changing the boundary never rearranges the pattern.
  public var includesCenter: (@Sendable (CGPoint) -> Bool)?

  /// Additional rectangular layers are opt-in. Unsupported masks and clips fail before drawing.
  public init(
    snapshot: TesseraSnapshot,
    size: CGSize,
    scale: CGFloat = 1,
    origin: CGPoint = .zero,
    effect: Effect? = nil,
    includePatternLayers: Bool = false,
  ) throws {
    let model = snapshot.renderModel
    guard includePatternLayers || model.additionalLayers.isEmpty else {
      throw Error.unsupportedSnapshot
    }

    let displacement = effect?.maximumDisplacement ?? 0
    let period = CGSize(width: snapshot.size.width * scale, height: snapshot.size.height * scale)
    guard [size.width, size.height, period.width, period.height, scale].allSatisfy({ $0.isFinite && $0 > 0 }),
          origin.x.isFinite, origin.y.isFinite, displacement.isFinite, displacement >= 0 else {
      throw Error.invalidGeometry
    }

    // Reject pathological zoom levels before allocating a batch on the drawing thread.
    let columns = ceil((size.width + 2 * displacement) / period.width)
    let rows = ceil((size.height + 2 * displacement) / period.height)
    let placements = model.additionalLayers.reduce(model.baseDrawing.entries.count) { $0 + $1.drawing.entries.count }
    if case .seamlessWrapping = model.edgeBehavior, columns * rows * CGFloat(placements) > 1_000_000 {
      throw Error.excessiveRepetition
    }

    self.snapshot = snapshot
    let basePitch = model.baseDrawing.pitch
    let layerPitch = model.additionalLayers.first { $0.drawing.pitch > 0 }?.drawing.pitch
    pitch = (basePitch > 0 ? basePitch : layerPitch ?? 0) * scale
    reservesBorder = snapshot.hasArtworkBorder
    drawsBorder = snapshot.renderModel.baseDrawing.border != nil
    self.size = size
    self.scale = scale
    self.origin = origin
    self.effect = effect
    additionalLayerEffect = effect
    tiles = model.fit?.tiles[.base] ?? [:]
  }
}

/// Displays the exact logical output frame used by composition export.
/// Fit the resulting view to the preview after layout to keep content coordinates unchanged.
public struct TesseraCompositionView: View {
  @State private var geometry = LayerGeometry()
  public let composition: TesseraComposition
  public let rendersAsynchronously: Bool

  public init(_ composition: TesseraComposition, rendersAsynchronously: Bool = false) {
    self.composition = composition
    self.rendersAsynchronously = rendersAsynchronously
  }

  public var body: some View {
    let model = composition.snapshot.renderModel
    let borderLayer = composition.boundary?.outline != nil && !composition.drawsBorder ?
      model.additionalLayers.first(where: { $0.drawing.border != nil })?.id : nil
    CompositionLayer(composition: composition, rendersAsynchronously: rendersAsynchronously, geometry: geometry[.base])
      .blendMode(model.baseBlendMode.swiftUIBlendMode)
      .background {
        if let fit = model.fit {
          CompositionFitCanvasView(
            composition: composition, fit: fit, rendersAsynchronously: rendersAsynchronously, geometry: geometry,
          )
        }
      }
      .overlay {
        if composition.includesPatternLayers {
          ZStack {
            ForEach(model.additionalLayers) { layer in
              CompositionLayer(
                composition: composition
                  .layer(
                    .additional(layer.id),
                    layer.drawing,
                    offset: layer.offset,
                    drawsBorder: layer.id == borderLayer,
                  ),
                rendersAsynchronously: rendersAsynchronously,
                geometry: geometry[.additional(layer.id)],
                clipMaskPath: layer.clipMaskPath,
              )
              .opacity(layer.opacity)
              .blendMode(layer.blendMode.swiftUIBlendMode)
              .zIndex(layer.zIndex)
            }
          }
        }
      }
      .overlay {
        if !model.mosaics.isEmpty {
          ZStack {
            ForEach(model.mosaics) { mosaic in
              CompositionLayer(
                composition: composition.layer(.mosaic(mosaic.id), mosaic.drawing, offset: mosaic.offset),
                rendersAsynchronously: rendersAsynchronously,
                geometry: geometry[.mosaic(mosaic.id)],
              )
            }
          }
        }
      }
      .overlay {
        if let pins = model.pinOverlay {
          CompositionLayer(
            composition: composition.layer(.pins, pins, offset: .zero),
            rendersAsynchronously: rendersAsynchronously,
            geometry: geometry[.pins],
          )
        }
      }
  }
}

/// Keeps one solved layout per layer, shared by its artwork and its tiles so both always move together.
@MainActor
final class LayerGeometry {
  /// The latest tiles that grew around moved shapes.
  let regrowth = FitRegrowth()
  private var caches: [SnapshotFit.Layer: TesseraComposition.GeometryCache] = [:]

  subscript(layer: SnapshotFit.Layer) -> TesseraComposition.GeometryCache {
    if let cache = caches[layer] { return cache }

    let cache = TesseraComposition.GeometryCache()
    caches[layer] = cache
    return cache
  }
}

extension TesseraComposition {
  func layer(
    _ layer: SnapshotFit.Layer,
    _ drawing: SnapshotLayerDrawing,
    offset: CGSize,
    drawsBorder: Bool = false,
  ) -> Self {
    var source = snapshot
    source.renderModel.baseDrawing = drawing
    source.renderModel.baseOffset = offset
    source.renderModel.additionalLayers = []
    var composition = Self(layerOf: self, snapshot: source)
    composition.drawsBorder = drawsBorder
    composition.tiles = snapshot.renderModel.fit?.tiles[layer] ?? [:]
    return composition
  }

  private init(layerOf parent: Self, snapshot: TesseraSnapshot) {
    self.snapshot = snapshot
    size = parent.size
    scale = parent.scale
    origin = parent.origin
    effect = parent.additionalLayerEffect
    includesCenter = parent.includesCenter
    boundary = parent.boundary
    pitch = snapshot.renderModel.baseDrawing.pitch > 0 ? snapshot.renderModel.baseDrawing.pitch * parent.scale : parent
      .pitch
    reservesBorder = parent.reservesBorder
  }
}

private struct CompositionLayer: View {
  let composition: TesseraComposition
  let rendersAsynchronously: Bool
  let geometry: TesseraComposition.GeometryCache
  var clipMaskPath: CGPath?

  var body: some View {
    let model = composition.snapshot.renderModel
    SnapshotPlacementCanvasView(
      drawing: model.baseDrawing,
      size: composition.size,
      edgeBehavior: .finite,
      offset: model.baseOffset,
      clipPath: clipMaskPath.map { Path($0) },
      rendersAsynchronously: rendersAsynchronously,
      showsCollisionShapes: false,
      highlightedSymbolIDs: [],
      symbolEmphasis: nil,
      composition: composition.resolvingArtwork(),
      compositionGeometry: geometry,
    )
  }
}
