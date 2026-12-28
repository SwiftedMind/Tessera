// By Dennis Müller

import Foundation
import SwiftUI
import TesseraCore
import TesseraPlacementEngines

/// Repeats a rendered tile symbol to fill available space.
struct SnapshotTiledCanvasView<Tile: View>: View {
  var tileSize: CGSize
  var tileView: Tile
  var rendersAsynchronously: Bool

  var body: some View {
    Canvas(
      opaque: false,
      colorMode: .nonLinear,
      rendersAsynchronously: rendersAsynchronously,
    ) { context, size in
      guard tileSize.width > 0, tileSize.height > 0, let tile = context.resolveSymbol(id: 0) else { return }

      let columns = Int(ceil(size.width / tileSize.width))
      let rows = Int(ceil(size.height / tileSize.height))

      for row in 0..<rows {
        for column in 0..<columns {
          let x = CGFloat(column) * tileSize.width + tileSize.width / 2
          let y = CGFloat(row) * tileSize.height + tileSize.height / 2
          context.draw(tile, at: CGPoint(x: x, y: y), anchor: .center)
        }
      }
    } symbols: {
      tileView.tag(0)
    }
  }
}

/// Renders one fully resolved snapshot layer stack.
struct SnapshotStaticCanvasView: View {
  @Environment(\.colorScheme) private var colorScheme
  @Environment(\.displayScale) private var displayScale
  @Environment(\.dynamicTypeSize) private var dynamicTypeSize
  @Environment(\.layoutDirection) private var layoutDirection
  @Environment(\.locale) private var locale

  var snapshot: TesseraSnapshot
  var rendersAsynchronously: Bool
  var debugOverlay: TesseraDebugOverlay
  var symbolEmphasis: SnapshotSymbolEmphasis?
  var pictures: [LivePictureStore.Layer: LayerPictures] = [:]

  var body: some View {
    let renderModel = snapshot.renderModel
    let snapshotFingerprint = snapshot.fingerprint.rawValue
    let showsCollisionShapes = debugOverlay.showsCollisionShapes
    let highlightedSymbolIDs = debugOverlay.highlightedSymbolIDs
    let shouldClipPolygon = renderModel.region.isPolygon && renderModel.regionRendering == .clipped
    let shouldClipAlphaMask = renderModel.region.isAlphaMask && renderModel.regionRendering == .clipped
    let clipPath = shouldClipPolygon ? renderModel.region.clipPath(in: snapshot.size) : nil
    let mosaicMaskRenderContext = SnapshotMaskImageCache.MosaicRenderContext(
      displayScale: max(displayScale, 0.1),
      colorScheme: colorScheme,
      layoutDirection: layoutDirection,
      dynamicTypeSize: dynamicTypeSize,
      localeIdentifier: locale.identifier,
    )
    let globalAlphaMaskView: AnyView? = if shouldClipAlphaMask,
                                           let globalMask = renderModel.resolvedGlobalAlphaMask {
      SnapshotMaskImageCache.maskView(
        for: globalMask,
        snapshotFingerprint: snapshotFingerprint,
        role: .globalRegionMask,
      )
    } else {
      nil
    }

    let baseLayer = SnapshotPlacementCanvasView(
      drawing: renderModel.baseDrawing,
      size: snapshot.size,
      edgeBehavior: renderModel.edgeBehavior,
      offset: renderModel.baseOffset,
      clipPath: clipPath,
      rendersAsynchronously: rendersAsynchronously,
      showsCollisionShapes: showsCollisionShapes,
      highlightedSymbolIDs: highlightedSymbolIDs,
      symbolEmphasis: symbolEmphasis,
      pictures: pictures[.base],
    )
    .blendMode(renderModel.baseBlendMode.swiftUIBlendMode)

    let layered = baseLayer
      .overlay {
        if renderModel.additionalLayers.isEmpty == false {
          ZStack {
            ForEach(renderModel.additionalLayers) { layer in
              let layerClip: Path? = if let maskCGPath = layer.clipMaskPath {
                Path(maskCGPath)
              } else {
                clipPath
              }
              SnapshotPlacementCanvasView(
                drawing: layer.drawing,
                size: snapshot.size,
                edgeBehavior: renderModel.edgeBehavior,
                offset: layer.offset,
                clipPath: layerClip,
                rendersAsynchronously: rendersAsynchronously,
                showsCollisionShapes: showsCollisionShapes,
                highlightedSymbolIDs: highlightedSymbolIDs,
                symbolEmphasis: symbolEmphasis,
                pictures: pictures[.additional(layer.id)],
              )
              .opacity(layer.opacity)
              .blendMode(layer.blendMode.swiftUIBlendMode)
              .zIndex(layer.zIndex)
            }
          }
        }
      }
      .background {
        SnapshotMosaicMaskDebugOverlayView(
          mosaics: renderModel.mosaics,
          size: snapshot.size,
          clipPath: clipPath,
          debugOverlay: debugOverlay,
          snapshotFingerprint: snapshotFingerprint,
          renderContext: mosaicMaskRenderContext,
        )
      }
      .overlay {
        if renderModel.mosaics.isEmpty == false {
          ZStack {
            ForEach(renderModel.mosaics) { mosaic in
              let mosaicLayer = SnapshotPlacementCanvasView(
                drawing: mosaic.drawing,
                size: snapshot.size,
                edgeBehavior: renderModel.edgeBehavior,
                offset: mosaic.offset,
                clipPath: clipPath,
                rendersAsynchronously: rendersAsynchronously,
                showsCollisionShapes: showsCollisionShapes,
                highlightedSymbolIDs: highlightedSymbolIDs,
                symbolEmphasis: symbolEmphasis,
                pictures: pictures[.mosaic(mosaic.id)],
              )

              if mosaic.rendering.clipsToMask {
                mosaicLayer.mask {
                  SnapshotMaskImageCache.maskView(
                    for: mosaic.maskDefinition,
                    size: snapshot.size,
                    snapshotFingerprint: snapshotFingerprint,
                    role: .mosaic(mosaic.id),
                    renderContext: mosaicMaskRenderContext,
                  ) ?? AnyView(
                    SnapshotMosaicMaskSymbolView(
                      mask: mosaic.maskDefinition,
                      size: snapshot.size,
                    ),
                  )
                }
              } else {
                mosaicLayer
              }
            }
          }
        }
      }
      .overlay {
        if let pins = renderModel.pinOverlay {
          SnapshotPlacementCanvasView(
            drawing: pins,
            size: snapshot.size,
            edgeBehavior: renderModel.edgeBehavior,
            offset: .zero,
            clipPath: clipPath,
            rendersAsynchronously: rendersAsynchronously,
            showsCollisionShapes: showsCollisionShapes,
            highlightedSymbolIDs: highlightedSymbolIDs,
            symbolEmphasis: symbolEmphasis,
            pictures: pictures[.pins],
          )
        }
      }

    let artwork = layered.background {
      if let fit = renderModel.fit {
        SnapshotFitCanvasView(
          fit: fit,
          model: renderModel,
          size: snapshot.size,
          clipPath: clipPath,
          rendersAsynchronously: rendersAsynchronously,
          symbolEmphasis: symbolEmphasis,
        )
      }
    }

    Group {
      if let globalAlphaMaskView {
        artwork.mask {
          globalAlphaMaskView
        }
      } else {
        artwork
      }
    }
    .frame(width: snapshot.size.width, height: snapshot.size.height)
    .clipped()
  }
}

