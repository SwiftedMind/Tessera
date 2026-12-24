// By Dennis Müller

import Foundation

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

  init(fit: PatternFit, shapes: [[FitShape.Share]]) {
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
    lead = darkest.map { $0.lightness < 0.27 ? $0 : $0.mixed(with: Self.black, 1 - 0.2 / $0.lightness) } ?? Self.black
    print = choices
      .filter { $0.difference(to: fit.ground) >= 0.1 }
      .max { first, second in
        func strength(_ ink: VectorGraphic.RGBA) -> Double {
          let contrast = shapes.map { Self.contrast(ink, $0) }.min() ?? 1
          // Where shapes use the whole palette already, the rarest color runs into the fewest of them.
          let lookalikes = shapes.joined().reduce(0) { sum, share in
            sum + share.amount * max(0, 1 - ink.difference(to: share.color) / 0.2)
          }
          return min(contrast, 0.2) * 2 + min(ink.difference(to: fit.ground), 0.4)
            - lookalikes / Double(max(1, shapes.count))
        }
        return strength(first) < strength(second)
      } ?? fit.ground.mixed(with: fit.ground.lightness > 0.5 ? Self.black : .init(red: 1, green: 1, blue: 1), 0.4)
    sharedPaper = choices
      .filter { ink in ink.difference(to: fit.ground) >= 0.1 }
      .map { ink in (ink, shapes.map { Self.contrast(ink, $0) }.min() ?? 1) }
      .filter { $0.1 >= Self.readable }
      .max { $0.1 < $1.1 }?.0
  }

  private static let black = VectorGraphic.RGBA(red: 0.07, green: 0.065, blue: 0.08)
  private static let readable = 0.17

  /// The color of one tile. `shape` tells shapes apart and `set` their copies, which mirrored ones share.
  func ink(for colors: [FitShape.Share], shape: Int, set: Int) -> VectorGraphic.RGBA {
    let main = colors.first?.color ?? Self.black
    switch fit.look {
    case .grow:
      return growsSolid ? main : tint(of: main, 0.42)
    case .echo:
      if main.difference(to: fit.ground) >= 0.12 { return main }
      return best(for: colors, behind: fit.ground) ?? tint(of: main)
    case .dots, .lines:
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
      ? fit.ground.mixed(with: color, share)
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

  /// Perceived difference to another color. About 0.02 is just noticeable, and black to white is 1.
  func difference(to other: Self) -> Double {
    let delta = oklab - other.oklab
    return (delta * delta).sum().squareRoot()
  }

  func mixed(with other: Self, _ share: Double) -> Self {
    let share = max(0, min(1, share))
    return Self(
      red: red + (other.red - red) * share, green: green + (other.green - green) * share,
      blue: blue + (other.blue - blue) * share,
    )
  }

  /// Björn Ottosson's Oklab: lightness, green to red, blue to yellow.
  private var oklab: SIMD3<Double> {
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
