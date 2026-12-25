// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
@testable import Tessera
@testable import TesseraCore
import Testing

@Suite("Tessera 6.0 Core Capabilities")
struct Tessera6Tests {
  private func makeVectorCircle(color: VectorGraphic.RGBA = .init(red: 0.9, green: 0.4, blue: 0.2),
                                radius: CGFloat = 14) -> Symbol {
    let rect = CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)
    let graphic = VectorGraphic(
      size: CGSize(width: radius * 2, height: radius * 2),
      elements: [
        .shape(
          path: .ellipse(in: rect),
          fill: .solid(color, role: .primary),
          stroke: .init(paint: .solid(.init(red: 0.1, green: 0.2, blue: 0.3), role: .secondary), lineWidth: 1.5),
        ),
      ],
      anchors: [
        SymbolAnchor(role: "opening", position: .zero, maxRadius: radius * 0.4),
      ],
    )
    return Symbol.vector(graphic: graphic)
  }

  @Test
  func `Phase 1: Unified organic opacity, curl flow, colorProgress & layer blend modes`() async throws {
    let sym = makeVectorCircle()
    let pattern = Pattern(
      symbols: [sym],
      placement: .organic(
        minimumSpacing: 6,
        density: 0.55,
        steering: .init(
          scaleMultiplier: .curlNoise(values: 0.7...1.3, frequency: 1.5, seed: 7),
          opacityMultiplier: .wave(values: 0.2...1.0, frequencyX: 1, frequencyY: 0),
          colorProgress: .linear(values: 0...1, from: .leading, to: .trailing),
          alignToFlow: FlowAlignment(strength: 0.8),
        ),
      ),
      blendMode: .multiply,
    )
    let renderer = TesseraRenderer(pattern)
    let snap = try await renderer.makeSnapshot(mode: .tile(size: CGSize(width: 240, height: 240)), seed: .fixed(42))
    #expect(!snap.renderModel.basePlacements.isEmpty)
    #expect(snap.renderModel.baseBlendMode == .multiply)
    let opacities = snap.renderModel.basePlacements.map(\.opacity)
    #expect(opacities.contains { $0 < 0.95 })
    #expect(snap.renderModel.basePlacements.allSatisfy { $0.hasColorField })
  }

  @Test
  @MainActor
  func `Phase 2: Composable BoundarySDF, Garland & Flow Make Room + Composition PDF`() async throws {
    let sym = makeVectorCircle(radius: 10)
    let pattern = Pattern(symbols: [sym], placement: .grid(columns: 8, rows: 8, seed: 7))
    let renderer = TesseraRenderer(pattern)
    let snap = try await renderer.makeSnapshot(mode: .tile(size: CGSize(width: 256, height: 256)), seed: .fixed(7))

    let sdf = BoundarySDF.smoothUnion([
      .circle(center: CGPoint(x: 160, y: 180), radius: 52),
      .star(center: CGPoint(x: 220, y: 200), points: 5, outerRadius: 56, innerRadius: 24),
    ], smoothness: 24)
    #expect(sdf.distance(at: CGPoint(x: 160, y: 180)) < 0)
    #expect(sdf.distance(at: CGPoint(x: 10, y: 10)) > 0)

    let flowEffect = TesseraComposition.Effect.makeRoom(
      around: sdf,
      reach: 60,
      amount: 1.1,
      behavior: .garland(rimAttraction: 0.75, alignTangent: true),
    )
    var comp = try TesseraComposition(
      snapshot: snap,
      size: CGSize(width: 360, height: 360),
      scale: 1,
      effect: flowEffect,
      includePatternLayers: true,
    )
    comp.boundary = sdf.asTesseraBoundary()

    let outDir = FileManager.default.temporaryDirectory
    let pdfURL = try renderer.exportPDF(
      composition: comp,
      options: .init(directory: outDir, fileName: "tessera6-sdf-comp-\(UUID().uuidString)"),
    )
    defer { try? FileManager.default.removeItem(at: pdfURL) }
    let data = try Data(contentsOf: pdfURL)
    #expect(data.count > 100)
  }

  @Test
  func `Phase 3: Multi-layer edits, ElasticLayoutSolver & EDT openings`() async throws {
    let baseSym = makeVectorCircle(radius: 16)
    let accentSym = makeVectorCircle(color: .init(red: 0.2, green: 0.8, blue: 0.7), radius: 6)
    let layer2ID = UUID()
    let pattern = Pattern(
      symbols: [baseSym],
      placement: .grid(columns: 4, rows: 4, seed: 11),
      additionalLayers: [
        PatternLayer(
          id: layer2ID,
          symbols: [accentSym],
          placement: .grid(columns: 3, rows: 3, seed: 12),
          interaction: .avoidPreviousLayers,
        ),
      ],
    )
    let snap = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 240, height: 240)),
      seed: .fixed(11),
    )

    let openings = snap.largestOpenings(count: 4, minimumRadius: 2)
    #expect(!openings.isEmpty)
    #expect(openings[0].radius >= 2)

    let solver = ElasticLayoutSolver(snapshot: snap, layerID: nil)
    let solved = solver.solveDrag(activeIndex: 0, proposedCenter: CGPoint(x: 55, y: 55))
    #expect(solved[0] != nil)

    let layer2Count = snap.originalPlacements(inLayer: layer2ID).count
    if layer2Count > 0 {
      let edited = snap.editingPlacements([0: .init(center: CGPoint(x: 120, y: 120))], inLayer: layer2ID)
      #expect(edited.originalPlacements(inLayer: layer2ID)[0].displayedCenter == CGPoint(x: 120, y: 120))
    }
  }

  @Test
  func `Phase 4: Fundamental-domain symmetry, Archimedean/Voronoi/BSP tilings & Path curves`() async throws {
    let sym = makeVectorCircle(radius: 10)

    // True layer-level p6m symmetry over organic scatter
    let symPattern = Pattern(
      symbols: [sym],
      placement: .organic(minimumSpacing: 8, density: 0.25, maximumCount: 6),
      symmetry: LayerSymmetry(group: .hexKaleidoscope6, columns: 2, rows: 2),
    )
    let symSnap = try await TesseraRenderer(symPattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 256, height: 256)),
      seed: .fixed(9),
    )
    #expect(symSnap.renderModel.basePlacements.count >= 24)

    // Voronoi cells + lattice placement
    let voronoiCells = LatticeGeometry.voronoiCells(
      in: CGSize(width: 256, height: 256),
      cellCount: 14,
      relaxationIterations: 3,
      seed: 5,
    )
    #expect(voronoiCells.count == 14)
    #expect(voronoiCells.allSatisfy { $0.vertices.count >= 3 && $0.inscribedRadius > 0 })

    for geo in [
      LatticeGeometry.cairoPentagonal,
      .kagome,
      .truncatedSquare,
      .snubSquare,
      .voronoi(cellCount: 10),
      .bsp(),
    ] {
      let p = Pattern(symbols: [sym], placement: .lattice(geo, columns: 3, rows: 3, seed: 3))
      let s = try await TesseraRenderer(p).makeSnapshot(
        mode: .tile(size: CGSize(width: 240, height: 240)),
        seed: .fixed(3),
      )
      #expect(!s.renderModel.basePlacements.isEmpty)
    }

    // Spline / Ogee Path placement
    let pathPattern = Pattern(
      symbols: [sym],
      placement: .path(.init(curve: .ogee(columns: 2), samplesPerCurve: 10, alternatingSides: true, seed: 5)),
    )
    let pathSnap = try await TesseraRenderer(pathPattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 240, height: 240)),
      seed: .fixed(5),
    )
    #expect(pathSnap.renderModel.basePlacements.count == 40)
  }

  @Test @MainActor
  func `Phase 5: Vector Scene IR, <defs>/<use> SVG, instant recolor & Ink-Plate PDF`() async throws {
    let sym = makeVectorCircle(radius: 12)
    let pattern = Pattern(symbols: [sym], placement: .grid(columns: 4, rows: 4, seed: 1))
    let snap = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 200, height: 200)),
      seed: .fixed(1),
    )

    let svg = TesseraVectorExporter.exportSVG(
      snapshot: snap,
      options: .init(backgroundColor: .init(red: 0.96, green: 0.94, blue: 0.90), emitCSSVariables: true),
    )
    #expect(svg != nil)
    #expect(svg?.contains("<defs>") == true)
    #expect(svg?.contains("<use href=\"#sym-1\"") == true)
    #expect(svg?.contains("--tessera-ink-1") == true)

    let recolored = snap.recoloring(palette: [.primary: .init(red: 0.1, green: 0.5, blue: 0.9)])
    let recoloredSVG = TesseraVectorExporter.exportSVG(snapshot: recolored)
    #expect(recoloredSVG?.contains("#1a80e6") == true)

    let platesURL = FileManager.default.temporaryDirectory
      .appendingPathComponent("tessera6-plates-\(UUID().uuidString).pdf")
    defer { try? FileManager.default.removeItem(at: platesURL) }
    _ = try TesseraVectorExporter.exportInkPlatesPDF(snapshot: snap, to: platesURL)
    let pdfData = try Data(contentsOf: platesURL)
    #expect(pdfData.count > 200)
  }

  @Test
  func `Phase 6: AttachToAnchors, ClipToPreviousLayer & Toroidal WFC`() async throws {
    let host = makeVectorCircle(radius: 22)
    let jewel = makeVectorCircle(color: .init(red: 0.98, green: 0.85, blue: 0.25), radius: 5)
    let stripe = makeVectorCircle(color: .init(red: 0.15, green: 0.35, blue: 0.85), radius: 4)

    let pattern = Pattern(
      symbols: [host],
      placement: .grid(columns: 3, rows: 3, seed: 2),
      additionalLayers: [
        PatternLayer(symbols: [jewel], placement: .organic(), interaction: .attachToAnchors(role: "opening")),
        PatternLayer(
          symbols: [stripe],
          placement: .grid(columns: 10, rows: 10, seed: 3),
          interaction: .clipToPreviousLayer(),
        ),
      ],
    )
    let snap = try await TesseraRenderer(pattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 240, height: 240)),
      seed: .fixed(2),
    )
    #expect(snap.renderModel.additionalLayers.count == 2)
    #expect(snap.renderModel.additionalLayers[0].placements.count == 9)
    #expect(snap.renderModel.additionalLayers[1].clipMaskPath != nil)

    // Toroidal WFC edge-socket consistency across all wrap borders
    let straight = makeVectorCircle(radius: 12)
    let corner = makeVectorCircle(color: .init(red: 0.3, green: 0.7, blue: 0.9), radius: 12)
    let blank = makeVectorCircle(color: .init(red: 0.2, green: 0.2, blue: 0.2), radius: 4)
    let wfcPattern = Pattern(
      symbols: [straight, corner, blank],
      placement: .connectedTiles(.init(
        columns: 6,
        rows: 6,
        rules: [
          .init(symbolID: straight.id, north: 1, east: 0, south: 1, west: 0, allowRotations: true, weight: 2),
          .init(symbolID: corner.id, north: 1, east: 1, south: 0, west: 0, allowRotations: true, weight: 3),
          .init(symbolID: blank.id, north: 0, east: 0, south: 0, west: 0, allowRotations: false, weight: 1),
        ],
        seed: 77,
      )),
    )
    let wfcSnap = try await TesseraRenderer(wfcPattern).makeSnapshot(
      mode: .tile(size: CGSize(width: 240, height: 240)),
      seed: .fixed(77),
    )
    #expect(wfcSnap.renderModel.basePlacements.count == 36)
  }

  @Test @MainActor
  func `Phase 7 & 8: Kinetic loop closure, SnapshotTransition, Lottie/SVG & SwiftUI Code Export`() async throws {
    let sym = makeVectorCircle(radius: 10)
    let p1 = Pattern(symbols: [sym], placement: .grid(columns: 4, rows: 4, seed: 1))
    let p2 = Pattern(symbols: [sym], placement: .grid(columns: 5, rows: 5, seed: 2))
    let s1 = try await TesseraRenderer(p1).makeSnapshot(
      mode: .tile(size: CGSize(width: 200, height: 200)),
      seed: .fixed(1),
    )
    let s2 = try await TesseraRenderer(p2).makeSnapshot(
      mode: .tile(size: CGSize(width: 200, height: 200)),
      seed: .fixed(2),
    )

    // Exact phase-locked loop closure (t=0 == t=1)
    let motion: PatternMotion = .composite([
      .breathe(amplitude: 0.2),
      .sway(angleDegrees: 15),
      .kaleidoscopeTurn(turns: 1),
    ])
    let f0 = s1.at(time: 0.0, motion: motion)
    let f1 = s1.at(time: 1.0, motion: motion)
    #expect(f0.renderModel.basePlacements.count == f1.renderModel.basePlacements.count)
    for (a, b) in zip(f0.renderModel.basePlacements, f1.renderModel.basePlacements) {
      #expect(abs(a.scale - b.scale) < 1e-4)
      #expect(abs(a.rotationRadians - b.rotationRadians) < 1e-4)
    }

    // Generalized transition across unequal counts (16 -> 25 motifs!)
    let transition = TesseraSnapshotTransition(from: s1, to: s2)
    let mid = transition.snapshot(at: 0.5)
    #expect(mid.renderModel.basePlacements.count == 25)

    // Animated SVG + Lottie JSON
    let animSVG = TesseraKineticExporter.exportAnimatedSVG(snapshot: s1, motion: .breathe())
    #expect(animSVG?.contains("@keyframes") == true)
    let lottie = try TesseraKineticExporter.exportLottieJSON(snapshot: s1, motion: .sway())
    #expect(lottie.count > 200)

    // SwiftUI Code Generator
    let swiftCode = TesseraSwiftUICodeExporter.generateCode(
      pattern: p1,
      mode: .tiled(tileSize: CGSize(width: 200, height: 200)),
      seed: 42,
      options: .init(viewName: "MyWallpaper", includeBackgroundHex: "#14161f"),
    )
    #expect(swiftCode.contains("import Tessera"))
    #expect(swiftCode.contains("struct MyWallpaper: View"))
  }
}
