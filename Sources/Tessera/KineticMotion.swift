// By Dennis Müller

import AVFoundation
import CoreGraphics
import Foundation
import SwiftUI
import TesseraCore
import TesseraPlacementEngines

/// Canonical Tessera 6.0 alias avoiding module/struct name shadowing in client apps.
public typealias TesseraPatternMotion = PatternMotion

/// Phase-locked seamless-looping kinetic choreography evaluated at normalized periodic time `t ∈ [0, 1)`.
///
/// Every motion mode guarantees exact loop closure (`t = 0 == t = 1`) and evaluates in sub-millisecond
/// time directly on an existing `TesseraSnapshot` without re-running placement.
public indirect enum PatternMotion: Hashable, Sendable {
  /// No kinetic motion.
  case still
  /// Gentle traveling scale pulse across the pattern.
  case breathe(amplitude: Double = 0.16, waveFrequencyX: Double = 1, waveFrequencyY: Double = 1)
  /// Periodic rotational sway like wind through botanical leaves.
  case sway(angleDegrees: Double = 18, waveFrequencyX: Double = 1, waveFrequencyY: Double = 1)
  /// Seamless toroidal drift across the repeating plane (integer cycles guarantee exact tile closure).
  case drift(cyclesX: Int = 1, cyclesY: Int = 0)
  /// Traveling wave of morph progress (`0...1`) driving parametric geometry bloom.
  case bloomWave(waveFrequencyX: Double = 1, waveFrequencyY: Double = 1)
  /// Traveling color-tide phase sweep across palette inks.
  case colorTide(waveFrequencyX: Double = 1, waveFrequencyY: Double = 0)
  /// Smooth full-turn rotation of every motif around its center (exact `360° × turns` closure).
  case kaleidoscopeTurn(turns: Int = 1, alternateDirection: Bool = true)
  /// Staggered motif-by-motif radial unfold reveal (0 → 1), ideal for Social video intros.
  case unfoldMotifByMotif(origin: CGPoint = CGPoint(x: 0.5, y: 0.5), overshoot: Double = 0.12)
  /// Combines multiple motions simultaneously (e.g., `breathe` + `sway` + `colorTide`).
  case composite([PatternMotion])
}

extension PatternMotion {
  /// How one copy moves in place.
  struct Pose {
    var rotation = 0.0
    var scale: CGFloat = 1
    var opacity = 1.0
  }

  /// The copy's movement at loop time `t` (`0...1`, both ends included), given its position in the tile.
  func pose(at t: Double, for position: CGPoint, index: Int) -> Pose {
    let u = Double(position.x), v = Double(position.y)
    var pose = Pose()
    switch self {
    case .still, .drift, .bloomWave, .colorTide:
      break
    case let .breathe(amplitude, fx, fy):
      pose.scale = max(0.05, 1 + amplitude * sin(2 * .pi * (fx * u + fy * v - t)))
    case let .sway(angleDegrees, fx, fy):
      pose.rotation = angleDegrees * .pi / 180 * sin(2 * .pi * (fx * u + fy * v - t))
    case let .kaleidoscopeTurn(turns, alternates):
      pose.rotation = (alternates && !index.isMultiple(of: 2) ? -1 : 1) * 2 * .pi * Double(turns) * t
    case let .unfoldMotifByMotif(origin, overshoot):
      let distance = hypot(u - Double(origin.x), v - Double(origin.y)) / 0.75
      let progress = max(0, min(1, (t - min(0.55, distance * 0.45)) / 0.45))
      // Critically damped spring-like pop with slight overshoot.
      let eased = 1 - pow(1 - progress, 3) + sin(progress * .pi) * overshoot * (1 - progress)
      pose.scale = max(0, eased)
      pose.opacity = min(1, progress * 3)
      pose.rotation = -(1 - progress) * 0.35
    case let .composite(motions):
      for motion in motions {
        let next = motion.pose(at: t, for: position, index: index)
        pose.scale *= next.scale
        pose.rotation += next.rotation
        pose.opacity *= next.opacity
      }
    }
    return pose
  }

