// By Dennis Müller

import CoreGraphics
import Foundation
@testable import Tessera
import Testing

struct FitGeometryTests {
  /// Cancel from inside the parallel sampler so this exercises in-flight work without a timing race.
  @Test func `Stopping a fresh Fit discards its unfinished field`() throws {
    let shape = try #require(FitShape(Self.pictures(1)[0], size: Self.pictureSize))
    let placements = [FitField.Placement(
      shape: shape, center: CGPoint(x: 80, y: 80), rotation: 0, scaleX: 1, scaleY: 1,
    )]
    let preparation = FitField.Preparation()
    let opening = FitField.Opening(bounds: []) { _ in
      preparation.cancel()
      return .infinity
    }
    let field = FitField(
      placements: placements, size: CGSize(width: 160, height: 160), wraps: true, margin: 0,
      samples: 65536, opening: opening, preparation: preparation,
    )
    #expect(preparation.isCancelled)
    #expect(field == nil)
  }

  /// Single opaque samples have their edge at the sample center. Symmetry gives whole rows and columns of ties.
  @Test func `Nearest ink stays exact across empty columns, ties and the far grid`() throws {
    let columns = 47, rows = 31
    let marks = [(7, 6), (39, 6), (7, 24), (39, 24)]
    var coverage = [Float](repeating: 0, count: columns * rows)
    for (x, y) in marks { coverage[y * columns + x] = 1 }
    let samples = FitShape.Samples(origin: .zero, step: 1, columns: columns, rows: rows, coverage: coverage)
    for y in [-700, -75] + Array(0..<rows) + [79, 710] {
      for x in [-610, -91] + Array(0..<columns) + [82, 633] {
        let expected = try #require(marks.map { mark in
          let dx = Float(mark.0 - x), dy = Float(mark.1 - y)
          return (dx * dx + dy * dy).squareRoot()
        }.min())
        let actual = samples.reader.distance(Float(x), Float(y))
        #expect(actual == expected, "Sample (\(x), \(y))")
      }
    }
  }

  @Test func `The far grid keeps small details along every side of a shape`() {
    let side = 95
    let marks = stride(from: 7, through: 87, by: 10).flatMap { offset in
      [(7, offset), (87, offset), (offset, 7), (offset, 87)]
    }
    var coverage = [Float](repeating: 0, count: side * side)
    for (x, y) in marks { coverage[y * side + x] = 1 }
    let samples = FitShape.Samples(origin: .zero, step: 1, columns: side, rows: side, coverage: coverage)

    for offset in stride(from: Float(-20), through: 116, by: 0.5) {
      for outside: Float in [-240, -1, 96, 330] {
        let dx = max(7 - outside, outside - 87)
        let closest = min(87, max(7, 7 + ((offset - 7) / 10).rounded() * 10))
        let dy = offset - closest
        let expected = (dx * dx + dy * dy).squareRoot()
        #expect(samples.reader.distance(outside, offset) == expected)
        #expect(samples.reader.distance(offset, outside) == expected)
      }
    }
  }

  @Test func `Cutouts merge close colors consistently and ignore faint pixels`() throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(
      data: nil, width: 16, height: 8, bitsPerComponent: 8, bytesPerRow: 16 * 4,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
    ))

    // Darker red comes first in the picture. The brighter red wins the tie and represents both.
    context.setFillColor(red: 0.92, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 4, height: 8))
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(x: 4, y: 0, width: 4, height: 8))
    context.setFillColor(red: 0, green: 0, blue: 1, alpha: 128 / 255)
    context.fill(CGRect(x: 8, y: 0, width: 4, height: 8))
    context.setFillColor(red: 0, green: 1, blue: 0, alpha: 127 / 255)
    context.fill(CGRect(x: 12, y: 0, width: 4, height: 8))

    let image = try #require(context.makeImage())
    let measured = try #require(FitShape(image, size: CGSize(width: 16, height: 8)))
    #expect(measured.colors.map(\.amount) == [2.0 / 3, 1.0 / 3])
    #expect(measured.colors.map(\.color) == [.init(red: 1, green: 0, blue: 0), .init(red: 0, green: 0, blue: 1)])
  }

  @Test func `Narrow masks share space on the canvas and rejected pictures leave room for smaller ones`() throws {
    let side = Int(FitShape.pictureSide.rounded(.up))
    func image(height: Int) throws -> CGImage {
      let context = try #require(CGContext(
        data: nil, width: side, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
      ))
      return try #require(context.makeImage())
    }

    var budget = FitShape.CanvasBudget()
    func reserved(_ image: CGImage, copies: Int = 1) -> Int {
      let size = CGSize(width: image.width, height: image.height)
      var accepted = 0
      while accepted < copies, budget.reserve(image, size: size) { accepted += 1 }
      return accepted
    }

    let square = try image(height: side), strip = try image(height: side / 2)
    #expect(reserved(square, copies: 127) == 127)
    #expect(reserved(strip) == 1)
    #expect(reserved(square) == 0)
    #expect(reserved(strip, copies: 2) == 1)

    // Small masks are inexpensive, but every variant still needs its own artwork key.
    let tiny = try image(height: 4)
    budget = FitShape.CanvasBudget()
    #expect(reserved(tiny, copies: 257) == 256)
  }

  @Test @MainActor
  func `A live canvas keeps its grid across recoloring but rejects a one-byte mask or size change`() throws {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(CGContext(
      data: nil, width: 8, height: 4, bitsPerComponent: 8, bytesPerRow: 8 * 4,
      space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
    ))
    let size = CGSize(width: 8, height: 4)
    context.setBlendMode(.copy)
    context.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
    context.fill(CGRect(origin: .zero, size: size))
    let red = try #require(context.makeImage())
    let first = try #require(FitShape(red, size: size, candidate: .init(refresh: .init("source"))))
    let canvas = try #require(first.canvasMeasurement)
    defer { withExtendedLifetime(canvas) {} }
    let candidate = FitShape.Candidate(canvas: canvas, refresh: .init("source"))

    // More distinct masks than the shared cache can keep. The canvas remains on screen.
    for index in 1...72 {
      _ = FitShape(red, size: CGSize(width: 8 + CGFloat(index) / 8, height: 4))
    }
    context.setFillColor(red: 0, green: 0, blue: 1, alpha: 1)
    context.fill(CGRect(origin: .zero, size: size))
    let blue = try #require(context.makeImage())
    let recolored = try #require(FitShape(blue, size: size, candidate: candidate))
    #expect(recolored.samples === first.samples)
    #expect(recolored.colors.first?.color == .init(red: 0, green: 0, blue: 1))

    let resized = try #require(FitShape(blue, size: CGSize(width: 8.0625, height: 4), candidate: candidate))
    #expect(resized.samples !== first.samples)
    context.setFillColor(red: 0, green: 0, blue: 1, alpha: 254 / 255)
    context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
    let softer = try #require(context.makeImage())
    let changed = try #require(FitShape(softer, size: size, candidate: candidate))
    #expect(changed.samples !== first.samples)
  }

  /// Growth measures only open space. A partial redraw leaves unvisited samples at infinity.
  @Test(arguments: [false, true])
  func `Growth reaches the requested share of measured open space`(partial: Bool) throws {
    let shapes = try Self.pictures(3).map { try #require(FitShape($0, size: Self.pictureSize)) }
    let field = try Self.field(shapes, wrapping: !partial, count: 64, clipped: true, partial: partial, samples: 96000)
    let open = field.distances.filter { $0.isFinite && $0 > 0 }.sorted()
    let maximum = try #require(open.last)
    #expect(field.distances.contains(.infinity) == partial)
    for share in [0.1, 0.51, 0.9] {
      let quantile = open[Int(share * Double(open.count))]
      let growth = field.growth(filling: share)
      #expect(abs(Float(growth) - quantile) < maximum / 1000)
    }
  }

  /// Run in isolation with TESSERA_FIT_BENCHMARK=1. Use the same build configuration and compare medians.
  @Test(.enabled(if: ProcessInfo.processInfo.environment["TESSERA_FIT_BENCHMARK"] == "1"))
  func `Benchmark full size Fit fields with cutouts`() throws {
    let pictures = try Self.pictures(20)
    let start = ContinuousClock.now
    let shapes = try pictures.map { try #require(FitShape($0, size: Self.pictureSize)) }
    print("[BENCH] Fit, 20 silhouettes", start.duration(to: .now))
    // Separate sizes keep each batch cold. Serial timings alone miss contention between the workers.
    for run in 1...5 {
      let side = Self.pictureSize.width + CGFloat(run)
      let size = CGSize(width: side, height: side)
      let begin = ContinuousClock.now
      DispatchQueue.concurrentPerform(iterations: pictures.count) { index in
        if FitShape(pictures[index], size: size) == nil { Issue.record("Missing silhouette at index \(index)") }
      }
      print("[BENCH] Fit, 20 silhouettes in parallel", run, begin.duration(to: .now))
    }

    for (name, count, wrapping, clipped, partial) in [
      ("finite", 64, false, false, false),
      ("seamless", 64, true, false, false),
      ("mixed", 120, true, true, false),
      ("partial", 120, false, true, true),
    ] {
      for run in 1...5 {
        let begin = ContinuousClock.now
        let field = try Self.field(shapes, wrapping: wrapping, count: count, clipped: clipped, partial: partial)
        let measured = ContinuousClock.now
        let growth = field.growth(filling: 0.72)
        let paths = field.outlines([.init(inset: 1.75, growth: growth, rounding: 0.8)])
        let end = ContinuousClock.now
        #expect(paths[0].contains { $0 != nil })
        print("[BENCH] Fit", name, run, "field", begin.duration(to: measured), "total", begin.duration(to: end))
      }
    }
  }

  private static let pictureSize = CGSize(width: 31, height: 31)

  private static func pictures(_ count: Int) throws -> [CGImage] {
    try (0..<count).map { variant in
      let context = try #require(CGContext(
        data: nil, width: 146, height: 146, bitsPerComponent: 8, bytesPerRow: 146 * 4,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
      ))
      context.setFillColor(red: 0.2, green: 0.6, blue: 0.4, alpha: 1)
      for ring in 0..<4 {
        for index in 0..<(7 + variant) {
          let angle = Double(index) * 2 * .pi / Double(7 + variant) + 1.5 * Double(ring)
          let x = 73 + cos(angle) * (8 + 18 * Double(ring))
          let y = 73 + sin(angle) * (8 + 15 * Double(ring))
          context.fillEllipse(in: CGRect(x: x - 9, y: y - 4, width: 18, height: 8))
        }
      }
      return try #require(context.makeImage())
    }
  }

  private static func field(
    _ shapes: [FitShape], wrapping: Bool, count: Int, clipped: Bool, partial: Bool,
    samples: CGFloat = FitField.standardSamples,
  ) throws -> FitField {
    let size = CGSize(width: 472.25, height: 353.17)
    let columns = count == 64 ? 8 : 12
    let placements = (0..<count).map { index in
      let angle = Double(index) * 2.397
      let x = (Double(index % columns) + 0.27 + sin(angle) * 0.22) * size.width / Double(columns)
      let y = (Double(index / columns) + 0.29 + cos(angle) * 0.25) * size.height / Double(count / columns)
      let clip = clipped && index.isMultiple(of: 3) ? CGRect(x: x - 7, y: y - 9, width: 16, height: 18) : nil
      return FitField.Placement(
        shape: shapes[index % shapes.count], center: CGPoint(x: x, y: y), rotation: angle,
        scaleX: index.isMultiple(of: 5) ? -0.8 : 1, scaleY: 0.9, clip: clip,
      )
    }
    var area = FitArea(CGRect(origin: .zero, size: size))
    area.insert(CGRect(x: 83.5, y: 92.5, width: 215, height: 190))
    return try #require(FitField(
      placements: placements, size: size, wraps: wrapping, margin: 4, samples: samples, in: partial ? area : nil,
    ))
  }
}
