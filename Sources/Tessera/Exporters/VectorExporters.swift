// By Dennis Müller

import CoreGraphics
import CoreText
import Foundation
import SwiftUI
import TesseraCore
import TesseraPlacementEngines

/// Vector exporters for any pattern.
///
/// Every motif is recorded once and reused for each copy, whether it was built from a `VectorGraphic` or drawn with
/// SwiftUI. Artwork vectors can't describe, such as a photo, is embedded as one sharp picture. Nothing is left out:
/// when
/// a layout can't be exported faithfully, the exporter reports it so you can fall back to a rendered image.
@MainActor
public enum TesseraVectorExporter {
  public struct SVGOptions: Hashable, Sendable {
    public var backgroundColor: VectorGraphic.RGBA?
    /// Names each color as a custom property, such as `--tessera-ink-1`, so a stylesheet can replace it.
    public var emitCSSVariables: Bool
    public var adaptiveLightPalette: [VectorGraphic.InkRole: VectorGraphic.RGBA]?
    public var adaptiveDarkPalette: [VectorGraphic.InkRole: VectorGraphic.RGBA]?
    public var precision: Int
    /// The displayed size. Defaults to the pattern's own size.
    public var size: CGSize?
    /// Fades the artwork without fading the background.
    public var artworkOpacity: Double

    public init(
      backgroundColor: VectorGraphic.RGBA? = nil,
      emitCSSVariables: Bool = true,
      adaptiveLightPalette: [VectorGraphic.InkRole: VectorGraphic.RGBA]? = nil,
      adaptiveDarkPalette: [VectorGraphic.InkRole: VectorGraphic.RGBA]? = nil,
      precision: Int = 2,
      size: CGSize? = nil,
      artworkOpacity: Double = 1,
    ) {
      self.backgroundColor = backgroundColor
      self.emitCSSVariables = emitCSSVariables
      self.adaptiveLightPalette = adaptiveLightPalette
      self.adaptiveDarkPalette = adaptiveDarkPalette
      self.precision = max(1, min(4, precision))
      self.size = size
      self.artworkOpacity = max(0, min(1, artworkOpacity))
    }
  }

  public struct InkPlateOptions: Hashable, Sendable {
    /// The paper. Artwork in this color is left unprinted. Defaults to white.
    public var backgroundColor: VectorGraphic.RGBA?
    public var includeCropMarks: Bool
    public var marginPoints: CGFloat
    /// The trimmed page. Defaults to the pattern's own size.
    public var pageSize: CGSize?
    /// The part of the page that shows artwork, such as the opening of a mat. Defaults to the whole page.
    public var artworkArea: CGRect?
    /// Where one tile goes on the page. A seamless pattern repeats from there. Defaults to the top left.
    public var tile: CGRect?

    public init(
      backgroundColor: VectorGraphic.RGBA? = nil,
      includeCropMarks: Bool = true,
      marginPoints: CGFloat = 24,
      pageSize: CGSize? = nil,
      artworkArea: CGRect? = nil,
      tile: CGRect? = nil,
    ) {
      self.backgroundColor = backgroundColor
      self.includeCropMarks = includeCropMarks
      self.marginPoints = max(0, marginPoints)
      self.pageSize = pageSize
      self.artworkArea = artworkArea
      self.tile = tile
    }
  }

  // MARK: - SVG

  /// Exports a pattern as compact SVG, with each motif defined once.
  ///
  /// Returns `nil` when the layout can't be expressed in SVG, such as one behind a soft alpha mask.
  public static func exportSVG(
    snapshot: TesseraSnapshot,
    options: SVGOptions = .init(),
    colorScheme: ColorScheme = .light,
  ) -> String? {
    guard let scene = VectorScene(snapshot, colorScheme: colorScheme) else { return nil }

    var writer = SVGWriter(scene: scene, options: options)
    return writer.document()
  }

  // MARK: - PDF

  /// Exports a pattern as a one-page PDF.
  public static func exportDirectPDF(
    snapshot: TesseraSnapshot,
    to destinationURL: URL,
    backgroundColor: VectorGraphic.RGBA? = nil,
    pageSize: CGSize? = nil,
    colorScheme: ColorScheme = .light,
  ) throws -> URL {
    guard let scene = VectorScene(snapshot, colorScheme: colorScheme)
    else { throw RenderError.unsupportedVectorArtwork }

    try writePDF(to: destinationURL, pageSize: pageSize ?? snapshot.size) { context in
      if let backgroundColor {
        context.setFillColor(backgroundColor.cgColor)
        context.fill(CGRect(origin: .zero, size: pageSize ?? snapshot.size))
      }
      scene.draw(in: context)
    }
    return destinationURL
  }

