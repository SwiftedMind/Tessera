// By Dennis Müller

import CoreGraphics
import SwiftUI
@testable import Tessera
@testable import TesseraCore
@testable import TesseraPlacementEngines
import Testing

@Suite("Wallpaper groups")
struct WallpaperGroupTests {
  private static let expectedNames: [WallpaperSymmetry: String] = [
    .none: "p1", .halfTurn: "p2", .mirrorX: "pm", .mirrorY: "pm", .glideX: "pg", .glideY: "pg",
    .centeredMirror: "cm", .mirrorXY: "pmm", .mirrorGlide: "pmg", .doubleGlide: "pgg", .centeredMirrorXY: "cmm",
    .pinwheel4: "p4", .kaleidoscope4: "p4m", .pinwheelMirror4: "p4g", .triad3: "p3", .triadMirror3: "p3m1",
    .triadGlide3: "p31m", .hex6: "p6", .hexKaleidoscope6: "p6m",
  ]

  @Test(arguments: WallpaperSymmetry.allCases, [0.12, 0.21, 0.25, 0.3])
  func `Tiling has the symmetry it names`(symmetry: WallpaperSymmetry, spread: Double) {
    let aspect = symmetry.requiredCellAspectRatio ?? 1.2
    for size in [CGSize(width: 200 * aspect, height: 200), CGSize(width: 200, height: 200 * aspect)] {
      let placed = Self.tiling(symmetry, spread: spread, in: size)
      #expect(DetectedGroup(placed, tileSize: size).name == Self.expectedNames[symmetry])
    }
  }

  private static func tiling(
    _ symmetry: WallpaperSymmetry,
    spread: Double,
    in size: CGSize,
  ) -> [ShapePlacementEngine.PlacedSymbolDescriptor] {
    LatticeShapePlacementEngine.placeSymbolDescriptors(
      in: size,
      symbolDescriptors: [descriptor(rotationDegrees: 17...17)],
      pinnedSymbolDescriptors: [],
      edgeBehavior: .seamlessWrapping,
      configuration: PlacementModel.Lattice(
        geometry: symmetry.usesHoneycomb ? .hexagonal : .square,
        sizing: .count(columns: 2, rows: 2),
        symmetry: symmetry,
        symmetrySpread: spread,
        seed: 7,
      ),
    )
  }

  @Test(arguments: WallpaperSymmetry.allCases, [PlacementModel.OrganicFillStrategy.rejection, .dense, .blueNoise])
  func `Scatter has the symmetry it names and its copies stay apart`(
    symmetry: WallpaperSymmetry,
    fillStrategy: PlacementModel.OrganicFillStrategy,
  ) async throws {
    let aspect = symmetry.requiredCellAspectRatio ?? 1.2
    let size = CGSize(width: 320 * aspect, height: 320)
    let symbol = Symbol(
      rotation: .degrees(-180)...(.degrees(180)),
      collider: .shape(.centeredPolygon(points: Self.lopsidedOutline)),
    ) { Color.red.frame(width: 40, height: 40) }
    let pattern = Pattern(
      symbols: [symbol],
      placement: .organic(minimumSpacing: 6, density: 0.4, fillStrategy: fillStrategy),
      symmetry: LayerSymmetry(group: symmetry, columns: 2, rows: 2),
    )
    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(mode: .tile(size: size), seed: .fixed(4))
    let metrics = snapshot.layoutMetrics()
    #expect(metrics.placedCount > 0)
    #expect(metrics.overlappingPairCount == 0)

    let placed = snapshot.renderModel.basePlacements.map { placement in
      ShapePlacementEngine.PlacedSymbolDescriptor(
        symbolId: placement.symbolId,
        position: placement.position,
        rotationRadians: placement.rotationRadians,
        scale: placement.scale,
        scaleX: placement.scaleX,
        scaleY: placement.scaleY,
        collisionShape: .circle(center: .zero, radius: 1),
      )
    }
    #expect(DetectedGroup(placed, tileSize: size).name == Self.expectedNames[symmetry])
  }

