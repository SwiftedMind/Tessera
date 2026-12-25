// By Dennis Müller

import CoreGraphics

/// How independent motifs respond around a `BoundarySDF` protected area.
public enum RoomBehavior: Hashable, Sendable {
  /// Sweeps motifs smoothly along the contour normal and tangent, resolving neighbor collisions.
  case flow(movement: CGFloat = 1, bend: CGFloat = 0.86)
  /// Keeps centers anchored while tapering scale and opacity cleanly to the exact silhouette.
  case shrink
  /// Pulls nearby motifs onto the outer rim iso-contour and aligns them tangentially like a wreath or garland.
  /// `blend` (`0...1`) smoothly interpolates from Flow (`0`) to a full decorative Garland wreath (`1`).
  case garland(rimAttraction: CGFloat = 0.82, alignTangent: Bool = true, blend: CGFloat = 1)
  /// Keeps motif geometry in place while softly fading opacity inside the contour.
  case veil(minimumOpacity: CGFloat = 0.12)
}

/// One arbitrary signed-distance protected region for SDF-native Make Room.
public struct SDFRoomRegion: Hashable, Sendable {
  public var boundary: BoundarySDF
  public var reach: CGFloat
  public var amount: CGFloat
  public var behavior: RoomBehavior

  public init(
    boundary: BoundarySDF,
    reach: CGFloat = 64,
    amount: CGFloat = 1,
    behavior: RoomBehavior = .flow(),
  ) {
    self.boundary = boundary
    self.reach = reach.isFinite ? max(1, reach) : 64
    self.amount = amount.isFinite ? max(0, min(2, amount)) : 1
    self.behavior = behavior
  }
}
