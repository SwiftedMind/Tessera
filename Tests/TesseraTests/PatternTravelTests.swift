// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
@testable import TesseraCore
import Testing

@MainActor
struct PatternTravelTests {
  private let reader = TravelReader()

  private struct Flower: View {
    var color: Color

    var body: some View {
      ZStack {
        ForEach(0..<5) { petal in
          Ellipse().fill(color).frame(width: 13, height: 20).offset(y: -9).rotationEffect(.degrees(Double(petal) * 72))
        }
        Circle().fill(.yellow).frame(width: 9, height: 9)
      }
      .frame(width: 40, height: 40)
    }
  }

  private struct Moon: Shape {
    func path(in rect: CGRect) -> Path {
      Path(ellipseIn: rect).subtracting(Path(ellipseIn: rect.offsetBy(dx: rect.width * 0.35, dy: 0)))
    }
  }

  private var flower: AnyView { AnyView(Flower(color: .pink)) }
  private var moon: AnyView { AnyView(Moon().fill(.indigo).frame(width: 34, height: 34)) }

  private func snapshot(
    _ views: [AnyView], columns: Int, rows: Int? = nil, size: CGSize = CGSize(width: 240, height: 240),
    rotation: ClosedRange<Angle> = .zero ... .zero, layers: [PatternLayer] = [],
  ) async throws -> TesseraSnapshot {
    try await TesseraRenderer(Pattern(
      symbols: views.map { view in
        TesseraSymbol(allowedRotationRange: rotation, collisionShape: .circle(center: .zero, radius: 12)) { view }
      },
      placement: .grid(columns: columns, rows: rows ?? columns, symbolOrder: .rowMajor, seed: 1),
      additionalLayers: layers,
    )).makeSnapshot(mode: .tile(size: size), seed: .fixed(1))
  }

  private func travel(_ old: TesseraSnapshot, _ new: TesseraSnapshot) async throws -> PatternTravel {
    let first = try #require(await reader.scene(of: old)), second = try #require(await reader.scene(of: new))
    return try #require(PatternTravel(from: first, to: second))
  }

