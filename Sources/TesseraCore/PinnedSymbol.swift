// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI

/// Primary pinned-symbol API alias.
public typealias PinnedSymbol = TesseraPinnedSymbol
/// Primary pinned-position API alias.
public typealias PinnedPosition = TesseraPlacementPosition

/// Describes where a fixed placement should appear inside a tessera canvas.
public enum TesseraPlacementPosition: Hashable, Sendable {
  /// Absolute position in canvas coordinates (origin at top-left).
  case absolute(CGPoint)
  /// Relative position as a `UnitPoint` within the canvas, with an optional point offset.
  case relative(UnitPoint, offset: CGSize = .zero)

  package func resolvedPoint(in canvasSize: CGSize) -> CGPoint {
    switch self {
    case let .absolute(point):
      point
    case let .relative(unitPoint, offset):
      CGPoint(
        x: unitPoint.x * canvasSize.width + offset.width,
        y: unitPoint.y * canvasSize.height + offset.height,
      )
    }
  }

  public static func == (lhs: TesseraPlacementPosition, rhs: TesseraPlacementPosition) -> Bool {
    switch (lhs, rhs) {
    case let (.absolute(lhsPoint), .absolute(rhsPoint)):
      lhsPoint.x == rhsPoint.x && lhsPoint.y == rhsPoint.y
    case let (.relative(lhsUnitPoint, lhsOffset), .relative(rhsUnitPoint, rhsOffset)):
      lhsUnitPoint.x == rhsUnitPoint.x
        && lhsUnitPoint.y == rhsUnitPoint.y
        && lhsOffset.width == rhsOffset.width
        && lhsOffset.height == rhsOffset.height
    default:
      false
    }
  }

  public func hash(into hasher: inout Hasher) {
    switch self {
    case let .absolute(point):
      hasher.combine(0)
      hasher.combine(point.x)
      hasher.combine(point.y)
    case let .relative(unitPoint, offset):
      hasher.combine(1)
      hasher.combine(unitPoint.x)
      hasher.combine(unitPoint.y)
      hasher.combine(offset.width)
      hasher.combine(offset.height)
    }
  }
}

public extension TesseraPlacementPosition {
  static func centered(offset: CGSize = .zero) -> Self { .relative(.center, offset: offset) }
  static func topLeading(offset: CGSize = .zero) -> Self { .relative(.topLeading, offset: offset) }
  static func top(offset: CGSize = .zero) -> Self { .relative(.top, offset: offset) }
  static func topTrailing(offset: CGSize = .zero) -> Self { .relative(.topTrailing, offset: offset) }
  static func leading(offset: CGSize = .zero) -> Self { .relative(.leading, offset: offset) }
  static func trailing(offset: CGSize = .zero) -> Self { .relative(.trailing, offset: offset) }
  static func bottomLeading(offset: CGSize = .zero) -> Self { .relative(.bottomLeading, offset: offset) }
  static func bottom(offset: CGSize = .zero) -> Self { .relative(.bottom, offset: offset) }
  static func bottomTrailing(offset: CGSize = .zero) -> Self { .relative(.bottomTrailing, offset: offset) }

  /// Creates an absolute pinned position in canvas coordinates.
  init(_ point: CGPoint) {
    self = .absolute(point)
  }

  /// Creates a relative pinned position inside the canvas.
  init(_ point: UnitPoint, offset: CGSize = .zero) {
    self = .relative(point, offset: offset)
  }
}

/// A fixed view placed once into a tessera canvas.
///
/// Fixed symbols participate in collision checks so generated symbols fill around them.
public struct TesseraPinnedSymbol: Identifiable, @unchecked Sendable {
  /// Stable identity for the pinned symbol.
  public var id: UUID
  /// Center position inside the canvas.
  public var position: TesseraPlacementPosition
  /// Draw order shared with generated and other pinned symbols. Lower values render behind higher values.
  public var zIndex: Double
  /// Rotation applied to drawing and collision checks.
  public var rotation: Angle
  /// Uniform scale applied to drawing and collision checks.
  public var scale: CGFloat
  /// Collision geometry used as an obstacle for generated symbols.
  public var collisionShape: CollisionShape
  /// Optional Make Room behavior applied around this pinned symbol's boundary.
  public var roomEffect: PinnedRoomEffect?
  private let builder: () -> AnyView
  package var imageProvider: (@MainActor (CGFloat) -> TesseraSymbolImage?)?

  /// Offer a ready image at the requested pixels per symbol point, or nil to draw the view.
  public func providingImage(_ image: @escaping @MainActor (CGFloat) -> TesseraSymbolImage?) -> Self {
    var copy = self
    copy.imageProvider = image
    return copy
  }

  package var artworkNaturalSize: (@MainActor () -> CGSize?)?
  package var artworkKey: (@MainActor () -> any Hashable & Sendable)?

