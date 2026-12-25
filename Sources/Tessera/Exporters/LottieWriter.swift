// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore
import TesseraPlacementEngines

/// Writes a `VectorScene` as a looping Lottie animation.
///
/// Each motif and each pattern layer is a reusable composition, so the artwork appears in the file once.
struct LottieWriter {
  let scene: VectorScene
  let motion: PatternMotion
  let frames: Int
  let fps: Int
  let background: VectorGraphic.RGBA?

  func document() -> [String: Any] {
    let width = Double(scene.size.width), height = Double(scene.size.height)
    // Lottie lists layers front to back.
    var layers: [[String: Any]] = scene.layers.enumerated().reversed().map { index, layer in
      var composition = layerProperties(index + 1, name: layer.id, type: 0)
      composition["refId"] = layer.id
      composition["w"] = width
      composition["h"] = height
      composition["bm"] = layer.blendMode.lottieMode
      composition["ks"] = transform(position: .zero, opacity: layer.opacity)
      if !layer.clips.isEmpty {
        composition["hasMask"] = true
        composition["masksProperties"] = layer.clips.map { mask($0) }
      }
      return composition
    }
    if let background {
      var paper = layerProperties(scene.layers.count + 1, name: "Paper", type: 1)
      paper["ks"] = transform(position: .zero)
      paper["sc"] = background.hexString
      paper["sw"] = Int(width.rounded(.up))
      paper["sh"] = Int(height.rounded(.up))
      layers.append(paper)
    }
    return [
      "v": "5.7.4", "fr": fps, "ip": 0, "op": frames, "w": Int(width.rounded()), "h": Int(height.rounded()),
      "nm": "Tessera Kinetic Pattern", "ddd": 0,
      "assets": scene.motifs.enumerated().flatMap { assets(for: $1, index: $0) } + scene.layers.map(asset),
      "layers": layers,
    ]
  }

  private func layerProperties(_ index: Int, name: String, type: Int) -> [String: Any] {
    ["ddd": 0, "ind": index, "ty": type, "nm": name, "sr": 1, "ip": 0, "op": frames, "st": 0, "ao": 0]
  }

  private func fixed(_ value: Any) -> [String: Any] { ["a": 0, "k": value] }

  private func transform(position: CGPoint, anchor: CGPoint = .zero, opacity: Double = 1) -> [String: Any] {
    [
      "o": fixed(opacity * 100), "r": fixed(0), "p": fixed([rounded(position.x), rounded(position.y), 0]),
      "a": fixed([rounded(anchor.x), rounded(anchor.y), 0]), "s": fixed([100, 100, 100]),
    ]
  }

  // MARK: - Layers

  private func asset(for layer: VectorScene.Layer) -> [String: Any] {
    let drift = motion.driftCycles
    let travel = CGPoint(x: CGFloat(drift.x) * scene.size.width, y: CGFloat(drift.y) * scene.size.height)
    // Start with the neighboring tiles the pattern slides through, so nothing is missing mid-loop.
    let tiles = (0...abs(drift.x)).flatMap { x in
      (0...abs(drift.y)).map { y in
        CGPoint(
          x: -CGFloat(x * drift.x.signum()) * scene.size.width, y: -CGFloat(y * drift.y.signum()) * scene.size.height,
        )
      }
    }
    let copies = tiles.flatMap { tile in layer.copies.map { (tile, $0) } }
    return [
      "id": layer.id, "nm": layer.id,
      "layers": copies.enumerated().reversed().map { index, item in
        self.layer(for: item.1, index: index + 1, tile: item.0, travel: travel)
      },
    ]
  }