/// Optional debug layer that visualizes effective mosaic masks.
private struct SnapshotMosaicMaskDebugOverlayView: View {
  var mosaics: [SnapshotMosaicLayer]
  var size: CGSize
  var clipPath: Path?
  var debugOverlay: TesseraDebugOverlay
  var snapshotFingerprint: UInt64
  var renderContext: SnapshotMaskImageCache.MosaicRenderContext

  var body: some View {
    if let opacity = debugOverlay.resolvedMosaicMaskOpacity, mosaics.isEmpty == false {
      let overlay = ZStack {
        ForEach(Array(mosaics.enumerated()), id: \.element.id) { index, mosaic in
          let symbolMask = SnapshotMaskImageCache.maskView(
            for: mosaic.maskDefinition,
            size: size,
            snapshotFingerprint: snapshotFingerprint,
            role: .mosaic(mosaic.id),
            renderContext: renderContext,
          ) ?? AnyView(
            SnapshotMosaicMaskSymbolView(
              mask: mosaic.maskDefinition,
              size: size,
            ),
          )
          let tinted = Rectangle().fill(debugColor(for: index).opacity(opacity))
          tinted.mask { symbolMask }
        }
      }
      .frame(width: size.width, height: size.height)

      if let clipPath {
        overlay.mask {
          clipPath.fill(Color.white)
        }
      } else {
        overlay
      }
    }
  }

  private func debugColor(for index: Int) -> Color {
    let palette: [Color] = [
      .cyan,
      .orange,
      .pink,
      .green,
      .yellow,
      .mint,
    ]
    return palette[index % palette.count]
  }
}

private struct SnapshotMosaicMaskSymbolView: View {
  var mask: MosaicMask
  var size: CGSize

  var body: some View {
    mask.symbol.makeView()
      .rotationEffect(mask.rotation)
      .scaleEffect(mask.scale)
      .position(mask.position.resolvedPoint(in: size))
      .frame(width: size.width, height: size.height, alignment: .topLeading)
  }
}

@MainActor
enum SnapshotMaskImageCache {
  struct MosaicRenderContext: Hashable {
    var displayScale: CGFloat
    var colorScheme: ColorScheme
    var layoutDirection: LayoutDirection
    var dynamicTypeSize: DynamicTypeSize
    var localeIdentifier: String
  }

  enum Role: Hashable {
    case globalRegionMask
    case mosaic(UUID)
  }

  private struct CacheKey: Hashable {
    var role: Role
    var mosaicRenderContext: MosaicRenderContext?
  }

  static let maximumSnapshotCount = 4
  private static var imagesBySnapshotFingerprint: [UInt64: [CacheKey: CGImage]] = [:]
  private static var recentSnapshotFingerprints: [UInt64] = []

  #if DEBUG
  static var generatedImageCount = 0
  static var cacheHitCount = 0
  #endif

  static func maskView(
    for mask: TesseraAlphaMask,
    snapshotFingerprint: UInt64,
    role: Role,
  ) -> AnyView? {
    guard let image = image(
      for: mask,
      snapshotFingerprint: snapshotFingerprint,
      role: role,
    ) else {
      return nil
    }

    let scale = max(mask.pixelScale, 0.1)
    return AnyView(
      Image(decorative: image, scale: scale, orientation: .up)
        .interpolation(.none)
        .frame(width: mask.size.width, height: mask.size.height),
    )
  }

  static func maskView(
    for mask: SliceAlphaMask,
    snapshotFingerprint: UInt64,
    role: Role,
  ) -> AnyView? {
    guard let image = image(
      for: mask,
      snapshotFingerprint: snapshotFingerprint,
      role: role,
    ) else {
      return nil
    }

    let scale = max(mask.pixelScale, 0.1)
    let sliceFrame = mask.sliceFrameInCanvas
    return AnyView(
      Image(decorative: image, scale: scale, orientation: .up)
        .interpolation(.none)
        .frame(width: sliceFrame.width, height: sliceFrame.height)
        .position(x: sliceFrame.midX, y: sliceFrame.midY)
        .frame(width: mask.rasterSize.width, height: mask.rasterSize.height, alignment: .topLeading),
    )
  }

