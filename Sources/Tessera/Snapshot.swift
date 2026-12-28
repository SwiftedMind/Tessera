// By Dennis Müller

import CoreGraphics
import SwiftUI
import TesseraCore
import TesseraPlacementEngines

/// Optional debug overlays for snapshot-backed rendering.
public struct TesseraDebugOverlay: Hashable, Sendable {
  /// Whether collision-shape overlays should be drawn.
  public var showsCollisionShapes: Bool
  /// Effective opacity for mosaic-mask overlays, or `nil` when disabled.
  public var mosaicMaskOpacity: Double?
  /// Symbol identifiers whose rendered occurrences should be highlighted.
  public var highlightedSymbolIDs: Set<UUID>

  /// Creates a debug overlay configuration.
  public init(
    showsCollisionShapes: Bool = false,
    mosaicMaskOpacity: Double? = nil,
    highlightedSymbolIDs: Set<UUID> = [],
  ) {
    self.showsCollisionShapes = showsCollisionShapes
    self.mosaicMaskOpacity = mosaicMaskOpacity.flatMap { opacity in
      guard opacity.isFinite else { return nil }

      return max(0, min(opacity, 1))
    }
    self.highlightedSymbolIDs = highlightedSymbolIDs
  }

  /// No debug overlay.
  public static let none = Self()
  /// Renders collision-shape overlays for symbols and pinned symbols.
  public static let collisionShapes = Self(showsCollisionShapes: true)
  /// Renders translucent fills for each effective mosaic mask.
  public static func mosaicMasks(opacity: Double = 0.18) -> Self {
    Self(mosaicMaskOpacity: opacity)
  }

  /// Renders collision shapes and translucent mosaic masks together.
  public static func collisionShapesAndMosaicMasks(opacity: Double = 0.18) -> Self {
    Self(showsCollisionShapes: true, mosaicMaskOpacity: opacity)
  }
}

/// Deterministic identity for a computed Tessera snapshot.
public struct TesseraFingerprint: Hashable, Sendable {
  /// Raw fingerprint value.
  public var rawValue: UInt64

  /// Creates a fingerprint from a raw value.
  public init(rawValue: UInt64) {
    self.rawValue = rawValue
  }
}

/// Progress events emitted while computing a `TesseraSnapshot`.
public enum TesseraComputationEvent: Sendable {
  /// Snapshot planning started.
  case started
  /// Mosaic mask coverage is being prepared.
  case preparingMasks(completed: Int, total: Int)
  /// Mosaic placement layers are being computed.
  case placingMosaics(completed: Int, total: Int)
  /// Base-layer placement is being computed.
  case placingBaseSymbols
  /// Final snapshot is available.
  case completed(TesseraSnapshot)
}

/// A fully prepared, reusable Tessera render snapshot.
public struct TesseraSnapshot: @unchecked Sendable {
  /// Rendering mode this snapshot was computed for.
  public var mode: Mode
  /// Resolved canvas or tile size.
  public var size: CGSize
  /// Strict compatibility fingerprint.
  public var fingerprint: TesseraFingerprint

  var requestKey: SnapshotRequestKey
  var renderModel: SnapshotRenderModel
  /// How many tiles lie side by side in this snapshot, each with its own arrangement.
  public internal(set) var repeats = SIMD2(1, 1)

  /// The size of one tile. Smaller than `size` when the snapshot varies its repeats.
  public var tileSize: CGSize {
    CGSize(width: size.width / CGFloat(repeats.x), height: size.height / CGFloat(repeats.y))
  }
}

/// Renders a precomputed `TesseraSnapshot` without re-running placement.
public struct TesseraSnapshotView: View {
  /// Snapshot to render.
  public var snapshot: TesseraSnapshot
  /// Whether drawing should use asynchronous `Canvas` rendering.
  public var rendersAsynchronously: Bool
  /// Optional debug overlay rendered beneath symbols.
  public var debugOverlay: TesseraDebugOverlay
  /// Symbols kept at full opacity while all others are dimmed, set through `emphasizingSymbols(_:dimmedOpacity:)`.
  var symbolEmphasis: SnapshotSymbolEmphasis?
  /// Drawn in place of the symbols they show.
  private var pictures: [LivePictureStore.Layer: LayerPictures] = [:]
  private var symbolImageScale: CGFloat?

