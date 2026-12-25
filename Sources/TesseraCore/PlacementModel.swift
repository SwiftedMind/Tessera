// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI

/// Grayscale luminance field extracted from a `CGImage` for continuous photo-driven shape halftoning.
public final class LuminanceField: Hashable, @unchecked Sendable {
  public let cacheKey: UInt64
  public let width: Int
  public let height: Int
  public let invert: Bool
  private let samples: [Float]

  public init?(cgImage: CGImage, maxResolution: Int = 128, invert: Bool = false, cacheKey: UInt64? = nil) {
    guard cgImage.width > 0, cgImage.height > 0 else { return nil }

    let maxSide = max(8, min(512, maxResolution))
    let scale = CGFloat(maxSide) / CGFloat(max(cgImage.width, cgImage.height))
    let w = max(4, Int((CGFloat(cgImage.width) * scale).rounded()))
    let h = max(4, Int((CGFloat(cgImage.height) * scale).rounded()))

    var pixels = [UInt8](repeating: 0, count: w * h * 4)
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
          ) else { return nil }

    ctx.interpolationQuality = .medium
    ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: w, height: h))

    var lum = [Float](repeating: 0, count: w * h)
    for i in 0..<(w * h) {
      let r = Float(pixels[i * 4]) / 255
      let g = Float(pixels[i * 4 + 1]) / 255
      let b = Float(pixels[i * 4 + 2]) / 255
      let l = 0.2126 * r + 0.7152 * g + 0.0722 * b
      lum[i] = invert ? (1 - l) : l
    }
    width = w
    height = h
    self.invert = invert
    samples = lum
    if let cacheKey {
      self.cacheKey = cacheKey
    } else {
      var hasher = DeterministicHasher()
      hasher.combine(w)
      hasher.combine(h)
      hasher.combine(invert)
      for i in stride(from: 0, to: lum.count, by: max(1, lum.count / 128)) {
        hasher.combine(Double(lum[i]))
      }
      self.cacheKey = hasher.finalize()
    }
  }

  /// Quantized 8-bit luminance samples (`0...255`) for compact document serialization.
  public var quantizedSamples: [UInt8] {
    samples.map { UInt8(max(0, min(255, Int(($0 * 255).rounded())))) }
  }

  /// Creates a luminance field directly from serialized 8-bit samples (`0...255`).
  public init(width: Int, height: Int, normalizedSamples: [UInt8], invert: Bool = false) {
    let w = max(1, width)
    let h = max(1, height)
    self.width = w
    self.height = h
    self.invert = invert
    var lum = [Float](repeating: 0, count: w * h)
    let limit = min(lum.count, normalizedSamples.count)
    for i in 0..<limit {
      lum[i] = Float(normalizedSamples[i]) / 255
    }
    samples = lum
    var hasher = DeterministicHasher()
    hasher.combine(w)
    hasher.combine(h)
    hasher.combine(invert)
    for i in stride(from: 0, to: lum.count, by: max(1, lum.count / 128)) {
      hasher.combine(Double(lum[i]))
    }
    cacheKey = hasher.finalize()
  }

  /// Bilinearly samples luminance (`0...1`) at normalized `(u, v)` coordinates.
  public func sample(u: Double, v: Double) -> Double {
    let cu = max(0, min(1, u)) * Double(width - 1)
    let cv = max(0, min(1, v)) * Double(height - 1)
    let x0 = Int(floor(cu)), x1 = min(width - 1, x0 + 1)
    let y0 = Int(floor(cv)), y1 = min(height - 1, y0 + 1)
    let fx = Float(cu - Double(x0)), fy = Float(cv - Double(y0))
    let s00 = samples[y0 * width + x0]
    let s10 = samples[y0 * width + x1]
    let s01 = samples[y1 * width + x0]
    let s11 = samples[y1 * width + x1]
    let top = s00 + (s10 - s00) * fx
    let bot = s01 + (s11 - s01) * fx
    return Double(top + (bot - top) * fy)
  }

  public static func == (lhs: LuminanceField, rhs: LuminanceField) -> Bool {
    lhs.cacheKey == rhs.cacheKey && lhs.width == rhs.width && lhs.height == rhs.height && lhs.invert == rhs.invert
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(cacheKey)
    hasher.combine(width)
    hasher.combine(height)
    hasher.combine(invert)
  }
}