  static func maskView(
    for mask: MosaicMask,
    size: CGSize,
    snapshotFingerprint: UInt64,
    role: Role,
    renderContext: MosaicRenderContext,
  ) -> AnyView? {
    guard let image = image(
      for: mask,
      size: size,
      snapshotFingerprint: snapshotFingerprint,
      role: role,
      renderContext: renderContext,
    ) else {
      return nil
    }

    let scale = max(renderContext.displayScale, 0.1)
    return AnyView(
      Image(decorative: image, scale: scale, orientation: .up)
        .frame(width: size.width, height: size.height),
    )
  }

  private static func image(
    for mask: TesseraAlphaMask,
    snapshotFingerprint: UInt64,
    role: Role,
  ) -> CGImage? {
    let key = CacheKey(role: role, mosaicRenderContext: nil)
    if let cachedImage = imagesBySnapshotFingerprint[snapshotFingerprint]?[key] {
      markSnapshotAsRecentlyUsed(snapshotFingerprint)
      #if DEBUG
      cacheHitCount += 1
      #endif
      return cachedImage
    }

    guard let generatedImage = mask.maskImage() else { return nil }

    #if DEBUG
    generatedImageCount += 1
    #endif

    var snapshotImages = imagesBySnapshotFingerprint[snapshotFingerprint] ?? [:]
    snapshotImages[key] = generatedImage
    imagesBySnapshotFingerprint[snapshotFingerprint] = snapshotImages
    markSnapshotAsRecentlyUsed(snapshotFingerprint)
    pruneIfNeeded()
    return generatedImage
  }

  private static func image(
    for mask: SliceAlphaMask,
    snapshotFingerprint: UInt64,
    role: Role,
  ) -> CGImage? {
    let key = CacheKey(role: role, mosaicRenderContext: nil)
    if let cachedImage = imagesBySnapshotFingerprint[snapshotFingerprint]?[key] {
      markSnapshotAsRecentlyUsed(snapshotFingerprint)
      #if DEBUG
      cacheHitCount += 1
      #endif
      return cachedImage
    }

    guard let generatedImage = mask.sliceImage() else { return nil }

    #if DEBUG
    generatedImageCount += 1
    #endif

    var snapshotImages = imagesBySnapshotFingerprint[snapshotFingerprint] ?? [:]
    snapshotImages[key] = generatedImage
    imagesBySnapshotFingerprint[snapshotFingerprint] = snapshotImages
    markSnapshotAsRecentlyUsed(snapshotFingerprint)
    pruneIfNeeded()
    return generatedImage
  }

  private static func image(
    for mask: MosaicMask,
    size: CGSize,
    snapshotFingerprint: UInt64,
    role: Role,
    renderContext: MosaicRenderContext,
  ) -> CGImage? {
    let key = CacheKey(role: role, mosaicRenderContext: renderContext)
    if let cachedImage = imagesBySnapshotFingerprint[snapshotFingerprint]?[key] {
      markSnapshotAsRecentlyUsed(snapshotFingerprint)
      #if DEBUG
      cacheHitCount += 1
      #endif
      return cachedImage
    }

    let renderer = ImageRenderer(
      content: SnapshotMosaicMaskSymbolView(mask: mask, size: size)
        .environment(\.displayScale, renderContext.displayScale)
        .environment(\.colorScheme, renderContext.colorScheme)
        .environment(\.layoutDirection, renderContext.layoutDirection)
        .environment(\.dynamicTypeSize, renderContext.dynamicTypeSize)
        .environment(\.locale, Locale(identifier: renderContext.localeIdentifier))
        .frame(width: size.width, height: size.height),
    )
    renderer.proposedSize = ProposedViewSize(size)
    renderer.scale = max(renderContext.displayScale, 0.1)
    guard let generatedImage = renderer.cgImage else { return nil }

    #if DEBUG
    generatedImageCount += 1
    #endif

    var snapshotImages = imagesBySnapshotFingerprint[snapshotFingerprint] ?? [:]
    snapshotImages[key] = generatedImage
    imagesBySnapshotFingerprint[snapshotFingerprint] = snapshotImages
    markSnapshotAsRecentlyUsed(snapshotFingerprint)
    pruneIfNeeded()
    return generatedImage
  }

  private static func markSnapshotAsRecentlyUsed(_ snapshotFingerprint: UInt64) {
    if let existingIndex = recentSnapshotFingerprints.firstIndex(of: snapshotFingerprint) {
      recentSnapshotFingerprints.remove(at: existingIndex)
    }
    recentSnapshotFingerprints.append(snapshotFingerprint)
  }

  static func pruneIfNeeded() {
    guard imagesBySnapshotFingerprint.count > maximumSnapshotCount else { return }

    while imagesBySnapshotFingerprint.count > maximumSnapshotCount, recentSnapshotFingerprints.isEmpty == false {
      let oldestSnapshotFingerprint = recentSnapshotFingerprints.removeFirst()
      imagesBySnapshotFingerprint.removeValue(forKey: oldestSnapshotFingerprint)
    }
  }

  #if DEBUG
  static let testingMosaicRenderContext = MosaicRenderContext(
    displayScale: 1,
    colorScheme: .light,
    layoutDirection: .leftToRight,
    dynamicTypeSize: .medium,
    localeIdentifier: "en_US_POSIX",
  )

  static func testingReset() {
    imagesBySnapshotFingerprint.removeAll()
    recentSnapshotFingerprints.removeAll()
    generatedImageCount = 0
    cacheHitCount = 0
  }

  static func testingGeneratedImageCount() -> Int {
    generatedImageCount
  }

  static func testingCacheHitCount() -> Int {
    cacheHitCount
  }
  #endif
}

/// A snapshot's placement order and variant buckets are independent of zoom, emphasis,
/// and Make Room. Keep context-specific resolved SwiftUI symbols in the Canvas itself.
struct SnapshotLayerDrawing {
  let sourceSymbols: [Symbol]
  let symbols: [Symbol]
  var placements: [SnapshotPlacementDescriptor]
  let pinnedSymbols: [PinnedSymbol]
  var entries: [SnapshotRenderEntry]
  let variantCounts: [UUID: Int]
  private(set) var variants: [ResolvedSymbolVariant]
  let artwork: [UUID: TesseraArtwork]
  private(set) var adaptations: VariantArtwork?
  /// Whether a motion colors shapes by their place. Variants then stand for colors instead of taking turns.
  private var colorMoves = false