  /// Whole tiles traveled per loop.
  var driftCycles: (x: Int, y: Int) {
    switch self {
    case let .drift(x, y): (x, y)
    case let .composite(motions):
      motions.map(\.driftCycles).reduce((0, 0)) { ($0.0 + $1.x, $0.1 + $1.y) }
    default: (0, 0)
    }
  }

  /// The most any copy grows during the loop.
  var largestScale: CGFloat {
    switch self {
    case let .breathe(amplitude, _, _): 1 + abs(amplitude)
    case let .unfoldMotifByMotif(_, overshoot): 1 + abs(overshoot)
    case let .composite(motions): motions.reduce(1) { $0 * $1.largestScale }
    case .still, .sway, .drift, .bloomWave, .colorTide, .kaleidoscopeTurn: 1
    }
  }

  /// Whether the motion moves copies in place, as opposed to sliding the pattern or changing its artwork.
  var movesInPlace: Bool {
    switch self {
    case .still, .drift, .bloomWave, .colorTide: false
    case .breathe, .sway, .kaleidoscopeTurn, .unfoldMotifByMotif: true
    case let .composite(motions): motions.contains(where: \.movesInPlace)
    }
  }

  /// Whether shapes change their form or their color, wherever they are.
  var changesArtwork: (form: Bool, color: Bool) {
    switch self {
    case .bloomWave: (true, false)
    case .colorTide: (false, true)
    case .still, .breathe, .sway, .drift, .kaleidoscopeTurn, .unfoldMotifByMotif: (false, false)
    case let .composite(motions):
      (motions.contains(where: \.changesArtwork.form), motions.contains(where: \.changesArtwork.color))
    }
  }
}

public extension TesseraSnapshot {
  /// How often `motion` runs until this snapshot looks the way it did at the start.
  ///
  /// More than once when the pattern drifts across repeats that differ.
  func loops(of motion: PatternMotion) -> Int {
    let drift = motion.driftCycles
    return max(1, drift.x == 0 ? 1 : repeats.x, drift.y == 0 ? 1 : repeats.y)
  }

  /// Evaluates a kinetic frame of this snapshot at normalized time `t ∈ [0, 1)` (exact loop closure at `0` and `1`).
  ///
  /// The whole time spans ``loops(of:)`` runs of the motion.
  func at(time: Double, motion: PatternMotion) -> TesseraSnapshot {
    if case .still = motion { return self }
    let loops = (time.isFinite ? (time - floor(time)) : 0) * Double(loops(of: motion))
    let t = loops - floor(loops)
    var copy = self
    let sz = tileSize
    guard sz.width > 0, sz.height > 0 else { return self }

    func applyMotion(to drawing: SnapshotLayerDrawing) -> SnapshotLayerDrawing {
      var updated = drawing
      let twoPi = 2 * Double.pi

      func applyOne(_ m: PatternMotion, to p: inout SnapshotPlacementDescriptor, index: Int) {
        // Every repeat moves alike, however its shapes are arranged.
        let across = Double(p.position.x / sz.width), down = Double(p.position.y / sz.height)
        let u = repeats.x > 1 ? across - floor(across) : across
        let v = repeats.y > 1 ? down - floor(down) : down
        switch m {
        case .still:
          break
        case let .drift(cx, cy):
          let dx = CGFloat(Double(cx) * loops) * sz.width
          let dy = CGFloat(Double(cy) * loops) * sz.height
          let next = CGPoint(x: p.position.x + dx, y: p.position.y + dy)
          p.position = wrapsPlacements ? ShapePlacementWrapping.wrappedPosition(next, in: size) : next
        case let .bloomWave(fx, fy):
          let phase = twoPi * (fx * u + fy * v - t)
          p.morphProgress = 0.5 + 0.5 * sin(phase)
          p.hasMorphField = true
        case let .colorTide(fx, fy):
          let phase = twoPi * (fx * u + fy * v - t)
          p.colorProgress = 0.5 + 0.5 * sin(phase)
          p.hasColorField = true
        case .breathe, .sway, .kaleidoscopeTurn, .unfoldMotifByMotif:
          let pose = m.pose(at: t, for: CGPoint(x: u, y: v), index: index)
          p.scale *= pose.scale
          p.rotationRadians += pose.rotation
          p.opacity *= pose.opacity
        case let .composite(motions):
          for sub in motions { applyOne(sub, to: &p, index: index) }
        }
      }

      updated.updatePlacements { index, placement in
        placement.animationTime = t
        applyOne(motion, to: &placement, index: index)
      }
      let changes = motion.changesArtwork
      updated.updateVariants(formMoves: changes.form, colorMoves: changes.color, time: t)
      return updated
    }

    copy.renderModel.baseDrawing = applyMotion(to: copy.renderModel.baseDrawing)
    for index in copy.renderModel.additionalLayers.indices {
      copy.renderModel.additionalLayers[index]
        .drawing = applyMotion(to: copy.renderModel.additionalLayers[index].drawing)
    }
    // Links hold on to shapes that move. Tiles stay still around them.
    if motion.movesInPlace, renderModel.fit?.fit.look == .connect { copy.updateFit() }
    return copy
  }
}

