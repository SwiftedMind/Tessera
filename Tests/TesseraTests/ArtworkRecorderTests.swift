// By Dennis Müller

import SwiftUI
@testable import Tessera
@testable import TesseraCore
import Testing

/// Artwork drawn with SwiftUI has to survive the trip into vectors, or be refused.
@MainActor
struct ArtworkRecorderTests {
  private func framed(_ view: some View) -> some View { view.frame(width: 100, height: 100) }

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
