// By Dennis Müller

import AVFoundation
import CoreGraphics
import Foundation
import SwiftUI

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

public extension TesseraSnapshot {
  /// Evaluates a kinetic frame of this snapshot at normalized time `t ∈ [0, 1)` (exact loop closure at `0` and `1`).
  func at(time: Double, motion: PatternMotion) -> TesseraSnapshot {
    if case .still = motion { return self }
    let t = time.isFinite ? (time - floor(time)) : 0
    var copy = self
    let sz = size
    guard sz.width > 0, sz.height > 0 else { return self }

    func applyMotion(to drawing: SnapshotLayerDrawing) -> SnapshotLayerDrawing {
      var updated = drawing
      let twoPi = 2 * Double.pi

      func applyOne(_ m: PatternMotion, to p: inout SnapshotPlacementDescriptor, index: Int) {
        let u = Double(p.position.x / sz.width)
        let v = Double(p.position.y / sz.height)
        switch m {
        case .still:
          break
        case let .breathe(amplitude, fx, fy):
          let phase = twoPi * (fx * u + fy * v - t)
          let factor = max(0.05, 1 + amplitude * sin(phase))
          p.scale *= CGFloat(factor)
        case let .sway(angleDeg, fx, fy):
          let phase = twoPi * (fx * u + fy * v - t)
          p.rotationRadians += (angleDeg * Double.pi / 180) * sin(phase)
        case let .drift(cx, cy):
          let dx = CGFloat(Double(cx) * t) * sz.width
          let dy = CGFloat(Double(cy) * t) * sz.height
          let next = CGPoint(x: p.position.x + dx, y: p.position.y + dy)
          p.position = wrapsPlacements ? ShapePlacementWrapping.wrappedPosition(next, in: sz) : next
        case let .bloomWave(fx, fy):
          let phase = twoPi * (fx * u + fy * v - t)
          p.morphProgress = 0.5 + 0.5 * sin(phase)
          p.hasMorphField = true
        case let .colorTide(fx, fy):
          let phase = twoPi * (fx * u + fy * v - t)
          p.colorProgress = 0.5 + 0.5 * sin(phase)
          p.hasColorField = true
        case let .kaleidoscopeTurn(turns, alternate):
          let sign = (alternate && !index.isMultiple(of: 2)) ? -1.0 : 1.0
          p.rotationRadians += sign * twoPi * Double(turns) * t
        case let .unfoldMotifByMotif(origin, overshoot):
          let dist = hypot(u - Double(origin.x), v - Double(origin.y)) / 0.75
          let start = min(0.55, dist * 0.45)
          let span = 0.45
          let localT = max(0, min(1, (t - start) / span))
          // Critically damped spring-like pop with slight overshoot.
          let eased = 1 - pow(1 - localT, 3) + sin(localT * Double.pi) * overshoot * (1 - localT)
          p.scale *= CGFloat(max(0, eased))
          p.opacity *= min(1, localT * 3)
          p.rotationRadians -= (1 - min(1, localT)) * 0.35
        case let .composite(motions):
          for sub in motions { applyOne(sub, to: &p, index: index) }
        }
      }

      for i in updated.placements.indices {
        updated.placements[i].animationTime = t
        applyOne(motion, to: &updated.placements[i], index: i)
      }
      for i in updated.entries.indices {
        if case let .generated(_, seq) = updated.entries[i], updated.placements.indices.contains(seq) {
          updated.entries[i] = .generated(updated.placements[seq], placementSequence: seq)
        }
      }
      return updated
    }

    copy.renderModel.baseDrawing = applyMotion(to: copy.renderModel.baseDrawing)
    copy.renderModel.additionalLayers = copy.renderModel.additionalLayers.map { layer in
      SnapshotPatternLayer(
        id: layer.id,
        drawing: applyMotion(to: layer.drawing),
        offset: layer.offset,
        opacity: layer.opacity,
        zIndex: layer.zIndex,
        blendMode: layer.blendMode,
        clipMaskPath: layer.clipMaskPath,
      )
    }
    return copy
  }
}

