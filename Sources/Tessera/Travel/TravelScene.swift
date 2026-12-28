// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
import TesseraCore

/// A pattern reduced to what can travel: its drawings, and where each shape sits in the repeat.
///
/// Read one with `TravelReader`. The two scenes of a journey can come from entirely different patterns.
public struct TravelScene: Sendable {
  typealias Point = SIMD2<Double>

  /// One placed shape. Repeats of it always move together.
  struct Body {
    var layer: Int
    var artwork: TravelArtwork
    /// Measured from the center of the tile, which is also the center of the view.
    var center: Point
    var angle: Double
    /// Points per unit of the artwork. A negative width is a mirror image.
    var scale: Point
    var opacity: Double
    /// How it blends with other shapes of its layer.
    var blendMode = TesseraBlendMode.normal
    /// Set when more than the order of the shapes decides which one is on top.
    var rank: PatternTravel.Rank?
    /// How far it would get in the time of a whole journey, at the speed it had when an earlier one was cut short.
    var momentum = Point.zero
  }

  var size: Point
  var wraps: Bool
  /// Back to front.
  var bodies: [Body]
  /// How strong each finished layer is, back to front.
  var layerOpacities: [Double]

  /// How many shapes one repeat holds.
  public var shapeCount: Int { bodies.count }
}

/// Reads patterns for `PatternTravel` and remembers every drawing it has seen.
///
/// SwiftUI captures drawings in short turns on the main thread. A handful of workers finish the
/// recordings and trace their outlines. Keep one reader for as long as people edit.
@MainActor
public final class TravelReader {
  private struct Memory {
    let artwork: TravelArtwork?
    let bytes: Int
    var lastUse: Int
  }

  /// Beyond this, nobody can follow a single shape, and finding the way takes longer than the change should.
  public static let maximumShapeCount = 1500

  private struct Drawing: Hashable {
    let source: SnapshotArtworkKey
    let tint: Color.Resolved?
    let colorScheme: ColorScheme
  }

  private let capacity: Int
  private let byteLimit: Int
  private var retainedBytes = 0
  private var known: [Int: Memory] = [:]
  // Several variants can paint the same picture. Keep one owner for the artwork, and
  // at most one reader's worth of shortcuts to proofs we've already checked.
  private var shortcuts: [Drawing: (proof: Int, lastUse: Int)] = [:]
  private var captureTime = Duration.zero
  private var nextCapture = ContinuousClock.now
  private var clock = 0
  /// How many drawings had to be read, rather than remembered.
  private(set) var readingCount = 0

  /// - Parameter capacity: Maximum number of drawings to remember, within 64 MiB of pictures and outlines.
  public convenience init(capacity: Int = 160) {
    self.init(capacity: capacity, byteLimit: 64 * 1024 * 1024)
  }

  /// Limits recent artwork without changing the current scene or its rendering.
  /// A drawing larger than the entire budget is read again the next time it appears.
  public init(capacity: Int, byteLimit: Int) {
    self.capacity = max(1, capacity)
    self.byteLimit = max(0, byteLimit)
  }

