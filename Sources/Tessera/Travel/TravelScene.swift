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
/// SwiftUI draws each new drawing on the main thread, one at a time, so touches get through in between. Everything
/// after
/// that happens in the background. Keep one reader for as long as people edit.
@MainActor
public final class TravelReader {
  private struct Memory {
    var artwork: TravelArtwork?
    var lastUse: Int
  }

  /// Beyond this, nobody can follow a single shape, and finding the way takes longer than the change should.
  public static let maximumShapeCount = 1500

  private let capacity: Int
  private var known: [Int: Memory] = [:]
  private var clock = 0
  /// How many drawings had to be read, rather than remembered.
  private(set) var readingCount = 0

  /// - Parameter capacity: How many drawings to remember.
  public init(capacity: Int = 160) {
    self.capacity = max(1, capacity)
  }

  /// Reads `snapshot`, or returns `nil` when its shapes only make sense where they are: joined to neighbors, cut by a
  /// cell or a mask, grown into tiles, or in a layer that blends with what lies below, such as the paper. Also `nil`
  /// when the surrounding task is cancelled.
  public func scene(of snapshot: TesseraSnapshot, colorScheme: ColorScheme = .light) async -> TravelScene? {
    let model = snapshot.renderModel
    guard !snapshot.hasConnectedArtwork, model.fit == nil, model.mosaics.isEmpty,
          model.baseDrawing.placements.count <= Self.maximumShapeCount,
          let (layout, views) = VectorScene.layout(of: snapshot, colorScheme: colorScheme),
          layout.layers
            .allSatisfy({ $0.blendMode == .normal && $0.clips.isEmpty && $0.copies.allSatisfy { $0.clip == nil } })
    else { return nil }

    var artworks: [Int: TravelArtwork] = [:]
    var isComplete = true
    await withTaskGroup { group in
      for motif in Set(layout.layers.flatMap(\.copies).map(\.motif)).sorted() {
        guard let source = views[motif].map(Source.view) ?? Source(layout.motifs[motif]) else { continue }

        group.addTask { await (motif, self.artwork(of: source, colorScheme: colorScheme)) }
      }
      for await (motif, reading) in group {
        switch reading {
        case let .drawing(artwork): artworks[motif] = artwork
        case .empty: break
        case .unreadable: isComplete = false
        }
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
  private enum Source: @unchecked Sendable {
    case view(AnyView)
    case graphic(VectorGraphic)

    init?(_ motif: VectorScene.Motif) {
      guard case let .graphic(graphic) = motif else { return nil }

      self = .graphic(graphic)
    }
  }

  private func artwork(of source: Source, colorScheme: ColorScheme) async -> Reading {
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

  /// A drawing is recognized by its pixels, because clients build new symbols for every edit.
  private func artwork(of view: AnyView, colorScheme: ColorScheme) async -> Reading {
    guard !Task.isCancelled else { return .unreadable }
    guard let size = ArtworkRecorder.measure(view) else { return .empty }
    guard let proof = ArtworkRecorder.proof(of: view, size: size, colorScheme: colorScheme) else { return .unreadable }

    let key = await Self.key(for: proof)
    if let memory = recall(key) { return memory }

    guard !Task.isCancelled else { return .unreadable }

    if let page = ArtworkRecorder.page(of: view, colorScheme: colorScheme),
       let graphic = await Self.graphic(on: page, matching: proof),
       let outlines = await Self.outlines(of: graphic) {
      return remember(outlines.artwork, for: key)
    }
    return await picture(of: view, colorScheme: colorScheme, for: key)
  }

  private func picture(of view: AnyView, colorScheme: ColorScheme, for key: Int) async -> Reading {
    guard let picture = ArtworkRecorder.picture(of: view, colorScheme: colorScheme, longestSide: 640) else {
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
    clock += 1
    readingCount += 1
    known[key] = Memory(artwork: artwork, lastUse: clock)
    if known.count > capacity, let oldest = known.min(by: { $0.value.lastUse < $1.value.lastUse }) {
      known[oldest.key] = nil
    }
    return artwork.map(Reading.drawing) ?? .empty
  }

  @concurrent
  private nonisolated static func key(for proof: ArtworkRecorder.Proof) async -> Int {
    let image = proof.image
    var hasher = Hasher()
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
    on page: ArtworkRecorder.Page, matching proof: ArtworkRecorder.Proof,
  ) async -> VectorGraphic? {
    ArtworkRecorder.graphic(on: page, matching: proof)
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
    let (parts, isExact) = TravelOutlines.parts(of: graphic)
    return isExact ? Outlines(artwork: TravelArtwork(parts)) : nil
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
