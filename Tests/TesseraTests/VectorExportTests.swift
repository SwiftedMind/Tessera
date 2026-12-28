// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
@testable import TesseraCore
import Testing

@MainActor
struct VectorExportTests {
  private let size = CGSize(width: 200, height: 200)

  @Test func `recorded paths remain values across source edits command edits and coding`() throws {
    let original = CGMutablePath()
    for index in 0..<18 {
      original.addEllipse(in: CGRect(x: 1.5 + Double(index), y: 2, width: 18.5, height: 27))
    }
    let recorded = VectorGraphic.VectorPath(cgPath: original)
    original.addRect(CGRect(x: 120, y: 80, width: 22, height: 34))
    let rebuilt = VectorGraphic.VectorPath(commands: recorded.commands)
    let data = try JSONEncoder().encode(recorded)
    let decoded = try JSONDecoder().decode(VectorGraphic.VectorPath.self, from: data)
    #expect(Set([recorded, rebuilt, decoded]).count == 1)
    #expect(recorded.makeCGPath() == rebuilt.makeCGPath())
    #expect(recorded.makeSwiftUIPath().cgPath == decoded.makeCGPath())

    var changed = recorded
    changed.commands.append(.moveTo(CGPoint(x: -10, y: -10)))
    changed.commands.append(.lineTo(CGPoint(x: 105, y: 110)))
    #expect(changed.makeCGPath().boundingBoxOfPath.maxY == 110)
    #expect(changed.makeSwiftUIPath().boundingRect.minX == -10)
    #expect(recorded.makeCGPath() == decoded.makeCGPath())

    let empty = VectorGraphic.VectorPath(commands: Array(repeating: .close, count: 100))
    #expect(empty.makeCGPath().isEmpty)
    #expect(empty.makeCGPath().isEmpty)
  }

  private func symbol(_ view: some View) -> TesseraSymbol {
    TesseraSymbol(allowedRotationRange: .zero ... .zero, collisionShape: .circle(center: .zero, radius: 20)) {
      view.frame(width: 40, height: 40)
    }
  }

  private func snapshot(_ symbols: [TesseraSymbol], layers: [PatternLayer] = []) async throws -> TesseraSnapshot {
    try await TesseraRenderer(Pattern(
      symbols: symbols,
      placement: .grid(columns: 4, rows: 4, symbolOrder: .rowMajor, seed: 1),
      additionalLayers: layers,
    )).makeSnapshot(mode: .tile(size: size), seed: .fixed(1))
  }

  private func count(_ text: String, in markup: String) -> Int {
    markup.components(separatedBy: text).count - 1
  }

