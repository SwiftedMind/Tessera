// By Dennis Müller

import AVFoundation
import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
@testable import TesseraCore
import Testing

@MainActor
@Suite("Live view")
struct LiveViewTests {
  private static let size = CGSize(width: 240, height: 240)

  // MARK: - Ready symbol images

  @Test(arguments: [CGFloat(1), CGFloat(2)])
  func `Images keep the exact frames and ink of partial-opacity variants and pins`(scale: CGFloat) async throws {
    let source = try renderedCGImage(
      from: Ellipse().fill(LinearGradient(colors: [.orange, .indigo], startPoint: .leading, endPoint: .bottom))
        .opacity(0.8), size: CGSize(width: 24, height: 31), scale: 2,
    )
    let shape = CollisionShape.circle(center: .zero, radius: 5)
    let size = CGSize(width: 37.125, height: 22.88)
    let alpha = 0.7963707942320897
    var offered: Set<Int> = [], built: Set<Int> = []
    func swatch(_ step: Int) -> some View {
      built.insert(step)
      return Image(decorative: source, scale: 1).resizable()
        .frame(width: size.width, height: size.height).opacity(step > 0 ? alpha : 1)
    }
    let symbol = Symbol(collisionShape: shape, variantCount: 6) { swatch($0.variantIndex) }
      .providingImage { context, proposed in
        offered.insert(context.variantIndex)
        guard context.variantIndex != 0, proposed == 0.5 else { return nil }

        return TesseraSymbolImage(source, size: size, opacity: alpha)
      }
    let pin = PinnedSymbol(id: symbol.id, position: .centered(), collisionShape: shape) { swatch(-1) }
      .providingImage { _ in
        offered.insert(-1)
        return TesseraSymbolImage(source, size: size)
      }
    let still = try await TesseraRenderer(Pattern(symbols: [symbol], placement: .grid(columns: 6, rows: 4)))
      .makeSnapshot(mode: .tile(size: Self.size), seed: .fixed(12), pinnedSymbols: [pin])
    let posed = still.posed { shape in
      .init(offset: CGSize(width: 0.45, height: -3.2), rotation: .degrees(27.5), scale: 1.091,
            opacity: 0.327858947302523, morphProgress: shape.index.isMultiple(of: 3) ? 0 : 1)
    }
    func printTile(_ view: TesseraSnapshotView) throws -> CGImage {
      try renderedCGImage(from: view.environment(\.displayScale, scale), size: Self.size, scale: scale)
    }
    let view = TesseraSnapshotView(snapshot: posed)
    let original = try printTile(view)
    #expect(offered.isEmpty)
    let used = built
    #expect(used.contains(-1) && used.contains(0) && used.contains { $0 > 0 })
    built.removeAll()
    let prepared = try printTile(view.usingSymbolImages(at: 0.5))
    #expect(offered == used)
    #if arch(arm64)
    #expect(built == [0])
    #else
    #expect(built == used.subtracting([-1]))
    #endif
    #expect(imagesArePixelEqual(original, prepared))
    let dimmed = view.emphasizingSymbols([UUID()])
    let faint = try printTile(dimmed)
    built.removeAll()
    let preparedFaint = try printTile(dimmed.usingSymbolImages(at: 0.5))
    #expect(!imagesArePixelEqual(original, faint))
    #expect(imagesArePixelEqual(faint, preparedFaint))
    #expect(!built.contains(-1))
    let collisions = TesseraSnapshotView(snapshot: posed, debugOverlay: .collisionShapes)
    let outlines = try printTile(collisions)
    let preparedOutlines = try printTile(collisions.usingSymbolImages(at: 0.5))
    #expect(!imagesArePixelEqual(original, outlines))
    #expect(imagesArePixelEqual(outlines, preparedOutlines))
  }