  /// Keep SwiftUI's identity stable while using a small tag local to the canvas.
  /// Indexes point into the corresponding symbols, variants and pins of this drawing.
  struct CanvasSymbol: Identifiable {
    let id: SnapshotRenderSymbolKey
    let index: Int
    let tag: Int
  }

  private(set) var canvasSymbols: [CanvasSymbol] = []

  /// A repeat can inherit unused variants, and a motion prepares every step for its
  /// pictures. Keep those contexts even when the canvas can skip their views.
  private mutating func prepareCanvasSymbols(checkVariants: Bool) {
    var used: Set<SnapshotRenderSymbolKey> = []
    if checkVariants, !variants.isEmpty {
      used.reserveCapacity(min(variants.count, placements.count))
      for placement in placements {
        guard let bucket = variantBucket(for: placement) else { continue }

        used.insert(.generatedVariant(placement.renderSymbolId, bucket))
      }
    }

    canvasSymbols = []
    canvasSymbols.reserveCapacity(artwork.count + min(variants.count, placements.count) + pinnedSymbols.count)
    for (index, symbol) in symbols.enumerated() where !symbol.isInstanceAware && artwork[symbol.id] != nil {
      canvasSymbols.append(CanvasSymbol(id: .generated(symbol.id), index: index, tag: canvasSymbols.count))
    }
    for (index, variant) in variants.enumerated() where !checkVariants || used.contains(variant.id) {
      canvasSymbols.append(CanvasSymbol(id: variant.id, index: index, tag: canvasSymbols.count))
    }
    for (index, pin) in pinnedSymbols.enumerated() {
      canvasSymbols.append(CanvasSymbol(id: .pinned(pin.id), index: index, tag: canvasSymbols.count))
    }
  }

  /// Variants belong to this immutable drawing. Only a destination using connected ink
  /// pays for resolving the additional style, and it does so once per used bucket.
  @MainActor final class VariantArtwork {
    nonisolated init() {}
    private var prepared: [SnapshotRenderSymbolKey: TesseraArtwork]?
    func resolve(_ variants: [ResolvedSymbolVariant]) -> [SnapshotRenderSymbolKey: TesseraArtwork] {
      if let prepared { return prepared }
      var result: [SnapshotRenderSymbolKey: TesseraArtwork] = [:]
      for variant in variants {
        result[variant.id] = variant.symbol.variantArtwork?(variant.context)
      }
      prepared = result
      return result
    }
  }

  let border: TesseraArtwork.Border?
  let upright: Set<UUID>
  let hasConnectedArtwork: Bool
  let respondsToRoom: Bool
  let stationary: Set<UUID>
  let accents: Set<UUID>
  let pitch: CGFloat
  let hasClippedPlacements: Bool
  /// How many placements in a row belong to one symmetric set.
  let copiesPerSet: Int
  /// Grid repeats continue in reading order across tile boundaries. Keep each source at its
  /// existing depth, including pins interleaved with generated content.
  let gridBands: [Int]

  var largestScale: CGFloat {
    placements.reduce(0) { max($0, abs($1.scale) * max(abs($1.scaleX), abs($1.scaleY))) }
  }

  static func gridBands(for entries: [SnapshotRenderEntry]) -> [Int] {
    guard entries.contains(where: { if case let .generated(p, _) = $0 { p.isGridCell } else { false } })
    else { return [] }

    var band = 0
    var previous: UUID?
    return entries.enumerated().map { index, entry in
      guard case let .generated(p, _) = entry, p.isGridCell else {
        previous = nil
        return index
      }

      if previous != p.symbolId { band = index }
      previous = p.symbolId
      return band
    }
  }

  struct GridCopy {
    let index: Int
    let offset: CGPoint
    let center: CGPoint
  }

  func gridCopies(
    offsets: [CGPoint],
    visibleBounds: ((SnapshotRenderEntry) -> CGRect)? = nil,
    includes: (SnapshotRenderEntry, CGPoint) -> Bool = { _, _ in true },
  ) -> [GridCopy] {
    guard !gridBands.isEmpty, offsets.count > 1 else { return [] }

    var copies: [GridCopy] = []
    copies.reserveCapacity(entries.count)
    for (index, entry) in entries.enumerated() {
      guard case let .generated(placement, _) = entry else {
        copies.append(GridCopy(index: index, offset: .zero, center: .zero))
        continue
      }

      let bounds = visibleBounds?(entry) ?? .infinite
      for offset in offsets {
        let center = CGPoint(x: placement.position.x + offset.x, y: placement.position.y + offset.y)
        if bounds.contains(center), includes(entry, center) { copies.append(GridCopy(
          index: index,
          offset: offset,
          center: center,
        )) }
      }
    }
    copies.sort { (gridBands[$0.index], $0.center.y, $0.center.x) < (gridBands[$1.index], $1.center.y, $1.center.x) }
    return copies
  }

