// By Dennis Müller

import Foundation
import TesseraCore
import TesseraPlacementEngines

/// Chooses tile colors that keep every shape readable.
struct FitInks {
  let fit: PatternFit
  /// The main colors of every shape in the pattern.
  let shapes: [[FitShape.Share]]
  /// One color all paper tiles can share, when there is one that suits every shape.
  private let sharedPaper: VectorGraphic.RGBA?
  /// Whether every shape has enough of a second color to be seen on its main one.
  private let growsSolid: Bool
  private let choices: [VectorGraphic.RGBA]
  /// The one color of a dot screen or line work, as different from the shapes as the palette allows.
  private let print: VectorGraphic.RGBA
  let lead: VectorGraphic.RGBA

  /// `areas` is how much of the canvas each shape covers.
  init(fit: PatternFit, shapes: [[FitShape.Share]], areas: [Double]) {
    self.fit = fit
    self.shapes = shapes
    var choices: [VectorGraphic.RGBA] = []
    for ink in fit.inks.isEmpty ? shapes.compactMap(\.first?.color) : fit.inks
      where !choices.contains(where: { $0.difference(to: ink) < 0.03 }) {
      var solid = ink
      solid.alpha = 1
      choices.append(solid)
    }
    self.choices = choices
    growsSolid = shapes.allSatisfy { colors in
      guard let main = colors.first?.color else { return true }

      return colors.reduce(0) { $0 + ($1.color.difference(to: main) >= Self.readable ? $1.amount : 0) } >= 0.2
    }
    let darkest = choices.min { $0.lightness < $1.lightness }
    if case let .color(ink) = fit.ink { lead = ink } else { lead = darkest.map { $0.lightness < 0.27 ? $0 : $0.mixed(
      with: Self.black,
      1 - 0.2 / $0.lightness,
    ) } ?? Self.black }
    let covered = max(areas.reduce(0, +), 1e-9)
    let clearest = Self.selectClearestInk(
      from: choices,
      ground: fit.ground,
      shapes: shapes,
      areas: areas,
      covered: covered,
    )
    // A shape in the very same color would get lost, so it stays brighter than what runs around it.
    let isTaken = shapes.contains { colors in
      colors.first.map { $0.amount > 0.6 && $0.color.difference(to: clearest) < 0.08 } ?? false
    }
    print = isTaken ? fit.ground.washed(with: clearest, 0.68) : clearest
    sharedPaper = Self.selectSharedPaper(from: choices, ground: fit.ground, shapes: shapes)
  }

  private static func selectClearestInk(
    from choices: [VectorGraphic.RGBA],
    ground: VectorGraphic.RGBA,
    shapes: [[FitShape.Share]],
    areas: [Double],
    covered: Double,
  ) -> VectorGraphic.RGBA {
    var bestInk: VectorGraphic.RGBA?
    var bestScore = -Double.infinity
    for ink in choices where ink.difference(to: ground) >= 0.1 {
      let score = inkStrength(ink, ground: ground, shapes: shapes, areas: areas, covered: covered)
      if bestInk == nil || score > bestScore {
        bestInk = ink
        bestScore = score
      }
    }
    if let bestInk {
      return bestInk
    }
    let fallbackTarget = ground.lightness > 0.5 ? Self.black : VectorGraphic.RGBA(red: 1, green: 1, blue: 1)
    return ground.mixed(with: fallbackTarget, 0.4)
  }