  @Test
  func `Blended, highlighted and vector artwork keep their own drawing when a picture is offered`() async throws {
    var requested = 0
    let shape = CollisionShape.circle(center: .zero, radius: 10)
    let symbol = Symbol(collisionShape: shape) { Circle().fill(.red).frame(width: 20, height: 20) }
      .providingImage { _, _ in
        requested += 1
        return nil
      }
    let view = try await TesseraSnapshotView(snapshot: grid([symbol]))
    _ = try image(view.usingSymbolImages(at: .nan))
    var highlighted = view
    highlighted.debugOverlay = .init(highlightedSymbolIDs: [symbol.id])
    _ = try image(highlighted.usingSymbolImages(at: 2))
    var blended = symbol
    blended.blendMode = .multiply
    let mixed = try await grid([blended])
    _ = try image(TesseraSnapshotView(snapshot: mixed).usingSymbolImages(at: 2))
    let graphic = VectorGraphic(size: CGSize(width: 20, height: 20), elements: [
      .shape(path: .ellipse(in: CGRect(x: -10, y: -10, width: 20, height: 20)),
             fill: .solid(.init(red: 0.8, green: 0.2, blue: 0.4))),
    ])
    let vector = Symbol.vector(graphic: graphic).providingImage { _, _ in
      requested += 1
      return nil
    }
    let vectors = try await grid([vector])
    _ = try image(TesseraSnapshotView(snapshot: vectors).usingSymbolImages(at: 2))
    #expect(requested == 0)
    _ = try image(view.usingSymbolImages(at: 2))
    #expect(requested > 0)
  }

  // MARK: - Motion of artwork

  @Test(arguments: [
    PatternMotion.bloomWave(), .colorTide(), .composite([.bloomWave(), .colorTide()]),
  ])
  func `Waves of form and color reach artwork made of views`(motion: PatternMotion) async throws {
    let symbol = Symbol(collider: .shape(.circle(center: .zero, radius: 10)), variantCount: 25) { context in
      Circle().frame(width: 6 + 14 * (context.morphProgress ?? 0), height: 20)
    }
    let still = try await grid([symbol])
    let drawing = still.at(time: 0.3, motion: motion).renderModel.baseDrawing
    let variants = Dictionary(uniqueKeysWithValues: drawing.variants.map { ($0.id, $0.context) })
    let step = motion.changesArtwork == (true, true) ? 1.0 / 4 : 1.0 / 24

    for entry in drawing.entries {
      guard case let .generated(placement, _) = entry else { continue }

      let context = try #require(variants[drawing.key(for: entry)])
      if motion.changesArtwork.form {
        #expect(try abs(#require(context.morphProgress) - placement.morphProgress) <= step / 2 + 1e-9)
      }
      if motion.changesArtwork.color {
        #expect(try abs(#require(context.colorProgress) - placement.colorProgress) <= step / 2 + 1e-9)
      }
    }
    #expect(Set(drawing.variants.map(\.context.seed)).count == 1)
  }

