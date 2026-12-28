// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
import TesseraCore

/// Pictures that stand in for a layer's shapes while they move.
struct LayerPictures {
  struct Picture {
    let image: CGImage
    /// The size of the shape itself, which decides where its copies are drawn.
    let size: CGSize
    /// The area the picture covers around the shape's center, with room for artwork that reaches past its frame.
    let frame: CGRect
    let pixelsPerPoint: CGFloat
    /// Only a ready image replaces the layout of an Image view. A recorded view already
    /// includes its own opacity and padding.
    var imageOpacity: Double?
  }

  var pictures: [SnapshotRenderSymbolKey: Picture] = [:]
  /// Parametric artwork that depends on nothing but its form and color, pictured at even steps of both.
  var flipBooks: [UUID: FlipBook] = [:]
  /// What each pictured variant stands for. Another motion gives the same key another form or color.
  var variants: [SnapshotRenderSymbolKey: SymbolPlacementContext] = [:]

  struct FlipBook: Equatable {
    let changesForm: Bool
    let changesColor: Bool

    var steps: SnapshotLayerDrawing.VariantSteps {
      let count = LivePictureStore.flipBookSteps
      return switch (changesForm, changesColor) {
      case (true, true): .init(form: count / 2, color: count / 2)
      case (true, false): .init(form: count, color: 1)
      case (false, true): .init(form: 1, color: count)
      case (false, false): .init(form: 1, color: 1)
      }
    }

    init(for placement: SnapshotPlacementDescriptor) {
      changesForm = placement.hasMorphField
      changesColor = placement.hasColorField
    }
  }

  /// The step of a flip book that comes closest to a placement. `nil` when the book was made for another motion.
  func flipBookKey(for placement: SnapshotPlacementDescriptor) -> SnapshotRenderSymbolKey? {
    guard let book = flipBooks[placement.renderSymbolId], book == FlipBook(for: placement) else { return nil }

    return .generatedVariant(
      placement.renderSymbolId, book.steps.bucket(form: placement.morphProgress, color: placement.colorProgress),
    )
  }

  /// Without the pictures of variants that look different in `drawing`.
  func matching(_ drawing: SnapshotLayerDrawing) -> LayerPictures {
    guard !variants.isEmpty else { return self }

    var matching = self
    for variant in drawing.variants {
      if let known = variants[variant.id], known != variant.stillContext { matching.forget(variant.id) }
    }
    return matching
  }

  mutating func forget(_ key: SnapshotRenderSymbolKey) {
    pictures[key] = nil
    variants[key] = nil
  }
}

private extension TesseraSymbolImage {
  func picture(at scale: CGFloat, displayScale: CGFloat) -> LayerPictures.Picture? {
    guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0,
          (0...1).contains(opacity) else { return nil }

    // Match Image.resizable().frame(...). SwiftUI snaps the extent to the display
    // pixel grid after positioning the unsnapped frame around the symbol's center.
    let pixel = 1 / displayScale
    func snapped(_ length: CGFloat) -> CGFloat { floor((length + 0.5 * pixel) / pixel) * pixel }
    let extent = CGSize(width: snapped(size.width), height: snapped(size.height))
    guard extent.width > 0, extent.height > 0, extent.width.isFinite, extent.height.isFinite else { return nil }

    // SwiftUI stores a view's opacity at half precision before composing it with the
    // placement's opacity. Keep that rounding step for partially transparent copies.
    #if arch(arm64)
    let alpha = Double(Float16(Float(opacity)))
    #else
    guard opacity == 1 else { return nil }

    let alpha = opacity
    #endif

    return LayerPictures.Picture(
      image: image, size: size, frame: CGRect(origin: .zero, size: extent),
      pixelsPerPoint: scale, imageOpacity: alpha,
    )
  }
}

private extension SnapshotLayerDrawing.ResolvedSymbolVariant {
  /// The context without its time, which changes with every frame. Artwork that reads it is never pictured.
  var stillContext: SymbolPlacementContext {
    var context = context
    context.time = 0
    return context
  }
}

