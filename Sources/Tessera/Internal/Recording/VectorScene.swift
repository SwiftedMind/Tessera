// By Dennis Müller

import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import TesseraCore
import TesseraPlacementEngines
import UniformTypeIdentifiers

/// A snapshot laid out for vector export: each distinct motif once, and every visible copy in drawing order.
///
/// Every exporter reads this scene, so they all draw the same copies the canvas draws.
struct VectorScene {
  enum Motif {
    case graphic(VectorGraphic)
    /// Artwork no vector can describe, such as a photo, kept as one sharp picture.
    case picture(CGImage, size: CGSize)

    var size: CGSize {
      switch self {
      case let .graphic(graphic): graphic.size
      case let .picture(_, size): size
      }
    }
  }

  /// A view needed only for a journey. An identified drawing can wait until the reader
  /// encounters a miss. Capture anonymous views at layout time, as for an export.
  struct DeferredView: Sendable {
    let source: SnapshotRenderSymbolKey
    let tint: Color.Resolved?
    let key: (@MainActor () -> any Hashable & Sendable)?
    let naturalSize: @MainActor () -> CGSize?
    let view: @MainActor () -> AnyView
  }

  struct Copy {
    var motif: Int
    /// Index of the placement this copy repeats, or `nil` for a pinned symbol.
    var placement: Int?
    /// Where the placement sits in the tile, from 0 to 1. Every repeat moves in step with it.
    var origin = CGPoint.zero
    var position: CGPoint
    var rotation: Double
    var scaleX: CGFloat
    var scaleY: CGFloat
    var opacity = 1.0
    var blendMode = TesseraBlendMode.normal
    var clip: CGRect?
    /// The place of its row in a grid that goes on across the edge of the tile. See `gridBands`.
    var band: Int?
  }

  struct Layer {
    var id: String
    var copies: [Copy]
    var opacity = 1.0
    var blendMode = TesseraBlendMode.normal
    var clips: [CGPath] = []
  }

  var size: CGSize
  /// The part of the endless pattern to draw, measured from the first tile's top left. Usually just that tile.
  var area: CGRect
  var motifs: [Motif]
  var layers: [Layer]

  var hasPictures: Bool {
    motifs.contains { if case .picture = $0 { true } else { false } }
  }

  /// Colors in the order they first appear, back to front.
  var inks: [Ink] {
    var seen: Set<Ink> = []
    var result: [Ink] = []
    var visited: Set<Int> = []
    for copy in layers.flatMap(\.copies) where visited.insert(copy.motif).inserted {
      guard case let .graphic(graphic) = motifs[copy.motif] else { continue }

      _ = graphic.mappingColors { color, role in
        let ink = Ink(color, role: role)
        if color.alpha > 0.01, seen.insert(ink).inserted { result.append(ink) }
        return color
      }
    }
    return result
  }
}

/// One printing ink: a named role when the artwork declares one, otherwise a color.
struct Ink: Hashable {
  var role: VectorGraphic.InkRole?
  var hex: String
  var color: VectorGraphic.RGBA

  init(_ color: VectorGraphic.RGBA, role: VectorGraphic.InkRole?) {
    self.role = role
    hex = color.hexString
    self.color = VectorGraphic.RGBA(red: color.red, green: color.green, blue: color.blue)
  }

  static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.role == rhs.role && (lhs.role != nil || lhs.hex == rhs.hex)
  }

  func hash(into hasher: inout Hasher) {
    hasher.combine(role)
    if role == nil { hasher.combine(hex) }
  }
}

@MainActor
extension VectorScene {
  /// Records every motif in `snapshot`. Returns `nil` when the layout uses something vectors can't hold, such as a
  /// soft alpha mask, so callers can fall back to a rendered image instead of leaving part of the design out.
  ///
  /// Pass `motion` to also keep copies that only swing into the tile while they move. Pass `area` to lay out every
  /// repeat that shows there. Each copy stays whole, so nothing is cut where repeats meet. Without `isBlended`, links
  /// between two colors change from one to the other in the middle, because a printing ink is a single color.
  init?(
    _ snapshot: TesseraSnapshot, colorScheme: ColorScheme, motion: PatternMotion = .still, area: CGRect? = nil,
    isBlended: Bool = true,
  ) {
    var recorder = MotifRecorder(colorScheme: colorScheme)
    self.init(snapshot, motion: motion, area: area, isBlended: isBlended, recorder: &recorder)
  }

  /// Lays `snapshot` out without recording anything. Returns the views still to be read, by motif, and lists every
  /// copy around the tile, because nobody knows yet how far each one reaches.
  static func layout(
    of snapshot: TesseraSnapshot, colorScheme: ColorScheme,
  ) -> (scene: VectorScene, views: [Int: DeferredView])? {
    var recorder = MotifRecorder(colorScheme: colorScheme, isDeferred: true)
    return VectorScene(snapshot, motion: .still, area: nil, isBlended: true, recorder: &recorder)
      .map { ($0, recorder.views) }
  }