  /// Share a drawing across Fit measurements and animated journeys. Only opt in if the returned
  /// value describes all inputs to the view's size and pixels, including its colors.
  ///
  /// If the view has a fixed layout, `naturalSize` can supply its exact unpadded SwiftUI size
  /// in points for new recordings. Include this size in the key. Return `nil` for automatic measurement.
  public func cachingArtwork(
    naturalSize: (@MainActor () -> CGSize?)? = nil,
    by key: @escaping @MainActor () -> some Hashable & Sendable,
  ) -> Self {
    var copy = self
    copy.artworkNaturalSize = naturalSize
    copy.artworkKey = { key() }
    return copy
  }

  /// Optional SDF Make Room wrapping applied around a pinned symbol on fixed canvases.
  public struct PinnedRoomEffect: Hashable, Sendable {
    public var behavior: RoomBehavior
    public var reach: CGFloat
    public var amount: CGFloat

    public init(behavior: RoomBehavior = .flow(), reach: CGFloat = 48, amount: CGFloat = 1) {
      self.behavior = behavior
      self.reach = reach.isFinite ? max(1, reach) : 48
      self.amount = amount.isFinite ? max(0, min(2, amount)) : 1
    }
  }

  public init(
    id: UUID = UUID(),
    position: TesseraPlacementPosition,
    zIndex: Double = 0,
    rotation: Angle = .degrees(0),
    scale: CGFloat = 1,
    collisionShape: CollisionShape,
    roomEffect: PinnedRoomEffect? = nil,
    @ViewBuilder content: @escaping () -> some View,
  ) {
    self.id = id
    self.position = position
    self.zIndex = zIndex
    self.rotation = rotation
    self.scale = scale
    self.collisionShape = collisionShape
    self.roomEffect = roomEffect
    builder = { AnyView(content()) }
  }

  public init(
    id: UUID = UUID(),
    position: CGPoint,
    zIndex: Double = 0,
    rotation: Angle = .degrees(0),
    scale: CGFloat = 1,
    collisionShape: CollisionShape,
    roomEffect: PinnedRoomEffect? = nil,
    @ViewBuilder content: @escaping () -> some View,
  ) {
    self.init(
      id: id,
      position: .absolute(position),
      zIndex: zIndex,
      rotation: rotation,
      scale: scale,
      collisionShape: collisionShape,
      roomEffect: roomEffect,
      content: content,
    )
  }

  public init(
    id: UUID = UUID(),
    position: TesseraPlacementPosition,
    zIndex: Double = 0,
    rotation: Angle = .degrees(0),
    scale: CGFloat = 1,
    approximateSize: CGSize = CGSize(width: 30, height: 30),
    roomEffect: PinnedRoomEffect? = nil,
    @ViewBuilder content: @escaping () -> some View,
  ) {
    let radius = hypot(approximateSize.width, approximateSize.height) / 2
    self.init(
      id: id,
      position: position,
      zIndex: zIndex,
      rotation: rotation,
      scale: scale,
      collisionShape: .circle(center: .zero, radius: radius),
      roomEffect: roomEffect,
      content: content,
    )
  }

  public init(
    id: UUID = UUID(),
    position: CGPoint,
    zIndex: Double = 0,
    rotation: Angle = .degrees(0),
    scale: CGFloat = 1,
    approximateSize: CGSize = CGSize(width: 30, height: 30),
    roomEffect: PinnedRoomEffect? = nil,
    @ViewBuilder content: @escaping () -> some View,
  ) {
    self.init(
      id: id,
      position: .absolute(position),
      zIndex: zIndex,
      rotation: rotation,
      scale: scale,
      approximateSize: approximateSize,
      roomEffect: roomEffect,
      content: content,
    )
  }

  public init(
    id: UUID = UUID(),
    position: PinnedPosition,
    zIndex: Double = 0,
    rotation: Angle = .zero,
    scale: CGFloat = 1,
    collider: Collider = .automatic(size: CGSize(width: 30, height: 30)),
    roomEffect: PinnedRoomEffect? = nil,
    @ViewBuilder content: @escaping () -> some View,
  ) {
    switch collider {
    case let .shape(shape):
      self.init(
        id: id,
        position: position,
        zIndex: zIndex,
        rotation: rotation,
        scale: scale,
        collisionShape: shape,
        roomEffect: roomEffect,
        content: content,
      )
    case let .automatic(size):
      self.init(
        id: id,
        position: position,
        zIndex: zIndex,
        rotation: rotation,
        scale: scale,
        approximateSize: size,
        roomEffect: roomEffect,
        content: content,
      )
    }
  }

  public static func absolute(
    _ point: CGPoint,
    zIndex: Double = 0,
    rotation: Angle = .zero,
    scale: CGFloat = 1,
    collider: Collider = .automatic(size: CGSize(width: 30, height: 30)),
    roomEffect: PinnedRoomEffect? = nil,
    @ViewBuilder content: @escaping () -> some View,
  ) -> Self {
    .init(
      id: UUID(),
      position: .absolute(point),
      zIndex: zIndex,
      rotation: rotation,
      scale: scale,
      collider: collider,
      roomEffect: roomEffect,
      content: content,
    )
  }

  package func makeView() -> some View {
    builder()
  }

  package func resolvedPosition(in canvasSize: CGSize) -> CGPoint {
    position.resolvedPoint(in: canvasSize)
  }
}
