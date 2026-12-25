// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
import TesseraCore

extension PatternTravel {
  /// One shape to draw.
  struct Instance {
    var track: Int
    var layer: Int
    var artwork: TravelArtwork
    /// How far it has gathered into its drop, from 0 to 1.
    var gathered = 0.0
    /// New ink spreading from the middle of the shape. Two inks never have to mix, so none turn muddy.
    var front: Front?
    /// Points from the center of the view.
    var center: Point
    var angle: Double
    var scale: Point
    var opacity: Double
    var blendMode = TesseraBlendMode.normal
    /// How far it has moved from its old rank to the new one.
    var depth = 0.0
  }

  struct Front {
    enum Ink {
      case plain(SIMD4<Double>)
      /// The same shape in its new colors.
      case artwork(TravelArtwork)
    }

    /// In the artwork's own units.
    var radius: Double
    var ink: Ink
  }

  struct Frame {
    var size: Point
    /// Back to front.
    var instances: [Instance]
    var layerOpacities: [Double]
  }

  /// How much shapes draw in while they are between places.
  private static let tuck = 0.12
  /// How far they bow out of a straight line.
  private static let bend = 0.1
  /// The part of a change a shape spends gathering, and again opening.
  private static let gathering = 0.42

  static func ease(_ time: Double) -> Double { time * time * time * (time * (6 * time - 15) + 10) }

  /// How far along one shape is when the whole journey is at `progress`.
  func progress(of track: Track, at progress: Double, pace: Pace) -> Double {
    guard case let .wave(origin, share) = pace else { return progress }

    let way = track.from - origin, distance = min(1, (way * way).sum().squareRoot() / 0.75)
    let crossing = share.clamped(to: 0...0.9)
    return ((progress - distance * crossing) / (1 - crossing)).clamped(to: 0...1)
  }

  /// The pattern at `progress`, from 0 to 1.
  func frame(at progress: Double, pace: Pace = .together) -> Frame {
    let whole = progress.clamped(to: 0...1)
    let size = fromSize + (toSize - fromSize) * Self.ease(whole)
    var instances: [(rank: Double, instance: Instance)] = []
    instances.reserveCapacity(tracks.count)
    for (index, track) in tracks.enumerated() {
      let time = self.progress(of: track, at: whole, pace: pace)
      guard var instance = instance(index, track, at: time, whole: whole, size: size) else { continue }

      let share = Self.ease(time)
      instance.depth = switch track.role {
      case .merge: min(1, share * 2)
      case .split: max(0, share * 2 - 1)
      case .travel, .bloom, .fold: share
      }
      instances.append((rank(of: instance), instance))
    }
    instances.sort { ($0.rank, $0.instance.track) < ($1.rank, $1.instance.track) }
    return Frame(
      size: size, instances: instances.map(\.instance),
      layerOpacities: layerOpacities.map { $0.from + ($0.to - $0.from) * Self.ease(whole) },
    )
  }

  /// Which shapes lie above and below a repeat of `instance`, `step` blocks away.
  private func rank(of instance: Instance, step: Point = .zero) -> Double {
    let track = tracks[instance.track]
    let from = track.fromRank.value(at: track.from + step), to = track.toRank.value(at: track.to + step)
    return from + (to - from) * instance.depth
  }

