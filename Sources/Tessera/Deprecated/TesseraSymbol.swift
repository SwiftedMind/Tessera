// By Dennis Müller

import Foundation
import SwiftUI

/// Determines how a choice symbol resolves one of its child symbols.
public enum TesseraSymbolChoiceStrategy: Hashable, Sendable {
  /// Picks a child using the child symbol's `weight` as relative probability.
  case weightedRandom
  /// Each child competes independently at a seeded site. Adjusting one weight preserves the
  /// ranking of all other children, provided the site and child order stay the same.
  case stableWeightedRandom
  /// Picks child symbols in deterministic order (`first`, `second`, ... then wrap).
  case sequence
  /// Picks child symbols using caller-provided indices (`indices[0]`, `indices[1]`, ... then wrap).
  /// Indices are normalized modulo child count, so negative and out-of-range values remain valid.
  case indexSequence([Int])
}

/// Describes a drawable symbol that can appear inside a tessera tile.
public struct TesseraSymbol: Identifiable, @unchecked Sendable {
  /// Stable identity for the symbol.
  public var id: UUID
  /// Relative probability of being selected during placement as a top-level symbol.
  public var weight: Double
  /// Draw order for generated symbols. Lower values render behind higher values.
  ///
  /// This affects rendering only. Placement, collisions, and symbol selection stay unchanged.
  public var zIndex: Double
  /// Rotation range sampled for each placed instance.
  public var allowedRotationRange: ClosedRange<Angle>
  /// Optional per-symbol scale override.
  public var scaleRange: ClosedRange<Double>?
  /// Collision geometry used during overlap checks.
  public var collisionShape: CollisionShape
  /// Strategy used when `choices` contains child symbols.
  public var choiceStrategy: TesseraSymbolChoiceStrategy
  /// Optional seed salt mixed into choice resolution.
  public var choiceSeed: UInt64?
  /// Optional child symbols. When non-empty, one child is resolved for each accepted placement.
  public var choices: [TesseraSymbol]
  /// Maximum number of distinct rendered variants resolved when this symbol uses per-placement context.
  public var variantCount: Int
  /// Geometric behavior in a destination composition. Ignored during ordinary tile rendering.
  public var artwork: TesseraArtwork = .motif

  var variantArtwork: (@MainActor (SymbolPlacementContext) -> TesseraArtwork)?

  /// The optional resolver uses the same canonical context as the ordinary symbol.
  /// Its geometry family must remain identical across variants.
  public func adapting(as artwork: TesseraArtwork,
                       variants: (@MainActor (SymbolPlacementContext) -> TesseraArtwork)? = nil) -> Self {
    var copy = self
    copy.artwork = artwork
    if case .connected = artwork { copy.variantArtwork = variants } else { copy.variantArtwork = nil }
    return copy
  }

  private let builder: () -> AnyView
  private let contextualBuilder: ((SymbolPlacementContext) -> AnyView)?

  /// Creates an symbol.
  /// - Parameters:
  ///   - id: Identifier; defaults to a random value so identical presets can coexist.
  ///   - weight: Relative probability of being chosen.
  ///   - zIndex: Draw order used when generated symbols overlap. Lower values render behind higher values.
  ///   - allowedRotationRange: Range of angles the symbol may rotate within.
  ///   - scaleRange: Optional scale range overriding the tessera's base scale range.
  ///   - collisionShape: Approximate geometry used for collision checks. Complex polygons and multi-polygon shapes
  ///     increase placement cost.
  ///   - content: View builder for the rendered symbol.
  public init(
    id: UUID = UUID(),
    weight: Double = 1,
    zIndex: Double = 0,
    allowedRotationRange: ClosedRange<Angle> = Angle.fullCircle,
    scaleRange: ClosedRange<Double>? = nil,
    collisionShape: CollisionShape,
    @ViewBuilder content: @escaping () -> some View,
  ) {
    self.id = id
    self.weight = weight
    self.zIndex = zIndex
    self.allowedRotationRange = allowedRotationRange
    self.scaleRange = scaleRange
    self.collisionShape = collisionShape
    choiceStrategy = .weightedRandom
    choiceSeed = nil
    choices = []
    variantCount = 1
    builder = { AnyView(content()) }
    contextualBuilder = nil
  }