  @Test func `Scatter shrinks large shapes to fit a kaleidoscope on an inexact cell`() async throws {
    let symbol = Symbol(collider: .shape(.circle(center: .zero, radius: 60))) {
      Circle().frame(width: 120, height: 120)
    }
    for (group, columns, rows) in [(WallpaperSymmetry.hexKaleidoscope6, 1, 2), (.kaleidoscope4, 3, 2)] {
      let pattern = Pattern(
        symbols: [symbol],
        placement: .organic(minimumSpacing: 20, density: 0.7),
        symmetry: LayerSymmetry(group: group, columns: columns, rows: rows),
      )
      let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
        mode: .tile(size: CGSize(width: 400, height: 400)),
        seed: .fixed(2),
      )
      let metrics = snapshot.layoutMetrics()
      #expect(metrics.placedCount >= group.operations(in: CGSize(width: 1, height: 1)).count * columns * rows)
      #expect(metrics.overlappingPairCount == 0)
    }
  }

  /// A mix arrives as one symbol with choices. A kaleidoscope has room for few sets, and chance used to leave out the
  /// largest members, which nothing can replace once small ones have taken the space.
  @Test(arguments: 1...12 as ClosedRange<UInt64>)
  func `A kaleidoscope uses every member of a mix`(seed: UInt64) async throws {
    let radii: [CGFloat] = [26, 18, 12, 9, 5]
    let members = radii.map { radius in
      Symbol(id: UUID(), collider: .shape(.circle(center: .zero, radius: radius))) {
        Circle().frame(width: radius * 2, height: radius * 2)
      }
    }
    let pattern = Pattern(
      symbols: [Symbol(choiceStrategy: .weightedRandom, choices: members)],
      placement: .organic(minimumSpacing: 4, density: 0.8, fillStrategy: .dense),
      symmetry: LayerSymmetry(group: .kaleidoscope4, columns: 2, rows: 2),
    )
    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 480, height: 480)),
      seed: .fixed(seed),
    )
    #expect(Set(snapshot.renderModel.basePlacements.map(\.renderSymbolId)) == Set(members.map(\.id)))
    #expect(snapshot.layoutMetrics().overlappingPairCount == 0)
  }

  /// Once large shapes run out of room, small ones get the remaining turns, even when the mix rarely picks them.
  @Test(arguments: 1...6 as ClosedRange<UInt64>)
  func `Rare small shapes fill what large ones leave`(seed: UInt64) async throws {
    let members = [(CGFloat(60), 1.0), (8, 0.01)].map { radius, weight in
      Symbol(id: UUID(), weight: weight, collisionShape: .circle(center: .zero, radius: radius)) {
        Circle().frame(width: radius * 2, height: radius * 2)
      }
    }
    let pattern = Pattern(
      symbols: [Symbol(choiceStrategy: .weightedRandom, choices: members)],
      placement: .organic(minimumSpacing: 8, density: 0.9, fillStrategy: .dense),
      symmetry: LayerSymmetry(group: .kaleidoscope4, columns: 1, rows: 1),
    )
    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 720, height: 720)),
      seed: .fixed(seed),
    )
    #expect(snapshot.renderModel.basePlacements.count { $0.renderSymbolId == members[1].id } > 160)
  }

  /// A square tile can’t hold regular hexagons. Copies still have to cover all of it instead of leaving bare stripes.
  @Test(arguments: [(WallpaperSymmetry.hexKaleidoscope6, 1, 2), (.hex6, 1, 2), (.triad3, 1, 2), (.kaleidoscope4, 3, 2)])
  func `Copies cover a tile whose cells have the wrong proportions`(
    symmetry: WallpaperSymmetry,
    columns: Int,
    rows: Int,
  ) throws {
    let size = CGSize(width: 720, height: 720)
    let orbit = try #require(LayerSymmetryOrbit(
      symmetry: LayerSymmetry(group: symmetry, columns: columns, rows: rows),
      tileSize: size,
    ))
    // Drop evenly spaced points into the region that stands for the others and count where their copies land.
    var counts = Array(repeating: 0, count: 36)
    for row in 0..<180 {
      for column in 0..<180 {
        let point = CGPoint(x: CGFloat(column) * 4 + 1.3, y: CGFloat(row) * 4 + 0.9)
        guard orbit.representsItsCopies(point) else { continue }

        for copy in orbit.copies(of: point) {
          counts[min(5, Int(copy.position.y / 120)) * 6 + min(5, Int(copy.position.x / 120))] += 1
        }
      }
    }
    #expect(Double(counts.min() ?? 0) > 0.93 * 900)
    #expect(Double(counts.max() ?? 0) < 1.07 * 900)
  }

  /// Moves one shape, carries the movement to its copies and looks for the group again.
  @Test(arguments: WallpaperSymmetry.allCases.filter { $0 != .none }, [false, true])
  func `Copies follow a moved shape without breaking the symmetry`(
    symmetry: WallpaperSymmetry,
    isTiling: Bool,
  ) async throws {
    let symbol = Symbol(collider: .shape(.circle(center: .zero, radius: 9))) { Circle().frame(width: 18, height: 18) }
    let cell = symmetry.usesHoneycomb ? CGSize(width: 180 * 3.0.squareRoot(), height: 180) : CGSize(
      width: 180,
      height: 180,
    )
    let size = CGSize(width: cell.width * 2, height: cell.height * 2)
    let pattern = isTiling
      ? Pattern(symbols: [symbol], placement: .lattice(.init(
        geometry: symmetry.usesHoneycomb ? .hexagonal : .square,
        sizing: .count(columns: 2, rows: 2),
        symmetry: symmetry,
      )))
      : Pattern(
        symbols: [symbol],
        placement: .organic(minimumSpacing: 30, density: 0.2),
        symmetry: LayerSymmetry(group: symmetry, columns: 2, rows: 2),
      )
    let snapshot = try await TesseraRenderer(pattern).makeSnapshot(mode: .tile(size: size), seed: .fixed(4))
    let sites = snapshot.originalBasePlacements
    let first = try #require(sites.first?.symmetryCopy)

    var edits: [Int: TesseraSnapshot.PlacementEdit] = [:]
    for (index, site) in sites.enumerated() {
      let copy = try #require(site.symmetryCopy)
      guard copy.set == first.set else { continue }

      let move = first.carry(CGVector(dx: 7.3, dy: -4.1), to: copy)
      edits[index] = .init(
        center: CGPoint(x: site.center.x + move.dx, y: site.center.y + move.dy),
        rotation: .radians(copy.isMirrored(from: first) ? -0.4 : 0.4),
      )
    }
    #expect(edits.count >= symmetry.operations(in: cell).count)

    let placed = snapshot.editingBasePlacements(edits).renderModel.basePlacements.map { placement in
      ShapePlacementEngine.PlacedSymbolDescriptor(
        symbolId: placement.symbolId,
        position: placement.position,
        rotationRadians: placement.rotationRadians,
        scale: placement.scale,
        scaleX: placement.scaleX,
        scaleY: placement.scaleY,
        collisionShape: .circle(center: .zero, radius: 1),
      )
    }
    #expect(DetectedGroup(placed, tileSize: size).name == Self.expectedNames[symmetry])
  }

  /// Copies that report equal surroundings must see the same shapes at the same distances.
  @Test(arguments: [LatticeSymbolOrder.rowMajor, .diagonal, .shuffle])
  func `Copies with equal surroundings have equal neighbors`(order: LatticeSymbolOrder) async throws {
    let symbols = (0..<3).map { index in
      Symbol(collider: .shape(.circle(center: .zero, radius: 5 + CGFloat(index)))) {
        Circle().frame(width: 10, height: 10)
      }
    }
    let pattern = Pattern(symbols: symbols, placement: .lattice(.init(
      sizing: .count(columns: 6, rows: 6),
      symmetry: .kaleidoscope4,
      symbolOrder: order,
      seed: 3,
    )))
    let size = CGSize(width: 600, height: 600)
    let sites = try await TesseraRenderer(pattern).makeSnapshot(mode: .tile(size: size), seed: .fixed(4))
      .originalBasePlacements
    let distances = sites.map { site in
      sites.map { other in
        let x = remainder(other.center.x - site.center.x, size.width)
        let y = remainder(other.center.y - site.center.y, size.height)
        return Int((hypot(x, y) * 10 + other.radius * 100_000).rounded())
      }.sorted()
    }
    var seen: [Int: [Int]] = [:]
    for (index, site) in sites.enumerated() {
      let surroundings = try #require(site.symmetryCopy?.surroundings)
      if let expected = seen[surroundings] {
        #expect(zip(expected, distances[index]).allSatisfy { abs($0 - $1) <= 1 })
      }
      seen[surroundings] = distances[index]
    }
    #expect(order == .shuffle ? seen.count > 24 : seen.count == 24)
  }

  private static let lopsidedOutline = [
    CGPoint(x: -20, y: -8), CGPoint(x: 20, y: -14), CGPoint(x: 6, y: 16), CGPoint(x: -14, y: 10),
  ]

  private static func descriptor(
    rotationDegrees: ClosedRange<Double>,
  ) -> ShapePlacementEngine.PlacementSymbolDescriptor {
    ShapePlacementEngine.PlacementSymbolDescriptor(
      id: UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 9)),
      weight: 1,
      allowedRotationRangeDegrees: rotationDegrees,
      resolvedScaleRange: 1...1,
      collisionShape: .centeredPolygon(points: lopsidedOutline),
    )
  }
}