/// Flow-tangent alignment configuration for any placement engine.
public struct FlowAlignment: Hashable, Sendable {
  /// Alignment blend strength (`0...1`), where `1` aligns fully along the local flow vector/gradient.
  public var strength: Double
  /// Additional constant angle offset applied after alignment.
  public var offset: Angle

  public init(strength: Double = 1, offset: Angle = .zero) {
    self.strength = strength.isFinite ? max(0, min(1, strength)) : 1
    self.offset = offset
  }
}

/// Describes how Tessera chooses symbol positions.
public enum PlacementModel: Hashable, Sendable {
  /// Evenly spaced, organic placement using wrap-aware sampling and packing.
  case organic(Organic)
  /// Grid-based placement with optional offsets between rows or columns.
  case grid(Grid)
  /// Generalized geometric lattice placement with symmetry groups, discrete transforms, and subdivision.
  case lattice(Lattice)
  /// Spline & curve-guided placement (ogees, garlands, vines, meandering ribbons).
  case path(PathPlacement)
  /// Toroidal edge-socket / Wave-Function-Collapse interlocking tile placement.
  case connectedTiles(ConnectedTilePlacement)

  /// Position-based scalar/vector field used to steer placement values.
  public struct SteeringField: Hashable, Sendable {
    /// Unit-space point (`0...1`) used as a field anchor.
    public struct Point: Hashable, Sendable {
      public var x: Double
      public var y: Double

      public init(x: Double, y: Double) {
        self.x = Self.sanitizedCoordinate(x)
        self.y = Self.sanitizedCoordinate(y)
      }

      public init(_ unitPoint: UnitPoint) {
        self.init(x: unitPoint.x, y: unitPoint.y)
      }

      private static func sanitizedCoordinate(_ value: Double) -> Double {
        let sanitized = value.isFinite ? value : 0
        return max(0, min(1, sanitized))
      }
    }

    public enum Easing: Hashable, Sendable {
      case linear
      case smoothStep
      case easeIn
      case easeOut
      case easeInOut
    }

    public enum Radius: Hashable, Sendable {
      case autoFarthestCorner
      case shortestSideFraction(Double)
    }

    /// Combinator operation for composable field algebra.
    public enum CombineOperation: Hashable, Sendable {
      case add
      case multiply
      case mix(Double)
      case max
      case min
    }

    /// Steering field shape.
    public indirect enum Shape: Hashable, Sendable {
      /// Linear gradient projected from `from` to `to` in unit space.
      case linear(from: Point, to: Point)
      /// Radial gradient expanding from `center`.
      case radial(center: Point, radius: Radius)
      /// Periodic sinusoidal wave field (`0...1`). Integer frequencies tile seamlessly across all four tile edges.
      case wave(frequencyX: Double, frequencyY: Double, phase: Double = 0)
      /// Periodic checkerboard field alternating between `0` and `1`.
      case checker(columns: Int, rows: Int)
      /// Seamless 4D-torus procedural noise field (`0...1`) that wraps smoothly across all four tile edges.
      case seamlessNoise(frequency: Double, seed: UInt64 = 0, octaves: Int = 2)
      /// Seamless divergence-free 2D curl-noise swirl field (smooth eddies with exact toroidal wrap).
      case curlNoise(frequency: Double, seed: UInt64 = 0, octaves: Int = 2, phase: Double = 0)
      /// Swirling vortex centered at `center` with radial falloff.
      case vortex(center: Point, strength: Double = 1, falloff: Double = 0.5)
      /// Signed distance from an arbitrary `BoundarySDF`, normalized over `range` points.
      case distanceTo(boundary: BoundarySDF, range: Double)
      /// Continuous luminance field sampled from a `CGImage` (photo-driven halftoning).
      case imageLuminance(LuminanceField)
      /// Combines two field shapes using `operation`.
      case combined(Shape, Shape, CombineOperation)
    }

    /// Interpolated scalar range.
    public var values: ClosedRange<Double> {
      didSet {
        let canonical = Self.canonicalizedValues(values)
        if canonical != values { values = canonical }
      }
    }