  /// `known` placements choose what the variants of a changing symbol look like before the ones that are drawn.
  init(
    symbols source: [Symbol],
    placements: [SnapshotPlacementDescriptor],
    pins: [PinnedSymbol] = [],
    copiesPerSet: Int = 1,
    variantsLike known: [SnapshotPlacementDescriptor] = [],
  ) {
    sourceSymbols = source
    self.copiesPerSet = max(1, copiesPerSet)
    let symbols = source.uniqueRenderableLeafSymbols
    self.symbols = symbols
    let ids = Set(placements.map(\.renderSymbolId))
    artwork = Dictionary(uniqueKeysWithValues: symbols.filter { ids.contains($0.id) }.map { ($0.id, $0.artwork) })
    border = symbols.lazy.filter { ids.contains($0.id) }.compactMap { symbol -> TesseraArtwork.Border? in
      if case let .connected(_, _, border, _) = symbol.artwork { return border }
      return nil
    }.first
    let roles = artwork
    pitch = placements.reduce(CGFloat.zero) { current, placement in
      guard case let .connected(_, step, _, _) = roles[placement.renderSymbolId] else { return current }

      return max(current, step * placement.scale * max(abs(placement.scaleX), abs(placement.scaleY)))
    }
    accents = Set(artwork.compactMap { id, role in
      if case .accent = role { return id }
      return nil
    })
    upright = Set(artwork.compactMap { id, role in if case .upright = role { return id }; return nil })
    respondsToRoom = artwork.values.contains { if case .field = $0 { return false }; return true }
    hasConnectedArtwork = artwork.values
      .contains { if case .connected = $0 { return true }; return false }
    stationary = Set(artwork.compactMap { id, role in
      switch role {
      case .connected, .field: id
      case .motif, .upright, .accent: nil
      }
    })
    self.placements = placements
    pinnedSymbols = pins
    entries = makeOrderedSnapshotRenderEntries(placements: placements, pinnedSymbols: pins)
    gridBands = Self.gridBands(for: entries)
    hasClippedPlacements = placements.contains { $0.clipRect != nil }
    variantCounts = symbols.reduce(into: [:]) { counts, symbol in
      if symbol.isInstanceAware { counts[symbol.id] = max(1, symbol.variantCount) }
    }
    adaptations = symbols.contains { $0.variantArtwork != nil } ? VariantArtwork() : nil
    variants = variantCounts.isEmpty
      ? [] : Self.buildResolvedSymbolVariants(symbols: symbols, placements: known + placements)
    prepareCanvasSymbols(checkVariants: !known.isEmpty)
  }

  struct ResolvedSymbolVariant: Identifiable {
    var symbol: Symbol
    var bucket: Int
    var context: SymbolPlacementContext

    var id: SnapshotRenderSymbolKey {
      .generatedVariant(symbol.id, bucket)
    }
  }

  /// The artwork an entry draws, including the variant of a symbol that changes across placements.
  func key(for entry: SnapshotRenderEntry) -> SnapshotRenderSymbolKey {
    guard case let .generated(placement, _) = entry, let bucket = variantBucket(for: placement) else {
      return entry.symbolKey
    }

    return .generatedVariant(placement.renderSymbolId, bucket)
  }

  func context(for entry: SnapshotRenderEntry) -> SymbolPlacementContext? {
    guard !variants.isEmpty else { return nil }

    let key = key(for: entry)
    return variants.first { $0.id == key }?.context
  }

  /// Whether a symbol is an unbroken background rather than a shape of its own.
  func isField(_ symbolID: UUID) -> Bool {
    if case .field = artwork[symbolID] { true } else { false }
  }

  /// The variant that draws a placement, or `nil` when its symbol looks the same everywhere.
  func variantBucket(for placement: SnapshotPlacementDescriptor) -> Int? {
    variantCounts[placement.renderSymbolId].map {
      Self.variantBucket(for: placement, variantCount: $0, colorMoves: colorMoves)
    }
  }

  private static func variantBucket(
    for placement: SnapshotPlacementDescriptor,
    variantCount: Int,
    colorMoves: Bool,
  ) -> Int {
    let count = max(1, variantCount)
    if colorMoves {
      let steps = VariantSteps(count: count, changesForm: placement.hasMorphField)
      return steps.bucket(form: placement.morphProgress, color: placement.colorProgress)
    }
    if placement.hasMorphField {
      return VariantSteps(form: count, color: 1).bucket(form: placement.morphProgress, color: 0)
    }

    return ((placement.occurrenceIndex % count) + count) % count
  }

  /// Splits the variants of a symbol between a change of form and a change of color.
  struct VariantSteps: Equatable {
    let form: Int
    let color: Int

    init(form: Int, color: Int) {
      self.form = form
      self.color = color
    }

    var count: Int { form * color }

    init(count: Int, changesForm: Bool) {
      form = changesForm ? max(1, Int(Double(count).squareRoot())) : 1
      color = max(1, count / form)
    }

    func bucket(form progress: Double, color colorProgress: Double) -> Int {
      Self.index(of: progress, in: form) + form * Self.index(of: colorProgress, in: color)
    }

    /// The form and color that stand for a bucket. `nil` where `placement` has none.
    func context(at bucket: Int, for placement: SnapshotPlacementDescriptor) -> SymbolPlacementContext {
      SymbolPlacementContext(
        variantIndex: bucket,
        morphProgress: placement.hasMorphField ? Self.progress(at: bucket % form, in: form) : nil,
        colorProgress: placement.hasColorField ? Self.progress(at: bucket / form, in: color) : nil,
      )
    }

    private static func index(of progress: Double, in steps: Int) -> Int {
      Int((max(0, min(1, progress)) * Double(steps - 1)).rounded())
    }

    private static func progress(at index: Int, in steps: Int) -> Double {
      steps > 1 ? Double(index) / Double(steps - 1) : 0.5
    }
  }

  /// Prepares the variants that placements need after a motion changed their form, color or time.
  mutating func updateVariants(formMoves: Bool, colorMoves: Bool, time: Double) {
    guard !variants.isEmpty else { return }

    if formMoves || colorMoves {
      self.colorMoves = colorMoves
      variants = symbols.filter(\.isInstanceAware).flatMap { symbol -> [ResolvedSymbolVariant] in
        // Shapes pass through every variant while they move. One seed keeps their details from jumping.
        guard let sample = placements.first(where: { $0.renderSymbolId == symbol.id }) else { return [] }

        let steps = colorMoves
          ? VariantSteps(count: symbol.variantCount, changesForm: sample.hasMorphField)
          : VariantSteps(form: max(1, symbol.variantCount), color: 1)
        return (0..<steps.count).map { bucket in
          var context = steps.context(at: bucket, for: sample)
          context.seed = sample.instanceSeed
          context.time = time
          return ResolvedSymbolVariant(symbol: symbol, bucket: bucket, context: context)
        }
      }
      // Only scan a moving layer when it has fewer placements than variants.
      // Dense frames can show every step and should not walk all placements again.
      prepareCanvasSymbols(checkVariants: variants.count > placements.count)
    } else {
      for index in variants.indices { variants[index].context.time = time }
    }
    if adaptations != nil { adaptations = VariantArtwork() }
  }

