// By Dennis Müller

import CoreGraphics
import SwiftUI

/// Grows the space around every shape into a tile, from a loose outline to a pattern that interlocks completely.
///
/// Fit works with every placement and symmetry, and the artwork itself never bends. Tiles lie below all layers.
/// Shapes that already fill their cell leave little room for them.
public struct PatternFit: Hashable, Sendable {
  public enum Look: String, CaseIterable, Codable, Sendable {
    /// Every shape sits on its own piece of cut paper.
    case paper
    /// Each shape's own ink spreads until it meets its neighbors, as a lighter wash where the shape would disappear.
    case grow
    /// Colored panes held by dark lead.
    case glass
    /// Lines that repeat each shape's outline into the open space.
    case echo
    /// A printed dot screen that fades out towards the shapes.
    case dots
    /// One line through the middle of the space between neighbors.
    case lines

    /// Whether tiles come as close to each other as the shapes do, so the shapes have to keep their distance.
    var needsRoomBetweenShapes: Bool {
      switch self {
      case .paper, .grow, .glass: true
      case .echo, .dots, .lines: false
      }
    }
  }

  public var look: Look
  /// How much of the open space the tiles fill, from 0 (none) to 1 (all of it).
  public var amount: Double
  /// The width of the space between neighboring tiles or of a line, or the distance between dots, in points.
  ///
  /// Scatter keeps shapes at least as far apart as their tiles, so those never pinch the artwork.
  public var gap: CGFloat
  /// Colors tiles may use. Each shape gets one that stands out from its artwork. Without any, tiles use the shapes'
  /// own colors.
  public var inks: [VectorGraphic.RGBA]
  /// The color behind the pattern, which tiles have to stand out from. Defaults to white.
  public var ground: VectorGraphic.RGBA

  public init(
    look: Look = .paper,
    amount: Double = 1,
    gap: CGFloat = 5,
    inks: [VectorGraphic.RGBA] = [],
    ground: VectorGraphic.RGBA = .init(red: 1, green: 1, blue: 1),
  ) {
    self.look = look
    self.amount = amount.isFinite ? max(0, min(1, amount)) : 1
    self.gap = gap.isFinite ? max(0, min(200, gap)) : 5
    self.inks = inks
    self.ground = ground
  }
}