  private func instance(_ index: Int, _ track: Track, at time: Double, whole: Double, size: Point) -> Instance? {
    // Shapes that leave go first. Their places are empty when others arrive.
    let time = switch track.role {
    case .fold: (time / 0.55).clamped(to: 0...1)
    case .bloom: ((time - 0.45) / 0.55).clamped(to: 0...1)
    case .travel, .split, .merge: time
    }
    let eased = Self.ease(time)
    // Leftovers are gone, or not there yet, at the end where they lie under their neighbor.
    let hidden = switch track.role {
    case .fold, .merge: eased
    case .bloom, .split: 1 - eased
    case .travel: 0.0
    }
    guard hidden < 1 else { return nil }

    let arc = 4 * time * (1 - time)
    var center = track.from + track.way * eased
    let points = track.way * size
    center += Point(-points.y, points.x) * (Self.bend * track.bow * arc * (1 - 0.5 * time)) / size
    // Speed from an earlier journey fades out, whether or not this wave has arrived yet.
    center += track.momentum * (whole * (1 - whole) * (1 - whole) * (1 - whole))
    let tuck = 1 - Self.tuck * arc * abs(track.bow)

    var instance = Instance(
      track: index, layer: track.layer, artwork: track.artwork, center: center * size,
      angle: track.angle + track.turn * eased,
      scale: track.fromScale, opacity: track.fromOpacity + (track.toOpacity - track.fromOpacity) * eased,
      blendMode: eased < 0.5 ? track.fromBlend : track.toBlend,
    )
    if track.isDrop, let next = track.next {
      change(&instance, track, into: next, at: eased, tuck: tuck)
      return instance
    }
    let sink = track.role == .merge || track.role == .split
      ? 1 - Self.ease(((hidden - 0.3) / 0.7).clamped(to: 0...1)) : 1
    instance.scale = Self.grow(track.fromScale, track.toScale, eased) * tuck * sink
    if let next = track.next {
      if eased >= 1 {
        instance.artwork = next
      } else if eased > 0 {
        instance.front = Front(radius: 1.05 * eased, ink: .artwork(next))
      }
    }
    return instance
  }

  /// Gather, let the new ink rise, open.
  private func change(
    _ instance: inout Instance, _ track: Track, into next: TravelArtwork, at eased: Double, tuck: Double,
  ) {
    let first = track.artwork.drop, second = next.drop
    let radius = (first.radius * track.fromScale.y * second.radius * track.toScale.y).squareRoot()
    // Each half keeps its own proportions and mirroring. Only a drop is visible in between.
    func scale(_ own: Point, _ drop: Double, _ share: Double) -> Point {
      guard own.y > 0 else { return .zero }

      let height = exp(log(own.y) * (1 - share) + log(max(radius, 1e-6) / drop) * share)
      return Point(own.x / own.y, 1) * height * tuck
    }
    if eased < 1 - Self.gathering {
      let share = min(1, eased / Self.gathering)
      instance.gathered = share * share
      instance.scale = scale(track.fromScale, first.radius, share)
      let rise = ((eased - Self.gathering) / (1 - 2 * Self.gathering)).clamped(to: 0...1)
      if rise > 0 { instance.front = Front(radius: first.radius * rise.squareRoot() * 1.02, ink: .plain(second.ink)) }
    } else {
      let share = (1 - eased) / Self.gathering
      instance.artwork = next
      instance.gathered = share * share
      instance.scale = scale(track.toScale, second.radius, share)
      instance.angle = track.nextAngle
    }
  }

  /// Equal steps in proportion look even. Equal steps in points rush the small end.
  private static func grow(_ from: Point, _ to: Point, _ share: Double) -> Point {
    guard from.x > 0, to.x > 0, from.y > 0, to.y > 0 else { return from + (to - from) * share }

    return Point(exp(log(from.x) * (1 - share) + log(to.x) * share), exp(log(from.y) * (1 - share) + log(to.y) * share))
  }

  // MARK: - Changing course