  /// Resolve ready images once per visible symbol or variant instead of mounting their
  /// SwiftUI views. Use the same pixels per point the views would request, including
  /// the current zoom. A nil scale, a missing image or a debug highlight uses the original view.
  public func usingSymbolImages(at scale: CGFloat?) -> Self {
    var copy = self
    copy.symbolImageScale = scale
    return copy
  }

  init(snapshot: TesseraSnapshot, pictures: [LivePictureStore.Layer: LayerPictures]) {
    self.init(snapshot: snapshot)
    self.pictures = pictures
  }

  /// Creates a snapshot-backed render view.
  public init(
    snapshot: TesseraSnapshot,
    rendersAsynchronously: Bool = false,
    debugOverlay: TesseraDebugOverlay = .none,
  ) {
    self.snapshot = snapshot
    self.rendersAsynchronously = rendersAsynchronously
    self.debugOverlay = debugOverlay
  }

  @Environment(\.displayScale) private var displayScale

  private func preparedPictures() -> [LivePictureStore.Layer: LayerPictures] {
    guard let scale = symbolImageScale, scale.isFinite, scale > 0, displayScale.isFinite, displayScale > 0,
          pictures.isEmpty, debugOverlay.highlightedSymbolIDs.isEmpty else { return pictures }

    return snapshot.renderModel.symbolImages(at: scale, displayScale: displayScale)
  }

  public var body: some View {
    let pictures = preparedPictures()
    switch snapshot.mode {
    case .tile:
      SnapshotStaticCanvasView(
        snapshot: snapshot,
        rendersAsynchronously: rendersAsynchronously,
        debugOverlay: debugOverlay,
        symbolEmphasis: symbolEmphasis,
        pictures: pictures,
      )
      .frame(width: snapshot.size.width, height: snapshot.size.height)

    case .canvas:
      SnapshotStaticCanvasView(
        snapshot: snapshot,
        rendersAsynchronously: rendersAsynchronously,
        debugOverlay: debugOverlay,
        symbolEmphasis: symbolEmphasis,
        pictures: pictures,
      )
      .frame(width: snapshot.size.width, height: snapshot.size.height)

    case let .tiled(tileSize):
      SnapshotTiledCanvasView(
        tileSize: tileSize,
        tileView: SnapshotStaticCanvasView(
          snapshot: snapshot,
          rendersAsynchronously: rendersAsynchronously,
          debugOverlay: debugOverlay,
          symbolEmphasis: symbolEmphasis,
          pictures: pictures,
        )
        .frame(width: tileSize.width, height: tileSize.height),
        rendersAsynchronously: rendersAsynchronously,
      )
    }
  }
}

public extension TesseraSnapshotView {
  /// Returns a copy that dims every symbol except the ones in `symbolIDs`.
  ///
  /// A generated placement stays at full opacity when `symbolIDs` contains its drawn leaf symbol or its placed
  /// choice symbol, the `symbolID` or `placedSymbolID` of a `TesseraSymbolHit`. Pinned symbols match by
  /// `PinnedSymbol.id`. Pass an empty set to draw every symbol normally.
  ///
  /// - Parameters:
  ///   - symbolIDs: Identifiers of the symbols that stay at full opacity.
  ///   - dimmedOpacity: Opacity multiplier for all other symbols, clamped to `0...1`.
  func emphasizingSymbols(_ symbolIDs: Set<UUID>, dimmedOpacity: Double = 0.25) -> TesseraSnapshotView {
    var view = self
    view.symbolEmphasis = symbolIDs.isEmpty ? nil : SnapshotSymbolEmphasis(
      symbolIDs: symbolIDs,
      dimmedOpacity: dimmedOpacity.isFinite ? max(0, min(dimmedOpacity, 1)) : 1,
    )
    return view
  }
}

public extension TesseraDebugOverlay {
  /// Returns the effective opacity for mosaic-mask overlays, or `nil` when disabled.
  var resolvedMosaicMaskOpacity: Double? {
    mosaicMaskOpacity
  }

  /// Returns a copy that adds collision overlays when requested.
  func addingCollisionShapesIfNeeded(_ isEnabled: Bool) -> TesseraDebugOverlay {
    guard isEnabled else { return self }

    var overlay = self
    overlay.showsCollisionShapes = true
    return overlay
  }

  /// Returns a copy that highlights the provided symbol identifiers.
  func addingHighlightedSymbolIDs(_ symbolIDs: Set<UUID>) -> TesseraDebugOverlay {
    guard symbolIDs.isEmpty == false else { return self }

    var overlay = self
    overlay.highlightedSymbolIDs.formUnion(symbolIDs)
    return overlay
  }
}
