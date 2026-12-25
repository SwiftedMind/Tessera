// By Dennis Müller

import CoreGraphics

package enum SVGNumber {
  package static func format(_ value: CGFloat, precision: Int) -> String {
    guard value.isFinite else { return "0" }

    let unit = [1, 10, 100, 1000, 10000][max(0, min(4, precision))]
    let scaled = Int((abs(Double(value)) * Double(unit)).rounded())
    guard scaled > 0 else { return "0" }

    var text = value < 0 ? "-" : ""
    text += String(scaled / unit)
    var rest = scaled % unit
    if rest > 0 {
      text += "."
      var place = unit / 10
      while rest > 0 {
        text += String(rest / place)
        rest %= place
        place /= 10
      }
    }
    return text
  }
}
