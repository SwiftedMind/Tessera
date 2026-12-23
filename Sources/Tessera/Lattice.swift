// By Dennis Müller

import CoreGraphics
import SwiftUI

/// Generalized 2D lattice geometry for structured, seamlessly repeating geometric patterns.
public enum LatticeGeometry: Hashable, Sendable {
  /// Standard orthogonal square/rectangular lattice.
  case square
  /// Horizontal running-bond / brick lattice where each row shifts by `shift` cell widths.
  ///
  /// For seamless tiling, rational shifts like `0.5` (half brick), `1.0 / 3.0`, or `0.25` work cleanly.
  case brick(shift: Double = 0.5)
  /// Vertical half-drop lattice where each column shifts vertically by `shift` cell heights.
  case halfDrop(shift: Double = 0.5)
  /// Centered rhombic / diamond lattice (places sites at both cell centers and cell corners).
  case diamond
  /// Hexagonal honeycomb lattice (two-site centered rectangular basis for exact seamless tiling).
  case hexagonal
  /// Isometric triangular lattice with alternating upright (`0°`) and inverted (`180°`) sites.
  case triangular
  /// Interlocking herringbone lattice pairing horizontal (`0°`) and vertical (`90°`) stepped elements.
  case herringbone
  /// Woven basketweave lattice alternating horizontal and vertical pairs in a 2x2 repeating block.
  case basketweave
  /// Repeated groups or continuous paths. Amount controls spread or displacement in 0...1.
  case rhythm(LatticeRhythm, amount: Double = 0.5)
  /// Cairo pentagonal interlocking dual tiling (4 pentagons per cell with orthogonal orientations).
  case cairoPentagonal
  /// Archimedean trihexagonal Kagome tiling (3.6.3.6 — hexagons interleaved with upright/inverted triangles).
  case kagome
  /// Archimedean truncated-square tiling (4.8.8 — large octagons paired with rotated accent squares).
  case truncatedSquare
  /// Archimedean snub-square tiling (3.3.4.3.4 — tilted squares surrounded by equilateral triangles).
  case snubSquare
  /// Toroidal centroidal Voronoi tessellation with Lloyd relaxation (seamless across all 4 tile edges).
  case voronoi(cellCount: Int = 12, relaxationIterations: Int = 3, seed: UInt64 = 0)
  /// Seamless irregular Mondrian / Tatami binary-space-partitioned rectangles.
  case bsp(minCellFraction: Double = 0.16, splitProbability: Double = 0.72, seed: UInt64 = 0)
  /// Custom 2D Bravais lattice defined by two basis vectors in cell-size units.
  ///
  /// For example, `(dx: 1, dy: 0)` and `(dx: 0.5, dy: 1)` reproduces a half-shifted brick lattice.
  case custom(basisU: CGVector, basisV: CGVector)

  /// Number of placement sites generated inside each base lattice cell.
  public var sitesPerCell: Int {
    switch self {
    case let .rhythm(rhythm, _): rhythm.sitesPerCell
    case .square, .brick, .halfDrop, .custom:
      1
    case .diamond, .hexagonal, .triangular, .herringbone, .basketweave, .truncatedSquare:
      2
    case .kagome:
      3
    case .cairoPentagonal:
      4
    case .snubSquare:
      6
    case let .voronoi(cellCount, _, _):
      max(1, cellCount)
    case .bsp:
      8
    }
  }

  /// Ideal cell width-to-height aspect ratio for this lattice geometry.
  ///
  /// For `.hexagonal`, a `√3 : 1` cell places sites on an exact regular honeycomb grid.
  public var naturalCellAspectRatio: Double {
    switch self {
    case .hexagonal, .kagome:
      3.0.squareRoot()
    case let .rhythm(rhythm, _): rhythm.naturalCellAspectRatio
    case .square, .brick, .halfDrop, .diamond, .triangular, .herringbone, .basketweave,
         .cairoPentagonal, .truncatedSquare, .snubSquare, .voronoi, .bsp, .custom:
      1
    }
  }
}

