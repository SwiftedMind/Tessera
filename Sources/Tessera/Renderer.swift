// By Dennis Müller

import CoreGraphics
import Foundation
import ImageIO
import SwiftUI
import TesseraCore
import TesseraPlacementEngines
import UniformTypeIdentifiers

/// Snapshot-first Tessera renderer that supports compute-once/render-many workflows.
public struct TesseraRenderer: Sendable {
  /// Replay saved moves, copies and replacements on the placement worker, before measuring and growing Fit.
  /// Return the supplied snapshot with placement edits applied. Indices belong to that snapshot alone.
  public enum PlacementAdjustment: Sendable {
    /// Edit only the base. Additional layers don't exist yet. They will use the edited
    /// placements as their obstacles, anchor points and clipping shapes.
    case base(@Sendable (TesseraSnapshot) -> TesseraSnapshot)
    /// Edit any layer after all placements have been generated, keeping the other layers in place.
    case all(@Sendable (TesseraSnapshot) -> TesseraSnapshot)
  }

  /// Called with the placed and edited artwork, before Fit records it. Use this to
  /// prepare costly drawings for the resolved copies. Return once they are ready.
  public typealias ArtworkPreparation = @MainActor @Sendable (TesseraSnapshot) async -> Void

  /// Pattern used for snapshot computation.
  public var pattern: Pattern

  private let computationActor = SnapshotComputationActor()

  /// Creates a renderer for the provided pattern.
  public init(_ pattern: Pattern) {
    self.pattern = pattern
  }

  /// Computes a reusable snapshot for the given render inputs.
  public func makeSnapshot(
    mode: Mode,
    seed: Seed = .automatic,
    region: Region = .rectangle,
    regionRendering: RegionRendering = .clipped,
    pinnedSymbols: [PinnedSymbol] = [],
  ) async throws -> TesseraSnapshot {
    try await makeSnapshot(mode: mode, seed: seed, region: region, regionRendering: regionRendering,
                           pinnedSymbols: pinnedSymbols, adjustingPlacements: nil)
  }

  /// Apply placement edits and prepare the resolved artwork before measuring Fit.
  public func makeSnapshot(
    mode: Mode,
    seed: Seed = .automatic,
    region: Region = .rectangle,
    regionRendering: RegionRendering = .clipped,
    pinnedSymbols: [PinnedSymbol] = [],
    adjustingPlacements adjustment: PlacementAdjustment? = nil,
    fitMeasurements measurements: FitMeasurements.Use? = nil,
    preparingArtwork prepare: ArtworkPreparation? = nil,
  ) async throws -> TesseraSnapshot {
    let pattern = pattern
    let computationActor = computationActor
    let resolvedSize = try resolveSize(for: mode)
    let resolvedSeed = resolveSeed(seed)

    return try await computationActor.compute(
      pattern: pattern,
      mode: mode,
      resolvedSize: resolvedSize,
      resolvedSeed: resolvedSeed,
      region: region,
      regionRendering: regionRendering,
      pinnedSymbols: pinnedSymbols,
      adjustment: adjustment,
      measurements: measurements,
      preparingArtwork: prepare,
    ) { _ in }
  }

  /// Re-plans additional layers against the edited base placements in `snapshot` so `.avoidPreviousLayers` layers
  /// respond to manual moves, copies, substitutions, and transforms applied after initial planning.
  public func rebuildAdditionalLayers(
    in snapshot: TesseraSnapshot,
    mode: Mode,
    seed: Seed = .automatic,
    region: Region = .rectangle,
    regionRendering: RegionRendering = .clipped,
    pinnedSymbols: [PinnedSymbol] = [],
  ) async throws -> TesseraSnapshot {
    guard pattern.additionalLayers.isEmpty == false else { return snapshot }

    let resolvedSize = try resolveSize(for: mode)
    let resolvedSeed = resolveSeed(seed)
    let planner = MosaicPlacementPlanner(
      inputs: .init(
        pattern: pattern,
        mode: mode,
        resolvedSize: resolvedSize,
        resolvedSeed: resolvedSeed,
        region: region,
        regionRendering: regionRendering,
        pinnedSymbols: pinnedSymbols,
      ),
    )
    return try await planner.rebuildAdditionalLayers(in: snapshot)
  }

