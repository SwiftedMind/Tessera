// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI

/// Native vector exporters powered by `VectorGraphic` Scene IR:
/// - `<defs>` / `<use>` reusable SVG (10–50× smaller, Figma/Illustrator-ready, CSS custom-property tokens)
/// - Direct CoreGraphics vector PDF (zero `ImageRenderer` overhead for vector layers)
/// - Color-separated Ink-Plate PDF & layered SVG for Risograph, screenprint, and pen plotters.
public enum TesseraVectorExporter {
  public struct SVGOptions: Hashable, Sendable {
    public var backgroundColor: VectorGraphic.RGBA?
    public var emitCSSVariables: Bool
    public var adaptiveLightPalette: [VectorGraphic.InkRole: VectorGraphic.RGBA]?
    public var adaptiveDarkPalette: [VectorGraphic.InkRole: VectorGraphic.RGBA]?
    public var precision: Int

    public init(
      backgroundColor: VectorGraphic.RGBA? = nil,
      emitCSSVariables: Bool = true,
      adaptiveLightPalette: [VectorGraphic.InkRole: VectorGraphic.RGBA]? = nil,
      adaptiveDarkPalette: [VectorGraphic.InkRole: VectorGraphic.RGBA]? = nil,
      precision: Int = 2,
    ) {
      self.backgroundColor = backgroundColor
      self.emitCSSVariables = emitCSSVariables
      self.adaptiveLightPalette = adaptiveLightPalette
      self.adaptiveDarkPalette = adaptiveDarkPalette
      self.precision = max(1, min(4, precision))
    }
  }

  public struct InkPlateOptions: Hashable, Sendable {
    public var backgroundColor: VectorGraphic.RGBA?
    public var includeCropMarks: Bool
    public var marginPoints: CGFloat
    public var pageSize: CGSize?

    public init(
      backgroundColor: VectorGraphic.RGBA? = nil,
      includeCropMarks: Bool = true,
      marginPoints: CGFloat = 24,
      pageSize: CGSize? = nil,
    ) {
      self.backgroundColor = backgroundColor
      self.includeCropMarks = includeCropMarks
      self.marginPoints = max(0, marginPoints)
      self.pageSize = pageSize
    }
  }

  // MARK: - Native <defs>/<use> SVG Export

