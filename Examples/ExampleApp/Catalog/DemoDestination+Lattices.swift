// By Dennis Müller

import SwiftUI
import Tessera

extension DemoDestination {
  func wallpaperSymmetryExplorerView() -> some View {
    DemoExampleScreen(title: "Wallpaper Symmetries", ignoresSafeArea: false) {
      WallpaperSymmetryExplorerView()
    }
  }

  func latticeGeometriesView() -> some View {
    DemoExampleScreen(title: "Lattice Geometries", ignoresSafeArea: false) {
      LatticeGeometriesDemoView()
    }
  }

  func multiScaleTruchetView() -> some View {
    DemoExampleScreen(title: "Multi-Scale Truchet", ignoresSafeArea: false) {
      MultiScaleTruchetDemoView()
    }
  }

  func matrixWeavingView() -> some View {
    DemoExampleScreen(title: "Matrix & Mirror Weaves", ignoresSafeArea: false) {
      MatrixWeavingDemoView()
    }
  }

  func multiLayerPatternView() -> some View {
    DemoExampleScreen(title: "Multi-Layer Patterns", ignoresSafeArea: false) {
      MultiLayerPatternDemoView()
    }
  }

  func blueNoiseOrganicView() -> some View {
    DemoExampleScreen(title: "Blue-Noise Organic", ignoresSafeArea: false) {
      BlueNoiseOrganicDemoView()
    }
  }

  func seamlessWaveFieldView() -> some View {
    DemoExampleScreen(title: "Seamless Wave Field") {
      Tessera(LatticeDemoPatterns.seamlessWaveOpArt)
        .mode(.tiled(tileSize: CGSize(width: 260, height: 260)))
        .seed(.fixed(501))
        .background(DemoPalette.canvasBackground)
    }
  }

  func seamlessNoiseFlowView() -> some View {
    DemoExampleScreen(title: "Seamless Noise Flow") {
      Tessera(LatticeDemoPatterns.seamlessNoiseFlowField)
        .mode(.tiled(tileSize: CGSize(width: 280, height: 280)))
        .seed(.fixed(601))
        .background(DemoPalette.canvasBackground)
    }
  }
}

// MARK: - Interactive Demo Views

private struct WallpaperSymmetryExplorerView: View {
  private enum MotifChoice: String, CaseIterable, Identifiable {
    case quarterArc = "Quarter Arc"
    case cornerLeaf = "Corner Leaf"
    case wedge = "Wedge"

    var id: String {
      rawValue
    }

    var symbol: Symbol {
      switch self {
      case .quarterArc: LatticeDemoSymbols.quarterArc
      case .cornerLeaf: LatticeDemoSymbols.cornerLeaf
      case .wedge: LatticeDemoSymbols.geometricWedge
      }
    }
  }

  @State private var selectedSymmetry: WallpaperSymmetry = .kaleidoscope4
  @State private var selectedMotif: MotifChoice = .quarterArc
  @State private var spread: Double = 0.24

  var body: some View {
    VStack(spacing: 0) {
      Tessera(
        LatticeDemoPatterns.wallpaperSymmetry(
          selectedSymmetry,
          symbol: selectedMotif.symbol,
          spread: spread,
        ),
      )
      .mode(.tiled(tileSize: CGSize(width: 260, height: 260)))
      .seed(.fixed(42))
      .background(DemoPalette.canvasBackground)

      VStack(spacing: 12) {
        HStack {
          Text("Symmetry")
            .font(.subheadline.weight(.medium))
          Spacer()
          Picker("Symmetry", selection: $selectedSymmetry) {
            ForEach(WallpaperSymmetry.allCases, id: \.self) { group in
              Text(group.displayTitle).tag(group)
            }
          }
          .pickerStyle(.menu)
        }

        Picker("Motif", selection: $selectedMotif) {
          ForEach(MotifChoice.allCases) { motif in
            Text(motif.rawValue).tag(motif)
          }
        }
        .pickerStyle(.segmented)

        HStack(spacing: 12) {
          Text("Spread")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
          Slider(value: $spread, in: 0.08...0.42)
          Text(spread, format: .number.precision(.fractionLength(2)))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 36, alignment: .trailing)
        }
      }
      .padding(16)
      .background(.ultraThinMaterial)
    }
    .background(DemoPalette.canvasBackground.ignoresSafeArea())
  }
}