/// All 17 crystallographic wallpaper symmetry groups, expressed with intuitive design names
/// and crystallographic aliases (`p1` through `p6m`).
///
/// Applying a symmetry group replicates a single symbol inside each lattice unit cell using
/// mathematically valid translations, rotations, and reflections so every group tiles seamlessly.
public enum WallpaperSymmetry: String, CaseIterable, Hashable, Sendable {
  /// Pure translation (`p1`). Places one copy per cell.
  case none
  /// 180° half-turn rotational pair (`p2`).
  case halfTurn
  /// Horizontal mirror pair (`pm`).
  case mirrorX
  /// Vertical mirror pair (`pm` vertical axis).
  case mirrorY
  /// Horizontal glide reflection (`pg`).
  case glideX
  /// Vertical glide reflection (`pg` vertical axis).
  case glideY
  /// Centered staggered mirror (`cm` — chevron/scallop rhythm).
  case centeredMirror
  /// 4-way rectangular mirror (`pmm` — ogees, quatrefoils, medallions).
  case mirrorXY
  /// Mirror combined with perpendicular glide (`pmg`).
  case mirrorGlide
  /// Double orthogonal glide reflections (`pgg` — interlocking woven chains).
  case doubleGlide
  /// Diamond-staggered 4-way mirror (`cmm` — Moroccan trellis & quilts).
  case centeredMirrorXY
  /// 4-fold 90° rotational pinwheel (`p4`).
  case pinwheel4
  /// 8-fold square kaleidoscope: 4 rotations × mirror (`p4m`).
  case kaleidoscope4
  /// 4-fold rotational symmetry with diagonal mirrors (`p4g`).
  case pinwheelMirror4
  /// 3-fold 120° rotational triad (`p3`).
  case triad3
  /// 6-fold triangular kaleidoscope, mirrors through centers (`p3m1`).
  case triadMirror3
  /// 6-fold triangular kaleidoscope, mirrors between centers (`p31m`).
  case triadGlide3
  /// 6-fold 60° rotational rosette (`p6`).
  case hex6
  /// 12-fold hexagonal kaleidoscope (`p6m` — snowflakes & Islamic stars).
  case hexKaleidoscope6

  // MARK: - Crystallographic IUC Aliases

  public static var p1: Self {
    .none
  }

  public static var p2: Self {
    .halfTurn
  }

  public static var pm: Self {
    .mirrorX
  }

  public static var pg: Self {
    .glideX
  }

  public static var cm: Self {
    .centeredMirror
  }

  public static var pmm: Self {
    .mirrorXY
  }

  public static var pmg: Self {
    .mirrorGlide
  }

  public static var pgg: Self {
    .doubleGlide
  }

  public static var cmm: Self {
    .centeredMirrorXY
  }

  public static var p4: Self {
    .pinwheel4
  }

  public static var p4m: Self {
    .kaleidoscope4
  }

  public static var p4g: Self {
    .pinwheelMirror4
  }

  public static var p3: Self {
    .triad3
  }

  public static var p3m1: Self {
    .triadMirror3
  }

  public static var p31m: Self {
    .triadGlide3
  }

  public static var p6: Self {
    .hex6
  }

  public static var p6m: Self {
    .hexKaleidoscope6
  }

  /// Number of symmetry copies placed per lattice site.
  public var copyCount: Int {
    transforms(spread: 0.25).count
  }