extension SnapshotLayerDrawing {
  mutating func updatePlacements(_ update: (_ index: Int, _ placement: inout SnapshotPlacementDescriptor) -> Void) {
    for index in placements.indices { update(index, &placements[index]) }
    for index in entries.indices {
      if case let .generated(_, sequence) = entries[index], placements.indices.contains(sequence) {
        entries[index] = .generated(placements[sequence], placementSequence: sequence)
      }
    }
  }
}

private extension TesseraSnapshot {
  /// Files that only move shapes can't draw links again, and a shape that shrinks would let go of its own. So shapes
  /// breathe between their still size and the largest one there.
  func holdingLinks(during motion: PatternMotion) -> (snapshot: TesseraSnapshot, motion: PatternMotion) {
    guard renderModel.fit?.fit.look == .connect else { return (self, motion) }

    var growth: CGFloat = 1
    func held(_ motion: PatternMotion) -> PatternMotion {
      switch motion {
      case let .breathe(amplitude, fx, fy):
        let middle = 1 + abs(amplitude) / 2
        growth *= middle
        return .breathe(amplitude: amplitude / 2 / middle, waveFrequencyX: fx, waveFrequencyY: fy)
      case let .composite(motions): return .composite(motions.map(held))
      case .still, .sway, .drift, .bloomWave, .colorTide, .kaleidoscopeTurn, .unfoldMotifByMotif: return motion
      }
    }
    let motion = held(motion)
    guard growth != 1 else { return (self, motion) }

    var copy = self
    copy.renderModel.baseDrawing.updatePlacements { $1.scale *= growth }
    for index in copy.renderModel.additionalLayers.indices {
      copy.renderModel.additionalLayers[index].drawing.updatePlacements { $1.scale *= growth }
    }
    return (copy, motion)
  }
}

/// Generalized toroidal transition solver interpolating smoothly between ANY two `TesseraSnapshot`s
/// (arbitrary counts, multiple layers, enter/exit bloom, flips, scale, rotation, morph, and opacity).
@available(
  *,
  deprecated,
  message: "Use PatternTravel. It also handles other shapes, other tile sizes and interruptions."
)
public struct TesseraSnapshotTransition: Sendable {
  private struct LayerRoute: Sendable {
    let targetIndex: Int
    let startPos: CGPoint
    let dx: CGFloat
    let dy: CGFloat
    let startAngle: Double
    let dAngle: Double
    let startScale: CGFloat
    let targetScale: CGFloat
    let startOpacity: Double
    let targetOpacity: Double
    let delay: Double
    let isEntering: Bool
  }

  private let target: TesseraSnapshot
  private let baseRoutes: [LayerRoute]
  private let layerRoutes: [UUID: [LayerRoute]]