  private func layer(for copy: VectorScene.Copy, index: Int, tile: CGPoint, travel: CGPoint) -> [String: Any] {
    let box = bounds(of: scene.motifs[copy.motif])
    var layer = layerProperties(index, name: "Motif \(index)", type: 0)
    layer["refId"] = "motif-\(copy.motif + 1)"
    layer["w"] = rounded(box.width)
    layer["h"] = rounded(box.height)
    layer["bm"] = copy.blendMode.lottieMode
    let start = CGPoint(x: copy.position.x + tile.x, y: copy.position.y + tile.y)
    let end = CGPoint(x: start.x + travel.x, y: start.y + travel.y)
    let moves = motion.movesInPlace && copy.placement != nil
    let steps = moves ? 24 : 0
    let poses = (0...steps).map { step in
      moves ? motion.pose(at: Double(step) / Double(steps), for: copy.origin, index: copy.placement ?? 0) : .init()
    }
    layer["ks"] = [
      "a": fixed([rounded(box.width / 2), rounded(box.height / 2), 0]),
      "p": keyframes([start, end].map { [Double($0.x), Double($0.y), 0] }),
      "r": keyframes(poses.map { [(copy.rotation + $0.rotation) * 180 / .pi] }),
      "s": keyframes(poses.map { [Double(copy.scaleX * $0.scale) * 100, Double(copy.scaleY * $0.scale) * 100, 100] }),
      "o": keyframes(poses.map { [copy.opacity * $0.opacity * 100] }),
    ]
    if let clip = copy.clip, copy.scaleX != 0, copy.scaleY != 0 {
      // Masks live in the copy's own space.
      var toCopy = CGAffineTransform(translationX: copy.position.x, y: copy.position.y)
        .rotated(by: copy.rotation).scaledBy(x: copy.scaleX, y: copy.scaleY)
        .translatedBy(x: -box.width / 2, y: -box.height / 2).inverted()
      layer["hasMask"] = true
      layer["masksProperties"] = [mask(CGPath(rect: clip, transform: &toCopy))]
    }
    return layer
  }

  /// Evenly spaced linear keyframes, or a single value when nothing changes.
  private func keyframes(_ values: [[Double]]) -> [String: Any] {
    guard let first = values.first, values.contains(where: { zip($0, first).contains { abs($0 - $1) > 1e-6 } }) else {
      let value = values.first ?? [0]
      return fixed(value.count == 1 ? rounded(value[0]) : value.map(rounded))
    }

    return ["a": 1, "k": values.enumerated().map { index, value -> [String: Any] in
      let time = Double(index) / Double(values.count - 1) * Double(frames)
      return [
        "t": rounded(time), "s": value.map(rounded),
        "o": ["x": [0.167], "y": [0.167]], "i": ["x": [0.833], "y": [0.833]],
      ]
    }]
  }

  private func rounded(_ value: Double) -> NSDecimalNumber { .rounded(value) }

  // MARK: - Motifs

  /// Leaves room for strokes that reach past the frame, because compositions crop to their size.
  private func bounds(of motif: VectorScene.Motif) -> CGSize {
    CGSize(width: motif.size.width * 1.3, height: motif.size.height * 1.3)
  }

  private func assets(for motif: VectorScene.Motif, index: Int) -> [[String: Any]] {
    let box = bounds(of: motif)
    let center = CGPoint(x: box.width / 2, y: box.height / 2)
    let id = "motif-\(index + 1)"
    switch motif {
    case let .graphic(graphic):
      let layers = graphic.printedShapes().enumerated().reversed().map { index, shape -> [String: Any] in
        var layer = layerProperties(index + 1, name: "Shape \(index + 1)", type: 4)
        layer["ks"] = transform(position: center, opacity: shape.opacity)
        layer["bm"] = shape.blendMode.lottieMode
        layer["shapes"] = [[
          "ty": "gr", "nm": "Shape",
          "it": shapes(shape.path) + [paint(shape.paint, evenOdd: shape.isEvenOdd), [
            "ty": "tr", "p": fixed([0, 0]), "a": fixed([0, 0]), "s": fixed([100, 100]), "r": fixed(0), "o": fixed(100),
          ]],
        ] as [String: Any]]
        return layer
      }
      return [["id": id, "nm": id, "layers": layers]]
    case let .picture(image, size):
      var layer = layerProperties(1, name: "Picture", type: 2)
      layer["refId"] = "\(id)-picture"
      var placement = transform(position: center, anchor: CGPoint(x: image.width / 2, y: image.height / 2))
      placement["s"] = fixed([
        size.width / CGFloat(image.width) * 100, size.height / CGFloat(image.height) * 100, 100,
      ])
      layer["ks"] = placement
      return [
        [
          "id": "\(id)-picture", "w": image.width, "h": image.height, "u": "", "e": 1,
          "p": "data:image/png;base64,\(image.pngData?.base64EncodedString() ?? "")",
        ],
        ["id": id, "nm": id, "layers": [layer]],
      ]
    }
  }

