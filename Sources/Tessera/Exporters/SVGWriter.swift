// By Dennis Müller

import CoreGraphics
import Foundation

/// Writes a `VectorScene` as SVG: motifs in `<defs>`, one `<use>` per copy.
struct SVGWriter {
  /// One looping movement. Each copy starts at its own point in the loop, so the movement travels across the pattern.
  struct Animation {
    var name: String
    /// Declarations for `@keyframes`.
    var keyframes: String
    var timing: String
    /// How far into the loop a copy begins, from 0 to 1, and whether it runs backwards.
    var start: (VectorScene.Copy) -> (progress: Double, isReversed: Bool)
  }

  let scene: VectorScene
  let options: TesseraVectorExporter.SVGOptions
  var animations: [Animation] = []
  /// Whole tiles the pattern travels per loop.
  var drift: (x: Int, y: Int) = (0, 0)
  var duration = 0.0

  private var definitions: [String] = []
  private var colorNames: [String: String] = [:]
  private var namedColors: [String: String] = [:]
  private var identifiers = 0

  init(scene: VectorScene, options: TesseraVectorExporter.SVGOptions) {
    self.scene = scene
    self.options = options
  }

  mutating func document() -> String {
    let width = scene.size.width, height = scene.size.height
    var background = ""
    if let color = options.backgroundColor {
      background = "<rect width=\"\(number(width))\" height=\"\(number(height))\" fill=\"\(name(color, role: .background))\"/>"
    }
    for (index, motif) in scene.motifs.enumerated() {
      definitions.append("<g id=\"sym-\(index + 1)\">\(markup(motif))</g>")
    }
    var content = scene.layers.map { markup($0) }.joined()
    if options.artworkOpacity < 0.999 { content = "<g opacity=\"\(number(options.artworkOpacity))\">\(content)</g>" }
    let shown = options.size ?? scene.size
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(number(shown.width))\" height=\"\(number(shown.height))\""
      + (options.size == nil ? "" : " preserveAspectRatio=\"none\"")
      + " viewBox=\"0 0 \(number(width)) \(number(height))\">"
      + style() + "<defs>\(definitions.joined())</defs>" + background + content + "</svg>"
  }

  // MARK: - Layers

  private mutating func markup(_ layer: VectorScene.Layer) -> String {
    var copies = layer.copies.map { markup($0) }.joined()
    if drift != (0, 0) {
      // Bring in the neighboring tiles the pattern slides through.
      copies = "<g id=\"\(layer.id)-tile\">\(copies)</g>"
      for x in 0...abs(drift.x) {
        for y in 0...abs(drift.y) where x + y > 0 {
          copies += "<use href=\"#\(layer.id)-tile\" x=\"\(number(-CGFloat(x * drift.x.signum()) * scene.size.width))\""
            + " y=\"\(number(-CGFloat(y * drift.y.signum()) * scene.size.height))\"/>"
        }
      }
      copies = "<g class=\"tessera-drift\">\(copies)</g>"
    }
    var styles: [String] = []
    if let mode = layer.blendMode.svgMixBlendMode { styles.append("mix-blend-mode:\(mode)") }
    if layer.copies.contains(where: { $0.blendMode != .normal }) { styles.append("isolation:isolate") }
    let attributes = "id=\"\(layer.id)\"" + fade(layer.opacity) +
      (styles.isEmpty ? "" : " style=\"\(styles.joined(separator: ";"))\"")
    return layer.clips.reduce("<g \(attributes)>\(copies)</g>") { inner, clip in
      "<g clip-path=\"url(#\(define(clip: .init(cgPath: clip))))\">\(inner)</g>"
    }
  }

  private mutating func markup(_ copy: VectorScene.Copy) -> String {
    let use = "<use href=\"#sym-\(copy.motif + 1)\""
    let transform = "translate(\(number(copy.position.x)) \(number(copy.position.y)))"
      + (abs(copy.rotation) > 1e-5 ? " rotate(\(number(copy.rotation * 180 / .pi)))" : "")
      + (copy.scaleX == 1 && copy.scaleY == 1 ? "" : " scale(\(number(copy.scaleX, 4)) \(number(copy.scaleY, 4)))")
    let look = fade(copy.opacity) + (copy.blendMode.svgMixBlendMode.map { " style=\"mix-blend-mode:\($0)\"" } ?? "")
    var result: String
    if animations.isEmpty || copy.placement == nil {
      result = "\(use) transform=\"\(transform)\"\(look)/>"
    } else {
      // A CSS transform replaces the attribute, so the movement needs an element of its own inside the placed copy.
      result = animations.reduce(use + "/>") { inner, animation in
        let start = animation.start(copy)
        let progress = start.progress - floor(start.progress)
        let timing = "animation-delay:-\(number(progress * duration, 3))s" +
          (start.isReversed ? ";animation-direction:reverse" : "")
        return "<g class=\"\(animation.name)\" style=\"\(timing)\">\(inner)</g>"
      }
      result = "<g transform=\"\(transform)\"\(look)>\(result)</g>"
    }
    if let clip = copy.clip {
      let id = define(clip: .init(cgPath: CGPath(rect: clip, transform: nil)))
      result = "<g clip-path=\"url(#\(id))\">\(result)</g>"
    }
    return result
  }