  private static func buildResolvedSymbolVariants(
    symbols: [Symbol],
    placements: [SnapshotPlacementDescriptor],
  ) -> [ResolvedSymbolVariant] {
    let instanceAwareByID = Dictionary(
      uniqueKeysWithValues: symbols.filter(\.isInstanceAware).map { ($0.id, $0) },
    )
    guard instanceAwareByID.isEmpty == false else { return [] }

    var contextsByKey: [SnapshotRenderSymbolKey: ResolvedSymbolVariant] = [:]
    var orderedKeys: [SnapshotRenderSymbolKey] = []

    for placement in placements {
      guard let symbol = instanceAwareByID[placement.renderSymbolId] else { continue }

      let count = max(1, symbol.variantCount)
      let bucket = Self.variantBucket(for: placement, variantCount: count, colorMoves: false)
      let key = SnapshotRenderSymbolKey.generatedVariant(symbol.id, bucket)
      guard contextsByKey[key] == nil else { continue }

      var context = VariantSteps(form: count, color: 1).context(at: bucket, for: placement)
      context.seed = placement.instanceSeed
      context.time = placement.animationTime
      if placement.hasColorField { context.colorProgress = placement.colorProgress }
      contextsByKey[key] = ResolvedSymbolVariant(symbol: symbol, bucket: bucket, context: context)
      orderedKeys.append(key)
    }

    return orderedKeys.compactMap { contextsByKey[$0] }
  }
}

private struct ResolvedPicture {
  let image: GraphicsContext.ResolvedImage
  let size: CGSize
  let frame: CGRect
  let imageOpacity: Double?

  func draw(in placement: GraphicsContext) {
    // The collision overlay uses the same placement, without the image's origin or opacity.
    var context = placement
    if let imageOpacity {
      // Keep the original center in the transform. Rounding it into the
      // destination rectangle can move an edge after rotation or mirroring.
      context.translateBy(x: -size.width / 2, y: -size.height / 2)
      context.opacity *= imageOpacity
    }
    context.draw(image, in: frame)
  }
}

/// Draws generated symbol placements for one render layer.
struct SnapshotPlacementCanvasView: View {
  let drawing: SnapshotLayerDrawing
  var size: CGSize
  var edgeBehavior: TesseraEdgeBehavior
  var offset: CGSize
  var clipPath: Path?
  var rendersAsynchronously: Bool
  var showsCollisionShapes: Bool
  var highlightedSymbolIDs: Set<UUID>
  var symbolEmphasis: SnapshotSymbolEmphasis?
  var pictures: LayerPictures?

  var composition: TesseraComposition?
  var compositionGeometry: TesseraComposition.GeometryCache?