  /// Builds a generalized transition from `source` to `target` radiating from normalized `origin`.
  public init(
    from source: TesseraSnapshot,
    to target: TesseraSnapshot,
    origin: CGPoint = CGPoint(x: 0.5, y: 0.5),
    stagger: Double = 0.28,
  ) {
    self.target = target
    baseRoutes = Self.match(
      from: source.renderModel.baseDrawing.placements,
      to: target.renderModel.baseDrawing.placements,
      size: target.size,
      wraps: target.wrapsPlacements,
      origin: origin,
      stagger: stagger,
    )
    var perLayer: [UUID: [LayerRoute]] = [:]
    for layer in target.renderModel.additionalLayers {
      let srcLayer = source.renderModel.additionalLayers.first(where: { $0.id == layer.id })
      perLayer[layer.id] = Self.match(
        from: srcLayer?.drawing.placements ?? [],
        to: layer.drawing.placements,
        size: target.size,
        wraps: target.wrapsPlacements,
        origin: origin,
        stagger: stagger,
      )
    }
    layerRoutes = perLayer
  }

  /// Evaluates the interpolated snapshot at `progress ∈ [0, 1]`.
  public func snapshot(at progress: Double) -> TesseraSnapshot {
    let p = max(0, min(1, progress))
    if p >= 0.9999 { return target }
    var result = target

    func apply(_ routes: [LayerRoute], to drawing: inout SnapshotLayerDrawing) {
      for route in routes where drawing.placements.indices.contains(route.targetIndex) {
        let span = max(0.2, 1 - route.delay)
        let localT = max(0, min(1, (p - route.delay) / span))
        // Smooth shallow-arc ease-out.
        let eased = localT * localT * (3 - 2 * localT)
        let bend = CGFloat(0.14 * localT * (1 - localT))
        var pos = CGPoint(
          x: route.startPos.x + route.dx * CGFloat(eased) - route.dy * bend,
          y: route.startPos.y + route.dy * CGFloat(eased) + route.dx * bend,
        )
        if target.wrapsPlacements, target.size.width > 0, target.size.height > 0 {
          pos = ShapePlacementWrapping.wrappedPosition(pos, in: target.size)
        }
        drawing.placements[route.targetIndex].position = pos
        drawing.placements[route.targetIndex].rotationRadians = route.startAngle + route.dAngle * eased
        drawing.placements[route.targetIndex].scale = route
          .startScale + (route.targetScale - route.startScale) * CGFloat(eased)
        drawing.placements[route.targetIndex].opacity = route
          .startOpacity + (route.targetOpacity - route.startOpacity) * eased
      }
      for i in drawing.entries.indices {
        if case let .generated(_, seq) = drawing.entries[i], drawing.placements.indices.contains(seq) {
          drawing.entries[i] = .generated(drawing.placements[seq], placementSequence: seq)
        }
      }
    }

    apply(baseRoutes, to: &result.renderModel.baseDrawing)
    for idx in result.renderModel.additionalLayers.indices {
      let id = result.renderModel.additionalLayers[idx].id
      guard let routes = layerRoutes[id] else { continue }

      apply(routes, to: &result.renderModel.additionalLayers[idx].drawing)
    }
    result.updateFit()
    return result
  }