  @Test
  func `Motions in place keep the variants of the still pattern`() async throws {
    let symbol = Symbol(collider: .shape(.circle(center: .zero, radius: 10)), variantCount: 3) { context in
      Circle().fill([Color.red, .green, .blue][context.variantIndex]).frame(width: 20, height: 20)
    }
    let still = try await grid([symbol])
    let moving = still.at(time: 0.4, motion: .sway())

    #expect(moving.renderModel.baseDrawing.variants.map(\.context.seed)
      == still.renderModel.baseDrawing.variants.map(\.context.seed))
    #expect(moving.renderModel.baseDrawing.variants.allSatisfy { $0.context.time == 0.4 })
  }

  @Test
  func `A sparse wave draws only the current steps and keeps pins and replacement choices`() async throws {
    var drawn: Set<Int> = []
    func swatch(_ step: Int) -> some View {
      drawn.insert(step)
      return Circle().frame(width: 20, height: 20)
    }
    let shape = CollisionShape.circle(center: .zero, radius: 10)
    let moving = Symbol(collisionShape: shape, variantCount: 20) { swatch($0.variantIndex) }
    let replacement = Symbol(collisionShape: shape) { swatch(-1) }
    let choice = Symbol(choiceStrategy: .indexSequence([0]), choices: [moving, replacement])
    let pin = PinnedSymbol(id: moving.id, position: .centered(), collisionShape: shape) { swatch(-2) }
    let still = try await TesseraRenderer(Pattern(symbols: [choice], placement: .grid(columns: 2, rows: 2)))
      .makeSnapshot(mode: .tile(size: Self.size), seed: .fixed(3), pinnedSymbols: [pin])

    func steps(_ snapshot: TesseraSnapshot) throws -> Set<Int> {
      drawn.removeAll()
      _ = try image(TesseraSnapshotView(snapshot: snapshot))
      return drawn
    }
    let first = still.posed { .init(morphProgress: $0.index.isMultiple(of: 2) ? 0 : 1) }
    let second = still.posed { _ in .init(morphProgress: 0.5) }
    let edited = still.arrangingBasePlacements(replacing: [0: replacement.id], duplicating: [])
      .posed { _ in .init(morphProgress: 0.5) }

    #expect(try steps(first) == [-2, 0, 19])
    #expect(try steps(second) == [-2, 10])
    #expect(try steps(edited) == [-2, -1, 10])
    #expect(try steps(first) == [-2, 0, 19])
  }

  // MARK: - Poses

  @Test
  func `Poses move shapes, wrap at the edge and leave the order alone`() async throws {
    let still = try await grid([leaf(.green)])
    let moved = still.posed { shape in
      TesseraShapePose(
        offset: shape.index == 0 ? CGSize(width: -80, height: 5) : .zero, rotation: .degrees(90), scale: 2,
        opacity: 0.5,
      )
    }
    let before = still.renderModel.basePlacements, after = moved.renderModel.basePlacements

    #expect(after.map(\.sourceOrder) == before.map(\.sourceOrder))
    #expect(abs(after[0].position.x - (before[0].position.x - 80 + Self.size.width)) < 1e-6)
    #expect(after[1].position == before[1].position)
    #expect(after.allSatisfy { $0.scale == before[0].scale * 2 && $0.opacity == 0.5 })
    #expect(still.posed { _ in TesseraShapePose() }.renderModel.basePlacements == before)
  }

  @Test
  func `A paused motion goes on from where it was`() {
    let clock = LiveClock(), start = Date.now
    func time(_ seconds: TimeInterval, isPaused: Bool = false) -> TimeInterval {
      clock.time(at: start + seconds, isPaused: isPaused)
    }
    #expect(time(0) == 0)
    #expect(abs(time(0.1) - 0.1) < 0.001)
    #expect(abs(time(0.1, isPaused: true) - 0.1) < 0.001)
    // The first frame after a pause can still carry the last date before it.
    #expect(abs(time(0.1) - 0.1) < 0.001)
    #expect(abs(time(5) - 0.1) < 0.001)
    #expect(abs(time(5.1) - 0.2) < 0.001)
  }

  // MARK: - Pictures

  @Test(arguments: Scene.allCases)
  func `Pictures of shapes match the shapes`(scene: Scene) async throws {
    let still = try await scene.snapshot(size: Self.size)
    let frame = still.at(time: 0.3, motion: scene.motion)
    let store = LivePictureStore()
    let count = prepare(store, for: frame)
    #expect(count >= scene.pictures)

    let exact = try image(TesseraSnapshotView(snapshot: frame))
    let live = try image(TesseraSnapshotView(snapshot: frame, pictures: store.pictures))
    #expect(share(ofPixelsIn: live, missingFrom: exact) < 0.0005)
    // The comparison sees when shapes are elsewhere.
    #expect(try share(ofPixelsIn: image(TesseraSnapshotView(snapshot: still)), missingFrom: exact) > 0.005)
  }

  @Test
  func `Artwork that can't stand still in a picture is drawn live`() async throws {
    let clock = Symbol(collider: .shape(.circle(center: .zero, radius: 10)), variantCount: 2) { context in
      Rectangle().frame(width: 4 + 16 * context.time, height: 20)
    }
    let unique = Symbol.parametric { context in
      Self.dot(radius: 4 + 6 * context.normalizedPosition.x)
    }
    let frame = try await grid([clock, unique]).at(time: 0.3, motion: .sway())
    let store = LivePictureStore()

    #expect(prepare(store, for: frame) == 0)
    #expect(try imagesArePixelEqual(
      image(TesseraSnapshotView(snapshot: frame)),
      image(TesseraSnapshotView(snapshot: frame, pictures: store.pictures)),
    ))
  }

  @Test
  func `Videos show the same frames as the still drawing`() async throws {
    let still = try await grid([leaf(.green, shadow: 3)]), motion = PatternMotion.sway(angleDegrees: 40)
    let url = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    let pixelSize = CGSize(width: Self.size.width * 2, height: Self.size.height * 2)
    _ = try await TesseraKineticExporter.exportLoopingMP4(
      snapshot: still, motion: motion, to: url, pixelSize: pixelSize, durationSeconds: 0.2, backgroundColor: .white,
    )

    let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
    generator.requestedTimeToleranceBefore = .zero
    generator.requestedTimeToleranceAfter = .zero
    let video = try await generator.image(at: CMTime(value: 6, timescale: 60)).image
    #expect(CGSize(width: video.width, height: video.height) == pixelSize)
    func exact(at time: Double) throws -> CGImage {
      try image(TesseraSnapshotView(snapshot: still.at(time: time, motion: motion)).background(.white))
    }
    let same = try share(ofPixelsIn: video, missingFrom: exact(at: 0.5))
    let other = try share(ofPixelsIn: video, missingFrom: exact(at: 0))
    #expect(same < 0.01 && same * 10 < other, "\(same) \(other)")
  }

  @Test
  func `A star layout that rearranges itself keeps its pictures`() async throws {
    let pattern = Pattern(symbols: [leaf(.green), leaf(.blue)], placement: .lattice(
      .star(.five), columns: 3, rows: 3, symbolOrder: .spots, seed: 7,
    ))
    let loop = try #require(try await TesseraShiftLoop(
      pattern: pattern, mode: .tile(size: Self.size), seed: .fixed(4),
    ))
    let store = LivePictureStore()
    for time in [0, 0.2, 0.5, 0.9] { store.prepare(for: loop.snapshot(at: time), scale: 2) }
    #expect(store.pictureCount == 2)
  }

  @Test
  func `Pictures follow the zoom and new artwork, and aren't made twice`() async throws {
    let id = UUID()
    let still = try await grid([leaf(.green, id: id)])
    let store = LivePictureStore()
    #expect(prepare(store, for: still) == 1)
    #expect(prepare(store, for: still.at(time: 0.2, motion: .breathe())) == 1)

    #expect(prepare(store, for: still, zoom: 3) == 2)
    let sharp = try #require(store.pictures[.base]?.pictures[.generated(id)])
    #expect(sharp.pixelsPerPoint >= 6)
    // Too large for a picture. Few such shapes fit on a screen.
    #expect(prepare(store, for: still, zoom: 40) == 2)
    #expect(store.pictures[.base]?.pictures.isEmpty == true)
    #expect(prepare(store, for: still, zoom: 3) == 3)

    let recolored = try await grid([leaf(Color(.displayP3, red: 1, green: 0, blue: 0), id: id)])
    #expect(prepare(store, for: recolored) == 4)
    let wide = try #require(store.pictures[.base]?.pictures[.generated(id)])
    #expect(wide.image.colorSpace?.name == CGColorSpace.extendedSRGB)
  }

  @Test
  func `Shapes of a wrapped grid stay while their pictures are missing`() async throws {
    let frame = try await grid([.parametric { Self.dot(radius: 3 + 6 * ($0.morphProgress ?? 0)) }])
      .at(time: 0.3, motion: .bloomWave())
    let store = LivePictureStore(maximumBytes: 0)
    store.prepare(for: frame, in: environment)
    #expect(store.pictureCount == 0)
    #expect(store.pictures[.base]?.flipBooks.isEmpty == false)
    #expect(try imagesArePixelEqual(
      image(TesseraSnapshotView(snapshot: frame)),
      image(TesseraSnapshotView(snapshot: frame, pictures: store.pictures)),
    ))
  }

  @Test(arguments: [true, false])
  func `Pictures follow a change of motion from its first frame on`(isVector: Bool) async throws {
    let symbol = isVector ? Symbol.parametric { Self.dot(radius: 3 + 6 * ($0.morphProgress ?? 0)) }
      : Symbol(collider: .shape(.circle(center: .zero, radius: 10)), variantCount: 25) { context in
        Circle().fill(Color(red: context.colorProgress ?? 0, green: 0.3, blue: 0.5))
          .frame(width: 6 + 14 * (context.morphProgress ?? 0), height: 20)
      }
    let still = try await grid([symbol])
    let store = LivePictureStore()
    for motion in [PatternMotion.sway(), .bloomWave(), .composite([.bloomWave(), .colorTide()]), .sway()] {
      let frame = still.at(time: 0.3, motion: motion)
      let exact = try image(TesseraSnapshotView(snapshot: frame))
      let count = store.pictureCount
      #expect(try share(ofPixelsIn: image(TesseraSnapshotView(snapshot: frame, pictures: store.pictures)),
                        missingFrom: exact) < 0.0005, "first frame of \(motion)")
      #expect(prepare(store, for: frame) > count)
      #expect(try share(ofPixelsIn: image(TesseraSnapshotView(snapshot: frame, pictures: store.pictures)),
                        missingFrom: exact) < 0.0005, "\(motion)")
    }
  }

  @Test
  func `Every frame makes a picture, however slow the device is`() async throws {
    let frame = try await grid([leaf(.green), leaf(.red), leaf(.blue)])
    let store = LivePictureStore()
    for count in 1...3 {
      store.prepare(for: frame, in: environment, within: .zero)
      #expect(store.pictureCount == count)
    }
  }

  @Test
  func `Pictures of a single layer stay within the memory limit`() async throws {
    let frame = try await Scene.form.snapshot(size: Self.size).at(time: 0.3, motion: Scene.form.motion)
    let limit = 400_000
    let store = LivePictureStore(maximumBytes: limit)
    store.prepare(for: frame, scale: 4)

    let pictures = try #require(store.pictures[.base]?.pictures)
    let bytes = pictures.values.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
    #expect(!pictures.isEmpty && bytes <= limit, "\(pictures.count) pictures, \(bytes) bytes")
    #expect(try share(
      ofPixelsIn: image(TesseraSnapshotView(snapshot: frame, pictures: store.pictures)),
      missingFrom: image(TesseraSnapshotView(snapshot: frame)),
    ) < 0.0005)
  }

  @Test
  func `Pictures have the size the artwork takes in its surroundings`() async throws {
    let frame = try await grid([Symbol(collider: .shape(.circle(center: .zero, radius: 15))) { Caption() }])
      .at(time: 0.3, motion: .sway())
    var environment = environment
    environment.dynamicTypeSize = .accessibility3
    let store = LivePictureStore()
    store.prepare(for: frame, in: environment, within: .seconds(60))
    #expect(store.pictureCount == 1)
    #expect(try share(
      ofPixelsIn: image(TesseraSnapshotView(snapshot: frame, pictures: store.pictures)
        .environment(\.dynamicTypeSize, .accessibility3)),
      missingFrom: image(TesseraSnapshotView(snapshot: frame).environment(\.dynamicTypeSize, .accessibility3)),
    ) < 0.0005)
  }

  // MARK: - Helpers

  /// Text that grows with the reader's setting, which the Mac's own fonts don't.
  private struct Caption: View {
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
      Text(verbatim: "Two words").font(.system(size: typeSize.isAccessibilitySize ? 9 : 4))
    }
  }

  private var environment: EnvironmentValues {
    var environment = EnvironmentValues()
    environment.displayScale = 2
    return environment
  }

  enum Scene: String, CaseIterable, Sendable {
    case plain
    case grid
    case layers
    case pinsAndMosaic
    case tints
    case shadows
    case form
    case variants
    case polygon
    case paperFit
    case connectedFit

    var motion: PatternMotion {
      switch self {
      case .form: .composite([.sway(), .bloomWave()])
      default: .composite([.sway(angleDegrees: 30), .breathe()])
      }
    }

    /// The least number of pictures the scene needs.
    var pictures: Int {
      switch self {
      case .form: LivePictureStore.flipBookSteps
      case .layers, .pinsAndMosaic, .variants: 3
      default: 1
      }
    }
  }

  private func prepare(_ store: LivePictureStore, for snapshot: TesseraSnapshot, zoom: CGFloat = 1) -> Int {
    var idle = 0
    while idle < 3 {
      let count = store.pictureCount
      store.prepare(for: snapshot, in: environment, zoom: zoom)
      idle = store.pictureCount == count ? idle + 1 : 0
    }
    return store.pictureCount
  }

  private func image(_ view: some View) throws -> CGImage {
    try renderedCGImage(from: view, size: Self.size, scale: 2)
  }

  private func grid(_ symbols: [Symbol]) async throws -> TesseraSnapshot {
    try await TesseraRenderer(Pattern(symbols: symbols, placement: .grid(columns: 6, rows: 6)))
      .makeSnapshot(mode: .tile(size: Self.size), seed: .fixed(3))
  }

  fileprivate nonisolated static func dot(radius: Double) -> VectorGraphic {
    VectorGraphic(size: CGSize(width: 20, height: 20), elements: [
      .shape(
        path: .ellipse(in: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)),
        fill: .solid(.init(red: 0.2, green: 0.4, blue: 0.7)),
      ),
    ])
  }

  /// The share of pixels unlike anything right next to them in `other`. Edges may land a fraction of a pixel apart.
  private func share(ofPixelsIn image: CGImage, missingFrom other: CGImage) -> Double {
    guard let a = imagePixelData(image), let b = imagePixelData(other), a.count == b.count else { return 1 }

    let width = image.width, height = image.height, row = a.count / height
    var missing = 0
    for y in 1..<height - 1 {
      for x in 1..<width - 1 {
        let isMissing = (0..<4).contains { channel in
          let value = Int(a[y * row + x * 4 + channel])
          guard abs(value - Int(b[y * row + x * 4 + channel])) > 24 else { return false }

          var low = 255, high = 0
          for near in y - 1...y + 1 {
            for column in x - 1...x + 1 {
              let neighbor = Int(b[near * row + column * 4 + channel])
              low = min(low, neighbor)
              high = max(high, neighbor)
            }
          }
          return value < low - 24 || value > high + 24
        }
        if isMissing { missing += 1 }
      }
    }
    return Double(missing) / Double(width * height)
  }
}