  /// Computes a reusable snapshot while emitting progress events.
  public func makeSnapshotEvents(
    mode: Mode,
    seed: Seed = .automatic,
    region: Region = .rectangle,
    regionRendering: RegionRendering = .clipped,
    pinnedSymbols: [PinnedSymbol] = [],
  ) -> AsyncThrowingStream<TesseraComputationEvent, Error> {
    makeSnapshotEvents(mode: mode, seed: seed, region: region, regionRendering: regionRendering,
                       pinnedSymbols: pinnedSymbols, adjustingPlacements: nil)
  }

  /// Emit progress while editing placements and preparing the artwork for Fit.
  public func makeSnapshotEvents(
    mode: Mode,
    seed: Seed = .automatic,
    region: Region = .rectangle,
    regionRendering: RegionRendering = .clipped,
    pinnedSymbols: [PinnedSymbol] = [],
    adjustingPlacements adjustment: PlacementAdjustment? = nil,
    fitMeasurements measurements: FitMeasurements.Use? = nil,
    preparingArtwork prepare: ArtworkPreparation? = nil,
  ) -> AsyncThrowingStream<TesseraComputationEvent, Error> {
    let pattern = pattern
    let computationActor = computationActor
    return AsyncThrowingStream { continuation in
      let continuationBox = EventContinuationBox(continuation)
      let resolvedSize: CGSize
      do {
        resolvedSize = try resolveSize(for: mode)
      } catch {
        continuation.finish(throwing: error)
        return
      }
      let resolvedSeed = resolveSeed(seed)

      let task = Task {
        do {
          _ = try await computationActor.compute(
            pattern: pattern,
            mode: mode,
            resolvedSize: resolvedSize,
            resolvedSeed: resolvedSeed,
            region: region,
            regionRendering: regionRendering,
            pinnedSymbols: pinnedSymbols,
            adjustment: adjustment,
            measurements: measurements,
            preparingArtwork: prepare,
          ) { event in
            continuationBox.continuation.yield(event)
          }
          continuationBox.continuation.finish()
        } catch is CancellationError {
          continuationBox.continuation.finish()
        } catch {
          continuationBox.continuation.finish(throwing: error)
        }
      }
      continuation.onTermination = { _ in
        task.cancel()
      }
    }
  }
}

@MainActor
public extension TesseraRenderer {
  /// Exports the same finite artwork shown by `TesseraCompositionView` as a PNG.
  @discardableResult
  func exportPNG(composition: TesseraComposition, options: ExportOptions) throws -> URL {
    try validate(snapshot: composition.snapshot)
    return try renderPNG(
      content: TesseraCompositionView(composition),
      pageSize: composition.size,
      options: options,
    )
  }

  /// Exports the same finite artwork shown by `TesseraCompositionView` as a vector-friendly PDF.
  @discardableResult
  func exportPDF(composition: TesseraComposition, options: ExportOptions) throws -> URL {
    try validate(snapshot: composition.snapshot)
    return try renderPDF(
      content: TesseraCompositionView(composition),
      pageSize: options.pageSize ?? composition.size,
      sourceSize: composition.size,
      options: options,
    )
  }

  /// Exports a precomputed snapshot in PNG or PDF format.
  @discardableResult
  func export(
    _ format: ExportFormat,
    snapshot: TesseraSnapshot,
    options: ExportOptions,
  ) throws -> URL {
    try validate(snapshot: snapshot)

    switch format {
    case .png:
      return try renderPNG(
        content: TesseraSnapshotView(
          snapshot: snapshot,
          debugOverlay: options.render.showsCollisionOverlay ? .collisionShapes : .none,
        ),
        pageSize: snapshot.size,
        options: options,
      )
    case .pdf:
      return try renderPDF(snapshot: snapshot, options: options)
    }
  }
}

extension TesseraRenderer {
  func resolveSeed(_ seed: Seed) -> UInt64 {
    switch seed {
    case .automatic:
      pattern.placementSeed ?? Pattern.randomSeed()
    case let .fixed(value):
      value
    }
  }
}

private extension TesseraRenderer {
  func resolveSize(for mode: Mode) throws -> CGSize {
    switch mode {
    case let .tile(size), let .tiled(tileSize: size):
      return size
    case let .canvas(size, _):
      guard let size else { throw RenderError.missingCanvasSize }

      return size
    }
  }

  func validate(snapshot: TesseraSnapshot) throws {
    let expectedFingerprint = TesseraFingerprint(
      rawValue: TesseraFingerprintBuilder.fingerprint(
        pattern: pattern,
        requestKey: snapshot.requestKey,
      ),
    )
    guard expectedFingerprint == snapshot.fingerprint else {
      throw RenderError.snapshotFingerprintMismatch
    }
  }