private struct LatticeGeometriesDemoView: View {
  private enum GeometryPreset: String, CaseIterable, Identifiable {
    case hexagonal = "Hexagonal"
    case triangular = "Triangular"
    case diamond = "Diamond"
    case brickHalf = "Brick 1/2"
    case brickThird = "Brick 1/3"
    case halfDrop = "Half-Drop"
    case herringbone = "Herringbone"
    case basketweave = "Basketweave"

    var id: String {
      rawValue
    }

    var geometry: LatticeGeometry {
      switch self {
      case .hexagonal: .hexagonal
      case .triangular: .triangular
      case .diamond: .diamond
      case .brickHalf: .brick(shift: 0.5)
      case .brickThird: .brick(shift: 1.0 / 3.0)
      case .halfDrop: .halfDrop(shift: 0.5)
      case .herringbone: .herringbone
      case .basketweave: .basketweave
      }
    }

    var symbol: Symbol {
      switch self {
      case .hexagonal: LatticeDemoSymbols.hexMedallion
      case .triangular: LatticeDemoSymbols.isometricTriangle
      case .diamond, .halfDrop: LatticeDemoSymbols.diamondMotif
      case .brickHalf, .brickThird, .herringbone, .basketweave: LatticeDemoSymbols.herringbonePlank
      }
    }
  }

  @State private var selectedPreset: GeometryPreset = .hexagonal

  var body: some View {
    VStack(spacing: 0) {
      Tessera(LatticeDemoPatterns.latticeGeometry(selectedPreset.geometry, symbol: selectedPreset.symbol))
        .mode(.tiled(tileSize: CGSize(width: 280, height: 280)))
        .seed(.fixed(77))
        .background(DemoPalette.canvasBackground)

      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 8) {
          ForEach(GeometryPreset.allCases) { preset in
            Button(preset.rawValue) {
              selectedPreset = preset
            }
            .buttonStyle(.bordered)
            .tint(selectedPreset == preset ? DemoPalette.teal : .secondary)
          }
        }
        .padding(14)
      }
      .background(.ultraThinMaterial)
    }
    .background(DemoPalette.canvasBackground.ignoresSafeArea())
  }
}

private struct MultiScaleTruchetDemoView: View {
  @State private var probability: Double = 0.42
  @State private var maxDepth = 2
  @State private var seed: UInt64 = 108

  var body: some View {
    VStack(spacing: 0) {
      Tessera(LatticeDemoPatterns.multiScaleTruchet(probability: probability, maxDepth: maxDepth, seed: seed))
        .mode(.tiled(tileSize: CGSize(width: 256, height: 256)))
        .seed(.fixed(seed))
        .background(DemoPalette.canvasBackground)

      VStack(spacing: 12) {
        HStack(spacing: 12) {
          Text("Split")
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
          Slider(value: $probability, in: 0...0.8)
          Text(probability, format: .percent.precision(.fractionLength(0)))
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .frame(width: 40, alignment: .trailing)
        }

        HStack {
          Stepper("Max Depth: \(maxDepth)", value: $maxDepth, in: 1...3)
            .font(.subheadline)
          Spacer()
          Button("Reseed") {
            seed &+= 1
          }
          .buttonStyle(.borderedProminent)
          .tint(DemoPalette.teal)
        }
      }
      .padding(16)
      .background(.ultraThinMaterial)
    }
    .background(DemoPalette.canvasBackground.ignoresSafeArea())
  }
}

private struct MatrixWeavingDemoView: View {
  private enum WeavePreset: String, CaseIterable, Identifiable {
    case chevron = "Chevron"
    case twill = "Twill"
    case houndstooth = "Houndstooth"

    var id: String {
      rawValue
    }

    var pattern: Pattern {
      switch self {
      case .chevron: LatticeDemoPatterns.chevronWeave
      case .twill: LatticeDemoPatterns.twillMatrix
      case .houndstooth: LatticeDemoPatterns.houndstoothMatrix
      }
    }
  }