/// Pictures each distinct shape of a moving snapshot once, a few per frame.
///
/// Shapes without a picture are drawn as usual. That is the case until their turn comes, when they are so large that
/// few
/// fit on screen, and when their artwork changes with time or from place to place.
@MainActor
final class LivePictureStore {
  enum Layer: Hashable {
    case base
    case additional(UUID)
    case mosaic(UUID)
    case pins
  }

  /// What symbols can read from their surroundings.
  private struct Appearance: Equatable {
    let colorScheme: ColorScheme
    let contrast: ColorSchemeContrast
    let displayScale: CGFloat
    let dynamicTypeSize: DynamicTypeSize
    let layoutDirection: LayoutDirection
    let locale: Locale
  }

  private struct Entry {
    /// Kept to notice new artwork, which arrives in a new array.
    var symbols: [Symbol]
    var pins: [PinnedSymbol]
    var pictures = LayerPictures()
    var frames: [SnapshotRenderSymbolKey: CGSize] = [:]
    /// Artwork that has to be drawn every time.
    var liveSymbols: Set<UUID> = []
    /// Nothing is left to do for these forms and colors, while the largest shape needs this many pixels per point.
    var settled: (pixelsPerPoint: ClosedRange<CGFloat>, artwork: ChangingArtwork)?
    var checkedSymbols: Set<UUID> = []
  }

  /// The forms and colors a motion gives to artwork that changes.
  private struct ChangingArtwork: Equatable {
    let books: [UUID: LayerPictures.FlipBook]
    let variants: [SymbolPlacementContext]

    init(_ drawing: SnapshotLayerDrawing) {
      books = drawing.symbols.reduce(into: [:]) { books, symbol in
        guard symbol.hasVectorGraphic, symbol.staticVectorGraphic == nil else { return }

        books[symbol.id] = drawing.placements.first { $0.renderSymbolId == symbol.id }.map(LayerPictures.FlipBook.init)
      }
      variants = drawing.variants.map(\.stillContext)
    }
  }

  fileprivate struct Request {
    let key: SnapshotRenderSymbolKey
    let scale: CGFloat
    /// The artwork, centered in the given area.
    let content: (_ frame: CGSize, _ area: CGSize) -> AnyView
    let measure: (EnvironmentValues) -> CGSize?
  }

  static let longestSide: CGFloat = 1024
  /// Main thread time spent on pictures in one frame, unless a single one takes longer.
  static let timePerFrame = Duration.milliseconds(3)
  nonisolated static let flipBookSteps = 24
  /// How far a picture is enlarged before it's made again.
  private static let sharpEnough: CGFloat = 1.1
  /// How far it is shrunk.
  private static let tooSharp: CGFloat = 4

  private var entries: [Layer: Entry] = [:]
  private var appearance: Appearance?
  private(set) var pictureCount = 0
  /// Memory for the pictures of all layers together.
  private let maximumBytes: Int

  init(maximumBytes: Int = 128 << 20) { self.maximumBytes = maximumBytes }

  var pictures: [Layer: LayerPictures] { entries.mapValues(\.pictures) }

  /// Memory the pictures of all layers take, with `entry` in place of what `layer` had before.
  private func bytes(with entry: Entry, in layer: Layer) -> Int {
    entries.reduce(entry.pictures.bytes) { $0 + ($1.key == layer ? 0 : $1.value.pictures.bytes) }
  }

