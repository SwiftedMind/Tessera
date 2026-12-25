// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore
import TesseraPlacementEngines

/// Generates clean, idiomatic SwiftUI + Tessera 6.0 source code reproducing a pattern,
/// turning Tessera Designer into the visual IDE for the open-source Tessera SDK.
public enum TesseraSwiftUICodeExporter {
  public struct Options: Hashable, Sendable {
    public var viewName: String
    public var includeBackgroundHex: String?
    public var motion: PatternMotion?
    public var includeMakeRoomSnippet: Bool

    public init(
      viewName: String = "TesseraPatternView",
      includeBackgroundHex: String? = nil,
      motion: PatternMotion? = nil,
      includeMakeRoomSnippet: Bool = false,
    ) {
      self.viewName = viewName
      self.includeBackgroundHex = includeBackgroundHex
      self.motion = motion
      self.includeMakeRoomSnippet = includeMakeRoomSnippet
    }
  }

  /// Generates a complete, self-contained SwiftUI `View` file using the `Tessera` package.
  public static func generateCode(
    pattern: Pattern,
    mode: Mode,
    seed: UInt64? = nil,
    options: Options = .init(),
  ) -> String {
    let safeName = options.viewName.isEmpty ? "TesseraPatternView" : options.viewName
    var lines: [String] = [
      "import SwiftUI",
      "import Tessera",
      "",
      "struct \(safeName): View {",
      "  var body: some View {",
      "    ZStack {",
    ]

    if let bgHex = options.includeBackgroundHex {
      lines.append("      Color(\(swiftColorLiteral(hex: bgHex))).ignoresSafeArea()")
    }

    lines.append("      Tessera(pattern)")
    lines.append("        .mode(\(modeExpression(mode)))")
    if let seed {
      lines.append("        .seed(.fixed(\(seed)))")
    }
    lines.append("        .ignoresSafeArea()")
    lines.append("    }")
    lines.append("  }")
    lines.append("")
    lines.append("  private var pattern: Pattern {")

    if pattern.additionalLayers.isEmpty {
      lines.append("    Pattern(")
      lines.append("      symbols: baseSymbols,")
      lines.append("      placement: \(placementExpression(pattern.placement, indent: "      ")),")
      if pattern.offset != .zero {
        lines
          .append("      offset: CGSize(width: \(fmt(pattern.offset.width)), height: \(fmt(pattern.offset.height))),")
      }
      if pattern.blendMode != .normal {
        lines.append("      blendMode: .\(pattern.blendMode.rawValue),")
      }
      if pattern.symmetry.isEnabled {
        lines
          .append(
            "      symmetry: LayerSymmetry(group: .\(pattern.symmetry.group.rawValue), columns: \(pattern.symmetry.columns), rows: \(pattern.symmetry.rows)),",
          )
      }
      lines.append("    )")
    } else {
      lines.append("    Pattern(layers: [")
      lines.append("      PatternLayer(")
      lines.append("        symbols: baseSymbols,")
      lines.append("        placement: \(placementExpression(pattern.placement, indent: "        ")),")
      if pattern.blendMode != .normal {
        lines.append("        blendMode: .\(pattern.blendMode.rawValue),")
      }
      lines.append("      ),")
      for (idx, layer) in pattern.additionalLayers.enumerated() {
        lines.append("      PatternLayer(")
        lines.append("        symbols: layer\(idx + 2)Symbols,")
        lines.append("        placement: \(placementExpression(layer.placement, indent: "        ")),")
        if layer.opacity < 0.999 { lines.append("        opacity: \(fmt(layer.opacity)),") }
        if layer.blendMode != .normal { lines.append("        blendMode: .\(layer.blendMode.rawValue),") }
        lines.append("        interaction: \(interactionExpression(layer.interaction)),")
        lines.append("      ),")
      }
      lines.append("    ])")
    }
    lines.append("  }")
    lines.append("")
    lines.append("  private var baseSymbols: [Symbol] {")
    lines.append("    [")
    for (idx, sym) in pattern.symbols.enumerated() {
      lines.append(symbolSnippet(sym, index: idx + 1, indent: "      "))
    }
    lines.append("    ]")
    lines.append("  }")

    for (lIdx, layer) in pattern.additionalLayers.enumerated() {
      lines.append("")
      lines.append("  private var layer\(lIdx + 2)Symbols: [Symbol] {")
      lines.append("    [")
      for (sIdx, sym) in layer.symbols.enumerated() {
        lines.append(symbolSnippet(sym, index: sIdx + 1, indent: "      "))
      }
      lines.append("    ]")
      lines.append("  }")
    }

    lines.append("}")
    return lines.joined(separator: "\n")
  }

  private static func modeExpression(_ mode: Mode) -> String {
    switch mode {
    case let .tiled(size):
      ".tiled(tileSize: CGSize(width: \(fmt(size.width)), height: \(fmt(size.height))))"
    case let .tile(size):
      ".tile(size: CGSize(width: \(fmt(size.width)), height: \(fmt(size.height))))"
    case let .canvas(size, edge):
      if let size {
        ".canvas(size: CGSize(width: \(fmt(size.width)), height: \(fmt(size.height))), edgeBehavior: .\(edge == .finite ? "finite" : "seamlessWrapping"))"
      } else {
        ".canvas(edgeBehavior: .\(edge == .finite ? "finite" : "seamlessWrapping"))"
      }
    }
  }

