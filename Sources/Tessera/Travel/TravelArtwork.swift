// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore

/// One drawing at radius 1, with what matching needs to know about it and the round drop it can gather into.
final class TravelArtwork: Sendable {
  typealias Point = SIMD2<Double>

  /// One piece in one ink. Holes follow the outline they belong to and wind the other way.
  struct Part: Hashable {
    var rings: [[Point]]
    /// The ink, or the average of its gradient.
    var color: SIMD4<Double>
    var shade: TravelShade?
  }

  /// How large the drop is, and the ink it consists of.
  struct Drop {
    var radius: Double
    var ink: SIMD4<Double>
  }

  let parts: [Part]
  /// Artwork without outlines, such as a photo. Lies under the parts.
  let picture: TravelPicture?
  /// Half its size in points, measured from its center.
  let radius: Double
  /// How many turns within a circle look the same.
  let turns: Int
  /// Turning the mirror image by this much gives the artwork again. `nil` when its two sides differ.
  let mirrorTurn: Double?
  let drop: Drop
  /// The parts once they have gathered into the drop, with as many points as `denseParts`.
  let gathered: [Part]
  let denseParts: [Part]
  /// The color that covers the most area, as OKLab.
  let ink: SIMD3<Double>

  /// The outline seen from the center in 48 directions.
  private let profile: [Double]
  /// Tells shapes apart, whatever their colors.
  private let signature: [SIMD4<Double>]

  /// `nil` when the drawing leaves no mark.
  convenience init?(_ parts: [Part]) {
    let radius = parts.lazy.flatMap(\.rings).joined().map { ($0 * $0).sum().squareRoot() }.max() ?? 0
    guard radius > 0 else { return nil }

    let scale = 1 / radius
    self.init(radius: radius, parts: parts.flatMap { part in
      Self.islands(part.rings.map { $0.map { $0 * scale } }).map {
        Part(rings: $0, color: part.color, shade: part.shade?.scaled(by: scale))
      }
    })
  }

  convenience init(picture: TravelPicture) {
    var picture = picture
    let radius = max(picture.reach.x, picture.reach.y, 0.001)
    picture.reach /= radius
    let x = picture.reach.x, y = picture.reach.y
    let frame = Part(rings: [[Point(-x, -y), Point(x, -y), Point(x, y), Point(-x, y)]], color: picture.ink)
    self.init(radius: radius, parts: [frame], picture: picture)
  }

  /// - Parameters:
  ///   - original: The drawing this one shows in part, because its new ink had only spread halfway. It still counts as
  ///     the same shape.
  ///   - filling: The same shape in that new ink.
  ///   - isPassing: Caught between two shapes. It never looks like anything else, so nobody has to compare it.
  init(
    radius: Double, parts: [Part], picture: TravelPicture? = nil, original: TravelArtwork? = nil,
    filling: TravelArtwork? = nil, isPassing: Bool = false,
  ) {
    self.radius = radius
    self.picture = picture

    // Without the frame, pictures have no outline of their own.
    self.parts = picture == nil ? parts : []
    profile = original?.profile ?? Self.profile(of: parts)
    signature = original?.signature ?? parts.map(Self.signature)
    let areas = parts.map { abs($0.rings.reduce(0) { $0 + TravelOutlines.area($1) }) }
    ink = areas.indices.max { areas[$0] < areas[$1] }.map { TravelInk.lab(parts[$0].color) } ?? .zero

    // Both inks show at once, and the new one may face a direction where the old one didn't.
    if let original {
      turns = Self.commonDivisor(original.turns, filling?.turns ?? original.turns)
      mirrorTurn = filling == nil || filling?.mirrorTurn == original.mirrorTurn ? original.mirrorTurn : nil
    } else if isPassing || picture != nil {
      turns = 1
      mirrorTurn = nil
    } else {
      (turns, mirrorTurn) = Self.symmetry(of: parts)
    }

    if let picture {
      let area = picture.cover * 4 * picture.reach.x * picture.reach.y
      let drop = Drop(radius: (area / .pi).squareRoot().clamped(to: 0.3...0.8), ink: picture.ink)
      let circle = (0..<48).map { step -> Point in
        let angle = Double(step) / 48 * 2 * .pi
        return Point(cos(angle), sin(angle)) * drop.radius
      }
      self.drop = drop
      // No outline to bend. A window closes around the picture while its main ink spreads from the middle.
      denseParts = [Part(rings: [circle.map { $0 * 0.02 }], color: picture.ink)]
      gathered = [Part(rings: [circle], color: picture.ink)]
    } else {
      let dense = parts.map { Part(rings: $0.rings.map(TravelOutlines.dense), color: $0.color, shade: $0.shade) }
      denseParts = dense
      (drop, gathered) = Self.gather(dense)
    }
  }