  private func paint(_ paint: VectorGraphic.Paint, evenOdd: Bool) -> [String: Any] {
    func gradient(_ stops: [VectorGraphic.Paint.GradientStop], type: Int, from start: CGPoint,
                  to end: CGPoint) -> [String: Any] {
      let colors = stops.flatMap { [$0.location, $0.color.red, $0.color.green, $0.color.blue] }
      let alphas = stops.contains { $0.color.alpha < 0.999 } ? stops.flatMap { [$0.location, $0.color.alpha] } : []
      return [
        "ty": "gf", "nm": "Gradient", "o": fixed(100), "r": evenOdd ? 2 : 1, "t": type,
        "s": fixed([rounded(start.x), rounded(start.y)]), "e": fixed([rounded(end.x), rounded(end.y)]),
        "g": ["p": stops.count, "k": fixed((colors + alphas).map(rounded))] as [String: Any],
      ]
    }
    switch paint {
    case let .solid(color, _):
      return [
        "ty": "fl", "nm": "Fill", "c": fixed([color.red, color.green, color.blue, 1].map(rounded)),
        "o": fixed(rounded(color.alpha * 100)), "r": evenOdd ? 2 : 1,
      ]
    case let .linearGradient(stops, start, end):
      return gradient(stops, type: 1, from: start, to: end)
    case let .radialGradient(stops, center, startRadius, endRadius):
      // Lottie gradients always begin at the center, so squeeze the stops into the part that shows.
      let inner = endRadius > 0 ? Double(startRadius / endRadius) : 0
      let squeezed = stops.map { stop in
        var stop = stop
        stop.location = inner + stop.location * (1 - inner)
        return stop
      }
      return gradient(squeezed, type: 2, from: center, to: CGPoint(x: center.x + endRadius, y: center.y))
    }
  }

  private func mask(_ path: CGPath) -> [String: Any] {
    // Masks hold one outline, so join separate shapes with zero-width seams that enclose nothing.
    var joined: [LottieOutline] = LottieOutline.outlines(in: path)
    if joined.count > 1 {
      var single = joined.removeFirst()
      let seam = single.vertices[0]
      for outline in joined {
        single.append(outline.rotatedToStartAndClosed())
        single.append(.init(vertices: [seam], incoming: [.zero], outgoing: [.zero], isClosed: false))
      }
      joined = [single]
    }
    return [
      "mode": "a", "inv": false, "nm": "Clip", "o": fixed(100), "x": fixed(0),
      "pt": fixed(joined.first?.json ?? LottieOutline(isClosed: true).json),
    ]
  }

  private func shapes(_ path: CGPath) -> [[String: Any]] {
    LottieOutline.outlines(in: path).map { ["ty": "sh", "nm": "Path", "ks": fixed($0.json)] }
  }
}

private extension NSDecimalNumber {
  /// Three decimals. Binary fractions would be written out with seventeen digits.
  static func rounded(_ value: Double) -> NSDecimalNumber {
    let scaled = (value * 1000).rounded()
    guard scaled.isFinite, abs(scaled) < 1e15 else { return .zero }

    return NSDecimalNumber(mantissa: UInt64(abs(scaled)), exponent: -3, isNegative: scaled < 0)
  }
}

/// A bezier outline with tangents relative to its points.
private struct LottieOutline {
  var vertices: [CGPoint] = []
  var incoming: [CGPoint] = []
  var outgoing: [CGPoint] = []
  var isClosed = false

  var json: [String: Any] {
    func pairs(_ points: [CGPoint]) -> [[NSDecimalNumber]] {
      points.map { [.rounded($0.x), .rounded($0.y)] }
    }
    return ["v": pairs(vertices), "i": pairs(incoming), "o": pairs(outgoing), "c": isClosed]
  }

  mutating func append(_ other: Self) {
    vertices += other.vertices
    incoming += other.incoming
    outgoing += other.outgoing
  }

  /// Repeats the first point at the end, so the outline can be part of a longer one.
  func rotatedToStartAndClosed() -> Self {
    guard let first = vertices.first else { return self }

    var result = self
    result.vertices.append(first)
    result.incoming.append(incoming[0])
    result.outgoing.append(.zero)
    result.incoming[0] = .zero
    return result
  }

