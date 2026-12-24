// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
import Testing

struct PatternFitTests {
  /// Two dots share a straight border halfway between them, so their tiles must end exactly half a gap before it.
  @Test(arguments: [0, 0.05, 0.28, 0.8, 1.29, 1.52, 1.5708, 1.85, 2.2] as [Double])
  func `Tiles keep half the gap from their border at any angle`(angle: Double) throws {
    let shape = try #require(FitShape(Self.dot(radius: 10)))
    let across = CGVector(dx: cos(angle), dy: sin(angle))
    let centers = [-1.0, 1].map { CGPoint(x: 200 + across.dx * 40 * $0, y: 200 + across.dy * 40 * $0) }
    let field = try #require(FitField(
      placements: centers.map { .init(shape: shape, center: $0, rotation: 0.4, scaleX: 1, scaleY: 1) },
      size: CGSize(width: 400, height: 400), wraps: false, margin: 4,
    ))
    let outlines = field.outlines([.init(inset: 4, growth: .infinity)])[0]

    for (center, outline) in zip(centers, outlines) {
      let outline = try #require(outline)
      let sign = center == centers[0] ? 1.0 : -1
      for along in stride(from: -280.0, through: 280, by: 2) {
        // From just outside the tile to just inside it, everywhere on the canvas.
        for (toBorder, isInside) in [(3.85, false), (4.15, true)] {
          let point = CGPoint(
            x: across.dx * sign * (40 - toBorder) - across.dy * along,
            y: across.dy * sign * (40 - toBorder) + across.dx * along,
          )
          guard CGRect(x: 0, y: 0, width: 400, height: 400)
            .contains(CGPoint(x: center.x + point.x, y: center.y + point.y)) else { continue }

          #expect(outline.contains(point) == isInside)
        }
      }
    }
  }

  @Test(arguments: PatternFit.Look.allCases)
  func `Mirrored copies share their color`(look: PatternFit.Look) async throws {
    let snapshot = try await Self.snapshot(
      fit: .init(look: look, inks: [0.3, 0.5, 0.7, 0.9].map { .init(red: $0, green: 0.8, blue: 1 - $0) }),
      symmetry: .init(group: .kaleidoscope4, columns: 1, rows: 1),
    )
    let model = snapshot.renderModel
    let tiles = try #require(model.fit?.tiles[.base])
    var colors: [Int: Set<VectorGraphic.RGBA>] = [:]
    for (index, entry) in model.baseDrawing.entries.enumerated() {
      guard case let .generated(placement, _) = entry, let tile = tiles[index] else { continue }

      colors[placement.occurrenceIndex / model.baseDrawing.copiesPerSet, default: []]
        .formUnion(tile.pieces.map(\.color))
    }
    #expect(model.baseDrawing.copiesPerSet == 8)
    #expect(colors.count > 1)
    #expect(colors.values.allSatisfy { $0.count == (look == .glass ? 2 : 1) })
  }

  @Test
  func `Scatter keeps shapes a gap apart so tiles never pinch them`() async throws {
    let snapshot = try await Self.snapshot(fit: .init(gap: 24))
    let centers = snapshot.renderModel.baseDrawing.entries.compactMap { entry in
      if case let .generated(placement, _) = entry { placement.position } else { nil }
    }
    #expect(centers.count > 5)
    for (index, first) in centers.enumerated() {
      for second in centers[(index + 1)...] {
        #expect(hypot(first.x - second.x, first.y - second.y) >= 20 + 24 - 0.01)
      }
    }
  }

  /// Dots and lines are printed between the shapes, so they repeat every reflection and leave the artwork alone.
  @Test(arguments: [PatternFit.Look.dots, .lines])
  func `Prints between shapes mirror exactly and stay off the ink`(look: PatternFit.Look) async throws {
    let snapshot = try await Self.snapshot(
      fit: .init(look: look, gap: look == .dots ? 9 : 2), symmetry: .init(group: .kaleidoscope4, columns: 1, rows: 1),
    )
    let model = snapshot.renderModel
    let tiles = try #require(model.fit?.tiles[.base])
    var prints: [(path: Path, center: CGPoint)] = []
    var centers: [CGPoint] = []
    for (index, entry) in model.baseDrawing.entries.enumerated() {
      guard case let .generated(placement, _) = entry else { continue }

      for x in -1...1 {
        for y in -1...1 {
          let center = CGPoint(x: placement.position.x + CGFloat(x) * 240, y: placement.position.y + CGFloat(y) * 240)
          centers.append(center)
          for piece in tiles[index]?.pieces ?? [] { prints.append((piece.path, center)) }
        }
      }
    }
    func isPrinted(_ x: CGFloat, _ y: CGFloat) -> Bool {
      prints.contains { $0.path.contains(CGPoint(x: x - $0.center.x, y: y - $0.center.y)) }
    }

    var printed = 0, total = 0, unlike = 0, onInk = 0
    for x in stride(from: CGFloat(1.5), to: 120, by: 3) {
      for y in stride(from: CGFloat(1.5), to: 120, by: 3) {
        let isInked = isPrinted(x, y)
        total += 1
        printed += isInked ? 1 : 0
        unlike += isPrinted(240 - x, y) == isInked && isPrinted(y, x) == isInked ? 0 : 1
        onInk += isInked && centers.contains { hypot($0.x - x, $0.y - y) < 10 } ? 1 : 0
      }
    }
    #expect(printed > total / 50)
    #expect(onInk == 0)
    // Points right on an edge may fall on either side of it.
    #expect(unlike <= total / 100)
  }

  @Test(arguments: [PatternFit.Look.echo, .dots, .lines])
  func `Prints between shapes leave Scatter as it was`(look: PatternFit.Look) async throws {
    let plain = try await Self.snapshot(fit: .init(amount: 0))
    let printed = try await Self.snapshot(fit: .init(look: look, gap: 24))
    #expect(printed.renderModel.fit != nil)
    #expect(printed.renderModel.basePlacements.map(\.position) == plain.renderModel.basePlacements.map(\.position))
  }

  @Test
  func `A line is even and runs halfway between its neighbors`() throws {
    let shape = try #require(FitShape(Self.dot(radius: 10)))
    let size = CGSize(width: 400, height: 400)
    let field = try #require(FitField(
      placements: [160.0, 240].map {
        .init(shape: shape, center: CGPoint(x: $0, y: 200), rotation: 0, scaleX: 1, scaleY: 1)
      },
      size: size, wraps: false, margin: 3,
    ))
    let lines = field.outlines([.init(inset: -0.5, growth: .infinity, line: 6)])[0]
    for y in stride(from: -60.0, through: 60, by: 5) {
      for (toBorder, isInside) in [(1.0, true), (2.7, true), (3.3, false), (8, false)] {
        // Each neighbor brings its own half.
        #expect(lines[0]?.contains(CGPoint(x: 40 - toBorder, y: y)) == isInside)
        #expect(lines[1]?.contains(CGPoint(x: toBorder - 40, y: y)) == isInside)
      }
    }
  }

  @Test
  func `Tiles follow a moved shape and disappear at zero`() async throws {
    let snapshot = try await Self.snapshot(fit: .init(gap: 4))
    let tiles = try #require(snapshot.renderModel.fit?.tiles[.base])
    let moved = snapshot.editingBasePlacements([0: .init(center: CGPoint(x: 9, y: 5), rotation: .zero)])
    #expect(moved.renderModel.fit?.tiles[.base]?[0]?.pieces.first?.path != tiles[0]?.pieces.first?.path)

    let none = try await Self.snapshot(fit: .init(amount: 0))
    #expect(none.renderModel.fit == nil)
  }

  @Test
  func `Refitting keeps every shape in place`() async throws {
    let snapshot = try await Self.snapshot(fit: .init(amount: 0.4, gap: 4))
    let wider = PatternFit(amount: 1, gap: 24)
    let refitted = try #require(snapshot.refitted(wider))
    #expect(refitted.renderModel.basePlacements.map(\.position) == snapshot.renderModel.basePlacements.map(\.position))
    #expect(refitted.renderModel.fit?.fit == wider)
    #expect(refitted.renderModel.fit?.tiles[.base]?[0]?.pieces.first?.path
      != snapshot.renderModel.fit?.tiles[.base]?[0]?.pieces.first?.path)

    let plain = try await Self.snapshot(fit: .init(amount: 0))
    #expect(plain.refitted(wider) == nil)
  }

  /// Tiles grow into the space that shapes leave, up to the cleared area and never into it.
  @Test
  @MainActor
  func `Tiles close around an area that was cleared`() async throws {
    let ink = VectorGraphic.RGBA(red: 1, green: 0, blue: 0)
    let snapshot = try await Self.snapshot(fit: .init(gap: 4, inks: [ink]))
    let area = CGRect(x: 80, y: 80, width: 80, height: 80)
    let composition = try TesseraComposition(
      snapshot: snapshot, size: CGSize(width: 240, height: 240),
      effect: .makeRoom(around: .roundedRect(area, cornerRadius: 0), reach: 40),
    )
    let image = try #require(ImageRenderer(content: TesseraCompositionView(composition)).cgImage)
    func share(of rect: CGRect) throws -> Double {
      let bitmap = try #require(CGContext(
        data: nil, width: 240, height: 240, bitsPerComponent: 8, bytesPerRow: 960,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
      ))
      bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 240, height: 240))
      let data = try #require(bitmap.data?.assumingMemoryBound(to: UInt8.self))
      var covered = 0, total = 0
      for y in Int(rect.minY)..<Int(rect.maxY) {
        for x in Int(rect.minX)..<Int(rect.maxX) {
          covered += data[y * 960 + x * 4 + 3] > 127 ? 1 : 0
          total += 1
        }
      }
      return Double(covered) / Double(total)
    }

    #expect(try share(of: area) == 0)
    // Just past the margin of 12 % of the reach and half the gap, only the gaps between tiles stay open.
    let rim = area.insetBy(dx: -9, dy: -9)
    #expect(try share(of: CGRect(x: rim.minX, y: rim.minY, width: 1, height: rim.height)) > 0.7)
    #expect(try share(of: CGRect(x: rim.minX, y: rim.minY, width: rim.width, height: 1)) > 0.7)
  }

  private static func snapshot(fit: PatternFit, symmetry: LayerSymmetry = .none) async throws -> TesseraSnapshot {
    var pattern = Pattern(
      symbols: [.vector(collider: .shape(.circle(center: .zero, radius: 10)), graphic: dot(radius: 10))],
      placement: .organic(minimumSpacing: 4, density: 1, scale: 1...1),
    )
    pattern.symmetry = symmetry
    pattern.fit = fit
    return try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 240, height: 240)), seed: .fixed(5),
    )
  }

  private static func dot(radius: CGFloat) -> VectorGraphic {
    let area = CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
    return VectorGraphic(size: area.size, elements: [
      .shape(path: .ellipse(in: area), fill: .solid(.init(red: 0, green: 0, blue: 0))),
    ])
  }
}