  /// Creates an instance-aware symbol whose rendered view can vary across placements.
  /// - Parameters:
  ///   - id: Identifier; defaults to a random value so identical presets can coexist.
  ///   - weight: Relative probability of being chosen.
  ///   - zIndex: Draw order used when generated symbols overlap. Lower values render behind higher values.
  ///   - allowedRotationRange: Range of angles the symbol may rotate within.
  ///   - scaleRange: Optional scale range overriding the tessera's base scale range.
  ///   - collisionShape: Approximate geometry used for collision checks.
  ///   - variantCount: Maximum distinct rendered variants cached per pass (clamped to `1...64`).
  ///   - content: View builder receiving each placement's `SymbolPlacementContext`.
  public init(
    id: UUID = UUID(),
    weight: Double = 1,
    zIndex: Double = 0,
    allowedRotationRange: ClosedRange<Angle> = Angle.fullCircle,
    scaleRange: ClosedRange<Double>? = nil,
    collisionShape: CollisionShape,
    variantCount: Int = 16,
    @ViewBuilder content: @escaping (SymbolPlacementContext) -> some View,
  ) {
    self.id = id
    self.weight = weight
    self.zIndex = zIndex
    self.allowedRotationRange = allowedRotationRange
    self.scaleRange = scaleRange
    self.collisionShape = collisionShape
    choiceStrategy = .weightedRandom
    choiceSeed = nil
    choices = []
    self.variantCount = max(1, min(64, variantCount))
    builder = { AnyView(content(SymbolPlacementContext())) }
    contextualBuilder = { context in AnyView(content(context)) }
  }

  /// Convenience initializer that derives a circular collision shape from an approximate size.
  /// - Parameters:
  ///   - id: Identifier; defaults to a random value so identical presets can coexist.
  ///   - weight: Relative probability of being chosen.
  ///   - zIndex: Draw order used when generated symbols overlap. Lower values render behind higher values.
  ///   - allowedRotationRange: Range of angles the symbol may rotate within.
  ///   - scaleRange: Optional scale range overriding the tessera's base scale range.
  ///   - approximateSize: Size used to build a conservative circular collider.
  ///   - content: View builder for the rendered symbol.
  public init(
    id: UUID = UUID(),
    weight: Double = 1,
    zIndex: Double = 0,
    allowedRotationRange: ClosedRange<Angle> = Angle.fullCircle,
    scaleRange: ClosedRange<Double>? = nil,
    approximateSize: CGSize = CGSize(width: 30, height: 30),
    @ViewBuilder content: @escaping () -> some View,
  ) {
    let radius = hypot(approximateSize.width, approximateSize.height) / 2
    self.init(
      id: id,
      weight: weight,
      zIndex: zIndex,
      allowedRotationRange: allowedRotationRange,
      scaleRange: scaleRange,
      collisionShape: .circle(center: .zero, radius: radius),
      content: content,
    )
  }

  /// Creates a choice symbol that resolves one child symbol per accepted placement.
  /// - Parameters:
  ///   - id: Identifier of the choice symbol.
  ///   - weight: Relative probability of selecting this symbol among top-level symbols.
  ///   - zIndex: Draw order used when generated symbols overlap. Lower values render behind higher values.
  ///   - choiceStrategy: Strategy used to resolve from `choices`.
  ///   - choiceSeed: Optional seed salt for deterministic per-symbol choice variation.
  ///   - choices: Child symbols to choose from.
  public init(
    id: UUID = UUID(),
    weight: Double = 1,
    zIndex: Double = 0,
    choiceStrategy: TesseraSymbolChoiceStrategy = .weightedRandom,
    choiceSeed: UInt64? = nil,
    choices: [TesseraSymbol],
  ) {
    self.id = id
    self.weight = weight
    self.zIndex = zIndex
    allowedRotationRange = Angle.fullCircle
    scaleRange = nil
    collisionShape = .circle(center: .zero, radius: 0)
    self.choiceStrategy = choiceStrategy
    self.choiceSeed = choiceSeed
    self.choices = choices
    variantCount = 1
    builder = { AnyView(EmptyView()) }
    contextualBuilder = nil
  }

  var isInstanceAware: Bool {
    contextualBuilder != nil && variantCount > 1
  }

  func makeView() -> some View {
    builder()
  }

  @ViewBuilder
  func makeView(context: SymbolPlacementContext) -> some View {
    if let contextualBuilder {
      contextualBuilder(context)
    } else {
      builder()
    }
  }
}

extension TesseraSymbol {
  var isChoiceSymbol: Bool {
    choices.isEmpty == false
  }

  var renderableLeafSymbols: [TesseraSymbol] {
    guard choices.isEmpty == false else { return [self] }

    return choices.flatMap(\.renderableLeafSymbols)
  }
}

extension Collection<TesseraSymbol> {
  var uniqueRenderableLeafSymbols: [TesseraSymbol] {
    var seen: Set<UUID> = []
    var result: [TesseraSymbol] = []
    for symbol in self {
      for leafSymbol in symbol.renderableLeafSymbols where seen.insert(leafSymbol.id).inserted {
        result.append(leafSymbol)
      }
    }
    return result
  }

  var renderableLeafLookupByID: [UUID: TesseraSymbol] {
    Dictionary(uniqueKeysWithValues: uniqueRenderableLeafSymbols.map { ($0.id, $0) })
  }
}

public extension Angle {
  /// The full 0°…360° range.
  static var fullCircle: ClosedRange<Angle> { .degrees(0)...(.degrees(360)) }
}