  private static func inkStrength(
    _ ink: VectorGraphic.RGBA,
    ground: VectorGraphic.RGBA,
    shapes: [[FitShape.Share]],
    areas: [Double],
    covered: Double,
  ) -> Double {
    var minContrast: Double?
    for shape in shapes {
      let value = Self.contrast(ink, shape)
      minContrast = minContrast.map { min($0, value) } ?? value
    }
    let contrast = minContrast ?? 1

    // Where shapes use the whole palette already, the rarest color leaves the large ones to stand out.
    var lookalikes = 0.0
    for (shape, area) in zip(shapes, areas) {
      var shapeOverlap = 0.0
      for share in shape {
        shapeOverlap += share.amount * max(0, 1 - ink.difference(to: share.color) / 0.2)
      }
      lookalikes += area * shapeOverlap
    }

    // A quiet yellow is brown on a dark ground, where other colors keep glowing.
    let dulls = contrast < 0.08 && ink.isYellow && ground.lightness < 0.6 ? 0.3 : 0
    return min(contrast, 0.2) * 2 + min(ink.difference(to: ground), 0.4) - lookalikes / covered - dulls
  }

  private static func selectSharedPaper(
    from choices: [VectorGraphic.RGBA],
    ground: VectorGraphic.RGBA,
    shapes: [[FitShape.Share]],
  ) -> VectorGraphic.RGBA? {
    var bestInk: VectorGraphic.RGBA?
    var bestContrast = -Double.infinity
    for ink in choices where ink.difference(to: ground) >= 0.1 {
      var minContrast: Double?
      for shape in shapes {
        let value = Self.contrast(ink, shape)
        minContrast = minContrast.map { min($0, value) } ?? value
      }
      let contrast = minContrast ?? 1
      guard contrast >= Self.readable else { continue }

      if bestInk == nil || contrast > bestContrast {
        bestInk = ink
        bestContrast = contrast
      }
    }
    return bestInk
  }

  private static let black = VectorGraphic.RGBA(red: 0.07, green: 0.065, blue: 0.08)
  private static let readable = 0.17

  /// The color of one tile. `shape` tells shapes apart and `set` their copies, which mirrored ones share.
  func ink(for colors: [FitShape.Share], shape: Int, set: Int) -> VectorGraphic.RGBA {
    let main = colors.first?.color ?? Self.black
    switch fit.ink {
    // The chosen color of glass is the lead's.
    case _ where fit.look == .glass || fit.look == .grow: break
    case .automatic: break
    case .shapes: return main.difference(to: fit.ground) >= 0.08 ? main : tint(of: main)
    case let .color(ink): return ink
    }
    switch fit.look {
    case .grow:
      return growsSolid ? main : tint(of: main, 0.42)
    case .echo:
      if main.difference(to: fit.ground) >= 0.12 { return main }
      return best(for: colors, behind: fit.ground) ?? tint(of: main)
    case .dots, .lines, .connect:
      return print
    case .paper:
      return sharedPaper ?? best(for: colors, behind: fit.ground) ?? tint(of: main)
    case .glass:
      let panes = choices
        .filter { Self.contrast($0, colors) >= 0.12 && $0.difference(to: lead) >= 0.18 }
      let variants = panes.count > 1 ? panes : (panes + [tint(of: main), tint(of: main).mixed(with: main, 0.3)])
      // The golden ratio spreads a few colors evenly, whatever the number of copies in a row.
      let share = (Double(set) * 0.618_034).truncatingRemainder(dividingBy: 1)
      return variants[(shape + Int(share * Double(variants.count))) % variants.count]
    }
  }

  private func best(for colors: [FitShape.Share], behind ground: VectorGraphic.RGBA) -> VectorGraphic.RGBA? {
    choices
      .filter { $0.difference(to: ground) >= 0.1 }
      .map { ($0, Self.contrast($0, colors)) }
      .filter { $0.1 >= Self.readable }
      .max { $0.1 < $1.1 }?.0
  }

  /// A quiet version of a shape's own color, for shapes that already use the whole palette.
  private func tint(of color: VectorGraphic.RGBA, _ share: Double = 0.26) -> VectorGraphic.RGBA {
    let paper = fit.ground.lightness
    return color.difference(to: fit.ground) >= 0.12
      ? fit.ground.washed(with: color, share)
      : fit.ground.mixed(with: paper > 0.5 ? Self.black : .init(red: 1, green: 1, blue: 1), 0.16)
  }

