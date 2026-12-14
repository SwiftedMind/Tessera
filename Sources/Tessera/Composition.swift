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
  public let effect: Effect?
  /// Keep whole copies by their final center in output points, including pinned copies.
  /// This runs after spacing, so changing the boundary never rearranges the pattern.
  public var includesCenter: (@Sendable (CGPoint) -> Bool)?

  /// Supports one unmasked rectangular layer with optional pins. Reject unsupported clips up front.
  public init(
    snapshot: TesseraSnapshot,
    size: CGSize,
    scale: CGFloat = 1,
    origin: CGPoint = .zero,
    effect: Effect? = nil,
  ) throws {
    let model = snapshot.renderModel
    guard case .rectangle = model.region,
          model.additionalLayers.isEmpty, model.mosaics.isEmpty,
          !model.baseDrawing.hasClippedPlacements else {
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
    let placements = model.baseDrawing.entries.count
    if case .seamlessWrapping = model.edgeBehavior, columns * rows * CGFloat(placements) > 1_000_000 {
      throw Error.excessiveRepetition
    }

    self.snapshot = snapshot
    self.size = size
    self.scale = scale
    self.origin = origin
    self.effect = effect
  }
}

/// Displays the exact logical output frame used by composition export.
/// Fit the resulting view to the preview after layout to keep content coordinates unchanged.
public struct TesseraCompositionView: View {
  @State private var geometry = TesseraComposition.GeometryCache()
  public let composition: TesseraComposition
  public let rendersAsynchronously: Bool

  public init(_ composition: TesseraComposition, rendersAsynchronously: Bool = false) {
    self.composition = composition
    self.rendersAsynchronously = rendersAsynchronously
  }

  public var body: some View {
    let model = composition.snapshot.renderModel
    SnapshotPlacementCanvasView(
      drawing: model.baseDrawing,
      size: composition.size,
      edgeBehavior: .finite,
      offset: model.baseOffset,
      clipPath: nil,
      rendersAsynchronously: rendersAsynchronously,
      showsCollisionShapes: false,
      highlightedSymbolIDs: [],
      symbolEmphasis: nil,
      composition: composition,
      compositionGeometry: geometry,
    )
  }
}