    /// Steering field shape.
    public var shape: Shape {
      didSet {
        let canonical = Self.canonicalizedShape(shape)
        if canonical != shape { shape = canonical }
      }
    }

    /// Easing applied to interpolation progress.
    public var easing: Easing

    /// Limit steering to these rendered leaf symbols. `nil` affects every symbol.
    public var transformSymbolIDs: Set<UUID>?

    public init(values: ClosedRange<Double>, from: UnitPoint, to: UnitPoint, easing: Easing = .smoothStep) {
      self.values = Self.canonicalizedValues(values)
      shape = Self.canonicalizedShape(.linear(from: Point(from), to: Point(to)))
      self.easing = easing
    }

    public init(
      values: ClosedRange<Double>,
      center: UnitPoint,
      radius: Radius = .autoFarthestCorner,
      easing: Easing = .smoothStep,
    ) {
      self.values = Self.canonicalizedValues(values)
      shape = Self.canonicalizedShape(.radial(center: Point(center), radius: radius))
      self.easing = easing
    }

    public static func linear(values: ClosedRange<Double>, from: UnitPoint, to: UnitPoint,
                              easing: Easing = .smoothStep) -> Self {
      .init(values: values, from: from, to: to, easing: easing)
    }

    public static func radial(
      values: ClosedRange<Double>,
      center: UnitPoint,
      radius: Radius = .autoFarthestCorner,
      easing: Easing = .smoothStep,
    ) -> Self {
      .init(values: values, center: center, radius: radius, easing: easing)
    }

    public static func wave(
      values: ClosedRange<Double>,
      frequencyX: Double = 2,
      frequencyY: Double = 0,
      phase: Double = 0,
      easing: Easing = .linear,
    ) -> Self {
      Self(values: values, shape: .wave(frequencyX: frequencyX, frequencyY: frequencyY, phase: phase), easing: easing)
    }

    public static func checker(values: ClosedRange<Double>, columns: Int = 4, rows: Int = 4,
                               easing: Easing = .linear) -> Self {
      Self(values: values, shape: .checker(columns: columns, rows: rows), easing: easing)
    }

    public static func seamlessNoise(
      values: ClosedRange<Double>,
      frequency: Double = 2,
      seed: UInt64 = 0,
      octaves: Int = 2,
      easing: Easing = .linear,
    ) -> Self {
      Self(values: values, shape: .seamlessNoise(frequency: frequency, seed: seed, octaves: octaves), easing: easing)
    }

    public static func curlNoise(
      values: ClosedRange<Double>,
      frequency: Double = 1.5,
      seed: UInt64 = 0,
      octaves: Int = 2,
      phase: Double = 0,
      easing: Easing = .smoothStep,
    ) -> Self {
      Self(
        values: values,
        shape: .curlNoise(frequency: frequency, seed: seed, octaves: octaves, phase: phase),
        easing: easing,
      )
    }

    public static func vortex(
      values: ClosedRange<Double>,
      center: UnitPoint = .center,
      strength: Double = 1,
      falloff: Double = 0.5,
      easing: Easing = .smoothStep,
    ) -> Self {
      Self(values: values, shape: .vortex(center: Point(center), strength: strength, falloff: falloff), easing: easing)
    }

    public static func distanceTo(
      boundary: BoundarySDF,
      range: Double = 80,
      values: ClosedRange<Double> = 0...1,
      easing: Easing = .smoothStep,
    ) -> Self {
      Self(values: values, shape: .distanceTo(boundary: boundary, range: range), easing: easing)
    }

    public static func imageLuminance(
      _ field: LuminanceField,
      values: ClosedRange<Double> = 0.2...1.0,
      easing: Easing = .linear,
    ) -> Self {
      Self(values: values, shape: .imageLuminance(field), easing: easing)
    }

    public init(values: ClosedRange<Double>, shape: Shape, easing: Easing = .smoothStep) {
      self.values = Self.canonicalizedValues(values)
      self.shape = Self.canonicalizedShape(shape)
      self.easing = easing
    }

    private static func canonicalizedValues(_ values: ClosedRange<Double>) -> ClosedRange<Double> {
      let lowerBound = sanitizedFinite(values.lowerBound, fallback: 0)
      let upperBound = sanitizedFinite(values.upperBound, fallback: lowerBound)
      return lowerBound...max(lowerBound, upperBound)
    }