  static func outlines(in path: CGPath) -> [Self] {
    var result: [Self] = []
    var current = Self()
    func finish() {
      if current.vertices.count > 1 { result.append(current) }
      current = Self()
    }
    func add(_ point: CGPoint, out: CGPoint = .zero, in tangent: CGPoint = .zero) {
      if !current.outgoing.isEmpty { current.outgoing[current.outgoing.count - 1] = out }
      current.vertices.append(point)
      current.incoming.append(tangent)
      current.outgoing.append(.zero)
    }
    path.applyWithBlock { pointer in
      let element = pointer.pointee, points = element.points
      switch element.type {
      case .moveToPoint:
        finish()
        add(points[0])
      case .addLineToPoint:
        add(points[0])
      case .addQuadCurveToPoint:
        let from = current.vertices.last ?? points[0], control = points[0], to = points[1]
        add(
          to, out: CGPoint(x: (control.x - from.x) * 2 / 3, y: (control.y - from.y) * 2 / 3),
          in: CGPoint(x: (control.x - to.x) * 2 / 3, y: (control.y - to.y) * 2 / 3),
        )
      case .addCurveToPoint:
        let from = current.vertices.last ?? points[0], to = points[2]
        add(
          to, out: CGPoint(x: points[0].x - from.x, y: points[0].y - from.y),
          in: CGPoint(x: points[1].x - to.x, y: points[1].y - to.y),
        )
      case .closeSubpath:
        if let first = current.vertices.first, let last = current.vertices.last, current.vertices.count > 1,
           hypot(first.x - last.x, first.y - last.y) < 0.001 {
          current.incoming[0] = current.incoming.removeLast()
          current.vertices.removeLast()
          current.outgoing.removeLast()
        }
        current.isClosed = true
        let start = current.vertices.first
        finish()
        if let start { add(start) }
      @unknown default:
        break
      }
    }
    finish()
    return result
  }
}

extension VectorGraphic {
  struct PrintedShape {
    var path: CGPath
    var paint: Paint
    var isEvenOdd = false
    var opacity: Double
    var blendMode: TesseraBlendMode
  }

  /// Every painted area as a plain filled path, back to front, with groups, clips and strokes resolved.
  func printedShapes() -> [PrintedShape] {
    func resolve(
      _ elements: [Element], transform: CGAffineTransform, clips: [CGPath], opacity: Double,
      blendMode: TesseraBlendMode,
    ) -> [PrintedShape] {
      elements.flatMap { element -> [PrintedShape] in
        switch element {
        case let .shape(vectorPath, fill, eoFill, stroke, ownOpacity, ownMode):
          let path = vectorPath.makeCGPath()
          var parts: [PrintedShape] = []
          func add(_ part: CGPath, _ paint: Paint, evenOdd: Bool) {
            var transform = transform
            guard var placed = part.copy(using: &transform) else { return }

            for clip in clips { placed = placed.intersection(clip, using: evenOdd ? .evenOdd : .winding) }
            guard !placed.isEmpty else { return }

            parts.append(PrintedShape(
              path: placed, paint: paint.applying(transform), isEvenOdd: evenOdd && clips.isEmpty,
              opacity: opacity * ownOpacity, blendMode: ownMode == .normal ? blendMode : ownMode,
            ))
          }
          if let fill { add(path, fill, evenOdd: eoFill) }
          if let stroke, stroke.lineWidth > 0 {
            let dashed = stroke.dash.isEmpty ? path : path.copy(
              dashingWithPhase: stroke.dashPhase,
              lengths: stroke.dash,
            )
            add(dashed.copy(
              strokingWithWidth: stroke.lineWidth, lineCap: stroke.lineCap.cgCap, lineJoin: stroke.lineJoin.cgJoin,
              miterLimit: stroke.miterLimit,
            ), stroke.paint, evenOdd: false)
          }
          return parts
        case let .group(translation, rotation, scaleX, scaleY, ownOpacity, ownMode, clipPath, children):
          var inner = CGAffineTransform(translationX: translation.x, y: translation.y)
            .rotated(by: rotation).scaledBy(x: scaleX, y: scaleY).concatenating(transform)
          return resolve(
            children, transform: inner, clips: clips + [clipPath?.makeCGPath().copy(using: &inner)].compactMap(\.self),
            opacity: opacity * ownOpacity, blendMode: ownMode == .normal ? blendMode : ownMode,
          )
        }
      }
    }
    return resolve(elements, transform: .identity, clips: [], opacity: 1, blendMode: .normal)
  }
}

private extension VectorGraphic.Paint {
  func applying(_ transform: CGAffineTransform) -> Self {
    switch self {
    case .solid: self
    case let .linearGradient(stops, start, end):
      .linearGradient(stops: stops, start: start.applying(transform), end: end.applying(transform))
    case let .radialGradient(stops, center, startRadius, endRadius):
      .radialGradient(
        stops: stops, center: center.applying(transform), startRadius: startRadius * hypot(transform.a, transform.b),
        endRadius: endRadius * hypot(transform.a, transform.b),
      )
    }
  }
}

private extension TesseraBlendMode {
  var lottieMode: Int {
    switch self {
    case .normal, .destinationOut: 0
    case .multiply: 1
    case .screen: 2
    case .overlay: 3
    case .darken: 4
    case .lighten: 5
    case .colorBurn: 7
    case .softLight: 9
    case .difference: 10
    }
  }
}