  /// Approximate retained storage for the reader, including the two outlines
  /// interpolated during a journey. Count only when a drawing enters the cache.
  var estimatedBytes: Int {
    var bytes = profile.capacity * MemoryLayout<Double>.stride + signature.capacity * MemoryLayout<SIMD4<Double>>.stride
    if let image = picture?.image { bytes += image.bytesPerRow * image.height }
    for pieces in [parts, denseParts, gathered] {
      bytes += pieces.capacity * MemoryLayout<Part>.stride
      for piece in pieces {
        bytes += (piece.shade?.stops.capacity ?? 0) * MemoryLayout<TravelShade.Stop>.stride
        bytes += piece.rings.capacity * MemoryLayout<[Point]>.stride
        for ring in piece.rings { bytes += ring.capacity * MemoryLayout<Point>.stride }
      }
    }
    return bytes
  }

  // MARK: - Gathering

  /// What to draw when the artwork has gathered by `share`, from 0 to 1. Both ends are exact.
  func parts(gatheredBy share: Double) -> [Part] {
    if share <= 0 { return parts }
    return zip(denseParts, gathered).map { first, last in
      Part(
        rings: zip(first.rings, last.rings).map { from, to in zip(from, to).map { $0 + ($1 - $0) * share } },
        color: TravelInk.mix(first.color, last.color, share),
        shade: first.shade.flatMap { share < 1 ? $0.mixed(with: last.color, share) : nil },
      )
    }
  }

  /// The radius of the round window a picture shows through, or `nil` when it is out of sight.
  func window(gatheredBy share: Double) -> Double? {
    if share <= 0 { return .infinity }
    return share < 1 ? 1.45 * (1 - share) + drop.radius * 0.98 * share : nil
  }

  /// Bends every outline into one round drop of the main ink. Round has no direction, so a drop can open again as
  /// anything, at any angle.
  private static func gather(_ parts: [Part]) -> (Drop, [Part]) {
    let areas = parts.map { abs(TravelOutlines.area($0.rings[0])) }
    let centers = parts.map { TravelOutlines.center(of: $0.rings[0]) }
    let hasSolidInk = parts.contains { $0.color.w > 0.6 }
    let isDetail = parts.indices.map { index in
      // Shadows and glows fade away under the shape that casts them.
      if hasSolidInk, parts[index].color.w <= 0.6 { return true }
      // What lies on top of something bigger is a detail.
      return (0..<index).contains {
        areas[$0] > areas[index] * 1.2 && TravelOutlines.contains(parts[$0].rings[0], centers[index])
      }
    }
    // Stripes and petals add up, so the ink that covers the most wins.
    var totals: [SIMD4<Double>: Double] = [:]
    for index in parts.indices where !isDetail[index] {
      // A printed shadow is as large as its shape, but hardly any of it shows.
      let isCovered = parts.indices.dropFirst(index + 1).contains {
        areas[$0] > areas[index] * 0.7 && TravelOutlines.contains(parts[$0].rings[0], centers[index])
      }
      totals[parts[index].color, default: 0] += areas[index] * (isCovered ? 0.1 : 1)
    }
    let ink = totals.max { ($0.value, $0.key.x) < ($1.value, $1.key.x) }?.key ?? SIMD4(0, 0, 0, 1)
    let area = zip(areas, isDetail).reduce(0) { $0 + ($1.1 ? 0 : $1.0) }
    let drop = Drop(radius: (area / .pi).squareRoot().clamped(to: 0.3...0.8), ink: ink)

    return (drop, parts.indices.map { index in
      let rings = parts[index].rings
      if isDetail[index] {
        let end = centers[index] * 0.35
        return Part(rings: rings.map { Array(repeating: end, count: $0.count) }, color: parts[index].color,
                    shade: parts[index].shade)
      }
      return Part(rings: rings.enumerated().map { number, ring in
        number == 0
          ? TravelOutlines.circle(for: ring, radius: drop.radius)
          : Array(repeating: TravelOutlines.center(of: ring) * 0.3, count: ring.count)
      }, color: ink)
    })
  }

  // MARK: - Comparing

  func isSameShape(as other: TravelArtwork) -> Bool {
    if self === other { return true }
    if picture != nil || other.picture != nil { return picture?.id == other.picture?.id }
    guard signature.count == other.signature.count else { return false }

    return zip(signature, other.signature).allSatisfy { a, b in
      abs(a.x - b.x) < 0.03 && abs(a.y - b.y) < 0.03 && abs(a.z - b.z) < 0.03 && a.w == b.w
    }
  }

