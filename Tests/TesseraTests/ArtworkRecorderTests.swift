// By Dennis Müller

import SwiftUI
@testable import Tessera
@testable import TesseraCore
import Testing

/// Artwork drawn with SwiftUI has to survive the trip into vectors, or be refused.
@MainActor
struct ArtworkRecorderTests {
  private func framed(_ view: some View) -> some View { view.frame(width: 100, height: 100) }

  @Test func `the proof checks displaced edges both ways and counts a missing pixel only once`() {
    let center = 4 * 4
    var a = [UInt8](repeating: 0, count: 3 * 3 * 4)
    for index in 0..<9 {
      a[index * 4 + 3] = 255
    }
    a[center] = 150
    var b = a
    func matches(_ a: [UInt8], _ b: [UInt8]) -> Bool {
      ArtworkRecorder.matches(a, b, width: 3, height: 3, tolerance: 0)
    }
    b[center] = 110
    #expect(matches(a, b))
    b[center] -= 1
    #expect(!matches(a, b))
    #expect(!matches(b, a))
    // Either diagonal can supply the high sample. The other image already has a sufficiently low neighbor.
    b[0] = 110
    #expect(matches(a, b))
    #expect(matches(b, a))
    b[0] = 109
    #expect(!matches(a, b))
    b[8 * 4] = 110
    #expect(matches(a, b))
    for index in 0..<9 {
      a[index * 4] = 150
    }
    #expect(!matches(a, b))
    #expect(!matches(b, a))

    var clear = [UInt8](repeating: 0, count: 4 * 3 * 4)
    clear[7] = 255 // The outermost row doesn't count.
    var ink = clear
    ink[20] = 235
    ink[21] = 190
    ink[23] = 255
    ink[27] = 8
    #expect(!ArtworkRecorder.matches(clear, ink, width: 4, height: 3, tolerance: 0.5))
    ink[27] = 9
    #expect(ArtworkRecorder.matches(clear, ink, width: 4, height: 3, tolerance: 0.5))
    #expect(!ArtworkRecorder.matches(ink, clear, width: 4, height: 3, tolerance: 0.49))
  }

  @Test func `prepared traces capture once and can be read from a worker`() async throws {
    let view = framed(Circle().fill(.primary).overlay(Rectangle().stroke(.purple, lineWidth: 3)))
    let expected = try #require(VectorGraphic(tracing: view, colorScheme: .dark))
    let read = VectorGraphic.prepareTrace(of: view, colorScheme: .dark)
    await withTaskGroup(of: VectorGraphic?.self) { group in
      for _ in 0..<4 { group.addTask { read() } }
      for await result in group { #expect(result == expected) }
    }
    #expect(read() == expected)
  }

  @Test
  func `Fit previews keep the padding and ink of fractional and intrinsically sized views`() throws {
    let views = [
      AnyView(Circle().fill(.blue).frame(width: 35.25, height: 47.5).offset(x: 2)),
      AnyView(Text(verbatim: "Räg & b").font(.system(size: 23)).fixedSize()),
      AnyView(Image(systemName: "leaf.fill").font(.system(size: 71))),
    ]
    for view in views {
      let expected = try #require(ArtworkRecorder.picture(of: view, longestSide: 128.5))
      let preview = try #require(ArtworkRecorder.previewPicture(of: view, longestSide: 128.5))
      #expect(preview.size == expected.size)
      let a = expected.image, b = preview.image
      try #require(a.width == b.width && a.height == b.height && a.bitsPerPixel == b.bitsPerPixel)
      let original = try #require(a.dataProvider?.data) as Data
      let reused = try #require(b.dataProvider?.data) as Data
      let bytes = a.width * a.bitsPerPixel / 8
      // Row alignment bytes are outside the artwork.
      let matches = (0..<a.height).allSatisfy { row in
        let x = row * a.bytesPerRow, y = row * b.bytesPerRow
        return original[x..<(x + bytes)] == reused[y..<(y + bytes)]
      }
      #expect(matches)
    }
  }

  @Test
  func `Records fills, lines, gradients, blending and letters`() {
    let ring = Circle().stroke(.blue, style: .init(lineWidth: 6, lineCap: .round, dash: [10, 12])).padding(5)
    let squashed = Circle().stroke(.purple, lineWidth: 10).padding(10).scaleEffect(x: 1, y: 0.4)
    let gradient = Circle().fill(LinearGradient(colors: [.red, .yellow, .blue], startPoint: .top, endPoint: .bottom))
    let radial = Circle().fill(RadialGradient(colors: [.red, .blue], center: .center, startRadius: 5, endRadius: 50))
    let blend = ZStack { Circle().fill(.red); Circle().fill(.yellow).padding(20).blendMode(.multiply) }
    #expect(ArtworkRecorder.record(framed(ring)) != nil)
    #expect(ArtworkRecorder.record(framed(squashed)) != nil)
    #expect(ArtworkRecorder.record(framed(gradient)) != nil)
    #expect(ArtworkRecorder.record(framed(radial)) != nil)
    #expect(ArtworkRecorder.record(framed(blend)) != nil)
    #expect(ArtworkRecorder.record(framed(Text("Räg & b").font(.system(size: 24)).foregroundStyle(.red))) != nil)
    #expect(ArtworkRecorder.record(framed(Image(systemName: "leaf.fill").resizable().scaledToFit())) != nil)
  }

  @Test(arguments: [57.65, 102.4, 128.0, 170.5])
  func `Fractional tiles keep hard edges when recorded`(side: Double) throws {
    let tile = Canvas { context, size in
      let frame = CGRect(origin: .zero, size: size)
      context.clip(to: Path(frame), style: FillStyle(antialiased: false))
      context.clip(to: Path(frame.insetBy(dx: -1, dy: -1)))
      let base = CGRect(x: -2, y: size.height * 0.65, width: size.width + 4, height: size.height * 0.35 + 2)
      context.fill(Path(base), with: .color(.indigo))
      let row = CGRect(x: 0, y: size.height * 0.65, width: size.width, height: size.height * 0.1)
      context.fill(Path(row), with: .color(.yellow))
    }.frame(width: side, height: side)
    let graphic = try #require(ArtworkRecorder.record(tile))
    #expect(graphic.size == CGSize(width: side, height: side))
  }

  /// PDF drops a gradient's transparency and turns shadows into bitmaps. Neither may pass as vectors.
  @Test
  func `Refuses artwork that PDF can't describe`() {
    let fade = Circle().fill(LinearGradient(colors: [.red, .red.opacity(0)], startPoint: .top, endPoint: .bottom))
    #expect(ArtworkRecorder.record(framed(fade)) == nil)
    #expect(ArtworkRecorder.record(framed(Circle().padding(20).shadow(radius: 6))) == nil)
    #expect(ArtworkRecorder.record(framed(Text(verbatim: "🐙").font(.system(size: 60)))) == nil)
    #expect(ArtworkRecorder.picture(of: framed(fade)) != nil)
  }
}