  /// Reads `snapshot`, or returns `nil` when its shapes only make sense where they are: joined to neighbors, cut by a
  /// cell or a mask, grown into tiles, or in a layer that blends with what lies below, such as the paper. Also `nil`
  /// when the surrounding task is cancelled.
  public func scene(of snapshot: TesseraSnapshot, colorScheme: ColorScheme = .light) async -> TravelScene? {
    let model = snapshot.renderModel
    guard !Task.isCancelled, !snapshot.hasConnectedArtwork, model.fit == nil, model.mosaics.isEmpty,
          model.baseDrawing.placements.count <= Self.maximumShapeCount,
          let (layout, views) = VectorScene.layout(of: snapshot, colorScheme: colorScheme),
          layout.layers
            .allSatisfy({ $0.blendMode == .normal && $0.clips.isEmpty && $0.copies.allSatisfy { $0.clip == nil } })
    else { return nil }

    var artworks: [Int: TravelArtwork] = [:]
    var isComplete = true
    // Bound the drawings, PDF contexts and paths in flight. Enqueuing the whole scene can
    // saturate the worker pool long enough to delay the edit that would cancel it.
    await withTaskGroup(of: (Int, Reading).self) { group in
      var remaining = Set(layout.layers.flatMap(\.copies).map(\.motif)).sorted().makeIterator()
      func startNext() {
        while !Task.isCancelled, let motif = remaining.next() {
          guard let source = views[motif].map(Source.view) ?? Source(layout.motifs[motif]) else { continue }

          _ = group.addTaskUnlessCancelled { await (motif, self.artwork(of: source, colorScheme: colorScheme)) }
          return
        }
      }

      for _ in 0..<4 { startNext() }
      for await (motif, reading) in group {
        switch reading {
        case let .drawing(artwork): artworks[motif] = artwork
        case .empty: break
        case .unreadable:
          group.cancelAll()
          isComplete = false
          return
        }
        startNext()
      }
    }
    guard isComplete, !Task.isCancelled else { return nil }

    return TravelScene(layout, wraps: snapshot.wrapsPlacements, artworks: artworks)
  }

  // MARK: - Drawings

  private enum Reading: Sendable {
    case drawing(TravelArtwork)
    /// Some symbols, such as spacers, deliberately draw nothing.
    case empty
    case unreadable
  }

  /// Views are only touched on the main actor, where the reader lives.
  private enum Source: Sendable {
    case view(VectorScene.DeferredView)
    case graphic(VectorGraphic)

    init?(_ motif: VectorScene.Motif) {
      guard case let .graphic(graphic) = motif else { return nil }

      self = .graphic(graphic)
    }
  }

  /// Pay for the time actually spent drawing, including work for other overlapping reads.
  /// A suspended capture rechecks the deadline because another drawing can get there first.
  private func beginCapture() async -> ContinuousClock.Instant? {
    while !Task.isCancelled, nextCapture > .now {
      try? await Task.sleep(until: nextCapture, clock: .continuous)
    }
    return Task.isCancelled ? nil : .now
  }

  private func endCapture(_ start: ContinuousClock.Instant) {
    captureTime += start.duration(to: .now)
    if captureTime >= .milliseconds(3) {
      nextCapture = .now.advanced(by: .milliseconds(2))
      captureTime = .zero
    }
  }

  private func capture<T: ~Copyable>(
    _ draw: () -> sending T?, while valid: () -> Bool = { true },
  ) async -> sending T? {
    guard let start = await beginCapture() else { return nil }

    defer { endCapture(start) }
    return valid() ? draw() : nil
  }

  private func artwork(of source: Source, colorScheme: ColorScheme) async -> Reading {
    guard !Task.isCancelled else { return .unreadable }

    switch source {
    case let .view(view): return await artwork(of: view, colorScheme: colorScheme)
    case let .graphic(graphic):
      let key = graphic.hashValue
      if let memory = recall(key) { return memory }

      if let outlines = await Self.outlines(of: graphic) {
        return remember(outlines.artwork, for: key)
      }
      let view = Canvas { context, size in
        context.translateBy(x: size.width / 2, y: size.height / 2)
        graphic.draw(in: &context)
      }
      .frame(width: graphic.size.width, height: graphic.size.height)
      return await picture(of: AnyView(view), colorScheme: colorScheme, for: key)
    }
  }