  private init?(
    _ snapshot: TesseraSnapshot, motion: PatternMotion, area: CGRect?, isBlended: Bool, recorder: inout MotifRecorder,
  ) {
    let model = snapshot.renderModel
    guard snapshot.size.width > 0, snapshot.size.height > 0,
          !(model.region.isAlphaMask && model.regionRendering == .clipped) else { return nil }

    let tile = CGRect(origin: .zero, size: snapshot.size)
    let area = area ?? tile
    size = snapshot.size
    self.area = area
    motifs = []
    layers = []
    let region = model.region.isPolygon && model.regionRendering == .clipped
      ? model.region.clipPath(in: snapshot.size)?.cgPath : nil

    // A clip covers one tile. It repeats along with the copies it cuts.
    func repeated(_ clip: CGPath) -> CGPath {
      guard area != tile else { return clip }

      let result = CGMutablePath()
      for offset in ShapePlacementWrapping
        .wrapOffsets(for: snapshot.size, edgeBehavior: model.edgeBehavior, covering: area) {
        result.addPath(clip, transform: CGAffineTransform(translationX: offset.x, y: offset.y))
      }
      return result
    }

    func add(
      _ id: String,
      _ drawing: SnapshotLayerDrawing,
      offset: CGSize = .zero,
      opacity: Double = 1,
      blendMode: TesseraBlendMode = .normal,
      clips: [CGPath] = [],
    ) -> Bool {
      guard opacity > 0,
            let copies = Self.copies(
              of: drawing, offset: offset, size: snapshot.size, edgeBehavior: model.edgeBehavior, motion: motion,
              area: area, recorder: &recorder,
            ) else { return opacity <= 0 }

      if !copies.isEmpty {
        layers.append(Layer(
          id: id, copies: copies, opacity: min(1, opacity), blendMode: blendMode, clips: clips.map(repeated),
        ))
      }
      return blendMode != .destinationOut
    }

    let regionClips = region.map { [$0] } ?? []
    if let fit = model.fit {
      let copies = fit.copies(in: model, size: snapshot.size, covering: area, isBlended: isBlended) {
        recorder.motif(for: $0, tint: nil)
      }
      if !copies.isEmpty { layers.append(Layer(id: "fit", copies: copies, clips: regionClips)) }
    }
    guard add(
      "base", model.baseDrawing, offset: model.baseOffset, blendMode: model.baseBlendMode, clips: regionClips,
    ) else { return nil }

    let additional = model.additionalLayers.enumerated().sorted {
      ($0.element.zIndex, $0.offset) < ($1.element.zIndex, $1.offset)
    }
    for (index, layer) in additional {
      guard add(
        "layer-\(index + 1)", layer.drawing, offset: layer.offset, opacity: layer.opacity, blendMode: layer.blendMode,
        clips: layer.clipMaskPath.map { [$0] } ?? regionClips,
      ) else { return nil }
    }
    for (index, mosaic) in model.mosaics.enumerated() {
      var clips = regionClips
      if mosaic.rendering.clipsToMask {
        guard let outline = Self.outline(of: mosaic.maskDefinition, in: snapshot.size) else { return nil }

        // Masks don't wrap around the tile.
        clips.append(area == tile ? outline : outline.intersection(CGPath(rect: tile, transform: nil)))
      }
      guard add("mosaic-\(index + 1)", mosaic.drawing, offset: mosaic.offset, clips: clips) else { return nil }
    }
    if let pins = model.pinOverlay {
      guard add("pinned", pins, clips: regionClips) else { return nil }
    }
    guard !recorder.failed else { return nil }

    motifs = recorder.motifs
  }

  private static func outline(of mask: MosaicMask, in size: CGSize) -> CGPath? {
    let center = mask.position.resolvedPoint(in: size)
    var transform = CGAffineTransform(translationX: center.x, y: center.y)
      .scaledBy(x: mask.scale, y: mask.scale)
      .rotated(by: mask.rotation.radians)
    return ArtworkRecorder.outline(of: mask.symbol.makeView())?.copy(using: &transform)
  }

  /// Mirrors the canvas: the same order, wrapping and variants. Returns `nil` for blending no export format supports.
  private static func copies(
    of drawing: SnapshotLayerDrawing,
    offset: CGSize,
    size: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
    motion: PatternMotion,
    area canvas: CGRect,
    recorder: inout MotifRecorder,
  ) -> [Copy]? {
    let shift = CGPoint(
      x: offset.width.truncatingRemainder(dividingBy: size.width),
      y: offset.height.truncatingRemainder(dividingBy: size.height),
    )
    let wraps = ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: edgeBehavior, covering: canvas)
    let symbols = drawing.symbols.reduce(into: [UUID: Symbol]()) { $0[$1.id] = $1 }
    let variants = drawing.variants
      .reduce(into: [SnapshotRenderSymbolKey: SnapshotLayerDrawing.ResolvedSymbolVariant]()) {
        $0[$1.id] = $1
      }

