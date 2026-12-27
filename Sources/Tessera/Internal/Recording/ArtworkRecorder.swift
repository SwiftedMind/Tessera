// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
import TesseraCore
import TesseraPlacementEngines

/// Turns any drawn view into reusable vectors.
///
/// SwiftUI writes its drawing to a one-page PDF, and `PDFArtworkReader` reads the paths, colors, gradients and
/// letters back. PDF can't hold everything a view can draw, so each recording is compared with the view itself.
/// Artwork that doesn't survive (photos, blurs, transparent gradients) returns `nil` instead of a wrong drawing.
@MainActor
enum ArtworkRecorder {
  /// Vectors that draw the same picture as `view`, or `nil` when the artwork can't be described that way.
  static func record(_ view: some View, colorScheme: ColorScheme = .light) -> VectorGraphic? {
    guard let page = page(of: view, colorScheme: colorScheme),
          let proof = proof(of: view, size: page.size, colorScheme: colorScheme) else { return nil }

    return graphic(on: page, matching: proof)
  }

  /// SwiftUI's drawing of a view, before anything has been read from it.
  struct Page: Sendable {
    // Quartz snaps hard clip rectangles outwards to whole PDF points.
    // Keep that rounding below a screen pixel, including at a fractional tile origin.
    nonisolated static let pointsPerUnit: CGFloat = 8
    var data: Data
    var size: CGSize
  }

  /// A view the way it looks on screen, to hold a recording against.
  struct Proof: @unchecked Sendable {
    var image: CGImage
    var scale: CGFloat
    var padded: CGSize
  }

  /// The part of `record` that doesn't need SwiftUI, so it can run in the background.
  nonisolated static func graphic(on page: Page, matching proof: Proof) -> VectorGraphic? {
    guard let recording = read(page),
          matches(recording.graphic, proof: proof,
                  // On screen, letters are thickened and moved to whole pixels.
                  tolerance: recording.hasText ? 0.12 : 0.01) else { return nil }

    return recording.graphic
  }

  /// The paths `view` draws, without comparing them to the view. For restyling artwork rather than reproducing it.
  static func trace(_ view: some View, colorScheme: ColorScheme = .light) -> VectorGraphic? {
    read(view, colorScheme: colorScheme)?.graphic
  }

  /// The filled shape of `view`'s ink, centered on zero. Much faster than `record`, for finding shapes rather
  /// than reproducing colors.
  static func outline(of view: some View) -> CGPath? {
    read(view, colorScheme: .light)?.graphic.inkOutline()
  }

  /// A picture of `view`, for artwork that can't be recorded. Sharp unless it would be longer than `longestSide`.
  static func picture(
    of view: some View,
    colorScheme: ColorScheme = .light,
    longestSide: CGFloat = 2048,
  ) -> (image: CGImage, size: CGSize)? {
    guard let size = measure(view) else { return nil }

    let padded = paddedSize(for: size)
    // Whole pixels, or the artwork would sit a little off the picture's center.
    let longest = max(padded.width, padded.height)
    let scale = min(3 * longest, longestSide).rounded(.down) / longest
    return render(view, size: size, padded: padded, scale: scale, colorScheme: colorScheme).map { ($0, padded) }
  }

  // MARK: - Reading

  private static func read(_ view: some View, colorScheme: ColorScheme) -> (graphic: VectorGraphic, hasText: Bool)? {
    page(of: view, colorScheme: colorScheme).flatMap(read)
  }

  static func page(of view: some View, colorScheme: ColorScheme) -> Page? {
    let renderer = ImageRenderer(content: view.environment(\.colorScheme, colorScheme))
    // Text settles on whole pixels of this scale, so use the one it's usually seen at.
    renderer.scale = 2
    let data = NSMutableData()
    var size = CGSize.zero
    renderer.render(rasterizationScale: 1) { drawnSize, draw in
      size = drawnSize
      let scale = Page.pointsPerUnit
      var page = CGRect(x: 0, y: 0, width: drawnSize.width * scale, height: drawnSize.height * scale)
      guard drawnSize.width > 0, drawnSize.height > 0,
            let consumer = CGDataConsumer(data: data),
            let context = CGContext(consumer: consumer, mediaBox: &page, nil) else { return }

      context.beginPDFPage(nil)
      context.scaleBy(x: scale, y: scale)
      draw(context)
      context.endPDFPage()
      context.closePDF()
    }
    return data.length > 0 ? Page(data: data as Data, size: size) : nil
  }