  /// Exports one page per ink for Risograph, screenprint and other layered printing.
  ///
  /// Each plate leaves gaps where another ink prints on top, so the plates together rebuild the artwork exactly.
  /// Throws `RenderError.unsupportedVectorArtwork` when the artwork contains pictures, which have no separate inks.
  public static func exportInkPlatesPDF(
    snapshot: TesseraSnapshot,
    to destinationURL: URL,
    options: InkPlateOptions = .init(),
    colorScheme: ColorScheme = .light,
  ) throws -> URL {
    let artSize = options.pageSize ?? snapshot.size
    let tile = options.tile ?? CGRect(origin: .zero, size: snapshot.size)
    guard tile.width > 0, tile.height > 0, snapshot.size.width > 0, snapshot.size.height > 0 else {
      throw RenderError.unsupportedVectorArtwork
    }

    // The page as the pattern sees it. Shapes are drawn whole across it, so no edges meet between repeats.
    let toPattern = CGAffineTransform(
      scaleX: snapshot.size.width / tile.width, y: snapshot.size.height / tile.height,
    ).translatedBy(x: -tile.minX, y: -tile.minY)
    let visible = options.pageSize == nil && options.tile == nil
      ? nil : CGRect(origin: .zero, size: artSize).applying(toPattern)
    guard let scene = VectorScene(snapshot, colorScheme: colorScheme, area: visible, isBlended: false),
          !scene.hasPictures else {
      throw RenderError.unsupportedVectorArtwork
    }

    let paper = options.backgroundColor?.hexString ?? "#ffffff"
    let inks = scene.inks.filter { $0.role != .background && $0.hex != paper }
    guard !inks.isEmpty else { throw RenderError.unsupportedVectorArtwork }

    let margin = options.includeCropMarks ? options.marginPoints : 0
    let trim = CGRect(origin: CGPoint(x: margin, y: margin), size: artSize)
    let page = CGSize(width: artSize.width + margin * 2, height: artSize.height + margin * 2)
    let opening = (options.artworkArea ?? .infinite).intersection(CGRect(origin: .zero, size: artSize))
    guard let consumer = CGDataConsumer(url: destinationURL as CFURL) else {
      throw RenderError.failedToCreateDestination
    }

    try writePDF(to: consumer, pageSize: page, pages: inks.enumerated().map { index, ink in
      let plate = scene.plate(for: ink), stamps = plate.stamps()
      return { context in
        context.saveGState()
        context.translateBy(x: margin, y: margin)
        context.clip(to: opening)
        context.translateBy(x: tile.minX, y: tile.minY)
        context.scaleBy(x: tile.width / snapshot.size.width, y: tile.height / snapshot.size.height)
        plate.draw(in: context, stamps: stamps)
        context.restoreGState()
        if options.includeCropMarks, margin >= 18 {
          drawRegistrationMarks(in: context, around: trim)
          drawLabel("\(index + 1)/\(inks.count)  \(ink.hex.uppercased())", in: context, page: page, margin: margin)
        }
      }
    })
    return destinationURL
  }

  private static func writePDF(to url: URL, pageSize: CGSize, draw: @escaping (CGContext) -> Void) throws {
    guard let consumer = CGDataConsumer(url: url as CFURL) else { throw RenderError.failedToCreateDestination }

    try writePDF(to: consumer, pageSize: pageSize, pages: [draw])
  }

  /// Pages draw from the top left, like SwiftUI.
  private static func writePDF(to consumer: CGDataConsumer, pageSize: CGSize, pages: [(CGContext) -> Void]) throws {
    var box = CGRect(origin: .zero, size: pageSize)
    guard let context = CGContext(consumer: consumer, mediaBox: &box, nil) else {
      throw RenderError.failedToCreateDestination
    }

    for draw in pages {
      context.beginPDFPage(nil)
      context.translateBy(x: 0, y: pageSize.height)
      context.scaleBy(x: 1, y: -1)
      draw(context)
      context.endPDFPage()
    }
    context.closePDF()
  }

  private static func drawRegistrationMarks(in context: CGContext, around trim: CGRect) {
    context.saveGState()
    context.setStrokeColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
    context.setLineWidth(0.5)
    let gap: CGFloat = 4, length: CGFloat = 10
    for (x, outwardX) in [(trim.minX, -1.0), (trim.maxX, 1.0)] {
      for (y, outwardY) in [(trim.minY, -1.0), (trim.maxY, 1.0)] {
        context.move(to: CGPoint(x: x + outwardX * gap, y: y))
        context.addLine(to: CGPoint(x: x + outwardX * (gap + length), y: y))
        context.move(to: CGPoint(x: x, y: y + outwardY * gap))
        context.addLine(to: CGPoint(x: x, y: y + outwardY * (gap + length)))
      }
    }
    context.strokePath()
    context.restoreGState()
  }