/// Finds a pattern's wallpaper group from its placements alone, assuming a motif without symmetry of its own.
private struct DetectedGroup {
  let name: String

  /// A placement, or an isometry `point -> matrix * point + shift`.
  private struct Isometry {
    var a, b, c, d: Double
    var x, y: Double

    var isMirrored: Bool { a * d - b * c < 0 }

    func apply(_ px: Double, _ py: Double) -> (x: Double, y: Double) {
      (a * px + b * py + x, c * px + d * py + y)
    }

    func after(_ other: Self) -> Self {
      let shift = apply(other.x, other.y)
      return Self(
        a: a * other.a + b * other.c, b: a * other.b + b * other.d,
        c: c * other.a + d * other.c, d: c * other.b + d * other.d,
        x: shift.x, y: shift.y,
      )
    }

    var inverse: Self {
      // The matrix is orthogonal, so its transpose is its inverse.
      Self(a: a, b: c, c: b, d: d, x: -(a * x + c * y), y: -(b * x + d * y))
    }

    func sameMatrix(_ other: Self) -> Bool {
      abs(a - other.a) + abs(b - other.b) + abs(c - other.c) + abs(d - other.d) < 0.001
    }
  }

  init(_ placements: [ShapePlacementEngine.PlacedSymbolDescriptor], tileSize: CGSize) {
    let width = Double(tileSize.width), height = Double(tileSize.height)
    let motifs = placements.map { placement in
      let cosine = cos(placement.rotationRadians), sine = sin(placement.rotationRadians)
      let flipX = Double(placement.scaleX), flipY = Double(placement.scaleY)
      return Isometry(
        a: cosine * flipX, b: -sine * flipY, c: sine * flipX, d: cosine * flipY,
        x: Double(placement.position.x), y: Double(placement.position.y),
      )
    }
    func isWhole(_ value: Double, _ period: Double) -> Bool {
      abs(value - (value / period).rounded() * period) < 0.02
    }
    func isTilePeriod(_ x: Double, _ y: Double) -> Bool { isWhole(x, width) && isWhole(y, height) }

    // A symmetry has to carry every motif, including those in neighboring tiles, onto another motif.
    let symmetries = motifs.map { $0.after(motifs[0].inverse) }.filter { symmetry in
      motifs.allSatisfy { motif in
        [(0.0, 0.0), (width, 0.0), (0.0, height)].allSatisfy { shift in
          var moved = motif
          moved.x += shift.0
          moved.y += shift.1
          let image = symmetry.after(moved)
          return motifs.contains { $0.sameMatrix(image) && isTilePeriod($0.x - image.x, $0.y - image.y) }
        }
      }
    }
    // Every symmetry again in the neighboring tiles, so centers and axes there count too.
    let all = symmetries.flatMap { symmetry in
      (-1...1).flatMap { column in
        (-1...1).map { row in
          var copy = symmetry
          copy.x += Double(column) * width
          copy.y += Double(row) * height
          return copy
        }
      }
    }
    let isIdentity = { (symmetry: Isometry) in symmetry.sameMatrix(Isometry(a: 1, b: 0, c: 0, d: 1, x: 0, y: 0)) }
    let translations = all.filter(isIdentity)
    func isTranslation(_ x: Double, _ y: Double) -> Bool {
      translations.contains { isTilePeriod($0.x - x, $0.y - y) }
    }

    let turns = all.filter { !$0.isMirrored && !isIdentity($0) }
    func order(_ turn: Isometry) -> Int { Int((2 * .pi / abs(atan2(turn.c, turn.a))).rounded()) }
    let highestOrder = turns.map(order).max() ?? 1

    // Split each reflection's shift into the part along its axis (the glide) and the rest.
    let reflections = all.filter(\.isMirrored).map { reflection in
      let angle = atan2(reflection.c, reflection.a) / 2
      let along = reflection.x * cos(angle) + reflection.y * sin(angle)
      let across = -reflection.x * sin(angle) + reflection.y * cos(angle)
      return (angle: angle, glide: along, offset: across / 2)
    }
    let mirrors = reflections.filter { abs($0.glide) < 0.02 }
    let mirrorAngles = Set(mirrors.map { mirror in
      let degrees = (mirror.angle * 180 / .pi).rounded()
      return Int(degrees < 0 ? degrees + 180 : degrees) % 180
    })
    // Centered when a period's part along a mirror isn't a period of its own.
    let isCentered = mirrors.first.map { mirror in
      translations.contains { period in
        let along = period.x * cos(mirror.angle) + period.y * sin(mirror.angle)
        return !isTranslation(along * cos(mirror.angle), along * sin(mirror.angle))
      }
    } ?? false
    let centersSitOnMirrors = turns.filter { order($0) == highestOrder }.allSatisfy { turn in
      let determinant = (1 - turn.a) * (1 - turn.d) - turn.b * turn.c
      let x = ((1 - turn.d) * turn.x + turn.b * turn.y) / determinant
      let y = (turn.c * turn.x + (1 - turn.a) * turn.y) / determinant
      // Centers near the edge of the searched area can miss their mirrors.
      guard (0...width).contains(x), (0...height).contains(y) else { return true }

      return mirrors.contains { abs(-x * sin($0.angle) + y * cos($0.angle) - $0.offset) < 0.02 }
    }

    name = switch (highestOrder, reflections.isEmpty, mirrors.isEmpty) {
    case (1, true, _): "p1"
    case (1, _, true): "pg"
    case (1, _, _): isCentered ? "cm" : "pm"
    case (2, true, _): "p2"
    case (2, _, true): "pgg"
    case (2, _, _): mirrorAngles.count == 1 ? "pmg" : isCentered ? "cmm" : "pmm"
    case (3, true, _): "p3"
    case (3, _, _): centersSitOnMirrors ? "p3m1" : "p31m"
    case (4, true, _): "p4"
    case (4, _, _): centersSitOnMirrors ? "p4m" : "p4g"
    case (6, true, _): "p6"
    case (6, _, _): "p6m"
    default: "unknown"
    }
  }
}