  /// How far `ink` stays from every color in the artwork.
  private static func contrast(_ ink: VectorGraphic.RGBA, _ colors: [FitShape.Share]) -> Double {
    colors.map { ink.difference(to: $0.color) }.min() ?? 1
  }
}

// MARK: - Perceived color

extension VectorGraphic.RGBA {
  /// Perceived lightness, from 0 to 1.
  var lightness: Double { oklab.x }

  var isYellow: Bool {
    let color = oklab
    return hypot(color.y, color.z) > 0.08 && (1.0...2.0).contains(atan2(color.z, color.y))
  }

  /// Perceived difference to another color. About 0.02 is just noticeable, and black to white is 1.
  func difference(to other: Self) -> Double {
    Self.oklabDifference(oklab, other.oklab)
  }

  static func oklabDifference(_ first: SIMD3<Double>, _ second: SIMD3<Double>) -> Double {
    let delta = first - second
    return (delta * delta).sum().squareRoot()
  }

  func mixed(with other: Self, _ share: Double) -> Self {
    let share = max(0, min(1, share))
    return Self(
      red: red + (other.red - red) * share, green: green + (other.green - green) * share,
      blue: blue + (other.blue - blue) * share,
    )
  }

  /// The color halfway in between as people see it, which stays clearer than the average of both.
  func blended(with other: Self, _ share: Double) -> Self {
    Self(oklab: oklab + (other.oklab - oklab) * share).clamped
  }

  /// A thin coat of another color on this one. It stays as rich as real ink would, where plain mixing turns yellow on
  /// a dark ground into mud.
  func washed(with ink: Self, _ share: Double) -> Self {
    let ground = oklab, color = ink.oklab
    let chroma = hypot(color.y, color.z), quiet = hypot(ground.y, ground.z)
    // Cream and gray have hardly a color of their own, so they take on the ground's.
    let vivid = min(1, max(0, chroma - 0.05) / 0.06)
    guard vivid > 0 else { return mixed(with: ink, share) }

    let lightness = ground.x + (color.x - ground.x) * share
    var hue = atan2(color.z, color.y)
    // Dark yellow looks olive, so it leans towards amber the darker it gets.
    let yellow = 1.75, amber = 0.95
    if hue > amber, hue < yellow + 0.25 {
      hue -= (hue - amber) * min(1, max(0, color.x - lightness) / 0.4) * 0.75
    }
    var strength = quiet + (chroma - quiet) * share.squareRoot()
    // Less color where the screen can't show as much.
    for _ in 0..<12 {
      let result = Self(oklab: SIMD3(lightness, cos(hue) * strength, sin(hue) * strength))
      if [result.red, result.green, result.blue].allSatisfy({ (-0.001...1.001).contains($0) }) {
        return mixed(with: ink, share).mixed(with: result.clamped, vivid)
      }
      strength *= 0.9
    }
    return mixed(with: ink, share)
  }

  private var clamped: Self {
    Self(red: min(1, max(0, red)), green: min(1, max(0, green)), blue: min(1, max(0, blue)))
  }

  private init(oklab: SIMD3<Double>) {
    func cube(_ value: Double) -> Double { value * value * value }
    func encoded(_ value: Double) -> Double {
      value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
    }
    let l = cube(oklab.x + 0.3963377774 * oklab.y + 0.2158037573 * oklab.z)
    let m = cube(oklab.x - 0.1055613458 * oklab.y - 0.0638541728 * oklab.z)
    let s = cube(oklab.x - 0.0894841775 * oklab.y - 1.2914855480 * oklab.z)
    self.init(
      red: encoded(4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s),
      green: encoded(-1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s),
      blue: encoded(-0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s),
    )
  }

  /// Björn Ottosson's Oklab: lightness, green to red, blue to yellow.
  var oklab: SIMD3<Double> {
    func linear(_ value: Double) -> Double {
      value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    let r = linear(red), g = linear(green), b = linear(blue)
    let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
    let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
    let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
    return SIMD3(
      0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s,
      1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s,
      0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s,
    )
  }
}