  /// The pattern as it looks at `progress`, ready to start another journey from there.
  ///
  /// - Parameter speed: How fast progress moves at that moment, compared with the first moment of the next journey.
  ///   Negative while playing backwards. Shapes carry this speed over, so nothing stops short.
  public func interrupted(at progress: Double, pace: Pace = .together, speed: Double = 1) -> TravelScene {
    let progress = progress.clamped(to: 0...1), step = progress < 0.99 ? 0.004 : -0.004
    let frame = frame(at: progress, pace: pace)
    let ahead = Dictionary(
      self.frame(at: progress + step, pace: pace).instances.map { ($0.track, $0.center) },
      uniquingKeysWith: { first, _ in first },
    )
    struct Look: Hashable {
      var artwork: ObjectIdentifier
      var gathered: Int
      var front: Int
      var next: ObjectIdentifier?
      var ink: SIMD4<Double>?
    }
    var known: [Look: TravelArtwork] = [:]
    let bodies = frame.instances.compactMap { instance -> TravelScene.Body? in
      guard max(abs(instance.scale.x), abs(instance.scale.y)) > 0.3 else { return nil }

      // Shapes that are nearly as far along share one drawing.
      let gathered = Int((instance.gathered * 24).rounded()),
          front = Int(((instance.front?.radius ?? 0) * 24).rounded())
      var look = Look(artwork: ObjectIdentifier(instance.artwork), gathered: gathered, front: front)
      if front > 0 {
        switch instance.front?.ink {
        case let .artwork(next): look.next = ObjectIdentifier(next)
        case let .plain(ink): look.ink = ink
        case nil: break
        }
      }
      let artwork = known[look] ?? Self.still(
        instance.artwork, gathered: Double(gathered) / 24, front: Double(front) / 24, ink: instance.front?.ink,
      )
      known[look] = artwork
      let speed = ahead[instance.track].map { ($0 - instance.center) / frame.size / step * speed } ?? .zero
      let track = tracks[instance.track], place = instance.center / frame.size
      let old = track.fromRank.part(1 - instance.depth, movedFrom: track.from, to: place)
      let new = track.toRank.part(instance.depth, movedFrom: track.to, to: place)
      return TravelScene.Body(
        layer: tracks[instance.track].layer, artwork: artwork, center: instance.center, angle: instance.angle,
        scale: instance.scale, opacity: instance.opacity, blendMode: instance.blendMode,
        // Whatever lies on top now stays there when the next journey starts.
        rank: .init(base: old.base + new.base, rows: old.rows + new.rows), momentum: speed,
      )
    }
    return TravelScene(size: frame.size, wraps: wraps, bodies: bodies, layerOpacities: frame.layerOpacities)
  }

  /// A moment of a change as a drawing of its own.
  private static func still(
    _ artwork: TravelArtwork, gathered: Double, front: Double, ink: Front.Ink?,
  ) -> TravelArtwork {
    guard gathered > 0 || front > 0 else { return artwork }

    if let picture = artwork.picture, let window = artwork.window(gatheredBy: gathered) {
      return TravelArtwork(picture: picture.seen(through: window, covered: artwork.parts(gatheredBy: gathered)))
    }
    var parts = artwork.parts(gatheredBy: gathered)
    if front > 0, let ink {
      let circle = CGPath(
        ellipseIn: CGRect(x: -front, y: -front, width: front * 2, height: front * 2), transform: nil,
      ).flattened(threshold: 0.004)
      let (source, color): ([TravelArtwork.Part], SIMD4<Double>?) = switch ink {
      case let .plain(ink): (parts, ink)
      case let .artwork(next): (next.parts, nil)
      }
      parts += source.flatMap { part in
        TravelArtwork.islands(TravelOutlines.rings(of: part.path.intersection(circle), isUnit: true)).map {
          TravelArtwork.Part(rings: $0, color: color ?? part.color, shade: color == nil ? part.shade : nil)
        }
      }
    }
    parts.removeAll { abs(TravelOutlines.area($0.rings[0])) < 1e-4 }
    guard !parts.isEmpty else { return artwork }

    let filling: TravelArtwork? = if case let .artwork(next) = ink, front > 0 { next } else { nil }
    // Half filled with new ink, it still is the same shape.
    return TravelArtwork(
      radius: 1, parts: parts, original: gathered == 0 ? artwork : nil, filling: filling, isPassing: gathered > 0,
    )
  }

  // MARK: - Drawing

