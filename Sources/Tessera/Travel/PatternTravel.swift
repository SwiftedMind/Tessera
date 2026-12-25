// By Dennis Müller

import Foundation
import TesseraCore

/// A journey from one pattern to any other: every shape travels to its place in the new pattern.
///
/// Shapes that stay themselves move, turn, grow and take on their new ink. A shape that becomes another gathers into a
/// round drop of its ink, lets the new ink rise inside, and opens as the new shape. Whatever has no counterpart slips
/// under a neighbor or out from under one.
///
/// ```swift
/// let reader = TravelReader()
/// guard let old = await reader.scene(of: before), let new = await reader.scene(of: after),
///       let travel = PatternTravel(from: old, to: new), travel.objection() == nil else { return }
///
/// Canvas { context, size in
///   travel.draw(in: context, size: size, at: progress)
/// }
/// ```
///
/// Preparing a journey decides which shape goes where, and can run in the background. After that, a picture depends on
/// nothing but its progress. It can follow a finger, change direction at any point, and both ends are the exact
/// patterns.
public struct PatternTravel: Sendable {
  typealias Point = SIMD2<Double>

  /// When each shape sets off.
  public enum Pace: Sendable {
    /// Every shape follows progress directly, for a finger.
    case together
    /// A wave that takes `share` of the time to cross. `origin` is measured from the center of the view, in repeats of
    /// `repeatSize`.
    case wave(origin: SIMD2<Double>, share: Double)
  }

  /// Why an ordinary crossfade suits a change better than a journey.
  public enum Objection: String, Sendable {
    /// Every shape stays as it is. Only its ink changes.
    case onlyInk
    /// The repeats have such different proportions that the whole page would stretch.
    case stretch
    /// Most shapes have no counterpart. The page would empty before it fills again.
    case mostlyNew
    /// Too fine to follow a single shape.
    case tooFine
  }

  enum Role: Sendable { case travel, split, merge, bloom, fold }

  /// What decides which shape lies on top. Higher ones do.
  struct Rank: Sendable {
    /// Repeats of a grid lie on each other from top left to bottom right.
    struct Row: Sendable {
      var spread: Double
      /// From where the shape is to where it counts, measured in repeats. Not zero once a journey was cut short.
      var offset = Point.zero
    }

    var base: Double
    var rows: [Row] = []
    /// How many repeats a block holds.
    var repeats = Point(1, 1)

    /// - Parameter position: Where the repeat is, measured in blocks.
    func value(at position: Point) -> Double {
      rows.reduce(base) { value, row in
        let point = position * repeats + row.offset
        let place = point.y * 64 + point.x
        return value + row.spread * (0.5 + 0.49 * place / (1 + abs(place)))
      }
    }

    /// The part of this rank that is left at `share`, for a shape that moved on from `old` to `new`.
    func part(_ share: Double, movedFrom old: Point, to new: Point) -> Rank {
      Rank(base: base * share, rows: share == 0 ? [] : rows.map {
        Row(spread: $0.spread * share, offset: old * repeats + $0.offset - new)
      })
    }
  }

  /// The way of one shape. Positions are unit coordinates measured from the center of the repeat.
  struct Track: Sendable {
    var role: Role
    /// Back to front. Shapes only change order within their layer.
    var layer: Int
    var artwork: TravelArtwork
    /// Set when it changes on the way, into other ink or another shape.
    var next: TravelArtwork?
    /// Gathers into a drop halfway. Otherwise the new ink spreads inside the shape as it is.
    var isDrop = false
    var from: Point
    var way: Point
    /// Sideways bow, already mirrored where a symmetry asks for it.
    var bow: Double
    var angle: Double
    var turn = 0.0
    /// Where the second shape faces.
    var nextAngle = 0.0
    var fromScale: Point
    var toScale: Point
    var fromOpacity: Double
    var toOpacity: Double
    var fromRank: Rank
    var toRank: Rank
    var fromBlend = TesseraBlendMode.normal
    var toBlend = TesseraBlendMode.normal
    var momentum = Point.zero

    var to: Point { from + way }
  }

  let wraps: Bool
  /// One block that holds whole repeats of either pattern.
  let fromSize: Point
  let toSize: Point
  let tracks: [Track]
  /// How strong each finished layer is at either end.
  let layerOpacities: [(from: Double, to: Double)]
  let drawings = TravelDrawings()

  /// Prepares the way from one pattern to another.
  ///
  /// Returns `nil` when only one of them repeats, or when two that don't repeat differ in proportions.
  public init?(from old: TravelScene, to new: TravelScene) {
    guard old.wraps == new.wraps, !old.bodies.isEmpty, !new.bodies.isEmpty else { return nil }

    var planner = TravelPlanner(from: old, to: new)
    if !new.wraps {
      guard planner.stretch < 0.02 else { return nil }
    }
    tracks = planner.tracks()
    // A layer only one pattern has comes and goes shape by shape.
    let from = old.layerOpacities, to = new.layerOpacities
    layerOpacities = (0..<max(from.count, to.count)).map { layer in
      (from.indices.contains(layer) ? from[layer] : to[layer], to.indices.contains(layer) ? to[layer] : from[layer])
    }
    wraps = new.wraps
    fromSize = planner.fromSize
    toSize = planner.toSize
  }

  /// The size of the area `Pace.wave` measures its origin in.
  public var repeatSize: CGSize { CGSize(width: fromSize.x, height: fromSize.y) }

  /// What speaks against this journey, or `nil` when it's worth taking.
  ///
  /// - Parameter zoom: How many points on screen one point of the pattern covers.
  public func objection(zoom: Double = 1) -> Objection? {
    if stretch > 0.25 { return .stretch }

    let lonely = tracks.count { $0.role == .bloom || $0.role == .fold }
    if Double(lonely) > 0.6 * Double(tracks.count) { return .mostlyNew }
    if (fromSize.x * fromSize.y / Double(tracks.count)).squareRoot() * zoom < 14 { return .tooFine }

    let moves = tracks.contains { track in
      let way = track.way * fromSize, growth = track.toScale - track.fromScale
      return track.isDrop || track.role != .travel || abs(track.turn) > 0.02 || (way * way).sum() > 1
        || (growth * growth).sum() > 0.25
    }
    return moves ? nil : .onlyInk
  }

  private var stretch: Double {
    max(abs(toSize.x / fromSize.x - 1), abs(toSize.y / fromSize.y - 1))
  }
}