  /// Estimates a collision-safe `symmetryScale` for copies of a symbol inside a cell of `cellSize`.
  ///
  /// Uses the exact minimum periodic center-to-center distance between symmetry copies (including copies
  /// in adjacent cells) so copies keep breathing room instead of piling on top of one another. When distinct
  /// copies coincide (for example, `spread == 0` on reflection or rotation groups), no positive scale can
  /// separate them and this returns the minimum clamp (`0.1`).
  ///
  /// - Parameters:
  ///   - cellSize: Dimensions of one lattice cell in points.
  ///   - symbolBoundingRadius: Unscaled bounding radius of the symbol in points.
  ///   - spread: Normalized offset (`0...0.5`) of each symmetry copy from the cell center.
  ///   - clearanceRatio: Desired fraction (`0..<1`) of inter-copy spacing kept as gap. Defaults to `0.15`.
  /// - Returns: A positive scale multiplier clamped to `0.1...2.0`.
  public func suggestedScale(
    cellSize: CGSize,
    symbolBoundingRadius: CGFloat,
    spread: Double = 0.25,
    clearanceRatio: Double = 0.15,
  ) -> Double {
    guard cellSize.width > 0, cellSize.height > 0, symbolBoundingRadius > 0 else {
      return 1
    }

    let safeSpread = spread.isFinite ? max(0, min(0.5, spread)) : 0.25
    let safeClearance = clearanceRatio.isFinite ? max(0, min(0.9, clearanceRatio)) : 0.15
    let copies = transforms(spread: safeSpread)
    let cellW = Double(cellSize.width)
    let cellH = Double(cellSize.height)

    // Minimum periodic distance between distinct copies (or across neighboring cells when copyCount == 1).
    var minDistance = min(cellW, cellH)
    for i in copies.indices {
      let x1 = copies[i].dx * cellW
      let y1 = copies[i].dy * cellH
      for j in i..<copies.count {
        let x2 = copies[j].dx * cellW
        let y2 = copies[j].dy * cellH
        for wrapX in -1...1 {
          for wrapY in -1...1 {
            if i == j, wrapX == 0, wrapY == 0 { continue }
            let dx = x1 - (x2 + Double(wrapX) * cellW)
            let dy = y1 - (y2 + Double(wrapY) * cellH)
            let dist = hypot(dx, dy)
            if dist < minDistance {
              minDistance = dist
            }
          }
        }
      }
    }

    let availableDiameter = minDistance * (1 - safeClearance)
    let rawScale = availableDiameter / (2 * Double(symbolBoundingRadius))
    guard rawScale.isFinite else { return 1 }

    return max(0.1, min(2.0, rawScale))
  }
}

extension WallpaperSymmetry {
  /// Internal per-copy transform inside a unit lattice cell.
  struct SymmetryTransform: Hashable, Sendable {
    var dx: Double
    var dy: Double
    var rotationDegrees: Double
    var flipX: Bool
    var flipY: Bool
  }