  private static func match(
    from source: [SnapshotPlacementDescriptor],
    to target: [SnapshotPlacementDescriptor],
    size: CGSize,
    wraps: Bool,
    origin: CGPoint,
    stagger: Double,
  ) -> [LayerRoute] {
    var usedSource = [Bool](repeating: false, count: source.count)
    var routes: [LayerRoute] = []
    routes.reserveCapacity(target.count)

    func delta(_ a: CGPoint, _ b: CGPoint) -> (dx: CGFloat, dy: CGFloat) {
      var dx = b.x - a.x
      var dy = b.y - a.y
      if wraps, size.width > 0, size.height > 0 {
        dx -= (dx / size.width).rounded() * size.width
        dy -= (dy / size.height).rounded() * size.height
      }
      return (dx, dy)
    }

    let safeW = max(1, size.width), safeH = max(1, size.height)
    for (tIdx, dst) in target.enumerated() {
      let distFromOrigin = hypot(
        Double(dst.position.x / safeW) - Double(origin.x),
        Double(dst.position.y / safeH) - Double(origin.y),
      )
      let delay = min(0.45, max(0, stagger * distFromOrigin))

      // Greedy nearest toroidal match of the same symbol (falls back to any free source symbol, else blooms in).
      var bestSrc: Int?
      var bestCost = CGFloat.greatestFiniteMagnitude
      for sIdx in source.indices where !usedSource[sIdx] && source[sIdx].renderSymbolId == dst.renderSymbolId {
        let d = delta(source[sIdx].position, dst.position)
        let cost = d.dx * d.dx + d.dy * d.dy
        if cost < bestCost {
          bestCost = cost
          bestSrc = sIdx
        }
      }
      if let sIdx = bestSrc {
        usedSource[sIdx] = true
        let src = source[sIdx]
        let d = delta(src.position, dst.position)
        let dAngle = (dst.rotationRadians - src.rotationRadians).remainder(dividingBy: 2 * .pi)
        routes.append(LayerRoute(
          targetIndex: tIdx,
          startPos: src.position,
          dx: d.dx,
          dy: d.dy,
          startAngle: src.rotationRadians,
          dAngle: dAngle,
          startScale: src.scale,
          targetScale: dst.scale,
          startOpacity: src.opacity,
          targetOpacity: dst.opacity,
          delay: delay,
          isEntering: false,
        ))
      } else {
        routes.append(LayerRoute(
          targetIndex: tIdx,
          startPos: dst.position,
          dx: 0,
          dy: 0,
          startAngle: dst.rotationRadians - 0.35,
          dAngle: 0.35,
          startScale: 0.01,
          targetScale: dst.scale,
          startOpacity: 0,
          targetOpacity: dst.opacity,
          delay: delay,
          isEntering: true,
        ))
      }
    }
    return routes
  }
}

extension SVGWriter.Animation {
  /// The CSS movements that make up `motion`, innermost first.
  static func steps(of motion: PatternMotion) -> [Self] {
    /// A cosine is an ease between its two ends. Shifting it a quarter turn lines it up with the sine in `pose`.
    func wave(_ name: String, from low: String, to high: String, _ fx: Double, _ fy: Double) -> Self {
      Self(
        name: name,
        keyframes: "0%,100%{transform:\(low)}50%{transform:\(high)}",
        timing: "cubic-bezier(.3642,0,.6358,1)",
        start: { (-(fx * Double($0.origin.x) + fy * Double($0.origin.y)) - 0.25, false) },
      )
    }
    func text(_ value: Double) -> String { SVGNumber.format(value, precision: 3) }
    switch motion {
    case .still, .drift:
      return []
    case let .breathe(amplitude, fx, fy):
      return [wave(
        "tessera-breathe", from: "scale(\(text(max(0.05, 1 - amplitude))))", to: "scale(\(text(1 + amplitude)))", fx,
        fy,
      )]
    case let .sway(degrees, fx, fy):
      return [wave("tessera-sway", from: "rotate(\(text(-degrees))deg)", to: "rotate(\(text(degrees))deg)", fx, fy)]
    case let .kaleidoscopeTurn(turns, alternates):
      return [Self(
        name: "tessera-turn",
        keyframes: "to{transform:rotate(\(turns * 360)deg)}",
        timing: "linear",
        start: { (0, alternates && !($0.placement ?? 0).isMultiple(of: 2)) },
      )]
    case let .composite(motions):
      return motions.flatMap(steps)
    case .bloomWave, .colorTide, .unfoldMotifByMotif:
      return [Self(
        name: "tessera-pulse", keyframes: "0%,100%{opacity:1}50%{opacity:.78}", timing: "ease-in-out",
        start: { _ in (0, false) },
      )]
    }
  }
}