  /// Exports a vector-backed `TesseraSnapshot` to clean `<defs>`/`<use>` SVG markup.
  /// Returns `nil` if the snapshot contains no `VectorGraphic`-backed symbols.
  public static func exportSVG(
    snapshot: TesseraSnapshot,
    options: SVGOptions = .init(),
  ) -> String? {
    let model = snapshot.renderModel
    let size = snapshot.size
    guard size.width > 0, size.height > 0 else { return nil }

    let layers: [(id: String, drawing: SnapshotLayerDrawing, offset: CGSize, opacity: Double, blendMode: TesseraBlendMode, clipPath: CGPath?)] =
      [("base", model.baseDrawing, model.baseOffset, 1.0, model.baseBlendMode, nil)] +
      model.additionalLayers.enumerated().map { idx, layer in
        ("layer-\(idx + 1)", layer.drawing, layer.offset, layer.opacity, layer.blendMode, layer.clipMaskPath)
      }

    var hasAnyVector = false
    for layer in layers {
      if layer.drawing.symbols.contains(where: \.hasVectorGraphic) {
        hasAnyVector = true
        break
      }
    }
    guard hasAnyVector else { return nil }

    let precision = options.precision
    var defs: [String] = []
    var defIDBySymbol: [UUID: String] = [:]
    var discoveredRoles: [VectorGraphic.InkRole: VectorGraphic.RGBA] = [:]
    var gradientCounter = 0

    func fmt(_ v: CGFloat) -> String {
      let scale = pow(10.0, Double(precision))
      let r = (Double(v) * scale).rounded() / scale
      if abs(r - r.rounded()) < 1e-6 { return String(Int(r.rounded())) }
      return String(format: "%.\(precision)f", r)
        .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
        .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
    }

    func paintAttr(_ paint: VectorGraphic.Paint) -> String {
      switch paint {
      case let .solid(rgba, role):
        if let role {
          discoveredRoles[role] = discoveredRoles[role] ?? rgba
          if options.emitCSSVariables {
            return "var(\(role.cssVariableName), \(rgba.hexString))"
          }
        }
        return rgba.hexString
      case let .linearGradient(stops, start, end):
        gradientCounter += 1
        let gid = "grad-\(gradientCounter)"
        let stopTags = stops.map { stop -> String in
          let col: String
          if let role = stop.role, options.emitCSSVariables {
            discoveredRoles[role] = discoveredRoles[role] ?? stop.color
            col = "var(\(role.cssVariableName), \(stop.color.hexString))"
          } else {
            col = stop.color.hexString
          }
          return "<stop offset=\"\(fmt(CGFloat(stop.location * 100)))%\" stop-color=\"\(col)\" stop-opacity=\"\(fmt(CGFloat(stop.color.alpha)))\"/>"
        }.joined()
        defs.append("<linearGradient id=\"\(gid)\" gradientUnits=\"userSpaceOnUse\" x1=\"\(fmt(start.x))\" y1=\"\(fmt(start.y))\" x2=\"\(fmt(end.x))\" y2=\"\(fmt(end.y))\">\(stopTags)</linearGradient>")
        return "url(#\(gid))"
      case let .radialGradient(stops, center, _, endRadius):
        gradientCounter += 1
        let gid = "grad-\(gradientCounter)"
        let stopTags = stops.map { stop -> String in
          "<stop offset=\"\(fmt(CGFloat(stop.location * 100)))%\" stop-color=\"\(stop.color.hexString)\" stop-opacity=\"\(fmt(CGFloat(stop.color.alpha)))\"/>"
        }.joined()
        defs.append("<radialGradient id=\"\(gid)\" gradientUnits=\"userSpaceOnUse\" cx=\"\(fmt(center.x))\" cy=\"\(fmt(center.y))\" r=\"\(fmt(endRadius))\">\(stopTags)</radialGradient>")
        return "url(#\(gid))"
      }
    }

    func renderElements(_ elements: [VectorGraphic.Element]) -> String {
      elements.map { element -> String in
        switch element {
        case let .shape(path, fill, eoFill, stroke, opacity, blendMode):
          var attrs: [String] = ["d=\"\(path.svgPathData(precision: precision))\""]
          if let fill {
            attrs.append("fill=\"\(paintAttr(fill))\"")
            if case let .solid(rgba, _) = fill, rgba.alpha < 0.999 {
              attrs.append("fill-opacity=\"\(fmt(CGFloat(rgba.alpha)))\"")
            }
            if eoFill { attrs.append("fill-rule=\"evenodd\"") }
          } else {
            attrs.append("fill=\"none\"")
          }
          if let stroke, stroke.lineWidth > 0 {
            attrs.append("stroke=\"\(paintAttr(stroke.paint))\"")
            attrs.append("stroke-width=\"\(fmt(stroke.lineWidth))\"")
            attrs.append("stroke-linecap=\"\(stroke.lineCap.rawValue)\"")
            attrs.append("stroke-linejoin=\"\(stroke.lineJoin.rawValue)\"")
            if !stroke.dash.isEmpty {
              attrs.append("stroke-dasharray=\"\(stroke.dash.map { fmt($0) }.joined(separator: " "))\"")
            }
          }
          if opacity < 0.999 { attrs.append("opacity=\"\(fmt(CGFloat(opacity)))\"") }
          if let mix = blendMode.svgMixBlendMode { attrs.append("style=\"mix-blend-mode:\(mix)\"") }
          return "<path \(attrs.joined(separator: " "))/>"
        case let .group(tx, rot, sx, sy, opacity, blendMode, _, children):
          var attrs: [String] = []
          let deg = rot * 180 / .pi
          var tf: [String] = []
          if abs(tx.x) > 1e-4 || abs(tx.y) > 1e-4 { tf.append("translate(\(fmt(tx.x)) \(fmt(tx.y)))") }
          if abs(deg) > 1e-3 { tf.append("rotate(\(fmt(CGFloat(deg))))") }
          if abs(sx - 1) > 1e-4 || abs(sy - 1) > 1e-4 { tf.append("scale(\(fmt(sx)) \(fmt(sy)))") }
          if !tf.isEmpty { attrs.append("transform=\"\(tf.joined(separator: " "))\"") }
          if opacity < 0.999 { attrs.append("opacity=\"\(fmt(CGFloat(opacity)))\"") }
          if let mix = blendMode.svgMixBlendMode { attrs.append("style=\"mix-blend-mode:\(mix)\"") }
          let attrStr = attrs.isEmpty ? "" : " " + attrs.joined(separator: " ")
          return "<g\(attrStr)>\(renderElements(children))</g>"
        }
      }.joined()
    }

    // Build reusable <defs> for static vector symbols.
    var symIndex = 0
    for layer in layers {
      for sym in layer.drawing.symbols where sym.staticVectorGraphic != nil && sym.vectorBuilder == nil {
        guard defIDBySymbol[sym.id] == nil, let graphic = sym.staticVectorGraphic else { continue }
        symIndex += 1
        let defID = "sym-\(symIndex)"
        defIDBySymbol[sym.id] = defID
        defs.append("<g id=\"\(defID)\">\(renderElements(graphic.elements))</g>")
      }
    }

    let offsets = ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: model.edgeBehavior)
    var bodyLayers: [String] = []