  private func temporaryURL() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).pdf")
  }

  private func pixels(
    of page: CGPDFPage, blendMode: CGBlendMode = .normal, onto base: [UInt8]? = nil, offset: CGFloat = 0,
  ) -> [UInt8] {
    let width = Int(size.width), height = Int(size.height)
    var bytes = base ?? [UInt8](repeating: 255, count: width * height * 4)
    bytes.withUnsafeMutableBytes { buffer in
      let context = CGContext(
        data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
      )!
      context.setBlendMode(blendMode)
      context.beginTransparencyLayer(auxiliaryInfo: nil)
      context.translateBy(x: offset, y: 0)
      context.drawPDFPage(page)
      context.endTransparencyLayer()
    }
    return bytes
  }

  @Test
  func `SVG keeps every copy and every color of a mixed design`() async throws {
    let dot = TesseraSymbol.vector(graphic: VectorGraphic(size: CGSize(width: 30, height: 30), elements: [
      .shape(
        path: .ellipse(in: CGRect(x: -15, y: -15, width: 30, height: 30)),
        fill: .solid(.init(red: 0, green: 0.4, blue: 0.4), role: .primary),
      ),
    ]))
    let other = TesseraSymbol.vector(graphic: VectorGraphic(size: CGSize(width: 30, height: 30), elements: [
      .shape(
        path: .ellipse(in: CGRect(x: -15, y: -15, width: 30, height: 30)),
        fill: .solid(.init(red: 0.8, green: 0.2, blue: 0.2), role: .primary),
      ),
    ]))
    let drawn = symbol(Rectangle().fill(Color(red: 0.2, green: 0.2, blue: 0.8)))
    let shadow = symbol(Circle().fill(.red).padding(8).shadow(radius: 4))
    let snapshot = try await snapshot([dot, other, drawn, shadow])
    let svg = try #require(TesseraVectorExporter.exportSVG(snapshot: snapshot))
    for motif in 1...3 { #expect(count("href=\"#sym-\(motif)\"", in: svg) == 4) }
    // The soft shadow also reaches into neighboring tiles.
    #expect(count("href=\"#sym-4\"", in: svg) >= 4)
    #expect(count("<image", in: svg) == 1)
    for color in ["#006666", "#cc3333", "#3333cc"] { #expect(count(",\(color))", in: svg) == 1) }
    // Two colors may never share one custom property.
    #expect(Set(["#006666", "#cc3333", "#3333cc"].compactMap { color in
      svg.range(of: "--tessera-ink-[0-9]+:\(color)", options: .regularExpression).map { svg[$0].prefix(16) }
    }).count == 3)
  }

  @Test
  func `Ink plates printed on top of each other rebuild the artwork`() async throws {
    let layered = ZStack {
      Circle().fill(Color(red: 1, green: 0.8, blue: 0))
      Rectangle().fill(Color(red: 0, green: 0.3, blue: 0.7)).padding(10)
      Circle().fill(.white).padding(15)
    }
    let snapshot = try await snapshot([symbol(layered), symbol(Circle().fill(Color(red: 1, green: 0.8, blue: 0)))])
    let artworkURL = temporaryURL(), platesURL = temporaryURL()
    defer {
      try? FileManager.default.removeItem(at: artworkURL)
      try? FileManager.default.removeItem(at: platesURL)
    }
    _ = try TesseraVectorExporter.exportDirectPDF(snapshot: snapshot, to: artworkURL)
    _ = try TesseraVectorExporter.exportInkPlatesPDF(
      snapshot: snapshot, to: platesURL, options: .init(includeCropMarks: false),
    )
    let artwork = try #require(CGPDFDocument(artworkURL as CFURL)?.page(at: 1))
    let plates = try #require(CGPDFDocument(platesURL as CFURL))
    #expect(plates.numberOfPages == 2)

    var print = [UInt8](repeating: 255, count: Int(size.width * size.height) * 4)
    for number in 1...plates.numberOfPages {
      print = try pixels(of: #require(plates.page(at: number)), blendMode: .multiply, onto: print)
    }
    let wrong = zip(pixels(of: artwork), print).count { abs(Int($0) - Int($1)) > 60 }
    #expect(Double(wrong) < Double(print.count) * 0.01)
  }

  @Test(arguments: [false, true])
  func `Repeats meet without a line on a printed page`(isMasked: Bool) async throws {
    // Bars reach past the tile and leave no paper between them. A cut between repeats would let the page show.
    let bar = TesseraSymbol(allowedRotationRange: .zero ... .zero, collisionShape: .circle(center: .zero, radius: 20)) {
      Rectangle().fill(.black).frame(width: 70, height: 70)
    }
    let layers = [PatternLayer(
      symbols: [symbol(Circle().fill(.black))], placement: .grid(columns: 4, rows: 4, seed: 1),
      interaction: .clipToPreviousLayer(),
    )]
    let pattern = Pattern(
      symbols: [bar], placement: .grid(columns: 4, rows: 4, seed: 1), additionalLayers: isMasked ? layers : [],
    )
    let renderer = TesseraRenderer(pattern)
    let snapshot = try await renderer.makeSnapshot(mode: .tile(size: size), seed: .fixed(1))
    let tile = CGRect(x: -20.3, y: -11.7, width: 61.4, height: 61.4)
    // Paper sizes are rarely whole points. Artwork must still reach every edge.
    let page = CGSize(width: 200.4, height: 200.4)
    let platesURL = temporaryURL()
    var urls = [platesURL]
    defer { urls.forEach { try? FileManager.default.removeItem(at: $0) } }
    _ = try TesseraVectorExporter.exportInkPlatesPDF(
      snapshot: snapshot, to: platesURL, options: .init(includeCropMarks: false, pageSize: page, tile: tile),
    )
    if !isMasked {
      try urls.append(renderer.export(.pdf, snapshot: snapshot, options: .init(
        directory: FileManager.default.temporaryDirectory, fileName: UUID().uuidString, pageSize: page, tile: tile,
      )))
    }
    for url in urls {
      let print = try pixels(of: #require(CGPDFDocument(url as CFURL)?.page(at: 1)), offset: -0.4)
      #expect(stride(from: 0, to: print.count, by: 4).allSatisfy { print[$0] < 8 })
    }
  }

  @Test
  func `Ink plates refuse pictures`() async throws {
    let snapshot = try await snapshot([symbol(Circle().fill(.red).padding(8).shadow(radius: 4))])
    #expect(throws: RenderError.unsupportedVectorArtwork) {
      try TesseraVectorExporter.exportInkPlatesPDF(snapshot: snapshot, to: temporaryURL())
    }
  }

  @Test
  func `Animated SVG moves copies without losing their place`() async throws {
    let snapshot = try await snapshot([symbol(Circle().fill(.red))])
    let swaying = try #require(TesseraKineticExporter.exportAnimatedSVG(snapshot: snapshot, motion: .sway()))
    #expect(count("<g transform=\"translate(", in: swaying) >= 16)
    #expect(count("<g class=\"tessera-sway\" style=\"animation-delay:-", in: swaying) >= 16)
    #expect(count("prefers-reduced-motion", in: swaying) == 1)

    let drifting = try #require(TesseraKineticExporter.exportAnimatedSVG(snapshot: snapshot, motion: .drift()))
    #expect(drifting.contains("<use href=\"#base-tile\" x=\"-200\" y=\"0\"/>"))
  }

  @Test
  func `Lottie draws the artwork in front of the paper`() async throws {
    let snapshot = try await snapshot([symbol(Rectangle().fill(Color(red: 0.2, green: 0.4, blue: 0.8)))])
    let data = try TesseraKineticExporter.exportLottieJSON(
      snapshot: snapshot, motion: .kaleidoscopeTurn(), backgroundColor: .init(red: 1, green: 1, blue: 0.9),
    )
    let document = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    let layers = try #require(document["layers"] as? [[String: Any]])
    #expect(layers.map { $0["nm"] as? String } == ["base", "Paper"])
    let assets = try #require(document["assets"] as? [[String: Any]])
    #expect(assets.map { $0["id"] as? String } == ["motif-1", "base"])
    #expect((assets[1]["layers"] as? [Any])?.count ?? 0 >= 16)
    #expect(String(decoding: data, as: UTF8.self).contains("[0.2,0.4,0.8,1]"))
  }

  @Test
  func `Filling shapes below follows their ink`() async throws {
    let ring = symbol(Circle().stroke(.red, lineWidth: 8).padding(4))
    let filler = symbol(Rectangle().fill(.blue))
    let snapshot = try await snapshot([ring], layers: [
      PatternLayer(
        symbols: [filler],
        placement: .grid(columns: 5, rows: 5, seed: 1),
        interaction: .clipToPreviousLayer(),
      ),
    ])
    let clip = try #require(snapshot.renderModel.additionalLayers[0].clipMaskPath)
    let center = snapshot.renderModel.basePlacements[0].position
    #expect(!clip.contains(center))
    #expect(clip.contains(CGPoint(x: center.x + 16, y: center.y)))
  }
}