  private mutating func define(clip path: VectorGraphic.VectorPath) -> String {
    identifiers += 1
    let id = "clip-\(identifiers)"
    definitions
      .append("<clipPath id=\"\(id)\"><path d=\"\(path.svgPathData(precision: options.precision))\"/></clipPath>")
    return id
  }

  // MARK: - Motifs

  private mutating func markup(_ motif: VectorScene.Motif) -> String {
    switch motif {
    case let .graphic(graphic):
      return markup(graphic.elements)
    case let .picture(image, size):
      let data = image.pngData?.base64EncodedString() ?? ""
      return "<image href=\"data:image/png;base64,\(data)\" x=\"\(number(-size.width / 2))\" y=\"\(number(-size.height / 2))\""
        + " width=\"\(number(size.width))\" height=\"\(number(size.height))\"/>"
    }
  }

  private mutating func markup(_ elements: [VectorGraphic.Element]) -> String {
    var result = ""
    for element in elements {
      switch element {
      case let .shape(path, fill, eoFill, stroke, opacity, blendMode):
        var attributes = "d=\"\(path.svgPathData(precision: options.precision))\""
        attributes += fill.map { paint($0, as: "fill") } ?? " fill=\"none\""
        if fill != nil, eoFill { attributes += " fill-rule=\"evenodd\"" }
        if let stroke, stroke.lineWidth > 0 {
          attributes += paint(stroke.paint, as: "stroke") + " stroke-width=\"\(number(stroke.lineWidth))\""
            + " stroke-linecap=\"\(stroke.lineCap.rawValue)\" stroke-linejoin=\"\(stroke.lineJoin.rawValue)\""
          if stroke.lineJoin == .miter { attributes += " stroke-miterlimit=\"\(number(stroke.miterLimit))\"" }
          if !stroke.dash.isEmpty {
            attributes += " stroke-dasharray=\"\(stroke.dash.map { number($0) }.joined(separator: " "))\""
            if stroke.dashPhase != 0 { attributes += " stroke-dashoffset=\"\(number(stroke.dashPhase))\"" }
          }
        }
        result += "<path \(attributes)\(fade(opacity))\(blending(blendMode))/>"
      case let .group(translation, rotation, scaleX, scaleY, opacity, blendMode, clipPath, children):
        var transforms: [String] = []
        if translation != .zero { transforms.append("translate(\(number(translation.x)) \(number(translation.y)))") }
        if abs(rotation) > 1e-5 { transforms.append("rotate(\(number(rotation * 180 / .pi)))") }
        if scaleX != 1 || scaleY != 1 { transforms.append("scale(\(number(scaleX, 4)) \(number(scaleY, 4)))") }
        var attributes = fade(opacity) + blending(blendMode)
        if !transforms.isEmpty { attributes += " transform=\"\(transforms.joined(separator: " "))\"" }
        if let clipPath { attributes += " clip-path=\"url(#\(define(clip: clipPath)))\"" }
        result += "<g\(attributes)>\(markup(children))</g>"
      }
    }
    return result
  }

  private func fade(_ opacity: Double) -> String {
    opacity < 0.999 ? " opacity=\"\(number(opacity))\"" : ""
  }

  private func blending(_ mode: TesseraBlendMode) -> String {
    mode.svgMixBlendMode.map { " style=\"mix-blend-mode:\($0)\"" } ?? ""
  }

  // MARK: - Colors