  /// Returns the normalized per-cell copy transforms for this symmetry group.
  func transforms(spread s: Double) -> [SymmetryTransform] {
    switch self {
    case .none:
      return [.init(dx: 0, dy: 0, rotationDegrees: 0, flipX: false, flipY: false)]

    case .halfTurn:
      return [
        .init(dx: -s, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: s, rotationDegrees: 180, flipX: false, flipY: false),
      ]

    case .mirrorX:
      return [
        .init(dx: -s, dy: 0, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: 0, rotationDegrees: 0, flipX: true, flipY: false),
      ]

    case .mirrorY:
      return [
        .init(dx: 0, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: 0, dy: s, rotationDegrees: 0, flipX: false, flipY: true),
      ]

    case .glideX:
      return [
        .init(dx: -s, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: s, rotationDegrees: 0, flipX: false, flipY: true),
      ]

    case .glideY:
      return [
        .init(dx: -s, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: s, rotationDegrees: 0, flipX: true, flipY: false),
      ]

    case .centeredMirror:
      return [
        .init(dx: -s * 0.7, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s * 0.7, dy: -s, rotationDegrees: 0, flipX: true, flipY: false),
        .init(dx: 0.5 - s * 0.7, dy: s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: -0.5 + s * 0.7, dy: s, rotationDegrees: 0, flipX: true, flipY: false),
      ]

    case .mirrorXY:
      return [
        .init(dx: -s, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: -s, rotationDegrees: 0, flipX: true, flipY: false),
        .init(dx: -s, dy: s, rotationDegrees: 0, flipX: false, flipY: true),
        .init(dx: s, dy: s, rotationDegrees: 0, flipX: true, flipY: true),
      ]

    case .mirrorGlide:
      return [
        .init(dx: -s, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: -s, rotationDegrees: 0, flipX: true, flipY: false),
        .init(dx: -s, dy: s, rotationDegrees: 180, flipX: true, flipY: false),
        .init(dx: s, dy: s, rotationDegrees: 180, flipX: false, flipY: false),
      ]

    case .doubleGlide:
      return [
        .init(dx: -s, dy: -s, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: s, dy: s, rotationDegrees: 180, flipX: false, flipY: false),
        .init(dx: s, dy: -s, rotationDegrees: 0, flipX: true, flipY: false),
        .init(dx: -s, dy: s, rotationDegrees: 0, flipX: false, flipY: true),
      ]

    case .centeredMirrorXY:
      let inner = s * 0.65
      return [
        .init(dx: -inner, dy: -inner, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: inner, dy: -inner, rotationDegrees: 0, flipX: true, flipY: false),
        .init(dx: -inner, dy: inner, rotationDegrees: 0, flipX: false, flipY: true),
        .init(dx: inner, dy: inner, rotationDegrees: 0, flipX: true, flipY: true),
        .init(dx: 0.5 - inner, dy: 0.5 - inner, rotationDegrees: 0, flipX: false, flipY: false),
        .init(dx: 0.5 + inner, dy: 0.5 - inner, rotationDegrees: 0, flipX: true, flipY: false),
        .init(dx: 0.5 - inner, dy: 0.5 + inner, rotationDegrees: 0, flipX: false, flipY: true),
        .init(dx: 0.5 + inner, dy: 0.5 + inner, rotationDegrees: 0, flipX: true, flipY: true),
      ]

    case .pinwheel4:
      return (0..<4).map { k in
        let angleDeg = Double(k) * 90
        let rad = angleDeg * Double.pi / 180
        return SymmetryTransform(
          dx: cos(rad) * s,
          dy: sin(rad) * s,
          rotationDegrees: angleDeg,
          flipX: false,
          flipY: false,
        )
      }

    case .kaleidoscope4:
      var transforms: [SymmetryTransform] = []
      transforms.reserveCapacity(8)
      for k in 0..<4 {
        let baseDeg = Double(k) * 90
        let a1 = (baseDeg + 22.5) * Double.pi / 180
        let a2 = (baseDeg - 22.5) * Double.pi / 180
        transforms.append(.init(dx: cos(a1) * s, dy: sin(a1) * s, rotationDegrees: baseDeg, flipX: false, flipY: false))
        transforms.append(.init(dx: cos(a2) * s, dy: sin(a2) * s, rotationDegrees: baseDeg, flipX: true, flipY: false))
      }
      return transforms

    case .pinwheelMirror4:
      var transforms: [SymmetryTransform] = []
      transforms.reserveCapacity(8)
      let inner = s * 0.7
      for k in 0..<4 {
        let angleDeg = Double(k) * 90
        let rad = angleDeg * Double.pi / 180
        transforms.append(.init(
          dx: cos(rad) * inner,
          dy: sin(rad) * inner,
          rotationDegrees: angleDeg,
          flipX: false,
          flipY: false,
        ))
        transforms.append(.init(
          dx: 0.5 + cos(rad) * inner,
          dy: 0.5 + sin(rad) * inner,
          rotationDegrees: angleDeg,
          flipX: true,
          flipY: false,
        ))
      }
      return transforms

    case .triad3:
      return (0..<3).map { k in
        let angleDeg = Double(k) * 120
        let rad = angleDeg * Double.pi / 180
        return SymmetryTransform(
          dx: cos(rad) * s,
          dy: sin(rad) * s,
          rotationDegrees: angleDeg,
          flipX: false,
          flipY: false,
        )
      }

    case .triadMirror3:
      var transforms: [SymmetryTransform] = []
      transforms.reserveCapacity(6)
      for k in 0..<3 {
        let baseDeg = Double(k) * 120
        let a1 = (baseDeg + 25) * Double.pi / 180
        let a2 = (baseDeg - 25) * Double.pi / 180
        transforms.append(.init(dx: cos(a1) * s, dy: sin(a1) * s, rotationDegrees: baseDeg, flipX: false, flipY: false))
        transforms.append(.init(dx: cos(a2) * s, dy: sin(a2) * s, rotationDegrees: baseDeg, flipX: true, flipY: false))
      }
      return transforms

    case .triadGlide3:
      var transforms: [SymmetryTransform] = []
      transforms.reserveCapacity(6)
      for k in 0..<3 {
        let baseDeg = Double(k) * 120
        let a1 = baseDeg * Double.pi / 180
        let a2 = (baseDeg + 60) * Double.pi / 180
        transforms.append(.init(dx: cos(a1) * s, dy: sin(a1) * s, rotationDegrees: baseDeg, flipX: false, flipY: false))
        transforms.append(.init(
          dx: cos(a2) * s,
          dy: sin(a2) * s,
          rotationDegrees: baseDeg + 60,
          flipX: true,
          flipY: false,
        ))
      }
      return transforms

    case .hex6:
      return (0..<6).map { k in
        let angleDeg = Double(k) * 60
        let rad = angleDeg * Double.pi / 180
        return SymmetryTransform(
          dx: cos(rad) * s,
          dy: sin(rad) * s,
          rotationDegrees: angleDeg,
          flipX: false,
          flipY: false,
        )
      }

    case .hexKaleidoscope6:
      var transforms: [SymmetryTransform] = []
      transforms.reserveCapacity(12)
      for k in 0..<6 {
        let baseDeg = Double(k) * 60
        let a1 = (baseDeg + 15) * Double.pi / 180
        let a2 = (baseDeg - 15) * Double.pi / 180
        transforms.append(.init(dx: cos(a1) * s, dy: sin(a1) * s, rotationDegrees: baseDeg, flipX: false, flipY: false))
        transforms.append(.init(dx: cos(a2) * s, dy: sin(a2) * s, rotationDegrees: baseDeg, flipX: true, flipY: false))
      }
      return transforms
    }
  }
}