  /// Draws the pattern at `progress`, from 0 to 1, repeated across `size` when it repeats.
  ///
  /// The middle of the tile is in the middle of `size`, moved by `pan`.
  public func draw(
    in context: GraphicsContext, size: CGSize, at progress: Double, pace: Pace = .together, zoom: CGFloat = 1,
    pan: CGSize = .zero,
  ) {
    guard zoom > 0 else { return }

    let frame = frame(at: progress, pace: pace)
    var context = context
    context.translateBy(x: size.width / 2 + pan.width, y: size.height / 2 + pan.height)
    context.scaleBy(x: zoom, y: zoom)
    let low = Point((-size.width / 2 - pan.width) / zoom, (-size.height / 2 - pan.height) / zoom)
    let high = Point((size.width / 2 - pan.width) / zoom, (size.height / 2 - pan.height) / zoom)

    for shapes in frame.instances.chunked(by: \.layer) {
      let copies = copies(of: shapes, in: frame, from: low, to: high)
      let opacity = frame.layerOpacities[shapes[shapes.startIndex].layer]
      guard opacity < 1 || shapes.contains(where: { $0.blendMode != .normal }) else {
        for copy in copies { draw(copy, in: context) }
        continue
      }

      // Shapes only blend with their own layer, and don't show through each other while it's translucent.
      var context = context
      context.opacity = opacity
      context.drawLayer { context in
        for copy in copies { draw(copy, in: context) }
      }
    }
  }

  private struct Copy {
    var instance: Instance
    var center: Point
    var rank: Double
  }

  /// Every repeat that shows between two corners, back to front.
  private func copies(of shapes: ArraySlice<Instance>, in frame: Frame, from low: Point, to high: Point) -> [Copy] {
    var copies: [Copy] = [], isSpread = false
    for instance in shapes {
      let reach = max(abs(instance.scale.x), abs(instance.scale.y)) * 1.3
      func repeats(_ center: Double, _ length: Double, _ low: Double, _ high: Double) -> ClosedRange<Int>? {
        guard wraps else { return 0...0 }

        let first = Int(((low - reach - center) / length).rounded(.up))
        let last = Int(((high + reach - center) / length).rounded(.down))
        return first <= last ? first...last : nil
      }
      guard let columns = repeats(instance.center.x, frame.size.x, low.x, high.x),
            let rows = repeats(instance.center.y, frame.size.y, low.y, high.y) else { continue }

      let track = tracks[instance.track]
      isSpread = isSpread || !track.fromRank.rows.isEmpty || !track.toRank.rows.isEmpty
      for row in rows {
        for column in columns {
          let step = Point(Double(column), Double(row))
          copies.append(Copy(
            instance: instance, center: instance.center + step * frame.size, rank: rank(of: instance, step: step),
          ))
        }
      }
    }
    // Everything else already comes in order.
    if isSpread { copies.sort { ($0.rank, $0.instance.track) < ($1.rank, $1.instance.track) } }
    return copies
  }

  private func draw(_ copy: Copy, in context: GraphicsContext) {
    let instance = copy.instance
    var context = context
    context.translateBy(x: copy.center.x, y: copy.center.y)
    context.rotate(by: .radians(instance.angle))
    context.scaleBy(x: instance.scale.x, y: instance.scale.y)
    context.opacity = instance.opacity
    context.blendMode = instance.blendMode.graphicsBlendMode
    draw(instance, in: context)
  }

  private func draw(_ instance: Instance, in context: GraphicsContext) {
    var context = context
    drawings.fill(instance.artwork, gathered: instance.gathered, in: context)
    guard let front = instance.front else { return }

    context.clip(to: Path(ellipseIn: CGRect(
      x: -front.radius, y: -front.radius, width: front.radius * 2, height: front.radius * 2,
    )))
    switch front.ink {
    case let .artwork(next): drawings.fill(next, gathered: 0, in: context)
    case let .plain(ink): drawings.fill(instance.artwork, gathered: instance.gathered, ink: ink, in: context)
    }
  }
}

private extension Array {
  func chunked(by key: (Element) -> some Equatable) -> [ArraySlice<Element>] {
    var chunks: [ArraySlice<Element>] = [], start = startIndex
    for index in indices where index > start && key(self[index]) != key(self[start]) {
      chunks.append(self[start..<index])
      start = index
    }
    return isEmpty ? [] : chunks + [self[start...]]
  }
}