  private nonisolated static func read(_ page: Page) -> (graphic: VectorGraphic, hasText: Bool)? {
    guard let provider = CGDataProvider(data: page.data as CFData),
          let drawing = CGPDFDocument(provider)?.page(at: 1) else { return nil }

    let reader = PDFArtworkReader(size: page.size, pointsPerUnit: Page.pointsPerUnit)
    return reader.read(drawing).map { (VectorGraphic(size: page.size, elements: $0), reader.hasText) }
  }

  static func hasSize(_ view: some View) -> Bool {
    measure(view) != nil
  }

  static func measure(_ view: some View) -> CGSize? {
    var size = CGSize.zero
    ImageRenderer(content: view).render { drawnSize, _ in size = drawnSize }
    return size.width > 0 && size.height > 0 ? size : nil
  }

  // MARK: - Checking

  /// Artwork may reach past its frame, as strokes and shadows do.
  private static func paddedSize(for size: CGSize) -> CGSize {
    let padding = max(4, max(size.width, size.height) * 0.15).rounded(.up)
    return CGSize(width: size.width + padding * 2, height: size.height + padding * 2)
  }

  private static func render(
    _ view: some View,
    size: CGSize,
    padded: CGSize,
    scale: CGFloat,
    colorScheme: ColorScheme,
  ) -> CGImage? {
    let renderer = ImageRenderer(
      content: view
        .frame(width: size.width, height: size.height)
        .frame(width: padded.width, height: padded.height)
        .environment(\.colorScheme, colorScheme),
    )
    renderer.scale = scale
    return renderer.cgImage
  }

  static func proof(of view: some View, size: CGSize, colorScheme: ColorScheme) -> Proof? {
    let padded = paddedSize(for: size)
    // Whole scales keep both drawings on the same pixels.
    let longest = max(padded.width, padded.height)
    let scale: CGFloat = longest <= 256 ? 2 : longest <= 1024 ? 1 : 0.5
    return render(view, size: size, padded: padded, scale: scale, colorScheme: colorScheme)
      .map { Proof(image: $0, scale: scale, padded: padded) }
  }

  private nonisolated static func matches(_ graphic: VectorGraphic, proof: Proof, tolerance: Double) -> Bool {
    let original = proof.image, padded = proof.padded, scale = proof.scale
    let width = original.width, height = original.height
    let drawn = pixels(width: width, height: height) { context in
      context.scaleBy(x: scale, y: scale)
      // ImageRenderer lays out from the top left. The bitmap includes the
      // fractional remainder of the last pixel below the requested frame.
      context.translateBy(x: padded.width / 2, y: CGFloat(height) / scale - padded.height / 2)
      context.scaleBy(x: 1, y: -1)
      graphic.draw(in: context)
    }
    let expected = pixels(width: width, height: height) { context in
      context.draw(original, in: CGRect(x: 0, y: 0, width: width, height: height))
    }
    // Edges may land a fraction of a pixel apart, so a value is only missing when nothing right next to it comes close.
    func isMissing(_ value: Int, near x: Int, _ y: Int, channel: Int, in image: [UInt8]) -> Bool {
      if abs(value - Int(image[(y * width + x) * 4 + channel])) <= 40 { return false }
      var low = 255, high = 0
      for row in (y - 1)...(y + 1) {
        for column in (x - 1)...(x + 1) {
          let neighbor = Int(image[(row * width + column) * 4 + channel])
          low = min(low, neighbor)
          high = max(high, neighbor)
        }
      }
      return value < low - 40 || value > high + 40
    }
    var inked = 0, different = 0
    for y in 1..<max(1, height - 1) {
      for x in 1..<max(1, width - 1) {
        let pixel = (y * width + x) * 4
        guard expected[pixel + 3] > 8 || drawn[pixel + 3] > 8 else { continue }

        inked += 1
        // Look both ways, so neither extra nor lost artwork goes unnoticed.
        if (0..<4).contains(where: { channel in
          isMissing(Int(drawn[pixel + channel]), near: x, y, channel: channel, in: expected)
            || isMissing(Int(expected[pixel + channel]), near: x, y, channel: channel, in: drawn)
        }) { different += 1 }
      }
    }
    return Double(different) <= Double(inked) * tolerance
  }

  nonisolated static func pixels(width: Int, height: Int, draw: (CGContext) -> Void) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    bytes.withUnsafeMutableBytes { buffer in
      guard let space = CGColorSpace(name: CGColorSpace.sRGB),
            let context = CGContext(
              data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
              space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ) else { return }

      draw(context)
    }
    return bytes
  }
}