    // The entry's copy in the middle tile, without the layer's shift.
    func copy(of entry: SnapshotRenderEntry) -> Copy? {
      switch entry {
      case let .pinned(pin, _):
        guard let motif = recorder.motif(
          for: .pinned(pin.id), tint: nil, artwork: pin.artworkKey, size: pin.artworkNaturalSize?(),
          view: { AnyView(pin.makeView()) },
        ) else { return nil }

        return Copy(
          motif: motif, position: pin.resolvedPosition(in: size), rotation: pin.rotation.radians,
          scaleX: pin.scale, scaleY: pin.scale,
        )
      case let .generated(placement, index):
        guard placement.opacity > 0, let symbol = symbols[placement.renderSymbolId] else { return nil }

        let motif: Int?
        if symbol.hasVectorGraphic {
          motif = symbol.resolvedVectorGraphic(for: placement.context(in: size)).flatMap {
            recorder.motif(for: $0, tint: placement.tint)
          }
        } else if let bucket = drawing.variantBucket(for: placement) {
          let key = SnapshotRenderSymbolKey.generatedVariant(symbol.id, bucket)
          motif = variants[key].flatMap { variant in
            let context = variant.context
            return recorder.motif(
              for: key, tint: placement.tint, artwork: symbol.key(for: context),
              size: symbol.artworkNaturalSize?(context),
            ) { AnyView(symbol.makeView(context: context)) }
          }
        } else {
          motif = recorder.motif(
            for: .generated(symbol.id), tint: placement.tint, artwork: symbol.key(for: .init()),
            size: symbol.artworkNaturalSize?(.init()),
          ) { AnyView(symbol.makeView()) }
        }
        guard let motif else { return nil }

        return Copy(
          motif: motif, placement: index,
          origin: CGPoint(x: placement.position.x / size.width, y: placement.position.y / size.height),
          position: placement.position, rotation: placement.rotationRadians,
          scaleX: placement.scale * placement.scaleX, scaleY: placement.scale * placement.scaleY,
          opacity: min(1, placement.opacity), blendMode: placement.blendMode, clip: placement.clipRect,
        )
      }
    }

    let base = drawing.entries.map(copy)
    guard !base.contains(where: { $0?.blendMode == .destinationOut }) else { return nil }

    func placed(_ index: Int, at wrap: CGPoint) -> Copy? {
      guard var copy = base[index] else { return nil }

      let isPinned = copy.placement == nil
      let move = CGPoint(x: wrap.x + (isPinned ? 0 : shift.x), y: wrap.y + (isPinned ? 0 : shift.y))
      copy.position.x += move.x
      copy.position.y += move.y
      copy.clip = copy.clip?.offsetBy(dx: move.x, dy: move.y)
      var bounds = recorder.bounds[copy.motif]
      if motion.movesInPlace {
        let reach = hypot(
          max(abs(bounds.minX), abs(bounds.maxX)), max(abs(bounds.minY), abs(bounds.maxY)),
        ) * motion.largestScale
        bounds = CGRect(x: -reach, y: -reach, width: reach * 2, height: reach * 2)
      }
      let area = bounds.applying(
        CGAffineTransform(translationX: copy.position.x, y: copy.position.y)
          .rotated(by: copy.rotation).scaledBy(x: copy.scaleX, y: copy.scaleY),
      )
      return area.intersects(canvas) ? copy : nil
    }

    guard !drawing.gridBands.isEmpty, wraps.count > 1 else {
      return drawing.entries.indices.flatMap { index in wraps.compactMap { placed(index, at: $0) } }
    }

    return drawing.gridCopies(offsets: wraps).flatMap { copy -> [Copy] in
      if case .pinned = drawing.entries[copy.index] { return wraps.compactMap { placed(copy.index, at: $0) } }
      guard var result = placed(copy.index, at: copy.offset) else { return [] }

      result.band = drawing.gridBands[copy.index]
      return [result]
    }
  }
}

@MainActor
private extension TesseraSymbol {
  func key(for context: SymbolPlacementContext) -> (@MainActor () -> any Hashable & Sendable)? {
    guard let artworkKey else { return nil }

    return { artworkKey(context) }
  }
}

/// Records each distinct motif once per export.
@MainActor
private struct MotifRecorder {
  private struct Key: Hashable {
    var source: SnapshotRenderSymbolKey
    var tint: Color.Resolved?
  }