  private static func placementExpression(_ placement: TesseraPlacement, indent: String) -> String {
    switch placement {
    case let .organic(o):
      let fill = switch o.fillStrategy {
      case .rejection: ".rejection"
      case .dense: ".dense"
      case .blueNoise: ".blueNoise"
      }
      return ".organic(minimumSpacing: \(fmt(o.minimumSpacing)), density: \(fmt(o.density)), scale: \(fmt(o.baseScaleRange.lowerBound))...\(fmt(o.baseScaleRange.upperBound)), fillStrategy: \(fill), relaxationIterations: \(o.relaxationIterations))"
    case let .grid(g):
      switch g.sizing {
      case let .count(cols, rows):
        return ".grid(columns: \(cols), rows: \(rows), seed: \(g.seed))"
      case let .fixed(cell, _):
        return ".grid(cellSize: CGSize(width: \(fmt(cell.width)), height: \(fmt(cell.height))), seed: \(g.seed))"
      }
    case let .lattice(l):
      let geo = latticeGeoExpression(l.geometry)
      switch l.sizing {
      case let .count(cols, rows):
        return ".lattice(\(geo), columns: \(cols), rows: \(rows), symmetry: .\(l.symmetry.rawValue), seed: \(l.seed))"
      case let .fixed(cell, _):
        return ".lattice(\(geo), cellSize: CGSize(width: \(fmt(cell.width)), height: \(fmt(cell.height))), symmetry: .\(l.symmetry.rawValue), seed: \(l.seed))"
      }
    case let .path(p):
      return ".path(.init(samplesPerCurve: \(p.samplesPerCurve), alternatingSides: \(p.alternatingSides), alignTangent: \(p.alignTangent), seed: \(p.seed)))"
    case let .connectedTiles(c):
      return ".connectedTiles(.init(columns: \(c.columns), rows: \(c.rows), rules: [], seed: \(c.seed)))"
    }
  }

  private static func latticeGeoExpression(_ geo: LatticeGeometry) -> String {
    switch geo {
    case .square: ".square"
    case let .brick(s): ".brick(shift: \(fmt(s)))"
    case let .halfDrop(s): ".halfDrop(shift: \(fmt(s)))"
    case .diamond: ".diamond"
    case .hexagonal: ".hexagonal"
    case .triangular: ".triangular"
    case .herringbone: ".herringbone"
    case .basketweave: ".basketweave"
    case .cairoPentagonal: ".cairoPentagonal"
    case .kagome: ".kagome"
    case .truncatedSquare: ".truncatedSquare"
    case .snubSquare: ".snubSquare"
    case let .voronoi(n, r, s): ".voronoi(cellCount: \(n), relaxationIterations: \(r), seed: \(s))"
    case let .bsp(m, p, s): ".bsp(minCellFraction: \(fmt(m)), splitProbability: \(fmt(p)), seed: \(s))"
    case let .rhythm(r, a): ".rhythm(.\(r), amount: \(fmt(a)))"
    case let .star(star, shift): ".star(.\(star), shift: \(fmt(shift)))"
    case let .custom(u, v): ".custom(basisU: CGVector(dx: \(fmt(u.dx)), dy: \(fmt(u.dy))), basisV: CGVector(dx: \(fmt(v.dx)), dy: \(fmt(v.dy))))"
    }
  }

  private static func interactionExpression(_ interaction: PatternLayerInteraction) -> String {
    switch interaction {
    case .independent: ".independent"
    case .avoidPreviousLayers: ".avoidPreviousLayers"
    case let .attachToAnchors(role): role.map { ".attachToAnchors(role: \"\($0)\")" } ?? ".attachToAnchors()"
    case .clipToPreviousLayer: ".clipToPreviousLayer()"
    }
  }

  private static func symbolSnippet(_ sym: Symbol, index: Int, indent: String) -> String {
    let r = max(4, sym.collisionShape.boundingRadius())
    let side = fmt(r * 2)
    return "\(indent)Symbol(weight: \(fmt(sym.weight)), collider: .automatic(size: CGSize(width: \(side), height: \(side)))) {\n\(indent)  // Motif \(index)\n\(indent)  Circle().frame(width: \(side), height: \(side))\n\(indent)},"
  }

  private static func swiftColorLiteral(hex: String) -> String {
    let cleaned = hex.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
    guard cleaned.count == 6, let val = UInt32(cleaned, radix: 16) else {
      return "red: 0.1, green: 0.1, blue: 0.12"
    }

    let r = Double((val >> 16) & 0xFF) / 255
    let g = Double((val >> 8) & 0xFF) / 255
    let b = Double(val & 0xFF) / 255
    return "red: \(fmt(r)), green: \(fmt(g)), blue: \(fmt(b))"
  }

  private static func fmt(_ v: Double) -> String {
    let rounded = (v * 1000).rounded() / 1000
    if abs(rounded - rounded.rounded()) < 1e-6 { return String(Int(rounded.rounded())) }
    return String(format: "%.3f", rounded)
      .replacingOccurrences(of: #"0+$"#, with: "", options: .regularExpression)
      .replacingOccurrences(of: #"\.$"#, with: "", options: .regularExpression)
  }

  private static func fmt(_ v: CGFloat) -> String { fmt(Double(v)) }
}