  /// Pictures what `snapshot` draws and has no sharp picture yet. Stops after `time` and goes on with the next frame,
  /// but makes at least one.
  func prepare(
    for snapshot: TesseraSnapshot, in environment: EnvironmentValues, zoom: CGFloat = 1,
    within time: Duration = timePerFrame,
  ) {
    let appearance = Appearance(
      colorScheme: environment.colorScheme, contrast: environment.colorSchemeContrast,
      displayScale: environment.displayScale, dynamicTypeSize: environment.dynamicTypeSize,
      layoutDirection: environment.layoutDirection, locale: environment.locale,
    )
    if appearance != self.appearance { entries = [:] }
    self.appearance = appearance

    let drawings = snapshot.renderModel.drawings
    let layers = Set(drawings.map(\.layer))
    entries = entries.filter { layers.contains($0.key) }

    let start = ContinuousClock.now
    let count = pictureCount
    // On a slow device, getting ready can take all the time there is. Make a picture anyway, or none would ever be.
    var isWithinTime: Bool { pictureCount == count || ContinuousClock.now - start < time }
    for (layer, drawing) in drawings {
      var entry = entries[layer].flatMap {
        $0.symbols.sharesStorage(with: drawing.sourceSymbols) && $0.pins.sharesStorage(with: drawing.pinnedSymbols)
          ? $0 : nil
      } ?? Entry(symbols: drawing.sourceSymbols, pins: drawing.pinnedSymbols)
      let needed = drawing.largestScale * environment.displayScale * zoom
      let artwork = ChangingArtwork(drawing)
      if let settled = entry.settled, settled.artwork == artwork, settled.pixelsPerPoint.contains(needed) { continue }
      entry.settled = nil
      defer { entries[layer] = entry }

      let requests = requests(for: drawing, entry: &entry, environment: environment)
      for request in requests {
        guard isWithinTime else { return }

        picture(
          request,
          pixelsPerPoint: environment.displayScale * zoom,
          environment: environment,
          in: &entry,
          of: layer,
        )
      }
      let sharpness = requests.map { entry.pictures.pictures[$0.key]?.pixelsPerPoint }
      let highest = (sharpness.compactMap(\.self).min() ?? needed) * Self.sharpEnough
      // Shapes too large for a picture may get one as soon as they are smaller.
      let lowest = sharpness.contains(nil) ? needed * 0.9 : (sharpness.compactMap(\.self).max() ?? 0) / Self.tooSharp
      entry.settled = (min(lowest, needed)...max(highest, needed), artwork)
    }
  }

  /// Pictures everything at once for an export with `scale` pixels per point.
  func prepare(for snapshot: TesseraSnapshot, scale: CGFloat) {
    var environment = EnvironmentValues()
    environment.displayScale = scale
    prepare(for: snapshot, in: environment, within: .seconds(3600))
  }

  private func requests(
    for drawing: SnapshotLayerDrawing,
    entry: inout Entry,
    environment: EnvironmentValues,
  ) -> [Request] {
    let scale = drawing.largestScale
    var requests: [Request] = []
    for symbol in drawing.symbols where drawing.artwork[symbol.id] != nil && !entry.liveSymbols.contains(symbol.id) {
      if let graphic = symbol.staticVectorGraphic {
        requests.append(.graphic(key: .generated(symbol.id), scale: scale) { graphic })
      } else if symbol.hasVectorGraphic {
        requests += flipBook(of: symbol, in: drawing, scale: scale, entry: &entry)
      } else if !symbol.isInstanceAware {
        requests.append(.view(key: .generated(symbol.id), scale: scale) { AnyView(symbol.makeView()) })
      }
    }
    for variant in drawing.variants {
      let context = variant.stillContext
      if let known = entry.pictures.variants[variant.id], known != context {
        entry.pictures.forget(variant.id)
        entry.frames[variant.id] = nil
        entry.checkedSymbols.remove(variant.symbol.id)
      }
    }
    for variant in drawing.variants where !entry.liveSymbols.contains(variant.symbol.id) {
      if entry.checkedSymbols.insert(variant.symbol.id).inserted, changesWithTime(variant, environment: environment) {
        entry.liveSymbols.insert(variant.symbol.id)
        continue
      }
      entry.pictures.variants[variant.id] = variant.stillContext
      requests.append(.view(key: variant.id, scale: scale) {
        AnyView(variant.symbol.makeView(context: variant.context))
      })
    }
    for pin in drawing.pinnedSymbols {
      requests.append(.view(key: .pinned(pin.id), scale: abs(pin.scale)) { AnyView(pin.makeView()) })
    }
    return requests
  }