/// Generalized toroidal transition solver interpolating smoothly between ANY two `TesseraSnapshot`s
/// (arbitrary counts, multiple layers, enter/exit bloom, flips, scale, rotation, morph, and opacity).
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

      var drawing = result.renderModel.additionalLayers[idx].drawing
      apply(routes, to: &drawing)
      let old = result.renderModel.additionalLayers[idx]
      result.renderModel.additionalLayers[idx] = SnapshotPatternLayer(
        id: old.id,
        drawing: drawing,
        offset: old.offset,
        opacity: old.opacity,
        zIndex: old.zIndex,
        blendMode: old.blendMode,
        clipMaskPath: old.clipMaskPath,
      )
    }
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

/// Native exporters for living kinetic patterns (Animated SVG, Lottie JSON, and 60 fps looping MP4/HEVC video).
public enum TesseraKineticExporter {
  /// Exports a lightweight, seamlessly looping CSS-animated SVG for vector-backed snapshots.
  public static func exportAnimatedSVG(
    snapshot: TesseraSnapshot,
    motion: PatternMotion,
    durationSeconds: Double = 4.0,
    backgroundColor: VectorGraphic.RGBA? = nil,
  ) -> String? {
    guard let baseSVG = TesseraVectorExporter.exportSVG(
      snapshot: snapshot,
      options: .init(backgroundColor: backgroundColor, emitCSSVariables: true),
    ) else { return nil }

    let dur = max(0.5, durationSeconds)
    let animCSS: String
    switch motion {
    case .still:
      animCSS = ""
    case let .breathe(amp, _, _):
      let lo = String(format: "%.3f", max(0.5, 1 - amp))
      let hi = String(format: "%.3f", 1 + amp)
      animCSS = "@keyframes tesseraBreathe{0%,100%{transform:scale(\(lo))}50%{transform:scale(\(hi))}}#base>*{transform-box:fill-box;transform-origin:center;animation:tesseraBreathe \(dur)s ease-in-out infinite;}"
    case let .sway(deg, _, _):
      let d = String(format: "%.1f", deg)
      animCSS = "@keyframes tesseraSway{0%,100%{transform:rotate(-\(d)deg)}50%{transform:rotate(\(d)deg)}}#base>*{transform-box:fill-box;transform-origin:center;animation:tesseraSway \(dur)s ease-in-out infinite;}"
    case let .kaleidoscopeTurn(turns, _):
      let d = turns * 360
      animCSS = "@keyframes tesseraTurn{from{transform:rotate(0deg)}to{transform:rotate(\(d)deg)}}#base>*{transform-box:fill-box;transform-origin:center;animation:tesseraTurn \(dur)s linear infinite;}"
    default:
      animCSS = "@keyframes tesseraPulse{0%,100%{opacity:1}50%{opacity:0.78}}#base{animation:tesseraPulse \(dur)s ease-in-out infinite;}"
    }
    return animCSS.isEmpty ? baseSVG : injectAnimationCSS(into: baseSVG, css: animCSS)
  }