private extension TravelPicture {
  /// What is left of the picture while its window closes and its ink spreads.
  func seen(through window: Double, covered parts: [TravelArtwork.Part]) -> TravelPicture {
    guard let context = CGContext(
      data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
    ) else { return self }

    let width = Double(image.width), height = Double(image.height)
    context.translateBy(x: width / 2, y: height / 2)
    context.scaleBy(x: width / 2 / reach.x, y: height / 2 / reach.y)
    context.saveGState()
    context.addEllipse(in: CGRect(x: -window, y: -window, width: window * 2, height: window * 2))
    context.clip()
    context.draw(image, in: CGRect(x: -reach.x, y: -reach.y, width: reach.x * 2, height: reach.y * 2))
    context.restoreGState()
    for part in parts {
      context.setFillColor(red: part.color.x, green: part.color.y, blue: part.color.z, alpha: part.color.w)
      context.addPath(part.path)
      context.fillPath(using: .evenOdd)
    }
    return context.makeImage().map { TravelPicture($0, size: CGSize(width: reach.x * 2, height: reach.y * 2)) } ?? self
  }
}

/// Keeps the paths of a journey between frames.
final class TravelDrawings: @unchecked Sendable {
  private struct Key: Hashable {
    var artwork: ObjectIdentifier
    var step: Int
  }

  private struct Drawing {
    var paths: [(path: Path, shading: GraphicsContext.Shading)]
  }

  private static let steps = 48.0
  private var known: [Key: Drawing] = [:]
  private let lock = NSLock()

  /// - Parameter ink: Prints every piece in one ink instead of its own.
  func fill(_ artwork: TravelArtwork, gathered: Double, ink: SIMD4<Double>? = nil, in context: GraphicsContext) {
    let step = (gathered * Self.steps).rounded()
    if ink == nil, let picture = artwork.picture, let window = artwork.window(gatheredBy: gathered) {
      var context = context
      if window < 2 {
        context.clip(to: Path(ellipseIn: CGRect(x: -window, y: -window, width: window * 2, height: window * 2)))
      }
      context.draw(Image(decorative: picture.image, scale: 1), in: CGRect(
        x: -picture.reach.x, y: -picture.reach.y, width: picture.reach.x * 2, height: picture.reach.y * 2,
      ))
    }
    for (path, shading) in drawing(of: artwork, step: Int(step)).paths {
      context.fill(path, with: ink.map { .color(Color($0)) } ?? shading)
    }
  }

  private func drawing(of artwork: TravelArtwork, step: Int) -> Drawing {
    let key = Key(artwork: ObjectIdentifier(artwork), step: step)
    lock.lock()
    defer { lock.unlock() }
    if let drawing = known[key] { return drawing }

    let drawing = Drawing(paths: artwork.parts(gatheredBy: Double(step) / Self.steps).map { part in
      (Path(part.path), part.shade?.shading ?? .color(Color(part.color)))
    })
    known[key] = drawing
    return drawing
  }
}

extension TravelArtwork.Part {
  var path: CGPath {
    let path = CGMutablePath()
    for ring in rings {
      path.addLines(between: ring.map { CGPoint(x: $0.x, y: $0.y) })
      path.closeSubpath()
    }
    return path
  }
}

private extension TravelShade {
  var shading: GraphicsContext.Shading {
    let gradient = Gradient(stops: stops.map { Gradient.Stop(color: Color($0.color), location: $0.location) })
    let start = CGPoint(x: start.x, y: start.y), end = CGPoint(x: end.x, y: end.y)
    return isRadial
      ? .radialGradient(gradient, center: start, startRadius: startRadius, endRadius: endRadius)
      : .linearGradient(gradient, startPoint: start, endPoint: end)
  }
}

private extension Color {
  init(_ ink: SIMD4<Double>) { self.init(.sRGB, red: ink.x, green: ink.y, blue: ink.z, opacity: ink.w) }
}