@MainActor
private func leaf(_ color: Color, id: UUID = UUID(), shadow: CGFloat = 0,
                  blendMode: TesseraBlendMode = .normal) -> Symbol {
  Symbol(
    id: id, rotation: .degrees(0)...(.degrees(360)), scale: 0.8...1.2,
    collider: .shape(.circle(center: .zero, radius: 15)), blendMode: blendMode,
  ) {
    Ellipse().fill(LinearGradient(colors: [color, .yellow], startPoint: .top, endPoint: .bottom))
      .overlay { Rectangle().fill(.white).frame(width: 2, height: 20) }
      .frame(width: 16, height: 30)
      .shadow(color: .black.opacity(shadow > 0 ? 0.6 : 0), radius: shadow, y: shadow)
  }
}

@MainActor
private extension LiveViewTests.Scene {
  func snapshot(size: CGSize) async throws -> TesseraSnapshot {
    let organic = TesseraPlacement.organic(minimumSpacing: 2, density: 0.8)
    var pattern = Pattern(symbols: [leaf(.green), leaf(.red)], placement: organic)
    var pins: [PinnedSymbol] = []
    var region = TesseraCanvasRegion.rectangle
    var mode = Mode.tile(size: size)
    switch self {
    case .plain:
      break
    case .grid:
      pattern = Pattern(symbols: [leaf(.green), leaf(.red)], placement: .grid(columns: 9, rows: 9))
    case .layers:
      pattern.additionalLayers = [
        PatternLayer(symbols: [leaf(.blue)], placement: organic, opacity: 0.6, zIndex: 1, blendMode: .multiply),
      ]
    case .pinsAndMosaic:
      mode = .canvas(size: size, edgeBehavior: .finite)
      pattern.mosaics = [Mosaic(
        mask: MosaicMask(symbol: Symbol(collider: .shape(.circle(center: .zero, radius: 60))) {
          Circle().frame(width: 120, height: 120)
        }),
        symbols: [leaf(.blue)], placement: organic,
      )]
      pins = [PinnedSymbol(
        position: .centered(), rotation: .degrees(20), scale: 1.5, collider: .shape(.circle(center: .zero, radius: 20)),
      ) { RoundedRectangle(cornerRadius: 6).fill(.orange).frame(width: 40, height: 24) }]
    case .tints:
      let still = try await TesseraRenderer(pattern).makeSnapshot(mode: mode, seed: .fixed(5))
      let tint = Color.purple.resolve(in: EnvironmentValues())
      let edits = still.originalBasePlacements.enumerated().filter { $0.offset.isMultiple(of: 2) }
        .map { ($0.offset, TesseraSnapshot.PlacementEdit(center: $0.element.center, tint: tint)) }
      return still.editingBasePlacements(Dictionary(uniqueKeysWithValues: edits))
    case .shadows:
      pattern = Pattern(symbols: [leaf(.green, shadow: 9)], placement: organic)
    case .form:
      pattern = Pattern(
        symbols: [.parametric { LiveViewTests.dot(radius: 3 + 10 * ($0.morphProgress ?? 0)) }],
        placement: organic,
      )
    case .variants:
      pattern = Pattern(symbols: [
        Symbol(collider: .shape(.circle(center: .zero, radius: 12)), variantCount: 3) { context in
          Capsule().fill([Color.red, .green, .blue][context.variantIndex]).frame(width: 12, height: 24)
        },
      ], placement: organic)
    case .polygon:
      mode = .canvas(size: size, edgeBehavior: .finite)
      region = .polygon([CGPoint(x: 20, y: 20), CGPoint(x: 220, y: 60), CGPoint(x: 120, y: 220)])
    case .paperFit:
      pattern.fit = PatternFit(look: .paper, amount: 0.7, gap: 3)
    case .connectedFit:
      pattern.fit = PatternFit(look: .connect, amount: 0.6, gap: 3, link: .melt)
    }
    return try await TesseraRenderer(pattern).makeSnapshot(
      mode: mode, seed: .fixed(5), region: region, pinnedSymbols: pins,
    )
  }
}