  var body: some View {
    let _ = compositionGeometry?.signal.revision
    // The first frame of another motion comes before its pictures.
    let pictures = pictures?.matching(drawing)
    let symbols = drawing.symbols
    let placements = drawing.placements
    let pinnedSymbols = drawing.pinnedSymbols
    let orderedRenderEntries = drawing.entries
    let overlayShapesBySymbolID: [UUID: CollisionOverlayShape] = showsCollisionShapes
      ? symbols.reduce(into: [:]) { cache, symbol in
        cache[symbol.id] = CollisionOverlayShape(collisionShape: symbol.collisionShape)
      }
      : [:]
    let overlayShapesByPinnedSymbolID: [UUID: CollisionOverlayShape] = showsCollisionShapes
      ? pinnedSymbols.reduce(into: [:]) { cache, pinnedSymbol in
        cache[pinnedSymbol.id] = CollisionOverlayShape(collisionShape: pinnedSymbol.collisionShape)
      }
      : [:]
    let highlightedRenderSymbolIDs: Set<UUID> = highlightedSymbolIDs.isEmpty
      ? Set()
      : Set(
        placements.compactMap { placement in
          guard highlightedSymbolIDs.contains(placement.symbolId) || highlightedSymbolIDs
            .contains(placement.renderSymbolId)
          else {
            return nil
          }

          return placement.renderSymbolId
        },
      )

    let canvasSymbols: [SnapshotLayerDrawing.CanvasSymbol] = if let pictures, !pictures.pictures.isEmpty {
      drawing.canvasSymbols.filter { pictures.pictures[$0.id] == nil }
    } else {
      drawing.canvasSymbols
    }

    return Canvas(
      opaque: false,
      colorMode: .nonLinear,
      rendersAsynchronously: rendersAsynchronously,
    ) { context, drawSize in
      guard drawSize.width > 0, drawSize.height > 0 else { return }

      if let clipPath {
        context.clip(to: clipPath)
      }

      let wrappedOffset = CGSize(
        width: offset.width.truncatingRemainder(dividingBy: drawSize.width),
        height: offset.height.truncatingRemainder(dividingBy: drawSize.height),
      )
      let offsets = ShapePlacementWrapping.wrapOffsets(for: drawSize, edgeBehavior: edgeBehavior)

      // Resolve each unique picture and SwiftUI symbol (or active variant bucket) once before the draw loop.
      let picturesByKey = (pictures?.pictures ?? [:]).mapValues {
        ResolvedPicture(
          image: context.resolve(Image(decorative: $0.image, scale: 1)), size: $0.size, frame: $0.frame,
          imageOpacity: $0.imageOpacity,
        )
      }
      var resolvedSymbolsByKey: [SnapshotRenderSymbolKey: GraphicsContext.ResolvedSymbol] = [:]
      resolvedSymbolsByKey.reserveCapacity(canvasSymbols.count)
      for symbol in canvasSymbols {
        resolvedSymbolsByKey[symbol.id] = context.resolveSymbol(id: symbol.tag)
      }

      if let composition {
        composition.draw(
          in: context,
          cache: compositionGeometry,
          asynchronous: rendersAsynchronously,
        ) { entry in
          resolvedSymbolsByKey[drawing.key(for: entry)]
        }
        return
      }

      let copies = drawing.gridCopies(offsets: offsets, visibleBounds: { entry in
        guard case let .generated(p, _) = entry,
              let symbolSize = picturesByKey[key(for: entry, in: pictures)]?.size
              // Shapes without a picture are drawn as usual.
              ?? resolvedSymbolsByKey[drawing.key(for: entry)]?.size else { return .null }

        let radius = hypot(symbolSize.width, symbolSize.height) * 0.5 * abs(p.scale) * max(
          abs(p.scaleX),
          abs(p.scaleY),
        ) + 2
        return showsCollisionShapes ? .infinite : CGRect(
          origin: CGPoint(x: -wrappedOffset.width, y: -wrappedOffset.height), size: drawSize,
        ).insetBy(dx: -radius, dy: -radius)
      })
      let wrappedGrid = !drawing.gridBands.isEmpty && offsets.count > 1
      let vectorSymbolsByID: [UUID: Symbol] = symbols.reduce(into: [:]) { acc, sym in
        if sym.hasVectorGraphic { acc[sym.id] = sym }
      }
      for index in 0..<(wrappedGrid ? copies.count : orderedRenderEntries.count) {
        let entry = orderedRenderEntries[wrappedGrid ? copies[index].index : index]
        switch entry {
        case let .generated(placedSymbol, _):
          let resolvedSymbolKey = key(for: entry, in: pictures)
          let picture = picturesByKey[resolvedSymbolKey]
          let vectorSym = picture == nil ? vectorSymbolsByID[placedSymbol.renderSymbolId] : nil
          let resolvedSymbol = vectorSym == nil ? resolvedSymbolsByKey[resolvedSymbolKey] : nil
          guard picture != nil || vectorSym != nil || resolvedSymbol != nil else { continue }

          let refSize = picture?.size ?? vectorSym?.resolvedVectorGraphic()?.size ?? resolvedSymbol?.size ?? .zero
          let maxAxisScale = abs(placedSymbol.scale) * max(abs(placedSymbol.scaleX), abs(placedSymbol.scaleY))
          let visualHalfDiagonal = hypot(refSize.width, refSize.height) * 0.5 * maxAxisScale + 2
          let baseX = wrappedOffset.width + placedSymbol.position.x
          let baseY = wrappedOffset.height + placedSymbol.position.y

          for copyIndex in 0..<(wrappedGrid ? 1 : offsets.count) {
            let wrapOffset = wrappedGrid ? copies[index].offset : offsets[copyIndex]
            // Cull off-screen wrap copies so interior symbols draw once instead of 9 times.
            if !wrappedGrid, offsets.count > 1, showsCollisionShapes == false {
              let drawnX = wrapOffset.x + baseX
              let drawnY = wrapOffset.y + baseY
              if drawnX + visualHalfDiagonal < 0 ||
                drawnX - visualHalfDiagonal > drawSize.width ||
                drawnY + visualHalfDiagonal < 0 ||
                drawnY - visualHalfDiagonal > drawSize.height {
                continue
              }
            }

            var symbolContext = context
            if placedSymbol.blendMode != .normal {
              symbolContext.blendMode = placedSymbol.blendMode.graphicsBlendMode
            }
            if placedSymbol.opacity < 1 {
              symbolContext.opacity *= max(0, placedSymbol.opacity)
            }
            if let symbolEmphasis {
              symbolContext.opacity *= symbolEmphasis.opacity(
                placedSymbolID: placedSymbol.symbolId,
                drawnSymbolID: placedSymbol.renderSymbolId,
              )
            }
            symbolContext.translateBy(
              x: wrapOffset.x + wrappedOffset.width,
              y: wrapOffset.y + wrappedOffset.height,
            )

            if let clipRect = placedSymbol.clipRect {
              symbolContext.clip(to: Path(clipRect))
            }
            symbolContext.translateBy(x: placedSymbol.position.x, y: placedSymbol.position.y)
            symbolContext.rotate(by: .radians(placedSymbol.rotationRadians))
            symbolContext.scaleBy(
              x: placedSymbol.scale * placedSymbol.scaleX,
              y: placedSymbol.scale * placedSymbol.scaleY,
            )
            if let tint = placedSymbol.tint { symbolContext.applyPlacementTint(tint) }
            if let picture {
              picture.draw(in: symbolContext)
            } else if let vectorSym {
              if let graphic = vectorSym.resolvedVectorGraphic(for: placedSymbol.context(in: drawSize)) {
                graphic.draw(in: &symbolContext)
              }
            } else if let symbol = resolvedSymbol {
              symbolContext.draw(symbol, at: .zero, anchor: .center)
            }

            if showsCollisionShapes,
               let overlayShape = overlayShapesBySymbolID[placedSymbol.renderSymbolId] {
              CollisionOverlayRenderer.draw(overlayShape: overlayShape, in: &symbolContext)
            }
          }
        case let .pinned(pinnedSymbol, _):
          let picture = picturesByKey[entry.symbolKey]
          let symbol = resolvedSymbolsByKey[entry.symbolKey]
          guard let symbolSize = picture?.size ?? symbol?.size else { continue }

          let resolvedPosition = pinnedSymbol.resolvedPosition(in: drawSize)
          let visualHalfDiagonal = hypot(symbolSize.width, symbolSize.height) * 0.5 * abs(pinnedSymbol.scale) + 2

          for wrapOffset in offsets {
            if offsets.count > 1 {
              let drawnX = wrapOffset.x + resolvedPosition.x
              let drawnY = wrapOffset.y + resolvedPosition.y
              if drawnX + visualHalfDiagonal < 0 ||
                drawnX - visualHalfDiagonal > drawSize.width ||
                drawnY + visualHalfDiagonal < 0 ||
                drawnY - visualHalfDiagonal > drawSize.height {
                continue
              }
            }

            var symbolContext = context
            if let symbolEmphasis {
              symbolContext.opacity *= symbolEmphasis.opacity(
                placedSymbolID: pinnedSymbol.id,
                drawnSymbolID: pinnedSymbol.id,
              )
            }
            symbolContext.translateBy(x: wrapOffset.x, y: wrapOffset.y)
            symbolContext.translateBy(x: resolvedPosition.x, y: resolvedPosition.y)
            symbolContext.rotate(by: pinnedSymbol.rotation)
            symbolContext.scaleBy(x: pinnedSymbol.scale, y: pinnedSymbol.scale)
            if let picture {
              picture.draw(in: symbolContext)
            } else if let symbol {
              symbolContext.draw(symbol, at: .zero, anchor: .center)
            }

            if showsCollisionShapes,
               let overlayShape = overlayShapesByPinnedSymbolID[pinnedSymbol.id] {
              CollisionOverlayRenderer.draw(overlayShape: overlayShape, in: &symbolContext)
            }
          }
        }
      }
    } symbols: {
      ForEach(canvasSymbols) { item in
        content(for: item, highlighted: highlightedRenderSymbolIDs).tag(item.tag)
      }
    }
    .frame(width: size.width, height: size.height)
    .clipped()
  }