  @State private var selectedPreset: WeavePreset = .chevron

  var body: some View {
    VStack(spacing: 0) {
      Tessera(selectedPreset.pattern)
        .mode(.tiled(tileSize: CGSize(width: 256, height: 256)))
        .seed(.fixed(12))
        .background(DemoPalette.canvasBackground)

      Picker("Weave", selection: $selectedPreset) {
        ForEach(WeavePreset.allCases) { preset in
          Text(preset.rawValue).tag(preset)
        }
      }
      .pickerStyle(.segmented)
      .padding(16)
      .background(.ultraThinMaterial)
    }
    .background(DemoPalette.canvasBackground.ignoresSafeArea())
  }
}

private struct MultiLayerPatternDemoView: View {
  private enum LayerPreset: String, CaseIterable, Identifiable {
    case heroAndFiller = "Hero + Filler (Avoid)"
    case argylePlaid = "Argyle Plaid (Independent)"

    var id: String {
      rawValue
    }

    var pattern: Pattern {
      switch self {
      case .heroAndFiller: LatticeDemoPatterns.multiLayerHeroAndFiller
      case .argylePlaid: LatticeDemoPatterns.multiLayerArgylePlaid
      }
    }
  }

  @State private var selectedPreset: LayerPreset = .heroAndFiller

  var body: some View {
    VStack(spacing: 0) {
      Tessera(selectedPreset.pattern)
        .mode(.tiled(tileSize: CGSize(width: 280, height: 280)))
        .seed(.fixed(900))
        .background(DemoPalette.canvasBackground)

      Picker("Layers", selection: $selectedPreset) {
        ForEach(LayerPreset.allCases) { preset in
          Text(preset.rawValue).tag(preset)
        }
      }
      .pickerStyle(.segmented)
      .padding(16)
      .background(.ultraThinMaterial)
    }
    .background(DemoPalette.canvasBackground.ignoresSafeArea())
  }
}

private struct BlueNoiseOrganicDemoView: View {
  @State private var relaxationIterations = 3

  var body: some View {
    VStack(spacing: 0) {
      Tessera(
        Pattern(
          symbols: DemoSymbols.denseOrnamental,
          placement: .organic(
            TesseraPlacement.Organic(
              seed: 404,
              minimumSpacing: 5,
              density: 0.9,
              baseScaleRange: 0.85...1.08,
              maximumSymbolCount: 280,
              fillStrategy: .blueNoise,
              relaxationIterations: relaxationIterations,
            ),
          ),
        ),
      )
      .mode(.tiled(tileSize: CGSize(width: 280, height: 280)))
      .seed(.fixed(404))
      .background(DemoPalette.canvasBackground)

      Stepper("Relaxation Passes: \(relaxationIterations)", value: $relaxationIterations, in: 0...6)
        .font(.subheadline)
        .padding(16)
        .background(.ultraThinMaterial)
    }
    .background(DemoPalette.canvasBackground.ignoresSafeArea())
  }
}

private extension WallpaperSymmetry {
  var displayTitle: String {
    switch self {
    case .none: "None (p1)"
    case .halfTurn: "Half Turn (p2)"
    case .mirrorX: "Mirror X (pm)"
    case .mirrorY: "Mirror Y (pm)"
    case .glideX: "Glide X (pg)"
    case .glideY: "Glide Y (pg)"
    case .centeredMirror: "Centered Mirror (cm)"
    case .mirrorXY: "4-Way Mirror (pmm)"
    case .mirrorGlide: "Mirror Glide (pmg)"
    case .doubleGlide: "Double Glide (pgg)"
    case .centeredMirrorXY: "Trellis Mirror (cmm)"
    case .pinwheel4: "Pinwheel 4 (p4)"
    case .kaleidoscope4: "Kaleidoscope 4 (p4m)"
    case .pinwheelMirror4: "Pinwheel Mirror (p4g)"
    case .triad3: "Triad 3 (p3)"
    case .triadMirror3: "Triad Mirror (p3m1)"
    case .triadGlide3: "Triad Glide (p31m)"
    case .hex6: "Hex Rosette (p6)"
    case .hexKaleidoscope6: "Hex Kaleidoscope (p6m)"
    }
  }
}