  private func pixels(_ view: some View, size: CGSize) throws -> [UInt8] {
    let renderer = ImageRenderer(content: view.frame(width: size.width, height: size.height).background(.white))
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    return ArtworkRecorder.pixels(width: image.width, height: image.height) { context in
      context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
  }

  /// The share of values that differ clearly. Edges are flattened a little differently, so none is ever zero.
  private func difference(_ travel: PatternTravel, at progress: Double, from snapshot: TesseraSnapshot,
                          tolerance: Int = 60) throws -> Double {
    let first = try pixels(Canvas { context, size in
      travel.draw(in: context, size: size, at: progress, pace: .wave(origin: SIMD2(0.2, 0.1), share: 0.34))
    }, size: snapshot.size)
    let second = try pixels(TesseraSnapshotView(snapshot: snapshot), size: snapshot.size)
    let different = zip(first, second).count { abs(Int($0) - Int($1)) > tolerance }
    return Double(different) / Double(first.count)
  }

  @Test
  func `Both ends are the patterns themselves`() async throws {
    let old = try await snapshot([flower, moon], columns: 4, rotation: .degrees(0) ... .degrees(360))
    let more = try await snapshot([moon, flower], columns: 6, rotation: .degrees(0) ... .degrees(360))
    let wider = try await snapshot([flower], columns: 5, size: CGSize(width: 360, height: 240))
    for new in [more, wider] {
      let travel = try await travel(old, new)
      try #expect(difference(travel, at: 0, from: old) < 0.002)
      try #expect(difference(travel, at: 1, from: new) < 0.002)
      try #expect(difference(travel, at: 0.5, from: new) > 0.02)
    }
  }

  @Test
  func `Shapes take the shortest way across the edges of the tile`() async throws {
    let old = try await reader.scene(of: snapshot([flower], columns: 4))
    var first = try #require(old)
    var second = first
    for index in second.bodies.indices { second.bodies[index].center.x += 14 }
    second.bodies.reverse()
    first.bodies.shuffle()

    let travel = try #require(PatternTravel(from: first, to: second))
    #expect(travel.tracks.count == 16)
    #expect(travel.tracks.allSatisfy { abs($0.way.x * travel.fromSize.x - 14) < 1e-6 && abs($0.way.y) < 1e-6 })
  }

  @Test
  func `Every shape of both patterns takes part, however many there are`() async throws {
    let few = try await snapshot([flower], columns: 3), many = try await snapshot([flower], columns: 5)
    let growing = try await travel(few, many), shrinking = try await travel(many, few)

    #expect(growing.frame(at: 0).instances.count == 9)
    #expect(growing.frame(at: 1).instances.count == 25)
    #expect(shrinking.frame(at: 0).instances.count == 25)
    #expect(shrinking.frame(at: 1).instances.count == 9)
    #expect(growing.tracks.allSatisfy { $0.role == .travel || $0.role == .split || $0.role == .bloom })
    #expect(shrinking.tracks.allSatisfy { $0.role == .travel || $0.role == .merge || $0.role == .fold })
    let origins = Dictionary(grouping: growing.tracks.filter { $0.role != .bloom }) { SIMD2(
      ($0.from.x * 1000).rounded(), ($0.from.y * 1000).rounded(),
    ) }
    #expect(origins.values.allSatisfy { $0.count <= 4 })

    // Shared symmetries between uneven patterns are where a shape could count twice.
    for (first, second) in [(2, 6), (6, 2), (4, 3), (3, 4), (4, 4), (2, 5)] {
      let travel = try await travel(snapshot([flower, moon], columns: first), snapshot([moon], columns: second))
      #expect(travel.frame(at: 0).instances.count == first * first)
      #expect(travel.frame(at: 1).instances.count == second * second)
    }
  }

  @Test
  func `A symmetry both patterns share holds all the way`() async throws {
    let base = try #require(await reader.scene(of: snapshot([flower], columns: 2)))
    // Four shapes around the center, each an equal way out along its diagonal.
    func ring(_ reach: Double, _ turn: Double) -> TravelScene {
      var scene = base
      for (index, corner) in [SIMD2(1.0, 1), SIMD2(-1, 1), SIMD2(-1, -1), SIMD2(1, -1)].enumerated() {
        let c = cos(turn), s = sin(turn)
        scene.bodies[index].center = SIMD2(c * corner.x - s * corner.y, s * corner.x + c * corner.y) * reach
      }
      return scene
    }
    let travel = try #require(PatternTravel(from: ring(30, 0), to: ring(52, 0.6)))
    for progress in stride(from: 0.0, through: 1, by: 0.1) {
      let centers = travel.frame(at: progress).instances.map(\.center)
      #expect(centers.count == 4)
      for center in centers {
        #expect(centers.contains { abs($0.x + center.y) + abs($0.y - center.x) < 1e-6 })
      }
    }
  }

  @Test
  func `A new shape opens from a round drop, and new ink never mixes`() async throws {
    let change = try await travel(snapshot([flower], columns: 3), snapshot([moon], columns: 3))
    #expect(change.objection() == nil)
    let middle = change.frame(at: 0.5).instances
    #expect(middle.count == 9)
    #expect(middle.allSatisfy { $0.gathered == 1 && $0.front != nil })
    for ring in middle[0].artwork.parts(gatheredBy: 1).filter({ $0.color == middle[0].artwork.drop.ink })
      .map({ $0.rings[0] }) {
      let radii = ring.map { ($0 * $0).sum().squareRoot() }
      #expect((radii.max() ?? 0) - (radii.min() ?? 1) < 1e-9)
    }

    let recolored = try await travel(
      snapshot([flower], columns: 3), snapshot([AnyView(Flower(color: .teal))], columns: 3),
    )
    #expect(recolored.objection() == .onlyInk)
    #expect(recolored.frame(at: 0.5).instances.allSatisfy { $0.gathered == 0 && $0.front != nil })
  }

  @Test
  func `A cut journey goes on from where every shape is, at its speed`() async throws {
    let first = try await snapshot([flower, moon], columns: 4), second = try await snapshot([moon], columns: 5)
    let travel = try await travel(first, second)
    let pace = PatternTravel.Pace.wave(origin: .zero, share: 0.34)
    for progress in [0.2, 0.45, 0.7] {
      let cut = travel.interrupted(at: progress, pace: pace)
      let target = try #require(await reader.scene(of: first))
      let next = try #require(PatternTravel(from: cut, to: target))
      let before = travel.frame(at: progress, pace: pace).instances.filter { max($0.scale.x, $0.scale.y) > 0.3 }
      let after = next.frame(at: 0, pace: .wave(origin: .zero, share: 0.1)).instances
      #expect(before.count == after.count)
      for instance in before {
        #expect(after.contains { other in
          let step = TravelMatching.wrapped((other.center - instance.center) / cut.size, true),
              size = other.scale - instance.scale
          return (step * step).sum() < 1e-12 && (size * size).sum() < 1e-12
        })
      }
    }