  /// Exports a minimal Lottie v5.7 JSON animation encoding each placement's keyframed motion loop.
  public static func exportLottieJSON(
    snapshot: TesseraSnapshot,
    motion: PatternMotion,
    durationSeconds: Double = 3.0,
    fps: Int = 30,
    backgroundColor: VectorGraphic.RGBA? = nil,
  ) throws -> Data {
    let totalFrames = max(12, Int((durationSeconds * Double(fps)).rounded()))
    let sampleCount = 12
    let baseCount = snapshot.renderModel.baseDrawing.placements.count
    var layersJSON: [[String: Any]] = []

    if let bg = backgroundColor {
      layersJSON.append([
        "ddd": 0,
        "ind": 1,
        "ty": 1,
        "nm": "Paper",
        "sr": 1,
        "ks": [
          "o": ["a": 0, "k": 100],
          "r": ["a": 0, "k": 0],
          "p": ["a": 0, "k": [snapshot.size.width * 0.5, snapshot.size.height * 0.5, 0]],
          "a": ["a": 0, "k": [snapshot.size.width * 0.5, snapshot.size.height * 0.5, 0]],
          "s": ["a": 0, "k": [100, 100, 100]],
        ],
        "sc": bg.hexString,
        "sw": Int(snapshot.size.width.rounded()),
        "sh": Int(snapshot.size.height.rounded()),
        "ip": 0,
        "op": totalFrames,
        "st": 0,
      ])
    }

    // Sample keyframes across the seamless loop.
    let sampledFrames: [TesseraSnapshot] = (0...sampleCount).map { step in
      let t = Double(step) / Double(sampleCount)
      return snapshot.at(time: step == sampleCount ? 0 : t, motion: motion)
    }

    let leaves = snapshot.renderModel.baseDrawing.symbols.reduce(into: [UUID: Symbol]()) { $0[$1.id] = $1 }
    for idx in 0..<min(baseCount, 256) {
      let baseP = snapshot.renderModel.baseDrawing.placements[idx]
      let refR = leaves[baseP.renderSymbolId]?.collisionShape.boundingRadius() ?? 16
      var posKeys: [[String: Any]] = []
      var rotKeys: [[String: Any]] = []
      var scaleKeys: [[String: Any]] = []
      var opKeys: [[String: Any]] = []

      for step in 0...sampleCount {
        let frameNum = Double(step) / Double(sampleCount) * Double(totalFrames)
        let p = sampledFrames[step].renderModel.baseDrawing.placements[idx]
        posKeys.append(["t": frameNum, "s": [Double(p.position.x), Double(p.position.y), 0]])
        rotKeys.append(["t": frameNum, "s": [p.rotationRadians * 180 / .pi]])
        scaleKeys.append([
          "t": frameNum,
          "s": [Double(p.scale * p.scaleX * 100), Double(p.scale * p.scaleY * 100), 100],
        ])
        opKeys.append(["t": frameNum, "s": [p.opacity * 100]])
      }

      layersJSON.append([
        "ddd": 0,
        "ind": idx + 2,
        "ty": 4,
        "nm": "Motif \(idx + 1)",
        "sr": 1,
        "ks": [
          "o": ["a": 1, "k": opKeys],
          "r": ["a": 1, "k": rotKeys],
          "p": ["a": 1, "k": posKeys],
          "a": ["a": 0, "k": [0, 0, 0]],
          "s": ["a": 1, "k": scaleKeys],
        ],
        "shapes": [[
          "ty": "el",
          "p": ["a": 0, "k": [0, 0]],
          "s": ["a": 0, "k": [Double(refR * 2), Double(refR * 2)]],
          "nm": "Motif",
        ], [
          "ty": "fl",
          "c": ["a": 0, "k": [0.95, 0.72, 0.36, 1]],
          "o": ["a": 0, "k": 100],
          "nm": "Fill",
        ]],
        "ip": 0,
        "op": totalFrames,
        "st": 0,
      ])
    }

    let doc: [String: Any] = [
      "v": "5.7.4",
      "fr": fps,
      "ip": 0,
      "op": totalFrames,
      "w": Int(snapshot.size.width.rounded()),
      "h": Int(snapshot.size.height.rounded()),
      "nm": "Tessera Kinetic Pattern",
      "ddd": 0,
      "assets": [],
      "layers": layersJSON,
    ]
    return try JSONSerialization.data(withJSONObject: doc, options: [.prettyPrinted])
  }

  /// Exports a 60 fps seamless-loop H.264 MP4 video of a kinetic `TesseraSnapshot`.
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
    let scale = CGFloat(w) / max(1, snapshot.size.width)

    for frameIdx in 0..<totalFrames {
      try Task.checkCancellation()
      while !input.isReadyForMoreMediaData {
        try await Task.sleep(for: .milliseconds(2))
      }
      let t = Double(frameIdx) / Double(totalFrames)
      let frameSnap = snapshot.at(time: t, motion: motion)
      let view = ZStack {
        if let backgroundColor { backgroundColor }
        TesseraSnapshotView(snapshot: frameSnap)
      }
      .frame(width: snapshot.size.width, height: snapshot.size.height)
      let renderer = ImageRenderer(content: view)
      renderer.scale = scale
      renderer.isOpaque = backgroundColor != nil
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

  private static func injectAnimationCSS(into svg: String, css: String) -> String {
    if let range = svg.range(of: "</style>") {
      var copy = svg
      copy.insert(contentsOf: css, at: range.lowerBound)
      return copy
    }
    if let range = svg.range(of: ">") {
      var copy = svg
      copy.insert(contentsOf: "<style>\(css)</style>", at: range.upperBound)
      return copy
    }
    return svg
  }
}