  private func key(for entry: SnapshotRenderEntry, in pictures: LayerPictures?) -> SnapshotRenderSymbolKey {
    if case let .generated(placement, _) = entry, let key = pictures?.flipBookKey(for: placement) { return key }
    return drawing.key(for: entry)
  }

  private func content(for item: SnapshotLayerDrawing.CanvasSymbol, highlighted ids: Set<UUID>) -> AnyView {
    switch item.id {
    case let .generated(id):
      return highlighted(drawing.symbols[item.index].makeView(), when: ids.contains(id))
    case let .generatedVariant(id, _):
      let variant = drawing.variants[item.index]
      return highlighted(variant.symbol.makeView(context: variant.context), when: ids.contains(id))
    case let .pinned(id):
      return highlighted(drawing.pinnedSymbols[item.index].makeView(), when: highlightedSymbolIDs.contains(id))
    }
  }

  private func highlighted(_ content: some View, when active: Bool) -> AnyView {
    guard active else { return AnyView(content) }

    return AnyView(content.overlay {
      RoundedRectangle(cornerRadius: 6, style: .continuous)
        .stroke(Color.accentColor.opacity(0.9), lineWidth: 2)
        .padding(1)
    })
  }
}

/// Keeps a set of symbols at full opacity and dims every other symbol.
struct SnapshotSymbolEmphasis: Hashable {
  /// Placed or drawn symbol identifiers that stay at full opacity.
  var symbolIDs: Set<UUID>
  /// Opacity multiplier for every other symbol.
  var dimmedOpacity: Double

  /// Opacity multiplier for one drawn symbol occurrence.
  func opacity(placedSymbolID: UUID, drawnSymbolID: UUID) -> Double {
    symbolIDs.contains(placedSymbolID) || symbolIDs.contains(drawnSymbolID) ? 1 : dimmedOpacity
  }
}

/// Canvas symbol tag for a generated leaf symbol or a pinned symbol.
enum SnapshotRenderSymbolKey: Hashable {
  case generated(UUID)
  case generatedVariant(UUID, Int)
  case pinned(UUID)
}

/// One generated placement or pinned symbol in a layer's draw list.
enum SnapshotRenderEntry {
  case generated(SnapshotPlacementDescriptor, placementSequence: Int)
  case pinned(PinnedSymbol, sourceOrder: Int)

  var symbolKey: SnapshotRenderSymbolKey {
    switch self {
    case let .generated(placedSymbol, _):
      .generated(placedSymbol.renderSymbolId)
    case let .pinned(pinnedSymbol, _):
      .pinned(pinnedSymbol.id)
    }
  }

  var renderOrder: RenderOrderKey {
    switch self {
    case let .generated(placedSymbol, placementSequence):
      RenderOrderKey(
        zIndex: placedSymbol.zIndex,
        layerOrder: RenderOrderLayer.generated.rawValue,
        sourceOrder: placedSymbol.sourceOrder,
        placementSequence: placementSequence,
      )
    case let .pinned(pinnedSymbol, sourceOrder):
      RenderOrderKey(
        zIndex: pinnedSymbol.zIndex,
        layerOrder: RenderOrderLayer.pinned.rawValue,
        sourceOrder: sourceOrder,
        placementSequence: sourceOrder,
      )
    }
  }
}

/// Merges a layer's placements and pinned symbols into back-to-front draw order.
///
/// Rendering and hit testing both use this order, so the topmost hit is the symbol drawn last.
func makeOrderedSnapshotRenderEntries(
  placements: [SnapshotPlacementDescriptor],
  pinnedSymbols: [PinnedSymbol],
) -> [SnapshotRenderEntry] {
  let generatedEntries = placements.enumerated().map { placementSequence, placedSymbol in
    SnapshotRenderEntry.generated(placedSymbol, placementSequence: placementSequence)
  }
  let pinnedEntries = pinnedSymbols.enumerated().map { sourceOrder, pinnedSymbol in
    SnapshotRenderEntry.pinned(pinnedSymbol, sourceOrder: sourceOrder)
  }

  return ShapePlacementOrdering.ordered(generatedEntries + pinnedEntries) { _, entry in
    entry.renderOrder
  }
}