    private static func canonicalizedShape(_ shape: Shape) -> Shape {
      switch shape {
      case let .linear(from, to):
        .linear(from: Point(x: from.x, y: from.y), to: Point(x: to.x, y: to.y))
      case let .radial(center, radius):
        .radial(center: Point(x: center.x, y: center.y), radius: canonicalizedRadius(radius))
      case let .wave(fx, fy, phase):
        .wave(
          frequencyX: sanitizedFinite(fx, fallback: 0),
          frequencyY: sanitizedFinite(fy, fallback: 0),
          phase: sanitizedFinite(phase, fallback: 0),
        )
      case let .checker(columns, rows):
        .checker(columns: max(1, columns), rows: max(1, rows))
      case let .seamlessNoise(frequency, seed, octaves):
        .seamlessNoise(
          frequency: max(0.01, sanitizedFinite(frequency, fallback: 1)),
          seed: seed,
          octaves: max(1, min(4, octaves)),
        )
      case let .curlNoise(frequency, seed, octaves, phase):
        .curlNoise(
          frequency: max(0.01, sanitizedFinite(frequency, fallback: 1)),
          seed: seed,
          octaves: max(1, min(4, octaves)),
          phase: sanitizedFinite(phase, fallback: 0),
        )
      case let .vortex(center, strength, falloff):
        .vortex(
          center: Point(x: center.x, y: center.y),
          strength: sanitizedFinite(strength, fallback: 1),
          falloff: max(0.05, sanitizedFinite(falloff, fallback: 0.5)),
        )
      case let .distanceTo(boundary, range):
        .distanceTo(boundary: boundary, range: max(1, sanitizedFinite(range, fallback: 80)))
      case let .imageLuminance(field):
        .imageLuminance(field)
      case let .combined(lhs, rhs, op):
        .combined(canonicalizedShape(lhs), canonicalizedShape(rhs), op)
      }
    }

    private static func canonicalizedRadius(_ radius: Radius) -> Radius {
      switch radius {
      case .autoFarthestCorner: .autoFarthestCorner
      case let .shortestSideFraction(fraction):
        fraction.isFinite && fraction > 0 ? .shortestSideFraction(fraction) : .autoFarthestCorner
      }
    }

    private static func sanitizedFinite(_ value: Double, fallback: Double) -> Double {
      value.isFinite ? value : fallback
    }
  }

  /// Organic steering controls (full unified channel matrix).
  public struct OrganicSteering: Hashable, Sendable {
    public var minimumSpacingMultiplier: SteeringField?
    public var scaleMultiplier: SteeringField?
    public var rotationMultiplier: SteeringField?
    public var rotationOffsetDegrees: SteeringField?
    public var opacityMultiplier: SteeringField?
    public var morphProgress: SteeringField?
    public var colorProgress: SteeringField?
    public var alignToFlow: FlowAlignment?
    public var speciesWeightBias: [UUID: SteeringField]

    public static let none = Self()