/// Native exporters for living kinetic patterns (Animated SVG, Lottie JSON, and 60 fps looping MP4/HEVC video).
public enum TesseraKineticExporter {
  /// Exports a seamlessly looping SVG animated with CSS, or `nil` when the layout can't be expressed in SVG.
  ///
  /// Breathing, swaying, turning and drifting match `TesseraSnapshot.at(time:motion:)`. Motions that change the
  /// artwork itself, such as a color tide, become a gentle pulse because CSS can't redraw a motif.
  @MainActor
  public static func exportAnimatedSVG(
    snapshot: TesseraSnapshot,
    motion: PatternMotion,
    durationSeconds: Double = 4.0,
    backgroundColor: VectorGraphic.RGBA? = nil,
    colorScheme: ColorScheme = .light,
  ) -> String? {
    let (snapshot, motion) = snapshot.holdingLinks(during: motion)
    guard let scene = VectorScene(snapshot, colorScheme: colorScheme, motion: motion) else { return nil }

    var writer = SVGWriter(scene: scene, options: .init(backgroundColor: backgroundColor))
    writer.duration = max(0.5, durationSeconds)
    writer.drift = motion.driftCycles
    writer.animations = SVGWriter.Animation.steps(of: motion)
    return writer.document()
  }

  /// Exports a seamlessly looping Lottie animation with the pattern's real artwork.
  ///
  /// Throws `RenderError.unsupportedVectorArtwork` when the layout can't be expressed in Lottie.
  @MainActor
  public static func exportLottieJSON(
    snapshot: TesseraSnapshot,
    motion: PatternMotion,
    durationSeconds: Double = 3.0,
    fps: Int = 30,
    backgroundColor: VectorGraphic.RGBA? = nil,
    colorScheme: ColorScheme = .light,
  ) throws -> Data {
    let (snapshot, motion) = snapshot.holdingLinks(during: motion)
    guard let scene = VectorScene(snapshot, colorScheme: colorScheme, motion: motion)
    else { throw RenderError.unsupportedVectorArtwork }

    let writer = LottieWriter(
      scene: scene, motion: motion, frames: max(12, Int((durationSeconds * Double(fps)).rounded())), fps: fps,
      background: backgroundColor,
    )
    return try JSONSerialization.data(withJSONObject: writer.document(), options: [.sortedKeys])
  }

  /// Exports a 60 fps seamless-loop H.264 MP4 video of a kinetic `TesseraSnapshot`.
  ///
  /// The snapshot fills `pixelSize`. Where their proportions differ, its edges are cut off evenly.
  @MainActor
  public static func exportLoopingMP4(
    snapshot: TesseraSnapshot,
    motion: PatternMotion,
    to outputURL: URL,
    pixelSize: CGSize,
    durationSeconds: Double = 3.6,
    framesPerSecond: Int32 = 60,
    backgroundColor: Color? = nil,
  ) async throws -> URL {
    let size = snapshot.size.cropped(toProportionsOf: pixelSize)
    let pictures = LivePictureStore()
    return try await exportLoopingMP4(
      to: outputURL, size: size, pixelSize: pixelSize, durationSeconds: durationSeconds,
      framesPerSecond: framesPerSecond,
    ) {
      let snapshot = snapshot.at(time: $0, motion: motion)
      pictures.prepare(for: snapshot, scale: pixelSize.width / size.width)
      return FrameView(snapshot: snapshot, pictures: pictures.pictures, size: size, background: backgroundColor)
    }
  }

  /// Exports a star layout that rearranges itself as a seamless looping MP4 video.
  ///
  /// - Parameter durationSeconds: `nil` uses the loop's own pace.
  @MainActor
  @discardableResult
  public static func exportLoopingMP4(
    loop: TesseraShiftLoop,
    to outputURL: URL,
    pixelSize: CGSize,
    durationSeconds: Double? = nil,
    framesPerSecond: Int32 = 60,
    backgroundColor: Color? = nil,
  ) async throws -> URL {
    let size = loop.size.cropped(toProportionsOf: pixelSize)
    let pictures = LivePictureStore()
    return try await exportLoopingMP4(
      to: outputURL, size: size, pixelSize: pixelSize, durationSeconds: durationSeconds ?? loop.duration,
      framesPerSecond: framesPerSecond,
    ) { time in
      let snapshot = await Task.detached { loop.snapshot(at: time) }.value
      pictures.prepare(for: snapshot, scale: pixelSize.width / size.width)
      return FrameView(snapshot: snapshot, pictures: pictures.pictures, size: size, background: backgroundColor)
    }
  }

  private struct FrameView: View {
    let snapshot: TesseraSnapshot
    let pictures: [LivePictureStore.Layer: LayerPictures]
    let size: CGSize
    let background: Color?