  private func artwork(of source: VectorScene.DeferredView, colorScheme: ColorScheme) async -> Reading {
    func drawingKey() -> Drawing? {
      source.key.map { key in
        Drawing(
          source: SnapshotArtworkKey(symbol: source.source, artwork: key()),
          tint: source.tint,
          colorScheme: colorScheme,
        )
      }
    }

    // Resolving a variant and asking SwiftUI for its size can take an entire turn
    // even before there are any pixels to record.
    guard let start = await beginCapture() else { return .unreadable }

    let identity = drawingKey()
    if let identity, let key = shortcuts[identity]?.proof, let memory = recall(key) {
      shortcuts[identity]?.lastUse = clock
      endCapture(start)
      return memory
    }

    // A view can read mutable state. Check its inputs again on the same actor turn as each capture.
    func current() -> Bool { identity == nil || identity == drawingKey() }
    let view = source.view()
    let supplied = identity == nil ? nil : source.naturalSize()
    let fixed = supplied.flatMap { size in
      size.width.isFinite && size.height.isFinite && size.width > 0 && size.height > 0 ? size : nil
    }
    let measured = fixed ?? ArtworkRecorder.measure(view)
    endCapture(start)
    guard let size = measured else { return .empty }
    guard let proof = await capture({
      ArtworkRecorder.proof(of: view, size: size, colorScheme: colorScheme)
    }, while: current) else { return .unreadable }

    let key = await Self.key(for: proof, size: size, colorScheme: colorScheme)
    guard !Task.isCancelled else { return .unreadable }

    defer {
      if let identity, !Task.isCancelled, known[key] != nil {
        shortcuts[identity] = (key, clock)
        if shortcuts.count > capacity, let oldest = shortcuts.min(by: { $0.value.lastUse < $1.value.lastUse }) {
          shortcuts[oldest.key] = nil
        }
      }
    }
    if let memory = recall(key) { return memory }

    if let drawing = await capture({ ArtworkRecorder.drawing(of: view, colorScheme: colorScheme) }, while: current),
       let graphic = await Self.graphic(finishing: drawing, matching: proof),
       let outlines = await Self.outlines(of: graphic) {
      return remember(outlines.artwork, for: key)
    }
    return await picture(of: view, colorScheme: colorScheme, for: key, naturalSize: fixed, while: current)
  }

  private func picture(
    of view: AnyView, colorScheme: ColorScheme, for key: Int, naturalSize: CGSize? = nil,
    while valid: () -> Bool = { true },
  ) async -> Reading {
    guard let picture = await capture({
      ArtworkRecorder.picture(of: view, naturalSize: naturalSize, colorScheme: colorScheme, longestSide: 640)
    }, while: valid) else {
      return .unreadable
    }

    return await remember(Self.artwork(of: picture.image, size: picture.size), for: key)
  }

  private func recall(_ key: Int) -> Reading? {
    guard let memory = known[key] else { return nil }

    clock += 1
    known[key]?.lastUse = clock
    return memory.artwork.map(Reading.drawing) ?? .empty
  }

  private func remember(_ artwork: TravelArtwork?, for key: Int) -> Reading {
    guard !Task.isCancelled else { return .unreadable }

    clock += 1
    readingCount += 1
    let result = artwork.map(Reading.drawing) ?? .empty
    let bytes = artwork?.estimatedBytes ?? 0
    guard bytes <= byteLimit else { return result }

    // Two variants can finish the same proof at once. Charge its storage once.
    let entry = Memory(artwork: artwork, bytes: bytes, lastUse: clock)
    let replaced = known.updateValue(entry, forKey: key)
    retainedBytes += bytes - (replaced?.bytes ?? 0)
    while known.count > capacity || retainedBytes > byteLimit,
          let oldest = known.min(by: { $0.value.lastUse < $1.value.lastUse }) {
      retainedBytes -= oldest.value.bytes
      known[oldest.key] = nil
    }
    return result
  }

  @concurrent
  private nonisolated static func key(for proof: ArtworkRecorder.Proof, size: CGSize,
                                      colorScheme: ColorScheme) async -> Int {
    let image = proof.image
    var hasher = Hasher()
    hasher.combine(size.width)
    hasher.combine(size.height)
    hasher.combine(colorScheme)
    hasher.combine(image.width)
    hasher.combine(image.height)
    hasher.combine(proof.scale)
    hasher.combine(ArtworkRecorder.pixels(width: image.width, height: image.height) { context in
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    })
    return hasher.finalize()
  }

