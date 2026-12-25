// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
@testable import TesseraCore
@testable import TesseraPlacementEngines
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

  /// Artwork that can't be recorded is measured from a picture, often with the soft end of a shadow in it.
  @MainActor
  @Test(arguments: [36, 48, 57] as [CGFloat])
  func `Pictures measure the ink where it is drawn`(side: CGFloat) throws {
    let artwork = Circle().frame(width: side, height: side)
      .background { Circle().fill(.black.opacity(0.2)).blur(radius: 1).offset(x: side * 0.1) }
    let picture = try #require(ArtworkRecorder.picture(of: artwork, longestSide: FitShape.resolution * 1.3))
    let shape = try #require(FitShape(picture.image, size: picture.size))
    let placement = FitField.Placement(shape: shape, center: .zero, rotation: 0, scaleX: 1, scaleY: 1)

    for angle in stride(from: 0, to: 2 * Double.pi, by: 0.3) {
      for reach in [side * 0.5, side * 0.7] {
        let gap = placement.gap(at: CGPoint(x: cos(angle) * reach, y: sin(angle) * reach))
        #expect(abs(gap - (reach - side / 2)) < 0.55)
      }
    }
  }

  /// Breathing never leaves a gap between a shape and its links, in a video frame or in a file that only moves shapes.
  @MainActor
  @Test func `Links hold on to shapes that breathe`() async throws {
    let snapshot = try await Self.snapshot(fit: .init(look: .connect, amount: 1, gap: 3, link: .melt))
    let still = snapshot.renderModel.baseDrawing.placements

    for time in [0.0, 0.3, 0.7] {
      let frame = snapshot.at(time: time, motion: .breathe(amplitude: 0.3)), model = frame.renderModel
      let fit = try #require(model.fit)
      for (tile, entry, _) in fit.placedTiles(in: model, size: snapshot.size) {
        guard case let .generated(placement, _) = entry else { continue }

        // Right outside the edge of the dot, wherever it is in its breath.
        let rim = stride(from: 0, to: 2 * Double.pi, by: 0.05).map { angle in
          CGPoint(x: cos(angle) * 10.3 * placement.scale, y: sin(angle) * 10.3 * placement.scale)
        }
        #expect(tile.pieces.allSatisfy { piece in rim.contains { piece.path.contains($0) } })
      }
    }
    let svg = try #require(TesseraKineticExporter.exportAnimatedSVG(
      snapshot: snapshot,
      motion: .breathe(amplitude: 0.3),
    ))
    // From the still size, 1.15 times 0.87, up to 1.3.
    #expect(svg.contains("scale(0.87)") || svg.contains("scale(.87)"))
    #expect(still.map(\.scale) == snapshot.renderModel.baseDrawing.placements.map(\.scale))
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
    // Rings can find no room around a shape.
    #expect(colors.values.allSatisfy { $0.count == (look == .glass ? 2 : 1) || $0.isEmpty && look == .echo })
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

  /// Dots, lines and links are printed between the shapes, so they repeat every reflection and leave the artwork alone.
  @Test(arguments: [(PatternFit.Look.dots, PatternFit.Link.thread), (.lines, .thread)]
    + PatternFit.Link.allCases.map { (.connect, $0) })
  func `Prints between shapes mirror exactly and stay off the ink`(
    look: PatternFit.Look, link: PatternFit.Link,
  ) async throws {
    let snapshot = try await Self.snapshot(
      fit: .init(look: look, gap: look == .dots ? 9 : look == .connect ? 4 : 2, link: link),
      symmetry: .init(group: .kaleidoscope4, columns: 1, rows: 1),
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
        // Links tuck their ends under the shapes they join.
        onInk += isInked && centers.contains { hypot($0.x - x, $0.y - y) < (look == .connect ? 6 : 10) } ? 1 : 0
      }
    }
    #expect(printed > total / 50)
    #expect(onInk == 0)
    // Points right on an edge may fall on either side of it.
    #expect(unlike <= total / 100)
  }

  @Test(arguments: [PatternFit.Look.echo, .dots, .lines, .connect])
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
  func `Links run from edge to edge of neighbors, also across the end of the tile`() throws {
    let shape = try #require(FitShape(Self.dot(radius: 10)))
    let size = CGSize(width: 200, height: 200)
    // The second dot is closer around the left edge of the tile than through its middle.
    let centers = [CGPoint(x: 30, y: 100), CGPoint(x: 160, y: 100)]
    let field = try #require(FitField(
      placements: centers.map { .init(shape: shape, center: $0, rotation: 0, scaleX: 1, scaleY: 1) },
      size: size, wraps: true, margin: 3,
    ))
    let paths = FitLinks(field, amount: 0)
      .paths(.init(link: .thread, amount: 0, width: 4, bend: 0, softness: 0.5, hangs: false))
    let left = try #require(paths[0]), right = try #require(paths[1])
    // 50 points of open space on that side, half of it for each dot.
    for step in 1...24 {
      #expect(left.contains(CGPoint(x: -10 - step, y: 0)))
      #expect(right.contains(CGPoint(x: 10 + step, y: 0)))
    }
    #expect(!left.contains(CGPoint(x: -20, y: 2.5)))
    #expect(!left.contains(CGPoint(x: -37, y: 0)))
    // More links join the far sides too.
    let all = FitLinks(field, amount: 1).paths(.init(
      link: .thread, amount: 1, width: 4, bend: 0, softness: 0.5, hangs: false,
    ))
    #expect(all[0]?.contains(CGPoint(x: 30, y: 0)) == true)
  }

  @Test(arguments: PatternFit.Link.allCases)
  func `Links that meet on a shape leave no holes`(link: PatternFit.Link) throws {
    let shape = try #require(FitShape(Self.dot(radius: 3)))
    func paths(_ centers: [Double]) throws -> [CGPath?] {
      let field = try #require(FitField(
        placements: centers.map {
          .init(shape: shape, center: CGPoint(x: $0, y: 50), rotation: 0, scaleX: 1, scaleY: 1)
        },
        size: CGSize(width: 200, height: 100), wraps: false, margin: 3,
      ))
      return FitLinks(field, amount: 1).paths(.init(
        link: link, amount: 1, width: 12, bend: 0, softness: 0.5, hangs: false,
      ))
    }
    let left = try #require(paths([40, 100])[1]), right = try #require(paths([100, 160])[0])
    let both = try #require(paths([40, 100, 160])[1])
    for x in stride(from: -25.25, through: 25, by: 1) {
      for y in stride(from: -15.25, through: 15, by: 1) {
        let point = CGPoint(x: x, y: y)
        #expect(both.contains(point) == (left.contains(point) || right.contains(point)))
      }
    }
  }

  /// However each star in a row is turned, the links between them stay on one line.
  @Test(arguments: [0, 0.1, 0.2, 0.3] as [Double])
  func `Links between turned stars in a row line up`(turn: Double) throws {
    let shape = try #require(FitShape(Self.star(points: 9, radius: 14, notch: 7)))
    let field = try #require(FitField(
      placements: [50.0, 110].enumerated().map { index, x in
        .init(shape: shape, center: CGPoint(x: x, y: 50), rotation: turn * Double(index + 1), scaleX: 1, scaleY: 1)
      },
      size: CGSize(width: 160, height: 100), wraps: false, margin: 3,
    ))
    let halves = FitLinks(field, amount: 0).halves(.init(
      link: .thread, amount: 0, width: 3, bend: 0.4, softness: 0.5, hangs: false,
    ))
    #expect(halves.count == 2)
    for half in halves {
      #expect(abs(half.middle.y) < 0.6)
      #expect(abs(half.end.y) < 0.6)
    }
  }

  /// A joint is round and free of steps, so it narrows steadily from the shape to the middle.
  @Test(arguments: [0, 0.25, 0.5, 0.75, 1] as [Double])
  func `Melting links narrow steadily and widen with softness`(softness: Double) throws {
    let shape = try #require(FitShape(Self.dot(radius: 20)))
    let field = try #require(FitField(
      placements: [50.0, 130]
        .map { .init(shape: shape, center: CGPoint(x: $0, y: 50), rotation: 0, scaleX: 1, scaleY: 1) },
      size: CGSize(width: 180, height: 100), wraps: false, margin: 3,
    ))
    func widths(_ softness: Double) throws -> [Int] {
      let path = try #require(FitLinks(field, amount: 1).paths(.init(
        link: .melt, amount: 1, width: 5, bend: 0, softness: softness, hangs: false,
      ))[0])
      return (20..<40).map { x in
        (0..<400).count { path.contains(CGPoint(x: Double(x) + 0.5, y: Double($0) * 0.1 - 19.95)) }
      }
    }
    let sharp = try widths(0), widths = try widths(softness)
    #expect(widths.allSatisfy { $0 > 10 })
    for (wide, narrow) in zip(widths, widths.dropFirst()) { #expect(wide >= narrow - 1) }
    if softness > 0 { #expect(widths[2] > sharp[2]) }
  }

  @Test
  func `Links blend the colors of both shapes, and ink plates keep them apart`() async throws {
    let inks = [VectorGraphic.RGBA(red: 0.9, green: 0.3, blue: 0.1), .init(red: 0.1, green: 0.4, blue: 0.9)]
    var pattern = Pattern(
      symbols: inks.map { ink in
        .vector(collider: .shape(.circle(center: .zero, radius: 10)), graphic: Self.dot(radius: 10, ink: ink))
      },
      placement: .organic(minimumSpacing: 12, density: 1, scale: 1...1),
    )
    pattern.fit = .init(look: .connect, gap: 4, ink: .shapes, link: .melt)
    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 240, height: 240)), seed: .fixed(5),
    )
    let pieces = try #require(snapshot.renderModel.fit?.tiles[.base]).values.flatMap(\.pieces)
    var middles: [VectorGraphic.RGBA] = []
    for piece in pieces {
      guard case let .linearGradient(stops, _, _) = piece.blend else { continue }

      middles.append(stops[0].color)
      #expect(stops.last?.color.difference(to: piece.color) ?? 1 < 0.01)
    }
    #expect(middles.count > 3)
    // Both halves of a link meet in the same color.
    #expect(middles.allSatisfy { $0.difference(to: middles[0]) < 0.01 })
    #expect(await MainActor.run { VectorScene(snapshot, colorScheme: .light, isBlended: false)?.inks.count } == 2)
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

  /// Only the part of a canvas that changed is measured again, so its tiles must match the ones of a whole canvas.
  @Test
  func `Tiles in a part of the canvas are the same as in all of it`() throws {
    let shape = try #require(FitShape(Self.dot(radius: 8)))
    let size = CGSize(width: 400, height: 300)
    let placements = (0..<120).map { index in
      let angle = Double(index) * 2.4, reach = Double(index).squareRoot() * 20
      return FitField.Placement(
        shape: shape, center: CGPoint(x: 200 + cos(angle) * reach, y: 150 + sin(angle) * reach), rotation: angle,
        scaleX: 0.8, scaleY: 0.8,
      )
    }
    let hole = CGRect(x: 120, y: 100, width: 60, height: 50)
    let opening = FitField.Opening(bounds: [hole]) { point in
      let x = abs(point.x - hole.midX) - hole.width / 2, y = abs(point.y - hole.midY) - hole.height / 2
      return hypot(max(0, x), max(0, y)) + min(0, max(x, y))
    }
    var area = FitArea(CGRect(origin: .zero, size: size))
    area.insert(hole.insetBy(dx: -50, dy: -50))
    func outlines(in area: FitArea?) throws -> [CGPath?] {
      let field = try #require(FitField(
        placements: placements, size: size, wraps: false, margin: 2, samples: 40000, opening: opening, in: area,
      ))
      return field.outlines([.init(inset: 2, growth: .infinity)])[0]
    }
    let whole = try outlines(in: nil), part = try outlines(in: area)
    var compared = 0
    for (index, placement) in placements.enumerated()
      where hole.insetBy(dx: -28, dy: -28).contains(placement.center) && !hole.contains(placement.center) {
      #expect(whole[index] == part[index])
      compared += 1
    }
    #expect(compared > 5)
    // Tiles stop half a gap before the opening.
    for (index, placement) in placements.enumerated() {
      guard let outline = whole[index] else { continue }

      for x in stride(from: hole.minX - 1.2, through: hole.maxX + 1.2, by: 3) {
        for y in stride(from: hole.minY - 1.2, through: hole.maxY + 1.2, by: 3) {
          #expect(!outline.contains(CGPoint(x: x - placement.center.x, y: y - placement.center.y)))
        }
      }
    }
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

  private static func star(points: Int, radius: CGFloat, notch: CGFloat) -> VectorGraphic {
    let path = CGMutablePath()
    path.addLines(between: (0..<points * 2).map { index in
      let angle = Double(index) * .pi / Double(points), reach = index.isMultiple(of: 2) ? radius : notch
      return CGPoint(x: cos(angle) * reach, y: sin(angle) * reach)
    })
    path.closeSubpath()
    return VectorGraphic(size: CGSize(width: radius * 2, height: radius * 2), elements: [
      .shape(path: .init(cgPath: path), fill: .solid(.init(red: 0, green: 0, blue: 0))),
    ])
  }

  private static func dot(
    radius: CGFloat, ink: VectorGraphic.RGBA = .init(red: 0, green: 0, blue: 0),
  ) -> VectorGraphic {
    let area = CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
    return VectorGraphic(size: area.size, elements: [
      .shape(path: .ellipse(in: area), fill: .solid(ink)),
    ])
  }
}

private extension FitLinks {
  /// Each shape's halves together.
  func paths(_ style: Style) -> [CGPath?] {
    let halves = halves(style)
    return (0...(halves.map(\.shape).max() ?? 0)).map { shape in
      let path = CGMutablePath()
      for half in halves where half.shape == shape { path.addPath(half.path) }
      return path.isEmpty ? nil : path
    }
  }
}