    if let bg = options.backgroundColor {
      discoveredRoles[.background] = bg
      let fill = options.emitCSSVariables ? "var(--tessera-paper, \(bg.hexString))" : bg.hexString
      bodyLayers.append("<rect width=\"\(fmt(size.width))\" height=\"\(fmt(size.height))\" fill=\"\(fill)\"/>")
    }

    for layer in layers {
      let leavesByID = layer.drawing.symbols.reduce(into: [UUID: Symbol]()) { $0[$1.id] = $1 }
      var clipAttr = ""
      if let cgClip = layer.clipPath {
        let cid = "clip-\(layer.id)"
        let vClip = VectorGraphic.VectorPath(cgPath: cgClip)
        defs.append("<clipPath id=\"\(cid)\"><path d=\"\(vClip.svgPathData(precision: precision))\"/></clipPath>")
        clipAttr = " clip-path=\"url(#\(cid))\""
      }

      var items: [String] = []
      for placement in layer.drawing.placements where placement.opacity > 0 {
        guard let leaf = leavesByID[placement.renderSymbolId], leaf.hasVectorGraphic else { continue }
        let deg = placement.rotationRadians * 180 / .pi
        let sx = placement.scale * placement.scaleX
        let sy = placement.scale * placement.scaleY

        for wrap in offsets {
          let x = placement.position.x + layer.offset.width + wrap.x
          let y = placement.position.y + layer.offset.height + wrap.y
          let pad = max(leaf.resolvedVectorGraphic()?.size.width ?? 0, leaf.resolvedVectorGraphic()?.size.height ?? 0) * max(abs(sx), abs(sy))
          if x + pad < 0 || x - pad > size.width || y + pad < 0 || y - pad > size.height { continue }

          let tf = "translate(\(fmt(x)) \(fmt(y))) rotate(\(fmt(CGFloat(deg)))) scale(\(fmt(sx)) \(fmt(sy)))"
          var extra = ""
          if placement.opacity < 0.999 { extra += " opacity=\"\(fmt(CGFloat(placement.opacity)))\"" }
          if let mix = placement.blendMode.svgMixBlendMode { extra += " style=\"mix-blend-mode:\(mix)\"" }

          if let defID = defIDBySymbol[leaf.id] {
            items.append("<use href=\"#\(defID)\" transform=\"\(tf)\"\(extra)/>")
          } else {
            let ctx = SymbolPlacementContext(
              variantIndex: placement.occurrenceIndex,
              seed: placement.instanceSeed,
              morphProgress: placement.hasMorphField ? placement.morphProgress : nil,
              colorProgress: placement.hasColorField ? placement.colorProgress : nil,
              time: placement.animationTime,
              normalizedPosition: CGPoint(x: x / size.width, y: y / size.height),
            )
            if let graphic = leaf.resolvedVectorGraphic(for: ctx) {
              items.append("<g transform=\"\(tf)\"\(extra)>\(renderElements(graphic.elements))</g>")
            }
          }
        }
      }

      var layerAttrs = "id=\"\(layer.id)\"\(clipAttr)"
      if layer.opacity < 0.999 { layerAttrs += " opacity=\"\(fmt(CGFloat(layer.opacity)))\"" }
      if let mix = layer.blendMode.svgMixBlendMode { layerAttrs += " style=\"mix-blend-mode:\(mix)\"" }
      bodyLayers.append("<g \(layerAttrs)>\(items.joined())</g>")
    }