  private mutating func paint(_ paint: VectorGraphic.Paint, as attribute: String) -> String {
    let stops: [VectorGraphic.Paint.GradientStop]
    let opening: String, closing: String
    switch paint {
    case let .solid(color, role):
      let alpha = color.alpha < 0.999 ? " \(attribute)-opacity=\"\(number(color.alpha))\"" : ""
      return " \(attribute)=\"\(name(color, role: role))\"\(alpha)"
    case let .linearGradient(colors, start, end):
      stops = colors
      opening = "<linearGradient x1=\"\(number(start.x))\" y1=\"\(number(start.y))\" x2=\"\(number(end.x))\" y2=\"\(number(end.y))\""
      closing = "</linearGradient>"
    case let .radialGradient(colors, center, startRadius, endRadius):
      stops = colors
      opening = "<radialGradient cx=\"\(number(center.x))\" cy=\"\(number(center.y))\" fr=\"\(number(startRadius))\" r=\"\(number(endRadius))\""
      closing = "</radialGradient>"
    }
    identifiers += 1
    let id = "grad-\(identifiers)"
    let colors = stops.map { stop in
      "<stop offset=\"\(number(stop.location * 100))%\" stop-color=\"\(name(stop.color, role: stop.role))\""
        + (stop.color.alpha < 0.999 ? " stop-opacity=\"\(number(stop.color.alpha))\"" : "") + "/>"
    }.joined()
    definitions.append("\(opening) id=\"\(id)\" gradientUnits=\"userSpaceOnUse\">\(colors)\(closing)")
    return " \(attribute)=\"url(#\(id))\""
  }

  /// The color as a custom property with the plain color as its fallback. One name always means one color, so artwork
  /// that gives two colors the same role still keeps both.
  private mutating func name(_ color: VectorGraphic.RGBA, role: VectorGraphic.InkRole?) -> String {
    let hex = color.hexString
    guard options.emitCSSVariables else { return hex }

    let property: String
    if let role, namedColors[role.cssVariableName, default: hex] == hex {
      property = role.cssVariableName
    } else if let known = colorNames[hex] {
      property = known
    } else {
      property = (1...).lazy.map { "--tessera-ink-\($0)" }.first { namedColors[$0] == nil } ?? "--tessera-ink"
      colorNames[hex] = property
    }
    namedColors[property] = hex
    return "var(\(property),\(hex))"
  }

  private func style() -> String {
    func root(_ colors: [String: String]) -> String {
      ":root{" + colors.sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
        .map { "\($0.key):\($0.value);" }.joined() + "}"
    }
    func palette(_ colors: [VectorGraphic.InkRole: VectorGraphic.RGBA]?) -> String? {
      guard let colors, !colors.isEmpty else { return nil }

      return root(colors.reduce(into: [:]) { $0[$1.key.cssVariableName] = $1.value.hexString })
    }
    var css = ""
    if options.emitCSSVariables, !namedColors.isEmpty {
      css += root(namedColors)
      if let light = palette(options.adaptiveLightPalette) { css += "@media (prefers-color-scheme:light){\(light)}" }
      if let dark = palette(options.adaptiveDarkPalette) { css += "@media (prefers-color-scheme:dark){\(dark)}" }
    }
    let seconds = number(duration, 3)
    for animation in animations {
      css += "@keyframes \(animation.name){\(animation.keyframes)}"
        + ".\(animation.name){animation:\(animation.name) \(seconds)s \(animation.timing) infinite}"
    }
    if drift != (0, 0) {
      css += "@keyframes tessera-drift{to{transform:translate(\(number(CGFloat(drift.x) * scene.size.width))px,"
        + "\(number(CGFloat(drift.y) * scene.size.height))px)}}.tessera-drift{animation:tessera-drift \(seconds)s linear infinite}"
    }
    if !animations.isEmpty || drift != (0, 0) {
      // Visitors who ask for less motion get the still pattern.
      css += "@media (prefers-reduced-motion:reduce){*{animation:none!important}}"
    }
    return css.isEmpty ? "" : "<style>\(css)</style>"
  }

  private func number(_ value: CGFloat, _ precision: Int? = nil) -> String {
    SVGNumber.format(value, precision: precision ?? options.precision)
  }
}

/// Shortest decimal text for a coordinate. Fixed-point arithmetic keeps exports with many thousands of points quick.
enum SVGNumber {
  static func format(_ value: CGFloat, precision: Int) -> String {
    guard value.isFinite else { return "0" }

    let unit = [1, 10, 100, 1000, 10000][max(0, min(4, precision))]
    let scaled = Int((abs(Double(value)) * Double(unit)).rounded())
    guard scaled > 0 else { return "0" }

    var text = value < 0 ? "-" : ""
    text += String(scaled / unit)
    var rest = scaled % unit
    if rest > 0 {
      text += "."
      var place = unit / 10
      while rest > 0 {
        text += String(rest / place)
        rest %= place
        place /= 10
      }
    }
    return text
  }
}