  /// Whether the two draw the same thing, so nothing has to change on the way.
  func looksLike(_ other: TravelArtwork) -> Bool {
    self === other || (isSameShape(as: other) && (picture != nil || parts == other.parts))
  }

  /// 0 for the same outline, about 1 for a disc and a thin line.
  func difference(from other: TravelArtwork) -> Double {
    if isSameShape(as: other) { return 0 }

    var best = Double.infinity
    for shift in stride(from: 0, to: 48, by: 4) {
      var sum = 0.0
      for index in 0..<48 {
        let step = profile[index] - other.profile[(index + shift) % 48]
        sum += step * step
      }
      best = min(best, sum)
    }
    return 0.25 + (best / 48).squareRoot() + 0.03 * Double(min(8, abs(parts.count - other.parts.count)))
  }

  private static func signature(of part: Part) -> SIMD4<Double> {
    let area = part.rings.reduce(0) { $0 + abs(TravelOutlines.area($1)) }
    let points = part.rings.joined()
    let center = points.reduce(Point.zero, +) / Double(max(1, points.count))
    return SIMD4(area, center.x, center.y, Double(part.rings.count))
  }

  private static func profile(of parts: [Part]) -> [Double] {
    var profile = [Double](repeating: 0, count: 48)
    for point in parts.lazy.flatMap(\.rings).joined() {
      let angle = atan2(point.y, point.x) / (2 * .pi) * 48
      let index = ((Int(angle.rounded()) % 48) + 48) % 48
      profile[index] = max(profile[index], (point * point).sum().squareRoot())
    }
    guard profile.contains(where: { $0 > 0 }) else { return profile }

    // Long straight sides skip directions. Fill them from their neighbors.
    for index in profile.indices where profile[index] == 0 {
      var left = 1, right = 1
      while left < 48, profile[(index - left + 48) % 48] == 0 { left += 1 }
      while right < 48, profile[(index + right) % 48] == 0 { right += 1 }
      let first = profile[(index - left + 48) % 48], last = profile[(index + right) % 48]
      profile[index] = (first * Double(right) + last * Double(left)) / Double(left + right)
    }
    return profile
  }

  /// Which turns and mirror images look the same.
  private static func symmetry(of parts: [Part]) -> (turns: Int, mirrorTurn: Double?) {
    let samples = parts.map { part in part.rings.flatMap { TravelOutlines.resample($0, count: 24) } }
    let byInk = Dictionary(grouping: parts.indices) { parts[$0].color }
    func matches(_ map: (Point) -> Point) -> Bool {
      func hasSameShade(_ index: Int, _ other: Part) -> Bool {
        guard let shade = parts[index].shade, let second = other.shade else {
          return parts[index].shade == other.shade
        }

        return shade.looksLike(second, after: map)
      }
      var images: [Int?] = []
      for (index, part) in samples.enumerated() {
        let options = byInk[parts[index].color, default: []].filter { hasSameShade(index, parts[$0]) }
        var previous: Int?
        var split = false
        for sample in part {
          let moved = map(sample)
          // Any part of the same color may take over. Neighboring samples usually stay on one piece.
          if let previous, TravelOutlines.isNear(parts[previous].rings, moved) { continue }

          guard let found = options.first(where: { TravelOutlines.isNear(parts[$0].rings, moved) })
          else { return false }

          if previous != nil { split = true }
          previous = found
        }
        // When the first matching piece held every sample, it already won the ordered search.
        // Otherwise one piece may still hold the whole outline, even if its neighbors helped.
        if split || previous == nil {
          previous = options.first { other in part.allSatisfy { TravelOutlines.isNear(parts[other].rings, map($0)) } }
        }
        images.append(previous)
      }
      return TravelOutlines.keepsOrder(parts, images: images)
    }
    func rotation(_ angle: Double) -> (Point) -> Point {
      let c = cos(angle), s = sin(angle)
      return { Point(c * $0.x - s * $0.y, s * $0.x + c * $0.y) }
    }
    var turns = [12, 10, 9, 8, 7, 6, 5, 4, 3, 2].first { matches(rotation(2 * .pi / Double($0))) } ?? 1
    if turns == 12, matches(rotation(0.1)), matches(rotation(0.23)) { turns = 360 }
    let mirrorTurn = stride(from: 0.0, to: 360, by: 7.5).lazy.map { $0 * .pi / 180 }.first { angle in
      let turn = rotation(angle)
      return matches { turn(Point(-$0.x, $0.y)) }
    }
    return (turns, mirrorTurn)
  }

  private static func commonDivisor(_ a: Int, _ b: Int) -> Int { b == 0 ? a : commonDivisor(b, a % b) }