  @MainActor
  func renderPNG(
    content: some View,
    pageSize: CGSize,
    options: ExportOptions,
  ) throws -> URL {
    let destinationURL = resolvedOutputURL(
      directory: options.directory,
      fileName: options.fileName,
      fileExtension: "png",
    )
    let rendererContent = makeRendererContent(
      artwork: content,
      options: options,
      pageSize: pageSize,
    )
    let renderer = ImageRenderer(content: rendererContent)
    renderer.proposedSize = ProposedViewSize(pageSize)
    renderer.scale = options.render.resolvedScale(contentSize: pageSize)
    renderer.isOpaque = options.render.isOpaque
    renderer.colorMode = options.render.colorMode

    guard let cgImage = renderer.cgImage else {
      throw RenderError.failedToCreateImage
    }
    guard let destination = CGImageDestinationCreateWithURL(
      destinationURL as CFURL,
      UTType.png.identifier as CFString,
      1,
      nil,
    ) else {
      throw RenderError.failedToCreateDestination
    }

    CGImageDestinationAddImage(destination, cgImage, nil)
    guard CGImageDestinationFinalize(destination) else {
      throw RenderError.failedToFinalizeDestination
    }

    return destinationURL
  }

  @MainActor
  func renderPDF(
    snapshot: TesseraSnapshot,
    options: ExportOptions,
  ) throws -> URL {
    let pageSize = options.pageSize ?? snapshot.size
    if let tile = options.tile, tile.width > 0, tile.height > 0 {
      // SwiftUI lays out whole points. Draw past a fractional page and let the page trim the rest.
      let drawnSize = CGSize(width: ceil(pageSize.width), height: ceil(pageSize.height))
      return try renderPDF(
        content: RepeatedSnapshotView(snapshot: snapshot, size: drawnSize, tile: tile),
        pageSize: pageSize,
        drawnSize: drawnSize,
        sourceSize: pageSize,
        options: options,
      )
    }
    return try renderPDF(
      content: TesseraSnapshotView(
        snapshot: snapshot,
        debugOverlay: options.render.showsCollisionOverlay ? .collisionShapes : .none,
      ),
      pageSize: pageSize,
      sourceSize: snapshot.size,
      options: options,
    )
  }

  @MainActor
  func renderPDF(
    content: some View,
    pageSize: CGSize,
    drawnSize: CGSize? = nil,
    sourceSize: CGSize,
    options: ExportOptions,
  ) throws -> URL {
    let destinationURL = resolvedOutputURL(
      directory: options.directory,
      fileName: options.fileName,
      fileExtension: "pdf",
    )
    var mediaBox = CGRect(origin: .zero, size: pageSize)
    let drawnSize = drawnSize ?? pageSize

    guard
      let consumer = CGDataConsumer(url: destinationURL as CFURL),
      let context = CGContext(consumer: consumer, mediaBox: &mediaBox, nil)
    else {
      throw RenderError.failedToCreateDestination
    }

    let rendererContent = makeRendererContent(
      artwork: content,
      options: options,
      pageSize: drawnSize,
    )
    let renderer = ImageRenderer(content: rendererContent)
    renderer.proposedSize = ProposedViewSize(drawnSize)
    renderer.scale = options.render.resolvedScale(contentSize: sourceSize)
    renderer.isOpaque = options.render.isOpaque
    renderer.colorMode = options.render.colorMode

    let rasterizationScale = options.render.resolvedScale(contentSize: sourceSize)
    renderer.render(rasterizationScale: rasterizationScale) { _, render in
      context.beginPDFPage(nil)
      // Pages grow from the bottom. Keep the top edge in place.
      context.translateBy(x: 0, y: pageSize.height - drawnSize.height)
      render(context)
      context.endPDFPage()
      context.closePDF()
    }

    return destinationURL
  }

  func resolvedOutputURL(directory: URL, fileName: String, fileExtension: String) -> URL {
    let baseName = (fileName as NSString).deletingPathExtension
    return directory
      .appending(path: baseName)
      .appendingPathExtension(fileExtension)
  }

  @MainActor
  func makeRendererContent(
    artwork: some View,
    options: ExportOptions,
    pageSize: CGSize,
  ) -> AnyView {
    let content = SnapshotExportRenderView(
      pageSize: pageSize,
      backgroundColor: options.backgroundColor,
      content: artwork,
    )
    if let colorScheme = options.colorScheme {
      return AnyView(content.environment(\.colorScheme, colorScheme))
    } else {
      return AnyView(content)
    }
  }
}