  let colorScheme: ColorScheme
  /// Keeps views for later instead of recording them.
  var isDeferred = false
  private(set) var views: [Int: VectorScene.DeferredView] = [:]
  private(set) var motifs: [VectorScene.Motif] = []
  /// What each motif paints, for skipping copies outside the tile.
  private(set) var bounds: [CGRect] = []
  private(set) var failed = false
  private var recorded: [Key: Int?] = [:]
  private var graphics: [VectorGraphic: Int] = [:]

  init(colorScheme: ColorScheme, isDeferred: Bool = false) {
    self.colorScheme = colorScheme
    self.isDeferred = isDeferred
  }

  mutating func motif(
    for source: SnapshotRenderSymbolKey,
    tint: Color.Resolved?,
    artwork: @autoclosure () -> (@MainActor () -> any Hashable & Sendable)?,
    size: @autoclosure @escaping @MainActor () -> CGSize?,
    view: @escaping @MainActor () -> AnyView,
  ) -> Int? {
    let key = Key(source: source, tint: tint)
    if let known = recorded[key] { return known }

    lazy var content = view()
    var index: Int?
    if isDeferred {
      motifs.append(.graphic(VectorGraphic(size: .zero, elements: [])))
      bounds.append(CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6))
      index = motifs.count - 1
      let identity = artwork()
      let build: @MainActor () -> AnyView
      if identity == nil {
        let captured = AnyView(content.placementTint(tint))
        build = { captured }
      } else {
        build = { AnyView(view().placementTint(tint)) }
      }
      views[motifs.count - 1] = .init(source: source, tint: tint, key: identity, naturalSize: size, view: build)
    } else if let graphic = ArtworkRecorder.record(content, colorScheme: colorScheme) {
      index = motif(for: graphic, tint: tint)
    } else if let picture = ArtworkRecorder.picture(of: content.placementTint(tint), colorScheme: colorScheme) {
      // Some symbols, such as spacers, deliberately draw nothing.
      if picture.image.hasInk {
        motifs.append(.picture(picture.image, size: picture.size))
        bounds.append(CGRect(
          x: -picture.size.width / 2, y: -picture.size.height / 2, width: picture.size.width,
          height: picture.size.height,
        ))
        index = motifs.count - 1
      }
    } else {
      failed = failed || ArtworkRecorder.hasSize(content)
    }
    recorded[key] = .some(index)
    return index
  }

  mutating func motif(for graphic: VectorGraphic, tint: Color.Resolved?) -> Int {
    let graphic = tint.map { tint in
      graphic.mappingColors { color, _ in
        color.tinted(tint)
      }
    } ?? graphic
    if let known = graphics[graphic] { return known }

    motifs.append(.graphic(graphic))
    bounds.append(isDeferred ? CGRect(x: -1e6, y: -1e6, width: 2e6, height: 2e6) : graphic.inkBounds())
    graphics[graphic] = motifs.count - 1
    return motifs.count - 1
  }
}

private extension View {
  /// The same tint `GraphicsContext.applyPlacementTint` gives a placed copy.
  @ViewBuilder
  func placementTint(_ tint: Color.Resolved?) -> some View {
    if let tint {
      let matrix = PlacementTintLayer(tint: tint)
      modifier(matrix)
    } else {
      self
    }
  }
}

private struct PlacementTintLayer: ViewModifier {
  var tint: Color.Resolved

  func body(content: Content) -> some View {
    content.hidden().overlay {
      Canvas { context, size in
        guard let symbol = context.resolveSymbol(id: 0) else { return }

        context.applyPlacementTint(tint)
        context.draw(symbol, at: CGPoint(x: size.width / 2, y: size.height / 2))
      } symbols: {
        content.tag(0)
      }
    }
  }
}

private extension CGImage {
  var hasInk: Bool {
    let side = 32
    var alpha = [UInt8](repeating: 0, count: side * side)
    alpha.withUnsafeMutableBytes { buffer in
      CGContext(
        data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue,
      )?.draw(self, in: CGRect(x: 0, y: 0, width: side, height: side))
    }
    return alpha.contains { $0 > 0 }
  }
}

extension CGImage {
  var pngData: Data? {
    let data = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil)
    else { return nil }

    CGImageDestinationAddImage(destination, self, nil)
    return CGImageDestinationFinalize(destination) ? data as Data : nil
  }
}

extension SnapshotPlacementDescriptor {
  func context(in size: CGSize) -> SymbolPlacementContext {
    SymbolPlacementContext(
      variantIndex: occurrenceIndex,
      seed: instanceSeed,
      morphProgress: hasMorphField ? morphProgress : nil,
      colorProgress: hasColorField ? colorProgress : nil,
      time: animationTime,
      normalizedPosition: CGPoint(
        x: size.width > 0 ? position.x / size.width : 0.5,
        y: size.height > 0 ? position.y / size.height : 0.5,
      ),
    )
  }
}