    var styleBlock = ""
    if options.emitCSSVariables, !discoveredRoles.isEmpty {
      let rootVars = discoveredRoles
        .sorted { $0.key.cssVariableName < $1.key.cssVariableName }
        .map { "\($0.key.cssVariableName):\($0.value.hexString);" }
        .joined()
      var css = ":root{\(rootVars)}"
      if let light = options.adaptiveLightPalette, !light.isEmpty {
        let lv = light.sorted { $0.key.cssVariableName < $1.key.cssVariableName }
          .map { "\($0.key.cssVariableName):\($0.value.hexString);" }.joined()
        css += "@media (prefers-color-scheme:light){:root{\(lv)}}"
      }
      if let dark = options.adaptiveDarkPalette, !dark.isEmpty {
        let dv = dark.sorted { $0.key.cssVariableName < $1.key.cssVariableName }
          .map { "\($0.key.cssVariableName):\($0.value.hexString);" }.joined()
        css += "@media (prefers-color-scheme:dark){:root{\(dv)}}"
      }
      styleBlock = "<style>\(css)</style>"
    }

    let defsBlock = defs.isEmpty ? "" : "<defs>\(defs.joined())</defs>"
    return "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(fmt(size.width))\" height=\"\(fmt(size.height))\" viewBox=\"0 0 \(fmt(size.width)) \(fmt(size.height))\">\(styleBlock)\(defsBlock)\(bodyLayers.joined())</svg>"
  }

  // MARK: - Direct CoreGraphics Vector PDF & Color-Separated Ink Plates

  /// Exports a vector-backed snapshot directly to a CoreGraphics PDF (zero `ImageRenderer` rasterization).
  public static func exportDirectPDF(
    snapshot: TesseraSnapshot,
    to destinationURL: URL,
    backgroundColor: VectorGraphic.RGBA? = nil,
    pageSize: CGSize? = nil,
  ) throws -> URL {
    let targetSize = pageSize ?? snapshot.size
    var mediaBox = CGRect(origin: .zero, size: targetSize)
    guard let consumer = CGDataConsumer(url: destinationURL as CFURL),
          let cg = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
      throw RenderError.failedToCreateDestination
    }

    cg.beginPDFPage(nil)
    // Flip to top-left origin matching SwiftUI coordinates.
    cg.translateBy(x: 0, y: targetSize.height)
    cg.scaleBy(x: 1, y: -1)
    if let bg = backgroundColor {
      cg.setFillColor(bg.cgColor)
      cg.fill(CGRect(origin: .zero, size: targetSize))
    }
    drawSnapshot(snapshot, in: cg, filteringRole: nil)
    cg.endPDFPage()
    cg.closePDF()
    return destinationURL
  }

  /// Exports a multi-page printmaking PDF with one separated ink plate per `InkRole`
  /// plus registration crop marks (for Risograph, screenprint, foil, and pen plotters).
  public static func exportInkPlatesPDF(
    snapshot: TesseraSnapshot,
    to destinationURL: URL,
    options: InkPlateOptions = .init(),
  ) throws -> URL {
    let roles = distinctInkRoles(in: snapshot)
    guard !roles.isEmpty else {
      return try exportDirectPDF(
        snapshot: snapshot,
        to: destinationURL,
        backgroundColor: options.backgroundColor,
        pageSize: options.pageSize,
      )
    }

    let artSize = options.pageSize ?? snapshot.size
    let margin = options.includeCropMarks ? options.marginPoints : 0
    let pageSize = CGSize(width: artSize.width + margin * 2, height: artSize.height + margin * 2)
    var mediaBox = CGRect(origin: .zero, size: pageSize)
    guard let consumer = CGDataConsumer(url: destinationURL as CFURL),
          let cg = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
      throw RenderError.failedToCreateDestination
    }

    for role in roles {
      cg.beginPDFPage(nil)
      cg.translateBy(x: 0, y: pageSize.height)
      cg.scaleBy(x: 1, y: -1)
      cg.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
      cg.fill(CGRect(origin: .zero, size: pageSize))

      cg.saveGState()
      cg.translateBy(x: margin, y: margin)
      cg.clip(to: CGRect(origin: .zero, size: artSize))
      drawSnapshot(snapshot, in: cg, filteringRole: role)
      cg.restoreGState()

      if options.includeCropMarks, margin >= 8 {
        drawRegistrationMarks(in: cg, artRect: CGRect(origin: CGPoint(x: margin, y: margin), size: artSize))
      }
      cg.endPDFPage()
    }
    cg.closePDF()
    return destinationURL
  }

  /// Returns the distinct `InkRole` plates present in a vector-backed snapshot.
  public static func distinctInkRoles(in snapshot: TesseraSnapshot) -> [VectorGraphic.InkRole] {
    var seen: Set<VectorGraphic.InkRole> = []
    var ordered: [VectorGraphic.InkRole] = []
    let allSymbols = snapshot.renderModel.baseDrawing.symbols +
      snapshot.renderModel.additionalLayers.flatMap(\.drawing.symbols)
    for sym in allSymbols {
      guard let graphic = sym.resolvedVectorGraphic() else { continue }
      for role in graphic.inkRoles() where seen.insert(role).inserted {
        ordered.append(role)
      }
    }
    return ordered
  }

  private static func drawSnapshot(
    _ snapshot: TesseraSnapshot,
    in cg: CGContext,
    filteringRole: VectorGraphic.InkRole?,
  ) {
    let model = snapshot.renderModel
    let size = snapshot.size
    let offsets = ShapePlacementWrapping.wrapOffsets(for: size, edgeBehavior: model.edgeBehavior)

    func drawLayer(
      _ drawing: SnapshotLayerDrawing,
      offset: CGSize,
      opacity: Double,
      blendMode: TesseraBlendMode,
      clipMaskPath: CGPath?,
    ) {
      let leaves = drawing.symbols.reduce(into: [UUID: Symbol]()) { $0[$1.id] = $1 }
      cg.saveGState()
      if opacity < 1 { cg.setAlpha(CGFloat(max(0, min(1, opacity)))) }
      if blendMode != .normal, filteringRole == nil { cg.setBlendMode(blendMode.cgBlendMode) }
      if let clipMaskPath {
        cg.addPath(clipMaskPath)
        cg.clip()
      }
      for placement in drawing.placements where placement.opacity > 0 {
        guard let leaf = leaves[placement.renderSymbolId], leaf.hasVectorGraphic else { continue }
        let ctx = SymbolPlacementContext(
          variantIndex: placement.occurrenceIndex,
          seed: placement.instanceSeed,
          morphProgress: placement.hasMorphField ? placement.morphProgress : nil,
          colorProgress: placement.hasColorField ? placement.colorProgress : nil,
          time: placement.animationTime,
          normalizedPosition: CGPoint(
            x: size.width > 0 ? placement.position.x / size.width : 0.5,
            y: size.height > 0 ? placement.position.y / size.height : 0.5,
          ),
        )
        guard let graphic = leaf.resolvedVectorGraphic(for: ctx) else { continue }
        for wrap in offsets {
          cg.saveGState()
          if placement.opacity < 1 { cg.setAlpha(CGFloat(max(0, min(1, placement.opacity)))) }
          if placement.blendMode != .normal, filteringRole == nil { cg.setBlendMode(placement.blendMode.cgBlendMode) }
          cg.translateBy(
            x: placement.position.x + offset.width + wrap.x,
            y: placement.position.y + offset.height + wrap.y,
          )
          cg.rotate(by: placement.rotationRadians)
          cg.scaleBy(x: placement.scale * placement.scaleX, y: placement.scale * placement.scaleY)
          graphic.draw(in: cg, filteringRole: filteringRole)
          cg.restoreGState()
        }
      }
      cg.restoreGState()
    }

    drawLayer(model.baseDrawing, offset: model.baseOffset, opacity: 1, blendMode: model.baseBlendMode, clipMaskPath: nil)
    for layer in model.additionalLayers where layer.opacity > 0 {
      drawLayer(layer.drawing, offset: layer.offset, opacity: layer.opacity, blendMode: layer.blendMode, clipMaskPath: layer.clipMaskPath)
    }
  }

  private static func drawRegistrationMarks(in cg: CGContext, artRect: CGRect) {
    cg.saveGState()
    cg.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    cg.setLineWidth(0.5)
    let len: CGFloat = 10
    let gap: CGFloat = 4
    let corners: [(CGPoint, CGFloat, CGFloat)] = [
      (CGPoint(x: artRect.minX, y: artRect.minY), -1, -1),
      (CGPoint(x: artRect.maxX, y: artRect.minY), 1, -1),
      (CGPoint(x: artRect.minX, y: artRect.maxY), -1, 1),
      (CGPoint(x: artRect.maxX, y: artRect.maxY), 1, 1),
    ]
    for (pt, sx, sy) in corners {
      cg.move(to: CGPoint(x: pt.x + sx * gap, y: pt.y))
      cg.addLine(to: CGPoint(x: pt.x + sx * (gap + len), y: pt.y))
      cg.move(to: CGPoint(x: pt.x, y: pt.y + sy * gap))
      cg.addLine(to: CGPoint(x: pt.x, y: pt.y + sy * (gap + len)))
    }
    cg.strokePath()
    cg.restoreGState()
  }
}
