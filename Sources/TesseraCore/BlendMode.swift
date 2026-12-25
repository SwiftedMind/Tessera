// By Dennis Müller

import CoreGraphics
import SwiftUI

/// Compositing blend mode applied to a pattern layer or individual symbol.
public enum TesseraBlendMode: String, CaseIterable, Codable, Hashable, Sendable {
  case normal
  case multiply
  case screen
  case overlay
  case darken
  case lighten
  case colorBurn
  case softLight
  case difference
  case destinationOut

  /// Equivalent SwiftUI view blend mode.
  public var swiftUIBlendMode: BlendMode {
    switch self {
    case .normal: .normal
    case .multiply: .multiply
    case .screen: .screen
    case .overlay: .overlay
    case .darken: .darken
    case .lighten: .lighten
    case .colorBurn: .colorBurn
    case .softLight: .softLight
    case .difference: .difference
    case .destinationOut: .destinationOut
    }
  }

  /// Equivalent SwiftUI `GraphicsContext.BlendMode`.
  public var graphicsBlendMode: GraphicsContext.BlendMode {
    switch self {
    case .normal: .normal
    case .multiply: .multiply
    case .screen: .screen
    case .overlay: .overlay
    case .darken: .darken
    case .lighten: .lighten
    case .colorBurn: .colorBurn
    case .softLight: .softLight
    case .difference: .difference
    case .destinationOut: .destinationOut
    }
  }

  /// Equivalent CoreGraphics blend mode for direct PDF/bitmap rendering.
  public var cgBlendMode: CGBlendMode {
    switch self {
    case .normal: .normal
    case .multiply: .multiply
    case .screen: .screen
    case .overlay: .overlay
    case .darken: .darken
    case .lighten: .lighten
    case .colorBurn: .colorBurn
    case .softLight: .softLight
    case .difference: .difference
    case .destinationOut: .destinationOut
    }
  }

  /// Equivalent CSS / SVG `mix-blend-mode` keyword (when representable in SVG).
  public var svgMixBlendMode: String? {
    switch self {
    case .normal, .destinationOut: nil
    case .multiply: "multiply"
    case .screen: "screen"
    case .overlay: "overlay"
    case .darken: "darken"
    case .lighten: "lighten"
    case .colorBurn: "color-burn"
    case .softLight: "soft-light"
    case .difference: "difference"
    }
  }
}