/// Deterministic per-cell rotation policy for lattice placement.
public enum LatticeRotationRule: Hashable, Sendable {
  /// Uses each symbol's own `allowedRotationRange` sampled deterministically per cell.
  case symbolDefault
  /// Applies a single fixed rotation angle to every cell.
  case fixed(Angle)
  /// Picks deterministically per cell from a discrete set of angles (ideal for Truchet tiles).
  case discrete([Angle])
  /// Advances rotation linearly by `step` for each successive cell.
  case stepped(by: Angle)
  /// Alternates between `even` and `odd` angles in a checkerboard `(row + column)` pattern.
  case checkerboard(even: Angle, odd: Angle)
  /// Alternates between `even` and `odd` angles across rows.
  case rowAlternating(even: Angle, odd: Angle)
  /// Alternates between `even` and `odd` angles across columns.
  case columnAlternating(even: Angle, odd: Angle)
  /// Aligns each symbol to the local gradient/flow angle of the active steering field.
  case alignToField(offset: Angle = .zero)

  /// Convenience discrete rule for 90° quarter-turn Truchet patterns (`0°, 90°, 180°, 270°`).
  public static var quarterTurns: Self {
    .discrete([.degrees(0), .degrees(90), .degrees(180), .degrees(270)])
  }

  /// Convenience discrete rule for 180° half-turn patterns (`0°, 180°`).
  public static var halfTurns: Self {
    .discrete([.degrees(0), .degrees(180)])
  }

  /// Convenience discrete rule for 60° hexagonal turns (`0°, 60°, 120°, 180°, 240°, 300°`).
  public static var sixthTurns: Self {
    .discrete([.degrees(0), .degrees(60), .degrees(120), .degrees(180), .degrees(240), .degrees(300)])
  }
}

/// Deterministic per-cell reflection/mirroring rule for lattice placement.
public enum LatticeFlipRule: Hashable, Sendable {
  /// No mirroring.
  case none
  /// Mirrors horizontally on odd columns (turns a single diagonal into a chevron/zigzag).
  case alternateColumns
  /// Mirrors vertically on odd rows.
  case alternateRows
  /// Mirrors horizontally on odd columns and vertically on odd rows.
  case checkerboard
  /// Deterministically mirrors each cell horizontally and/or vertically based on the seed.
  case random(horizontal: Bool = true, vertical: Bool = false)
}

/// Recursive cell subdivision rule for multi-scale geometric patterns (such as multi-scale Truchet or Mondrian grids).
public enum LatticeSubdivision: Hashable, Sendable {
  /// No subdivision; every cell places one motif.
  case none
  /// Recursively subdivides cells into `2x2` child cells up to `maxDepth`.
  ///
  /// - Parameters:
  ///   - probability: Probability (`0...1`) that a cell subdivides at each depth level.
  ///   - maxDepth: Maximum recursion depth (clamped to `1...4`).
  ///   - scaleSymbols: When `true`, automatically scales symbols by `0.5^depth` to fit child cells.
  case quadtree(probability: Double = 0.35, maxDepth: Int = 2, scaleSymbols: Bool = true)
}