    var body: some View {
      TesseraSnapshotView(snapshot: snapshot, pictures: pictures)
        .frame(width: snapshot.size.width, height: snapshot.size.height)
        .frame(width: size.width, height: size.height)
        .background(background ?? .clear)
        .clipped()
    }
  }

  /// Exports any view that changes over time as a seamless looping MP4 video, for example a pattern on a designed page.
  ///
  /// - Parameters:
  ///   - size: The size `content` is laid out in. It should have the proportions of `pixelSize`.
  ///   - onProgress: Called with the finished share of the video, from `0` to `1`.
  ///   - content: The view at a time from `0` up to, but not including, `1`.
  @MainActor
  @discardableResult
  public static func exportLoopingMP4(
    to outputURL: URL,
    size: CGSize,
    pixelSize: CGSize,
    durationSeconds: Double,
    framesPerSecond: Int32 = 60,
    onProgress: (Double) -> Void = { _ in },
    content: (Double) async throws -> some View,
  ) async throws -> URL {
    try? FileManager.default.removeItem(at: outputURL)
    let w = max(2, Int((pixelSize.width / 2).rounded()) * 2)
    let h = max(2, Int((pixelSize.height / 2).rounded()) * 2)
    let totalFrames = max(2, Int((durationSeconds * Double(framesPerSecond)).rounded()))

    let writer = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
    let settings: [String: Any] = [
      AVVideoCodecKey: AVVideoCodecType.h264,
      AVVideoWidthKey: w,
      AVVideoHeightKey: h,
      AVVideoCompressionPropertiesKey: [
        AVVideoAverageBitRateKey: max(8_000_000, w * h * 6),
        AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
        AVVideoExpectedSourceFrameRateKey: framesPerSecond,
      ],
    ]
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
    input.expectsMediaDataInRealTime = false
    let attrs: [String: Any] = [
      kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
      kCVPixelBufferWidthKey as String: w,
      kCVPixelBufferHeightKey as String: h,
      kCVPixelBufferCGImageCompatibilityKey as String: true,
      kCVPixelBufferCGBitmapContextCompatibilityKey as String: true,
    ]
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: attrs)
    guard writer.canAdd(input) else { throw RenderError.failedToCreateDestination }

    writer.add(input)
    guard writer.startWriting() else { throw RenderError.failedToCreateDestination }

    writer.startSession(atSourceTime: .zero)

    let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let scale = CGFloat(w) / max(1, size.width)

    for frameIdx in 0..<totalFrames {
      try Task.checkCancellation()
      while !input.isReadyForMoreMediaData {
        try await Task.sleep(for: .milliseconds(2))
      }
      let t = Double(frameIdx) / Double(totalFrames)
      onProgress(t)
      let renderer = try await ImageRenderer(content: content(t).frame(width: size.width, height: size.height))
      renderer.scale = scale
      renderer.isOpaque = true
      guard let cgImage = renderer.cgImage, let pool = adaptor.pixelBufferPool else { continue }

      var pxOut: CVPixelBuffer?
      guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &pxOut) == kCVReturnSuccess,
            let buffer = pxOut else { continue }

      CVPixelBufferLockBaseAddress(buffer, [])
      if let base = CVPixelBufferGetBaseAddress(buffer),
         let ctx = CGContext(
           data: base,
           width: w,
           height: h,
           bitsPerComponent: 8,
           bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
           space: colorSpace,
           bitmapInfo: bitmapInfo,
         ) {
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))
      }
      CVPixelBufferUnlockBaseAddress(buffer, [])
      adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frameIdx), timescale: framesPerSecond))
    }

    input.markAsFinished()
    await withCheckedContinuation { cont in writer.finishWriting { cont.resume() } }
    return outputURL
  }
}

private extension CGSize {
  /// The largest area with the proportions of `other`.
  func cropped(toProportionsOf other: CGSize) -> CGSize {
    guard other.width > 0, other.height > 0 else { return self }

    let scale = min(width / other.width, height / other.height)
    return CGSize(width: other.width * scale, height: other.height * scale)
  }
}