  /// Every step of a parametric symbol, or nothing when its artwork differs between placements in other ways.
  private func flipBook(
    of symbol: Symbol, in drawing: SnapshotLayerDrawing, scale: CGFloat, entry: inout Entry,
  ) -> [Request] {
    guard let sample = drawing.placements.first(where: { $0.renderSymbolId == symbol.id }) else { return [] }

    let book = LayerPictures.FlipBook(for: sample), steps = book.steps
    func graphic(at step: Int, elsewhere: Bool = false) -> VectorGraphic? {
      var context = steps.context(at: step, for: sample)
      context.variantIndex = 0
      if elsewhere {
        context.variantIndex = 5
        context.seed = sample.instanceSeed | 1
        context.time = 0.37
        context.normalizedPosition = CGPoint(x: 0.83, y: 0.21)
      }
      return symbol.resolvedVectorGraphic(for: context)
    }
    if entry.pictures.flipBooks[symbol.id] != book {
      guard [steps.count / 3, steps.count - 1].allSatisfy({ graphic(at: $0) == graphic(at: $0, elsewhere: true) })
      else {
        entry.liveSymbols.insert(symbol.id)
        return []
      }

      func isOther(_ key: SnapshotRenderSymbolKey) -> Bool {
        if case .generatedVariant(symbol.id, _) = key { false } else { true }
      }
      entry.pictures.pictures = entry.pictures.pictures.filter { isOther($0.key) }
      entry.frames = entry.frames.filter { isOther($0.key) }
      entry.pictures.flipBooks[symbol.id] = book
    }
    return (0..<steps.count).map { step in
      .graphic(key: .generatedVariant(symbol.id, step), scale: scale) { graphic(at: step) }
    }
  }

  private func changesWithTime(
    _ variant: SnapshotLayerDrawing.ResolvedSymbolVariant, environment: EnvironmentValues,
  ) -> Bool {
    func picture(at time: Double) -> Data? {
      var context = variant.context
      context.time = time
      let renderer = ImageRenderer(
        content: variant.symbol.makeView(context: context).environment(\.self, environment),
      )
      return renderer.cgImage?.dataProvider?.data as Data?
    }
    return picture(at: 0) != picture(at: 0.37)
  }

  // MARK: - Drawing

  private func picture(
    _ request: Request, pixelsPerPoint: CGFloat, environment: EnvironmentValues, in entry: inout Entry,
    of layer: Layer,
  ) {
    let needed = max(0.01, request.scale) * pixelsPerPoint
    let known = entry.pictures.pictures[request.key]
    // Shapes that grow and shrink keep one picture.
    if let known, needed <= known.pixelsPerPoint * Self.sharpEnough,
       needed * Self.tooSharp >= known.pixelsPerPoint { return }
    if entry.frames[request.key] == nil { entry.frames[request.key] = request.measure(environment) ?? .zero }
    guard let frame = entry.frames[request.key], frame.width > 0, frame.height > 0 else { return }

    // Artwork may reach past its frame, as shadows do.
    for share in [0.15, 0.5, 1.2] {
      let margin = max(4, max(frame.width, frame.height) * share).rounded(.up)
      let area = CGSize(width: frame.width + margin * 2, height: frame.height + margin * 2)
      let longest = max(area.width, area.height)
      // Whole pixels, or the artwork would sit a little off the picture's center.
      let pixels = min(Self.longestSide, max(32, longest * needed * (known == nil ? 1.2 : 1.5)).rounded(.up))
      // Vivid colors take eight bytes per pixel.
      let size = 8 * pixels * pixels * min(area.width, area.height) / longest
      guard longest * needed <= Self.longestSide,
            bytes(with: entry, in: layer) + Int(size.rounded(.up)) <= maximumBytes else { break }

      let renderer = ImageRenderer(content: request.content(frame, area).environment(\.self, environment))
      renderer.scale = pixels / longest
      guard let image = renderer.cgImage else { break }

      if image.hasInkAtEdge { continue }
      entry.pictures.pictures[request.key] = .init(
        image: image, size: frame,
        frame: CGRect(x: -area.width / 2, y: -area.height / 2, width: area.width, height: area.height),
        pixelsPerPoint: pixels / longest,
      )
      pictureCount += 1
      return
    }
    entry.pictures.pictures[request.key] = nil
  }
}