/// Symbol assignment order for lattice cells, including 2D periodic pattern matrices.
public enum LatticeSymbolOrder: Hashable, Sendable {
  /// Left-to-right row-major sequence.
  case rowMajor
  /// Top-to-bottom column-major sequence.
  case columnMajor
  /// Diagonal stripes (`row + column`).
  case diagonal
  /// Alternating checkerboard parity (`(row + column) % 2`).
  case checkerboard
  /// Row-major with reversed progression on odd rows.
  case snake
  /// Balanced deterministic shuffle across all visible cells.
  case shuffle
  /// Weighted random choice per cell.
  case randomWeightedPerCell
  /// Periodic 2D symbol-index matrix repeating modulo `(matrix.count, row.count)` — ideal for twill,
  /// houndstooth, tartan, and pixel-art rhythms.
  case matrix([[Int]])
}

public extension PlacementModel {
  /// Steering controls for generalized lattice placement.
  struct LatticeSteering: Hashable, Sendable {
    /// Position-based multiplier applied to symbol scale.
    public var scaleMultiplier: SteeringField?
    /// Position-based multiplier applied to symbol rotation.
    public var rotationMultiplier: SteeringField?
    /// Position-based additive rotation offset in degrees.
    public var rotationOffsetDegrees: SteeringField?
    /// Position-based opacity multiplier (`0...1`).
    public var opacityMultiplier: SteeringField?
    /// Position-based morph progress (`0...1`) passed to instance-aware symbols via `SymbolPlacementContext`.
    public var morphProgress: SteeringField?
    /// Position-based color tide progress (`0...1`) decoupled from `morphProgress`.
    public var colorProgress: SteeringField?
    /// Optional flow-tangent alignment blending rotation toward the active steering field direction.
    public var alignToFlow: FlowAlignment?
    /// Spatial weight multipliers keyed by symbol ID for smooth motif-family transitions across space.
    public var speciesWeightBias: [UUID: SteeringField]

    /// Disables lattice steering.
    public static let none = Self()

    /// Creates lattice steering controls.
    public init(
      scaleMultiplier: SteeringField? = nil,
      rotationMultiplier: SteeringField? = nil,
      rotationOffsetDegrees: SteeringField? = nil,
      opacityMultiplier: SteeringField? = nil,
      morphProgress: SteeringField? = nil,
      colorProgress: SteeringField? = nil,
      alignToFlow: FlowAlignment? = nil,
      speciesWeightBias: [UUID: SteeringField] = [:],
    ) {
      self.scaleMultiplier = scaleMultiplier
      self.rotationMultiplier = rotationMultiplier
      self.rotationOffsetDegrees = rotationOffsetDegrees
      self.opacityMultiplier = opacityMultiplier
      self.morphProgress = morphProgress
      self.colorProgress = colorProgress
      self.alignToFlow = alignToFlow
      self.speciesWeightBias = speciesWeightBias
    }
  }

  /// Configuration for generalized lattice placement with symmetry groups, discrete transforms, and subdivision.
  struct Lattice: Hashable, Sendable {
    /// Lattice geometry (square, brick, diamond, hexagonal, triangular, herringbone, basketweave, or custom basis).
    public var geometry: LatticeGeometry
    /// Grid cell sizing (count-based or fixed-cell).
    public var sizing: Grid.Sizing
    /// Optional wallpaper symmetry group applied within each lattice cell.
    public var symmetry: WallpaperSymmetry
    /// Normalized offset (`0...0.5`) of each symmetry copy from the cell center when `symmetry != .none`.
    public var symmetrySpread: Double
    /// Scale multiplier applied to each symmetry copy when `symmetry != .none`.
    public var symmetryScale: Double
    /// Per-cell rotation policy.
    public var rotation: LatticeRotationRule
    /// Per-cell flip/mirroring policy.
    public var flip: LatticeFlipRule
    /// Symbol assignment order across lattice cells.
    public var symbolOrder: LatticeSymbolOrder
    /// Optional recursive cell subdivision (e.g., multi-scale quadtree Truchet).
    public var subdivision: LatticeSubdivision
    /// Optional per-symbol phase offsets in cell units.
    public var symbolPhases: [UUID: Grid.SymbolPhase]
    /// Deterministic seed driving random symbol orders, discrete rotations, flips, and subdivisions.
    public var seed: UInt64
    /// Optional position-based steering fields (scale, rotation, opacity, and flow alignment).
    public var steering: LatticeSteering