    // Halfway, the fastest shape must still move the way it went.
    let moving = travel.interrupted(at: 0.5), back = travel.interrupted(at: 0.5, speed: -1)
    let fastest = try #require(moving.bodies.indices.max {
      (moving.bodies[$0].momentum * moving.bodies[$0].momentum).sum()
        < (moving.bodies[$1].momentum * moving.bodies[$1].momentum).sum()
    })
    let speed = moving.bodies[fastest].momentum
    #expect((speed * speed).sum() > 0.01)
    #expect(((speed + back.bodies[fastest].momentum) * (speed + back.bodies[fastest].momentum)).sum() < 1e-12)
    let onward = try #require(PatternTravel(from: moving, to: moving))
    let start = onward.frame(at: 0).instances, soon = onward.frame(at: 0.01).instances
    let step = try #require(start.indices.map { soon[$0].center - start[$0].center }
      .max { ($0 * $0).sum() < ($1 * $1).sum() })
    #expect(((step / moving.size) * speed).sum() > 0)
  }

  @Test
  func `Layers never change places`() async throws {
    func layered(_ columns: Int, _ accents: Int) async throws -> TesseraSnapshot {
      try await snapshot([flower], columns: columns, layers: [PatternLayer(
        symbols: [TesseraSymbol(collisionShape: .circle(center: .zero, radius: 8)) { moon }],
        placement: .grid(columns: accents, rows: accents, seed: 2),
      )])
    }
    let travel = try await travel(layered(3, 6), layered(6, 3))
    for progress in stride(from: 0.0, through: 1, by: 0.05) {
      let layers = travel.frame(at: progress, pace: .wave(origin: SIMD2(0.4, 0), share: 0.5)).instances
        .map { travel.tracks[$0.track].layer }
      #expect(layers == layers.sorted())
    }
    #expect(travel.interrupted(at: 0.5).layerOpacities.count == 2)
  }

  @Test
  func `Cancelled scenes leave every drawing available for a later edit`() async throws {
    let flowers = (0..<12).map { AnyView(Flower(color: Color(hue: Double($0) / 12, saturation: 0.9, brightness: 1))) }
    let sheet = try await snapshot(flowers, columns: 4, rows: 3)
    let obsolete = Task { await reader.scene(of: sheet) }
    obsolete.cancel()
    #expect(await obsolete.value == nil)
    #expect(reader.readingCount == 0)

    let ready = try #require(await reader.scene(of: sheet))
    #expect(ready.shapeCount == flowers.count)
    #expect(reader.readingCount == flowers.count)
    #expect(await reader.scene(of: sheet) == ready)
    #expect(reader.readingCount == flowers.count)
  }

  @Test
  func `Remembering an outline never displaces a scene still on screen`() async throws {
    let first = try await snapshot([flower], columns: 2)
    let second = try await snapshot([moon], columns: 2)
    let petals = try #require(await reader.scene(of: first))
    let crescent = try #require(await reader.scene(of: second))
    let size = try #require(petals.bodies.first?.artwork.estimatedBytes)
    let other = try #require(crescent.bodies.first?.artwork.estimatedBytes)
    let small = TravelReader(capacity: 20, byteLimit: max(size, other))

    let visible = try #require(await small.scene(of: first))
    #expect(await small.scene(of: first) == petals)
    #expect(small.readingCount == 1)
    #expect(await small.scene(of: second) == crescent)
    #expect(await small.scene(of: first) == visible)
    #expect(small.readingCount == 3)
    #expect(visible == petals)

    let tiny = TravelReader(capacity: 20, byteLimit: 1)
    #expect(await tiny.scene(of: first) == petals)
    #expect(await tiny.scene(of: first) == petals)
    #expect(tiny.readingCount == 2)
  }

  @Test
  func `Journeys share identified drawings but check appearance, pins and each resolved variant`() async throws {
    let id = UUID()
    var built: [Int] = [], pins = 0
    func makeSnapshot(blue: Bool) async throws -> TesseraSnapshot {
      let shape = TesseraSymbol(id: id, collisionShape: .circle(center: .zero, radius: 11),
                                variantCount: 3) { context in
        let _ = built.append(context.variantIndex)
        let side = Double(16 + context.variantIndex)
        Rectangle().fill(blue && context.variantIndex == 1 ? .blue : .red).frame(width: side, height: side)
      }.cachingArtwork { $0.variantIndex + (blue && $0.variantIndex == 1 ? 100 : 0) }
      let pin = TesseraPinnedSymbol(id: id, position: .centered(), collisionShape: .circle(center: .zero, radius: 8)) {
        let _ = pins += 1
        Circle().fill(.primary).frame(width: 21.75, height: 25.875)
      }.cachingArtwork(naturalSize: { CGSize(width: 21.75, height: 25.875) }) { 0 }
      let pattern = Pattern(symbols: [shape], placement: .grid(columns: 3, rows: 3, seed: 11))
      return try await TesseraRenderer(pattern).makeSnapshot(
        mode: .tile(size: CGSize(width: 128, height: 128)), seed: .fixed(11), pinnedSymbols: [pin],
      )
    }

    let red = try await makeSnapshot(blue: false), blue = try await makeSnapshot(blue: true)
    built = []
    pins = 0
    let first = try #require(await reader.scene(of: red))
    // The pinned dot occupies the middle grid cell.
    #expect(first.shapeCount == 9)
    #expect(built.sorted() == [0, 1, 2])
    #expect(pins == 1)
    built = []
    #expect(await reader.scene(of: red) == first)
    #expect(built.isEmpty)
    #expect(pins == 1)
    let changed = try #require(await reader.scene(of: blue))
    #expect(changed != first)
    #expect(built == [1])
    #expect(pins == 1)
    let dark = try #require(await reader.scene(of: blue, colorScheme: .dark))
    #expect(dark != changed)
    #expect(pins == 2)
    #expect(await reader.scene(of: red) == first)
    #expect(await TravelReader().scene(of: blue, colorScheme: .dark) == dark)
  }

  @Test
  func `Drawings are read once, and fixed artwork is refused`() async throws {
    let first = try await snapshot([flower, moon], columns: 3)
    _ = await reader.scene(of: first)
    #expect(reader.readingCount == 2)
    // New symbols, same looks.
    let again = try await snapshot([flower, moon], columns: 3)
    #expect(await reader.scene(of: first) == reader.scene(of: again))
    let second = try await snapshot([moon, flower], columns: 4)
    #expect(await reader.scene(of: second)?.shapeCount == 16)
    #expect(reader.readingCount == 2)

    let fitted = try await TesseraRenderer(Pattern(
      symbols: [TesseraSymbol(collisionShape: .circle(center: .zero, radius: 12)) { flower }],
      placement: .grid(columns: 3, rows: 3), fit: PatternFit(inks: [.init(red: 0.2, green: 0.4, blue: 0.6)]),
    )).makeSnapshot(mode: .tile(size: CGSize(width: 240, height: 240)), seed: .fixed(1))
    #expect(await reader.scene(of: fitted) == nil)
  }

  @Test
  func `Layers fade as a whole`() async throws {
    let disc = AnyView(Circle().fill(.pink).frame(width: 70, height: 70))
    let band = AnyView(Rectangle().fill(.teal).frame(width: 60, height: 30))
    func layered(
      _ columns: Int, _ opacity: Double, _ blendMode: TesseraBlendMode = .normal,
    ) async throws -> TesseraSnapshot {
      try await snapshot([band], columns: 3, layers: [PatternLayer(
        symbols: [TesseraSymbol(collisionShape: .circle(center: .zero, radius: 8)) { disc }],
        placement: .grid(columns: columns, rows: columns, seed: 2), opacity: opacity, blendMode: blendMode,
      )])
    }
    let old = try await layered(4, 0.5), new = try await layered(5, 0.8)
    let travel = try await travel(old, new)
    try #expect(difference(travel, at: 0, from: old, tolerance: 8) < 0.01)
    try #expect(difference(travel, at: 1, from: new, tolerance: 8) < 0.01)
    let cut = try #require(PatternTravel(from: travel.interrupted(at: 0), to: travel.interrupted(at: 1)))
    try #expect(difference(cut, at: 0, from: old, tolerance: 8) < 0.01)
    // The paper takes part in the picture, and a journey doesn't know it.
    #expect(try await reader.scene(of: layered(4, 0.5, .multiply)) == nil)
  }

  @Test
  func `Shapes of a grid lie on each other the same way across its edge`() async throws {
    let scale = AnyView(Circle().fill(LinearGradient(colors: [.white, .indigo], startPoint: .top, endPoint: .bottom))
      .overlay { Circle().stroke(.black, lineWidth: 3) }.frame(width: 110, height: 110))
    let old = try await snapshot([scale], columns: 3), new = try await snapshot([scale], columns: 4)
    let travel = try await travel(old, new)
    try #expect(difference(travel, at: 0, from: old) < 0.005)
    try #expect(difference(travel, at: 1, from: new) < 0.005)

    // Cut short once and again, nothing changes places.
    func image(_ travel: PatternTravel, _ progress: Double) throws -> [UInt8] {
      try pixels(Canvas { context, size in travel.draw(in: context, size: size, at: progress) }, size: old.size)
    }
    let target = try #require(await reader.scene(of: old))
    var current = travel
    for progress in [0.3, 0.4, 0.6] {
      let next = try #require(PatternTravel(from: current.interrupted(at: progress), to: target))
      let before = try image(current, progress), after = try image(next, 0)
      let different = zip(before, after).count { abs(Int($0) - Int($1)) > 60 }
      #expect(Double(different) / Double(before.count) < 0.005)
      current = next
    }
  }

  @Test
  func `Shapes in the same place are counted once each`() async throws {
    var scene = try #require(await reader.scene(of: snapshot([flower], columns: 2)))
    for index in scene.bodies.indices { scene.bodies[index].center = index < 2 ? SIMD2(-40, 0) : SIMD2(40, 0) }
    let travel = try #require(PatternTravel(from: scene, to: scene))
    #expect(travel.frame(at: 0).instances.count == 4)
    #expect(travel.frame(at: 1).instances.count == 4)
  }

  @Test
  func `Overlapping pieces fade together`() async throws {
    let rings = ZStack {
      Circle().fill(.pink).frame(width: 30, height: 30).offset(x: -6)
      Circle().fill(.pink).frame(width: 30, height: 30).offset(x: 6)
    }
    .frame(width: 44, height: 44)
    let faded = AnyView(rings.compositingGroup().opacity(0.5))
    let blended = AnyView(ZStack {
      rings
      Circle().fill(.teal).frame(width: 20, height: 20).blendMode(.multiply)
    })
    for view in [faded, blended] {
      let old = try await snapshot([view], columns: 3), new = try await snapshot([moon], columns: 4)
      try await #expect(difference(travel(old, new), at: 0, from: old, tolerance: 8) < 0.01)
    }

    let graphic = VectorGraphic(size: CGSize(width: 44, height: 44), elements: [.group(
      opacity: 0.5,
      children: [-6.0, 6].map { x in
        .shape(
          path: .ellipse(in: CGRect(x: x - 15, y: -15, width: 30, height: 30)),
          fill: .solid(.init(red: 0.8, green: 0.2, blue: 0.4)),
        )
      },
    )])
    let symbol = Symbol.vector(graphic: graphic)
    let old = try await TesseraRenderer(Pattern(symbols: [symbol], placement: .grid(columns: 3, rows: 3)))
      .makeSnapshot(mode: .tile(size: CGSize(width: 240, height: 240)), seed: .fixed(1))
    try await #expect(difference(travel(old, snapshot([moon], columns: 4)), at: 0, from: old, tolerance: 8) < 0.01)

    // The canvas fades a single shape piece by piece.
    let pair = AnyView(ZStack { Rectangle().fill(.red); Circle().fill(.blue) }.frame(width: 40, height: 40))
    let placed = try await snapshot([pair], columns: 3).posed { _ in TesseraShapePose(opacity: 0.5) }
    try await #expect(
      difference(travel(placed, snapshot([moon], columns: 4)), at: 0, from: placed, tolerance: 8) < 0.01,
    )
  }

  @Test
  func `Gradients keep the direction they face`() async throws {
    let ball = AnyView(Circle().fill(LinearGradient(colors: [.white, .black], startPoint: .top, endPoint: .bottom))
      .frame(width: 40, height: 40))
    let old = try await snapshot([ball], columns: 3, rotation: .degrees(80) ... .degrees(100))
    let new = try await snapshot([ball], columns: 4)
    let travel = try await travel(old, new)
    try #expect(difference(travel, at: 0, from: old, tolerance: 24) < 0.01)
    try #expect(difference(travel, at: 1, from: new, tolerance: 24) < 0.01)

    // Stretched, a gradient isn't round or straight across anymore.
    for angle in [0.0, 0.7] {
      let stops: [VectorGraphic.Paint.GradientStop] = [
        .init(color: .init(red: 1, green: 1, blue: 1), location: 0),
        .init(color: .init(red: 0.1, green: 0.2, blue: 0.6), location: 1),
      ]
      let paint: VectorGraphic.Paint = angle == 0
        ? .radialGradient(stops: stops, center: .zero, startRadius: 0, endRadius: 10)
        : .linearGradient(stops: stops, start: CGPoint(x: -10, y: -10), end: CGPoint(x: 10, y: 10))
      let symbol = Symbol.vector(graphic: VectorGraphic(size: CGSize(width: 44, height: 24), elements: [
        .group(rotationRadians: angle, scaleX: 2, children: [
          .shape(path: .ellipse(in: CGRect(x: -10, y: -10, width: 20, height: 20)), fill: paint),
        ]),
      ]))
      let stretched = try await TesseraRenderer(Pattern(symbols: [symbol], placement: .grid(columns: 3, rows: 3)))
        .makeSnapshot(mode: .tile(size: CGSize(width: 240, height: 240)), seed: .fixed(1))
      try await #expect(difference(self.travel(stretched, new), at: 0, from: stretched, tolerance: 24) < 0.01)
    }

    // Half filled with a gradient, a plain disc has a direction too.
    let disc = AnyView(Circle().fill(.pink).frame(width: 40, height: 40))
    let filling = try await self.travel(snapshot([disc], columns: 3), new).interrupted(at: 0.5)
    #expect(filling.bodies.allSatisfy { $0.artwork.turns == 1 })
  }

  @Test
  func `A turn can exchange whole pieces when the inks that meet stay in order`() {
    func square(_ center: Double, red: Bool) -> TravelArtwork.Part {
      let left = center - 0.1, right = center + 0.1
      return .init(rings: [[.init(left, -0.1), .init(right, -0.1), .init(right, 0.1), .init(left, 0.1)]],
                   color: red ? .init(1, 0, 0, 1) : .init(0, 0, 1, 1))
    }

    let left = square(-0.45, red: true), right = square(0.45, red: true)
    func turns(_ parts: [TravelArtwork.Part]) -> Int {
      TravelArtwork(radius: 1, parts: parts).turns
    }
    let blueLeft = square(-0.55, red: false), blueRight = square(0.55, red: false)
    #expect(turns([left, blueLeft, right, blueRight]) == 2)
    #expect(turns([left, blueLeft, blueRight, right]) == 1)
    #expect(turns([left, square(-0.8, red: false), square(0.8, red: false), right]) == 2)
  }

  @Test
  func `Pieces that cover each other decide which turns look the same`() async throws {
    func discs(_ colors: [Color]) -> AnyView {
      AnyView(ZStack {
        ForEach(Array(zip([-7.0, -7, 7, 7], colors).enumerated()), id: \.offset) { _, disc in
          Circle().fill(disc.1).frame(width: 26, height: 26).offset(x: disc.0)
        }
      }
      .frame(width: 44, height: 44))
    }
    // Each color has the same outlines after half a turn, but the other one is on top then.
    let uneven = discs([.red, .blue, .blue, .red])
    let old = try await snapshot([uneven], columns: 3, rotation: .degrees(180) ... .degrees(180))
    let new = try await snapshot([uneven], columns: 4)
    try await #expect(difference(travel(old, new), at: 0, from: old, tolerance: 24) < 0.01)

    let flowers = try #require(await reader.scene(of: snapshot([flower], columns: 2)))
    #expect(flowers.bodies.allSatisfy { $0.artwork.turns == 5 && $0.artwork.mirrorTurn != nil })
  }

  @Test
  func `Photos travel whole and gather behind a closing window`() async throws {
    let image = try #require(CGContext(
      data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
    ).flatMap { context -> CGImage? in
      for x in 0..<8 {
        for y in 0..<8 {
          context.setFillColor(red: 0.8, green: Double(x) / 16, blue: Double(y) / 16, alpha: 1)
          context.fill(CGRect(x: x * 8, y: y * 8, width: 8, height: 8))
        }
      }
      return context.makeImage()
    })
    let photo = AnyView(Image(decorative: image, scale: 2).blur(radius: 0.5).frame(width: 40, height: 40))
    let old = try await snapshot([photo], columns: 3), new = try await snapshot([moon], columns: 3)
    let travel = try await travel(old, new)
    #expect(travel.tracks.allSatisfy { $0.artwork.picture != nil && $0.isDrop })
    try #expect(difference(travel, at: 0, from: old) < 0.01)
    let cut = travel.interrupted(at: 0.3)
    #expect(cut.bodies.count == 9)
    #expect(cut.bodies.allSatisfy { $0.artwork.picture != nil })
  }
}