  @concurrent
  private nonisolated static func graphic(
    finishing drawing: consuming sending ArtworkRecorder.Drawing, matching proof: ArtworkRecorder.Proof,
  ) async -> VectorGraphic? {
    guard let page = drawing.finish(), !Task.isCancelled else { return nil }

    return ArtworkRecorder.graphic(on: page, matching: proof)
  }

  private struct Outlines: Sendable {
    /// `nil` when there is nothing to see.
    var artwork: TravelArtwork?
  }

  /// `nil` when the pieces only look right as a whole.
  @concurrent
  private nonisolated static func outlines(
    of graphic: VectorGraphic,
  ) async -> Outlines? {
    guard !Task.isCancelled else { return nil }

    let (parts, isExact) = TravelOutlines.parts(of: graphic)
    guard isExact, !Task.isCancelled else { return nil }

    return Outlines(artwork: TravelArtwork(parts))
  }

  @concurrent
  private nonisolated static func artwork(of image: CGImage, size: CGSize) async -> TravelArtwork? {
    TravelArtwork(picture: TravelPicture(image, size: size))
  }
}

extension TravelScene {
  init?(_ scene: VectorScene, wraps: Bool, artworks: [Int: TravelArtwork]) {
    size = Point(scene.size.width, scene.size.height)
    self.wraps = wraps
    layerOpacities = scene.layers.map(\.opacity)
    bodies = []

    // The layout lists every copy around the tile. Keep one of each.
    struct Occurrence: Hashable {
      var motif: Int
      var placement: Int?
      var x = 0.0, y = 0.0
    }
    for (index, layer) in scene.layers.enumerated() {
      var seen: Set<Occurrence> = []
      let bandCount = Double((layer.copies.compactMap(\.band).max() ?? 0) + 1)
      for copy in layer.copies {
        guard let artwork = artworks[copy.motif] else { continue }

        var center = Point(copy.position.x, copy.position.y) - size / 2
        if wraps { center -= (center / size + Point(repeating: 0.5)).rounded(.down) * size }
        var occurrence = Occurrence(motif: copy.motif, placement: copy.placement)
        if copy.placement == nil {
          // Pins have no number. Both edges of the tile are the same place.
          let place: Point = (center * 1000 / size).rounded(.toNearestOrAwayFromZero)
          occurrence.x = place.x == 500 ? -500 : place.x
          occurrence.y = place.y == 500 ? -500 : place.y
        }
        guard seen.insert(occurrence).inserted else { continue }

        bodies.append(Body(
          layer: index, artwork: artwork, center: center, angle: copy.rotation,
          scale: Point(Double(copy.scaleX), Double(copy.scaleY)) * artwork.radius,
          opacity: copy.opacity, blendMode: copy.blendMode,
          rank: copy.band.map {
            // Rows go on across the edge of the tile.
            .init(base: Double(index) + Double($0) / bandCount, rows: [.init(spread: 1 / bandCount)])
          },
        ))
      }
    }
    guard !bodies.isEmpty else { return nil }
  }
}

extension TravelScene: Equatable {
  /// The same drawings in the same places. Speed left over from an earlier journey doesn't count.
  public static func == (first: Self, second: Self) -> Bool {
    first.size == second.size && first.wraps == second.wraps && first.bodies.count == second.bodies.count
      && first.layerOpacities == second.layerOpacities
      && zip(first.bodies, second.bodies).allSatisfy { a, b in
        a.center == b.center && a.angle == b.angle && a.scale == b.scale && a.opacity == b.opacity
          && a.layer == b.layer && a.blendMode == b.blendMode
          && a.artwork.looksLike(b.artwork)
      }
  }
}