  /// Names the plate in the margin, outside the trim, so loose sheets can't be mixed up.
  private static func drawLabel(_ label: String, in context: CGContext, page: CGSize, margin: CGFloat) {
    let font = CTFontCreateUIFontForLanguage(.userFixedPitch, 7, nil) ?? CTFontCreateWithName(
      "Menlo" as CFString,
      7,
      nil,
    )
    let text = NSAttributedString(string: label, attributes: [
      NSAttributedString.Key(kCTFontAttributeName as String): font,
      NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(red: 0, green: 0, blue: 0, alpha: 1),
    ])
    context.saveGState()
    context.translateBy(x: margin + 20, y: page.height - margin / 2 + 2)
    context.scaleBy(x: 1, y: -1)
    context.textPosition = .zero
    CTLineDraw(CTLineCreateWithAttributedString(text), context)
    context.restoreGState()
  }
}

// MARK: - Drawing

extension VectorScene {
  /// The scene printed with one ink. Everything else becomes bare paper, so ink underneath is knocked out exactly as
  /// much as the artwork on top covers it. That holds for translucent artwork and gradients too.
  func plate(for ink: Ink) -> Self {
    var plate = self
    plate.motifs = motifs.map { motif in
      guard case let .graphic(graphic) = motif else { return motif }

      return .graphic(graphic.mappingColors { color, role in
        Ink(color, role: role) == ink ? color : .init(red: 1, green: 1, blue: 1, alpha: color.alpha)
      })
    }
    return plate
  }

  /// One page per motif. A PDF stores a page once and points to it from every copy, which keeps posters small.
  func stamps() -> [Stamp?] {
    motifs.map { motif in
      guard case let .graphic(graphic) = motif else { return nil }

      let bounds = graphic.inkBounds().insetBy(dx: -1, dy: -1), data = NSMutableData()
      var box = CGRect(origin: .zero, size: bounds.size)
      guard !bounds.isNull, !bounds.isInfinite, let consumer = CGDataConsumer(data: data),
            let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return nil }

      context.beginPDFPage(nil)
      context.translateBy(x: -bounds.minX, y: bounds.maxY)
      context.scaleBy(x: 1, y: -1)
      graphic.draw(in: context)
      context.endPDFPage()
      context.closePDF()
      return CGDataProvider(data: data).flatMap(CGPDFDocument.init)?.page(at: 1).map { Stamp(page: $0, bounds: bounds) }
    }
  }

  struct Stamp {
    let page: CGPDFPage
    /// What the page shows, around the motif's center.
    let bounds: CGRect
  }

  /// Draws from the top left of a flipped context.
  func draw(in context: CGContext, stamps: [Stamp?] = []) {
    context.saveGState()
    context.clip(to: area)
    for layer in layers {
      context.saveGState()
      for clip in layer.clips {
        context.addPath(clip)
        context.clip()
      }
      // Copies blend with their own layer only, as they do on the canvas.
      let isLayer = layer.opacity < 1 || layer.blendMode != .normal || layer.copies.contains { $0.blendMode != .normal }
      context.setAlpha(layer.opacity)
      context.setBlendMode(layer.blendMode.cgBlendMode)
      if isLayer { context.beginTransparencyLayer(auxiliaryInfo: nil) }
      for copy in layer.copies {
        draw(copy, stamp: stamps.isEmpty ? nil : stamps[copy.motif], in: context)
      }
      if isLayer { context.endTransparencyLayer() }
      context.restoreGState()
    }
    context.restoreGState()
  }

  private func draw(_ copy: Copy, stamp: Stamp?, in context: CGContext) {
    context.saveGState()
    if let clip = copy.clip { context.clip(to: clip) }
    context.translateBy(x: copy.position.x, y: copy.position.y)
    context.rotate(by: copy.rotation)
    context.scaleBy(x: copy.scaleX, y: copy.scaleY)
    context.setAlpha(copy.opacity)
    context.setBlendMode(copy.blendMode.cgBlendMode)
    let isLayer = copy.opacity < 1 || copy.blendMode != .normal
    if isLayer { context.beginTransparencyLayer(auxiliaryInfo: nil) }
    switch motifs[copy.motif] {
    case let .graphic(graphic):
      if let stamp {
        context.translateBy(x: stamp.bounds.minX, y: stamp.bounds.maxY)
        context.scaleBy(x: 1, y: -1)
        context.drawPDFPage(stamp.page)
      } else {
        graphic.draw(in: context)
      }
    case let .picture(image, size):
      context.scaleBy(x: 1, y: -1)
      context.draw(image, in: CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height))
    }
    if isLayer { context.endTransparencyLayer() }
    context.restoreGState()
  }
}