@MainActor
private extension LivePictureStore.Request {
  static func view(
    key: SnapshotRenderSymbolKey, scale: CGFloat, view: @escaping @MainActor () -> AnyView,
  ) -> Self {
    Self(key: key, scale: scale) { frame, area in
      AnyView(view().frame(width: frame.width, height: frame.height).frame(width: area.width, height: area.height))
    } measure: {
      ArtworkRecorder.measure(view().environment(\.self, $0))
    }
  }

  static func graphic(
    key: SnapshotRenderSymbolKey, scale: CGFloat, graphic: @escaping () -> VectorGraphic?,
  ) -> Self {
    Self(key: key, scale: scale) { _, area in
      let graphic = graphic()
      return AnyView(Canvas { context, size in
        context.translateBy(x: size.width / 2, y: size.height / 2)
        graphic?.draw(in: &context)
      }
      .frame(width: area.width, height: area.height))
    } measure: { _ in
      graphic()?.size
    }
  }
}

private extension LayerPictures {
  var bytes: Int { pictures.values.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height } }
}

extension SnapshotRenderModel {
  /// One layer can use both images and views. Resolve only the variants this canvas draws,
  /// including the actual pin overlay. Never reuse a key across two different layers.
  @MainActor
  func symbolImages(at scale: CGFloat, displayScale: CGFloat) -> [LivePictureStore.Layer: LayerPictures] {
    var result: [LivePictureStore.Layer: LayerPictures] = [:]
    for (layer, drawing) in drawings {
      var pictures = LayerPictures()
      // GraphicsContext applies non-normal blending differently to an image and a
      // resolved symbol. A key shared by several placements has to work for all of them.
      var blended: Set<SnapshotRenderSymbolKey> = []
      for entry in drawing.entries {
        if case let .generated(placement, _) = entry, placement.blendMode != .normal {
          blended.insert(drawing.key(for: entry))
        }
      }
      for item in drawing.canvasSymbols where !blended.contains(item.id) {
        let image: TesseraSymbolImage?
        switch item.id {
        case .generated:
          // A vector can change continuously per placement, independently of view variants.
          let symbol = drawing.symbols[item.index]
          guard !symbol.hasVectorGraphic else { continue }

          image = symbol.imageProvider?(.init(), scale)
        case .generatedVariant:
          let variant = drawing.variants[item.index]
          image = variant.symbol.imageProvider?(variant.context, scale)
        case .pinned:
          image = drawing.pinnedSymbols[item.index].imageProvider?(scale)
        }
        if let image {
          pictures.pictures[item.id] = image.picture(at: scale, displayScale: displayScale)
        }
      }
      if !pictures.pictures.isEmpty { result[layer] = pictures }
    }
    return result
  }

  fileprivate var drawings: [(layer: LivePictureStore.Layer, drawing: SnapshotLayerDrawing)] {
    [(.base, baseDrawing)]
      + additionalLayers.map { (.additional($0.id), $0.drawing) }
      + mosaics.map { (.mosaic($0.id), $0.drawing) }
      + (pinOverlay.map { [(.pins, $0)] } ?? [])
  }
}

private extension Array {
  func sharesStorage(with other: Self) -> Bool {
    withUnsafeBufferPointer { a in
      other.withUnsafeBufferPointer { a.baseAddress == $0.baseAddress && a.count == $0.count }
    }
  }
}

private extension CGImage {
  var hasInkAtEdge: Bool {
    var alpha = [UInt8](repeating: 0, count: width * height)
    return alpha.withUnsafeMutableBytes { bytes in
      guard let context = CGContext(
        data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
        space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue,
      ) else { return false }

      context.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
      let last = (height - 1) * width
      return (0..<width).contains { bytes[$0] > 2 || bytes[last + $0] > 2 }
        || (0..<height).contains { bytes[$0 * width] > 2 || bytes[$0 * width + width - 1] > 2 }
    }
  }
}