  /// Splits artwork into outlines, each followed by its own holes.
  static func islands(_ rings: [[Point]]) -> [[[Point]]] {
    guard rings.count > 1 else {
      return rings.map { [TravelOutlines.area($0) < 0 ? $0.reversed() : $0] }
    }

    let sizes = rings.map { abs(TravelOutlines.area($0)) }
    let order = rings.indices.sorted { sizes[$0] > sizes[$1] }
    var depths: [Int: Int] = [:], result: [Int: [[Point]]] = [:], roots: [Int] = []
    for (position, index) in order.enumerated() {
      let parent = order[..<position].last { TravelOutlines.contains(rings[$0], rings[index][0]) }
      let depth = parent.map { depths[$0, default: 0] + 1 } ?? 0
      depths[index] = depth
      let isForward = TravelOutlines.area(rings[index]) > 0
      if depth.isMultiple(of: 2) {
        roots.append(index)
        result[index] = [isForward ? rings[index] : rings[index].reversed()]
      } else if let parent {
        result[parent]?.append(isForward ? rings[index].reversed() : rings[index])
      }
    }
    return roots.sorted().compactMap { result[$0] }
  }
}

extension Comparable {
  func clamped(to range: ClosedRange<Self>) -> Self { min(range.upperBound, max(range.lowerBound, self)) }
}

/// A gradient in the artwork's own units.
struct TravelShade: Hashable {
  struct Stop: Hashable {
    var color: SIMD4<Double>
    var location: Double
  }

  var isRadial: Bool
  var start: SIMD2<Double>
  var end: SIMD2<Double>
  var startRadius = 0.0
  var endRadius = 0.0
  var stops: [Stop]

  func scaled(by scale: Double) -> Self {
    var copy = self
    copy.start *= scale
    copy.end *= scale
    copy.startRadius *= scale
    copy.endRadius *= scale
    return copy
  }

  /// Whether this gradient turns into `other` when every point moves by `map`.
  func looksLike(_ other: Self, after map: (SIMD2<Double>) -> SIMD2<Double>) -> Bool {
    func isNear(_ point: SIMD2<Double>, _ target: SIMD2<Double>) -> Bool {
      let way = map(point) - target
      return (way * way).sum() < 0.02 * 0.02
    }
    return isRadial == other.isRadial && stops == other.stops && isNear(start, other.start) && isNear(end, other.end)
      && abs(startRadius - other.startRadius) < 0.02 && abs(endRadius - other.endRadius) < 0.02
  }

  /// The same gradient with every stop part of the way to a single ink.
  func mixed(with ink: SIMD4<Double>, _ share: Double) -> Self {
    var copy = self
    for index in copy.stops.indices { copy.stops[index].color = TravelInk.mix(stops[index].color, ink, share) }
    return copy
  }
}

/// Artwork without outlines. It travels as it is, and gathers behind a closing circle.
struct TravelPicture: @unchecked Sendable {
  var image: CGImage
  /// Half its size.
  var reach: SIMD2<Double>
  var id: Int
  var ink: SIMD4<Double>
  /// The share of its frame that has any ink.
  var cover: Double

  init(_ image: CGImage, size: CGSize) {
    self.image = image
    reach = SIMD2(size.width, size.height) / 2
    let side = 24
    let pixels = ArtworkRecorder.pixels(width: side, height: side) { context in
      context.interpolationQuality = .medium
      context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
    }
    var hasher = Hasher()
    hasher.combine(pixels)
    hasher.combine(image.width)
    hasher.combine(image.height)
    id = hasher.finalize()

    // The most common ink. An average of the whole picture would be mud.
    var groups: [SIMD3<Int>: SIMD4<Double>] = [:], total = 0.0
    // A soft shadow can cover more than the shape that casts it.
    let hasSolidInk = stride(from: 3, to: pixels.count, by: 4).count { pixels[$0] > 200 } > 20
    for index in stride(from: 0, to: pixels.count, by: 4) where pixels[index + 3] > (hasSolidInk ? 200 : 24) {
      let color = SIMD4(
        Double(pixels[index]), Double(pixels[index + 1]), Double(pixels[index + 2]), Double(pixels[index + 3]),
      ) / 255
      total += color.w
      let step = SIMD3(color.x, color.y, color.z) / color.w * 3.99
      groups[SIMD3(Int(step.x), Int(step.y), Int(step.z)), default: .zero] += color
    }
    let main = groups.values.max { ($0.w, $0.x) < ($1.w, $1.x) } ?? SIMD4(0, 0, 0, 1)
    ink = SIMD4(main.x / main.w, main.y / main.w, main.z / main.w, 1)
    cover = total / Double(side * side)
  }
}