/// A page covered by a pattern.
private struct RepeatedSnapshotView: View {
  var snapshot: TesseraSnapshot
  var size: CGSize
  var tile: CGRect

  /// A mask ends at its tile, so those designs can only repeat tile by tile.
  private var hasMasks: Bool {
    let model = snapshot.renderModel
    return model.regionRendering == .clipped && (model.region.isPolygon || model.region.isAlphaMask)
      || !model.mosaics.isEmpty
      || ([model.baseDrawing] + model.additionalLayers.map(\.drawing)).contains(where: \.hasClippedPlacements)
      || model.additionalLayers.contains { $0.clipMaskPath != nil }
  }

  var body: some View {
    let scale = tile.width / snapshot.size.width
    if !hasMasks, let composition = try? TesseraComposition(
      snapshot: snapshot, size: size, scale: scale, origin: tile.origin, includePatternLayers: true,
    ) {
      TesseraCompositionView(composition)
    } else {
      let page = CGRect(
        x: -tile.minX / scale, y: -tile.minY / scale, width: size.width / scale, height: size.height / scale,
      )
      let offsets = ShapePlacementWrapping.wrapOffsets(
        for: snapshot.size, edgeBehavior: snapshot.renderModel.edgeBehavior, covering: page,
      )
      .filter { page.intersects(CGRect(origin: $0, size: snapshot.size)) }
      ZStack(alignment: .topLeading) {
        ForEach(offsets.indices, id: \.self) { index in
          TesseraSnapshotView(snapshot: snapshot)
            .scaleEffect(scale, anchor: .topLeading)
            .offset(x: tile.minX + offsets[index].x * scale, y: tile.minY + offsets[index].y * scale)
        }
      }
      .frame(width: size.width, height: size.height, alignment: .topLeading)
    }
  }
}

private struct SnapshotExportRenderView<Content: View>: View {
  var pageSize: CGSize
  var backgroundColor: Color?
  var content: Content

  var body: some View {
    ZStack {
      if let backgroundColor {
        backgroundColor
      }
      content
    }
    .frame(width: pageSize.width, height: pageSize.height)
    .clipped()
  }
}

/// Actor that serializes snapshot computations and drops stale completions.
actor SnapshotComputationActor {
  private var activeComputationID: UInt64 = 0
  private var activeComputationTask: Task<TesseraSnapshot, Error>?

  func compute(
    pattern: Pattern,
    mode: Mode,
    resolvedSize: CGSize,
    resolvedSeed: UInt64,
    region: Region,
    regionRendering: RegionRendering,
    pinnedSymbols: [PinnedSymbol],
    adjustment: TesseraRenderer.PlacementAdjustment? = nil,
    measurements: TesseraRenderer.FitMeasurements.Use? = nil,
    preparingArtwork prepare: TesseraRenderer.ArtworkPreparation? = nil,
    onEvent: @escaping @Sendable (TesseraComputationEvent) -> Void,
  ) async throws -> TesseraSnapshot {
    activeComputationID &+= 1
    let computationID = activeComputationID
    onEvent(.started)
    activeComputationTask?.cancel()

    let planner = MosaicPlacementPlanner(
      inputs: .init(
        pattern: pattern,
        mode: mode,
        resolvedSize: resolvedSize,
        resolvedSeed: resolvedSeed,
        region: region,
        regionRendering: regionRendering,
        pinnedSymbols: pinnedSymbols,
      ),
    )
    let computationTask = Task {
      try await planner.makeSnapshot(adjustment: adjustment, measurements: measurements,
                                     preparingArtwork: prepare, onEvent: onEvent)
    }
    activeComputationTask = computationTask

    do {
      let snapshot = try await withTaskCancellationHandler {
        try await computationTask.value
      } onCancel: {
        computationTask.cancel()
      }
      guard computationID == activeComputationID else {
        throw CancellationError()
      }

      onEvent(.completed(snapshot))
      if computationID == activeComputationID {
        activeComputationTask = nil
      }
      return snapshot
    } catch {
      if computationID == activeComputationID {
        activeComputationTask = nil
      }
      throw error
    }
  }
}

/// Sendable box used to yield stream events from async tasks safely.
private final class EventContinuationBox: @unchecked Sendable {
  var continuation: AsyncThrowingStream<TesseraComputationEvent, Error>.Continuation

  init(_ continuation: AsyncThrowingStream<TesseraComputationEvent, Error>.Continuation) {
    self.continuation = continuation
  }
}