    public init(
      minimumSpacingMultiplier: SteeringField? = nil,
      scaleMultiplier: SteeringField? = nil,
      rotationMultiplier: SteeringField? = nil,
      rotationOffsetDegrees: SteeringField? = nil,
      opacityMultiplier: SteeringField? = nil,
      morphProgress: SteeringField? = nil,
      colorProgress: SteeringField? = nil,
      alignToFlow: FlowAlignment? = nil,
      speciesWeightBias: [UUID: SteeringField] = [:],
    ) {
      self.minimumSpacingMultiplier = minimumSpacingMultiplier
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

  /// Grid steering controls (full unified channel matrix).
  public struct GridSteering: Hashable, Sendable {
    public var scaleMultiplier: SteeringField?
    public var rotationMultiplier: SteeringField?
    public var rotationOffsetDegrees: SteeringField?
    public var opacityMultiplier: SteeringField?
    public var morphProgress: SteeringField?
    public var colorProgress: SteeringField?
    public var alignToFlow: FlowAlignment?
    public var speciesWeightBias: [UUID: SteeringField]

    public static let none = Self()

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

  /// Organic placement algorithm.
  public enum OrganicFillStrategy: Hashable, Sendable {
    case rejection
    case dense
    case blueNoise
  }

  /// Configuration for organic placement.
  public struct Organic: Hashable, Sendable {
    public var seed: UInt64
    public var minimumSpacing: Double
    public var density: Double
    public var baseScaleRange: ClosedRange<Double>
    public var maximumSymbolCount: Int
    public var steering: OrganicSteering
    public var fillStrategy: OrganicFillStrategy
    public var relaxationIterations: Int
    public var showsCollisionOverlay: Bool

    public init(
      seed: UInt64 = Pattern.randomSeed(),
      minimumSpacing: Double,
      density: Double = 0.5,
      baseScaleRange: ClosedRange<Double> = 0.9...1.1,
      maximumSymbolCount: Int = 512,
      steering: OrganicSteering = .none,
      fillStrategy: OrganicFillStrategy = .rejection,
      relaxationIterations: Int = 0,
      showsCollisionOverlay: Bool = false,
    ) {
      self.seed = seed
      self.minimumSpacing = minimumSpacing
      self.density = density
      self.baseScaleRange = baseScaleRange
      self.maximumSymbolCount = maximumSymbolCount
      self.steering = steering
      self.fillStrategy = fillStrategy
      self.relaxationIterations = max(0, relaxationIterations)
      self.showsCollisionOverlay = showsCollisionOverlay
    }
  }

  /// Offset strategies for grid placement.
  public enum GridOffsetStrategy: Hashable, Sendable {
    case none
    case rowShift(fraction: Double)
    case columnShift(fraction: Double)
    case checkerShift(fraction: Double)
  }

  /// Symbol assignment order for grid placement.
  public enum GridSymbolOrder: Hashable, Sendable {
    case rowMajor
    case columnMajor
    case randomWeightedPerCell
    case shuffle
    case diagonal
    case snake
  }

  /// Configuration for grid placement.
  public struct Grid: Hashable, Sendable {
    public struct Subgrid: Hashable, Sendable {
      public struct LocalGrid: Hashable, Sendable {
        public var sizing: Grid.Sizing {
          didSet {
            let canonical = Grid.canonicalizedSizing(sizing)
            if canonical != sizing { sizing = canonical }
          }
        }

        public var offsetStrategy: GridOffsetStrategy
        public var symbolOrder: GridSymbolOrder
        public var seed: UInt64?

        public init(
          sizing: Grid.Sizing,
          offsetStrategy: GridOffsetStrategy = .none,
          symbolOrder: GridSymbolOrder = .rowMajor,
          seed: UInt64? = nil,
        ) {
          self.sizing = Grid.canonicalizedSizing(sizing)
          self.offsetStrategy = offsetStrategy
          self.symbolOrder = symbolOrder
          self.seed = seed
        }
      }

      public struct Origin: Hashable, Sendable {
        public var row: Int
        public var column: Int
        public init(row: Int, column: Int) { self.row = row; self.column = column }
      }

      public struct Span: Hashable, Sendable {
        public var rows: Int
        public var columns: Int
        public init(rows: Int, columns: Int) { self.rows = rows; self.columns = columns }
      }

      public var origin: Origin
      public var span: Span
      public var symbolIDs: [UUID]
      public var symbolOrder: GridSymbolOrder
      public var seed: UInt64?
      public var clipsToBounds: Bool
      public var grid: LocalGrid?

      public init(
        origin: Origin,
        span: Span,
        symbolIDs: [UUID],
        symbolOrder: GridSymbolOrder = .rowMajor,
        seed: UInt64? = nil,
        clipsToBounds: Bool = false,
        grid: LocalGrid? = nil,
      ) {
        self.origin = origin
        self.span = span
        self.symbolIDs = symbolIDs
        self.symbolOrder = symbolOrder
        self.seed = seed
        self.clipsToBounds = clipsToBounds
        self.grid = grid
      }

      public init(
        at origin: Origin,
        spanning span: Span,
        symbolIDs: [UUID],
        symbolOrder: GridSymbolOrder = .rowMajor,
        seed: UInt64? = nil,
        clipsToBounds: Bool = false,
        grid: LocalGrid? = nil,
      ) {
        self.init(
          origin: origin,
          span: span,
          symbolIDs: symbolIDs,
          symbolOrder: symbolOrder,
          seed: seed,
          clipsToBounds: clipsToBounds,
          grid: grid,
        )
      }

      public static func == (lhs: Subgrid, rhs: Subgrid) -> Bool {
        let lhsIdentity = lhs.identityConfiguration
        let rhsIdentity = rhs.identityConfiguration
        return lhs.origin == rhs.origin &&
          lhs.span == rhs.span &&
          lhs.symbolIDs == rhs.symbolIDs &&
          lhs.clipsToBounds == rhs.clipsToBounds &&
          lhsIdentity.symbolOrder == rhsIdentity.symbolOrder &&
          lhsIdentity.seed == rhsIdentity.seed &&
          lhs.grid == rhs.grid
      }

      public func hash(into hasher: inout Hasher) {
        let identity = identityConfiguration
        hasher.combine(origin)
        hasher.combine(span)
        hasher.combine(symbolIDs)
        hasher.combine(clipsToBounds)
        hasher.combine(identity.symbolOrder)
        hasher.combine(identity.seed)
        hasher.combine(grid)
      }

      private var identityConfiguration: (symbolOrder: GridSymbolOrder?, seed: UInt64?) {
        grid == nil ? (symbolOrder, seed) : (nil, nil)
      }
    }

    public enum Sizing: Hashable, Sendable {
      case count(columns: Int, rows: Int)
      case fixed(cellSize: CGSize, origin: CGPoint = .zero)

      public static func square(_ side: Double, origin: CGPoint = .zero) -> Self {
        .fixed(cellSize: CGSize(width: side, height: side), origin: origin)
      }
    }

    public struct SymbolPhase: Hashable, Sendable {
      public var x: Double { didSet { x = Self.sanitizedComponent(x) } }
      public var y: Double { didSet { y = Self.sanitizedComponent(y) } }

      public init(x: Double, y: Double) {
        self.x = Self.sanitizedComponent(x)
        self.y = Self.sanitizedComponent(y)
      }

      private static func sanitizedComponent(_ value: Double) -> Double {
        value.isFinite ? value : 0
      }
    }

    public var sizing: Sizing {
      didSet {
        let canonical = Self.canonicalizedSizing(sizing)
        if canonical != sizing { sizing = canonical }
      }
    }

    public var offsetStrategy: GridOffsetStrategy
    public var symbolOrder: GridSymbolOrder
    public var seed: UInt64
    public var symbolPhases: [UUID: SymbolPhase] {
      didSet {
        let canonical = Self.canonicalizedSymbolPhases(symbolPhases)
        if canonical != symbolPhases { symbolPhases = canonical }
      }
    }

    public var steering: GridSteering
    public var showsGridOverlay: Bool
    public var subgrids: [Subgrid]

    public init(
      sizing: Sizing,
      offsetStrategy: GridOffsetStrategy = .none,
      symbolOrder: GridSymbolOrder = .rowMajor,
      seed: UInt64 = Pattern.randomSeed(),
      symbolPhases: [UUID: SymbolPhase] = [:],
      steering: GridSteering = .none,
      showsGridOverlay: Bool = false,
      subgrids: [Subgrid] = [],
    ) {
      self.sizing = Self.canonicalizedSizing(sizing)
      self.offsetStrategy = offsetStrategy
      self.symbolOrder = symbolOrder
      self.seed = seed
      self.symbolPhases = Self.canonicalizedSymbolPhases(symbolPhases)
      self.steering = steering
      self.showsGridOverlay = showsGridOverlay
      self.subgrids = subgrids
    }

    private static func canonicalizedSymbolPhases(_ symbolPhases: [UUID: SymbolPhase]) -> [UUID: SymbolPhase] {
      symbolPhases.mapValues { SymbolPhase(x: $0.x, y: $0.y) }
    }

    private static func canonicalizedSizing(_ sizing: Sizing) -> Sizing {
      switch sizing {
      case let .count(columns, rows):
        .count(columns: max(1, columns), rows: max(1, rows))
      case let .fixed(cellSize, origin):
        .fixed(
          cellSize: CGSize(
            width: sanitizedCellDimension(cellSize.width),
            height: sanitizedCellDimension(cellSize.height),
          ),
          origin: CGPoint(
            x: origin.x.isFinite ? origin.x : 0,
            y: origin.y.isFinite ? origin.y : 0,
          ),
        )
      }
    }

    private static func sanitizedCellDimension(_ value: CGFloat) -> CGFloat {
      value.isFinite && value > 0 ? max(1, value) : 1
    }
  }

  /// Spline & curve-guided placement along seamless periodic paths (ogees, garlands, vines, ribbons).
  public struct PathPlacement: Hashable, Sendable {
    public enum Curve: Hashable, Sendable {
      /// Classic damask/ogee double S-curve repeating seamlessly across tile edges.
      case ogee(columns: Int = 2, amplitude: Double = 0.22)
      /// Parallel undulating waves across rows.
      case sinusoidRibbon(rows: Int = 3, frequency: Double = 1, amplitude: Double = 0.14)
      /// Scallop garland arches.
      case scallopGarland(rows: Int = 3, arches: Int = 3, depth: Double = 0.14)
      /// Vertical winding botanical vines.
      case meanderVine(columns: Int = 3, frequency: Double = 1, amplitude: Double = 0.12)
      /// Custom normalized control points (`0...1` tile coordinates) joined with Catmull-Rom interpolation.
      case customSpline(points: [CGPoint], closed: Bool = false)
    }

    public var curve: Curve
    /// Number of motif sites sampled along each curve period.
    public var samplesPerCurve: Int
    /// Whether motifs branch alternately to the left and right of the curve normal (ideal for botanical leaves).
    public var alternatingSides: Bool
    /// Perpendicular offset from the curve centerline in points when `alternatingSides` is true.
    public var lateralOffset: CGFloat
    /// Aligns each motif's rotation with the local curve tangent.
    public var alignTangent: Bool
    /// Additional rotation offset applied when `alignTangent` is enabled.
    public var tangentAngleOffset: Angle
    public var seed: UInt64
    public var steering: LatticeSteering

    public init(
      curve: Curve = .ogee(),
      samplesPerCurve: Int = 12,
      alternatingSides: Bool = false,
      lateralOffset: CGFloat = 10,
      alignTangent: Bool = true,
      tangentAngleOffset: Angle = .zero,
      seed: UInt64 = Pattern.randomSeed(),
      steering: LatticeSteering = .none,
    ) {
      self.curve = curve
      self.samplesPerCurve = max(2, min(256, samplesPerCurve))
      self.alternatingSides = alternatingSides
      self.lateralOffset = lateralOffset.isFinite ? lateralOffset : 0
      self.alignTangent = alignTangent
      self.tangentAngleOffset = tangentAngleOffset
      self.seed = seed
      self.steering = steering
    }
  }

  /// Toroidal Edge-Socket / Wave-Function-Collapse (WFC) interlocking tile placement.
  public struct ConnectedTilePlacement: Hashable, Sendable {
    /// Edge socket labels declared on a tile in clockwise order (North, East, South, West).
    public struct TileRule: Hashable, Sendable {
      public var symbolID: UUID
      public var north: Int
      public var east: Int
      public var south: Int
      public var west: Int
      public var allowRotations: Bool
      public var weight: Double

      public init(
        symbolID: UUID,
        north: Int,
        east: Int,
        south: Int,
        west: Int,
        allowRotations: Bool = true,
        weight: Double = 1,
      ) {
        self.symbolID = symbolID
        self.north = north
        self.east = east
        self.south = south
        self.west = west
        self.allowRotations = allowRotations
        self.weight = weight.isFinite && weight > 0 ? weight : 1
      }
    }

    public var columns: Int
    public var rows: Int
    public var rules: [TileRule]
    public var seed: UInt64
    public var steering: LatticeSteering

    public init(
      columns: Int = 6,
      rows: Int = 6,
      rules: [TileRule],
      seed: UInt64 = Pattern.randomSeed(),
      steering: LatticeSteering = .none,
    ) {
      self.columns = max(1, columns)
      self.rows = max(1, rows)
      self.rules = rules
      self.seed = seed
      self.steering = steering
    }
  }
}