    /// Creates a generalized lattice configuration.
    public init(
      geometry: LatticeGeometry = .square,
      sizing: Grid.Sizing,
      symmetry: WallpaperSymmetry = .none,
      symmetrySpread: Double = 0.25,
      symmetryScale: Double = 1,
      rotation: LatticeRotationRule = .symbolDefault,
      flip: LatticeFlipRule = .none,
      symbolOrder: LatticeSymbolOrder = .rowMajor,
      subdivision: LatticeSubdivision = .none,
      symbolPhases: [UUID: Grid.SymbolPhase] = [:],
      seed: UInt64 = Pattern.randomSeed(),
      steering: LatticeSteering = .none,
    ) {
      self.geometry = geometry
      self.sizing = PlacementModel.Grid(sizing: sizing).sizing
      self.symmetry = symmetry
      self.symmetrySpread = symmetrySpread.isFinite ? max(0, min(0.5, symmetrySpread)) : 0.25
      self.symmetryScale = symmetryScale.isFinite ? max(0, symmetryScale) : 1
      self.rotation = rotation
      self.flip = flip
      self.symbolOrder = symbolOrder
      self.subdivision = subdivision
      self.symbolPhases = symbolPhases
      self.seed = seed
      self.steering = steering
    }
  }
}

public extension TesseraPlacement {
  /// Creates a generalized lattice placement with count-based sizing.
  ///
  /// Example:
  /// ```swift
  /// let pattern = Pattern(
  ///   symbols: [quarterCircle],
  ///   placement: .lattice(.square, columns: 6, rows: 6, symmetry: .kaleidoscope4)
  /// )
  /// ```
  static func lattice(
    _ geometry: LatticeGeometry = .square,
    columns: Int,
    rows: Int,
    symmetry: WallpaperSymmetry = .none,
    symmetrySpread: Double = 0.25,
    symmetryScale: Double = 1,
    rotation: LatticeRotationRule = .symbolDefault,
    flip: LatticeFlipRule = .none,
    symbolOrder: LatticeSymbolOrder = .rowMajor,
    subdivision: LatticeSubdivision = .none,
    symbolPhases: [UUID: Grid.SymbolPhase] = [:],
    seed: UInt64 = Pattern.randomSeed(),
    steering: PlacementModel.LatticeSteering = .none,
  ) -> TesseraPlacement {
    .lattice(
      PlacementModel.Lattice(
        geometry: geometry,
        sizing: .count(columns: columns, rows: rows),
        symmetry: symmetry,
        symmetrySpread: symmetrySpread,
        symmetryScale: symmetryScale,
        rotation: rotation,
        flip: flip,
        symbolOrder: symbolOrder,
        subdivision: subdivision,
        symbolPhases: symbolPhases,
        seed: seed,
        steering: steering,
      ),
    )
  }

  /// Creates a generalized lattice placement with fixed cell dimensions.
  static func lattice(
    _ geometry: LatticeGeometry = .square,
    cellSize: CGSize,
    origin: CGPoint = .zero,
    symmetry: WallpaperSymmetry = .none,
    symmetrySpread: Double = 0.25,
    symmetryScale: Double = 1,
    rotation: LatticeRotationRule = .symbolDefault,
    flip: LatticeFlipRule = .none,
    symbolOrder: LatticeSymbolOrder = .rowMajor,
    subdivision: LatticeSubdivision = .none,
    symbolPhases: [UUID: Grid.SymbolPhase] = [:],
    seed: UInt64 = Pattern.randomSeed(),
    steering: PlacementModel.LatticeSteering = .none,
  ) -> TesseraPlacement {
    .lattice(
      PlacementModel.Lattice(
        geometry: geometry,
        sizing: .fixed(cellSize: cellSize, origin: origin),
        symmetry: symmetry,
        symmetrySpread: symmetrySpread,
        symmetryScale: symmetryScale,
        rotation: rotation,
        flip: flip,
        symbolOrder: symbolOrder,
        subdivision: subdivision,
        symbolPhases: symbolPhases,
        seed: seed,
        steering: steering,
      ),
    )
  }
}
