// By Dennis Müller

import SwiftUI
import Tessera

/// Geometric symbols tailored for lattice, wallpaper symmetry, Truchet, and flow-field demos.
enum LatticeDemoSymbols {
  static var quarterArc: Symbol {
    Symbol(
      collider: .shape(.rectangle(center: .zero, size: CGSize(width: 24, height: 24))),
    ) {
      QuarterArcMotif(primary: DemoPalette.teal, accent: DemoPalette.amber)
        .frame(width: 24, height: 24)
    }
  }

  static var cornerLeaf: Symbol {
    Symbol(
      collider: .shape(.rectangle(center: .zero, size: CGSize(width: 22, height: 22))),
    ) {
      CornerLeafMotif(color: DemoPalette.coral, highlight: DemoPalette.amber)
        .frame(width: 22, height: 22)
    }
  }

  static var geometricWedge: Symbol {
    Symbol(
      collider: .shape(.rectangle(center: .zero, size: CGSize(width: 22, height: 22))),
    ) {
      GeometricWedgeMotif(primary: DemoPalette.blue, accent: DemoPalette.strokePrimary)
        .frame(width: 22, height: 22)
    }
  }

  static var truchetTile: Symbol {
    Symbol(
      collider: .shape(.rectangle(center: .zero, size: CGSize(width: 64, height: 64))),
    ) {
      TruchetArcTile(stroke: DemoPalette.teal, accent: DemoPalette.amber)
        .frame(width: 64, height: 64)
    }
  }

  static var hexMedallion: Symbol {
    Symbol(
      collider: .shape(.circle(center: .zero, radius: 18)),
    ) {
      HexagonMedallion(stroke: DemoPalette.teal, fill: DemoPalette.teal.opacity(0.18))
        .frame(width: 36, height: 36)
    }
  }

  static var isometricTriangle: Symbol {
    Symbol(
      collider: .shape(.triangle(size: CGSize(width: 36, height: 32))),
    ) {
      IsometricTriangleMotif(fill: DemoPalette.blue.opacity(0.32), stroke: DemoPalette.strokePrimary)
        .frame(width: 36, height: 32)
    }
  }

  static var herringbonePlank: Symbol {
    Symbol(
      collider: .shape(.rectangle(center: .zero, size: CGSize(width: 34, height: 14))),
    ) {
      RoundedRectangle(cornerRadius: 3.5, style: .continuous)
        .fill(DemoPalette.amber.opacity(0.24))
        .overlay {
          RoundedRectangle(cornerRadius: 3.5, style: .continuous)
            .stroke(DemoPalette.amber, lineWidth: 2)
        }
        .frame(width: 34, height: 14)
    }
  }

  static var diamondMotif: Symbol {
    Symbol(
      collider: .shape(.circle(center: .zero, radius: 16)),
    ) {
      RoundedRectangle(cornerRadius: 4, style: .continuous)
        .fill(DemoPalette.coral.opacity(0.25))
        .overlay {
          RoundedRectangle(cornerRadius: 4, style: .continuous)
            .stroke(DemoPalette.coral, lineWidth: 2)
        }
        .frame(width: 22, height: 22)
        .rotationEffect(.degrees(45))
    }
  }

  static var diagonalSlashTeal: Symbol {
    Symbol(
      collider: .shape(.rectangle(center: .zero, size: CGSize(width: 32, height: 32))),
    ) {
      DiagonalSlashTile(color: DemoPalette.teal, lineWidth: 5)
        .frame(width: 32, height: 32)
    }
  }

  static var diagonalSlashAmber: Symbol {
    Symbol(
      collider: .shape(.rectangle(center: .zero, size: CGSize(width: 32, height: 32))),
    ) {
      DiagonalSlashTile(color: DemoPalette.amber, lineWidth: 5)
        .frame(width: 32, height: 32)
    }
  }

  static var matrixBlockPrimary: Symbol {
    Symbol(
      collider: .shape(.rectangle(center: .zero, size: CGSize(width: 26, height: 26))),
    ) {
      RoundedRectangle(cornerRadius: 5, style: .continuous)
        .fill(DemoPalette.teal)
        .frame(width: 24, height: 24)
    }
  }

  static var matrixBlockSecondary: Symbol {
    Symbol(
      collider: .shape(.rectangle(center: .zero, size: CGSize(width: 26, height: 26))),
    ) {
      RoundedRectangle(cornerRadius: 5, style: .continuous)
        .stroke(DemoPalette.strokeMuted, lineWidth: 2.5)
        .frame(width: 24, height: 24)
    }
  }

  static var matrixBlockAccent: Symbol {
    Symbol(
      collider: .shape(.circle(center: .zero, radius: 10)),
    ) {
      Circle()
        .fill(DemoPalette.coral)
        .frame(width: 14, height: 14)
    }
  }

  static var flowArrow: Symbol {
    Symbol(
      collider: .shape(.rectangle(center: .zero, size: CGSize(width: 22, height: 10))),
    ) {
      FlowArrowMotif(color: DemoPalette.teal, tipColor: DemoPalette.amber)
        .frame(width: 22, height: 10)
    }
  }

  static var waveDot: Symbol {
    Symbol(
      collider: .shape(.circle(center: .zero, radius: 11)),
    ) {
      Circle()
        .fill(DemoPalette.blue)
        .frame(width: 22, height: 22)
    }
  }

  static var heroMedallion: Symbol {
    Symbol(
      collider: .shape(.circle(center: .zero, radius: 28)),
    ) {
      ZStack {
        Circle()
          .fill(DemoPalette.coral.opacity(0.22))
        Circle()
          .stroke(DemoPalette.coral, lineWidth: 2.5)
        Circle()
          .fill(DemoPalette.amber)
          .frame(width: 12, height: 12)
      }
      .frame(width: 52, height: 52)
    }
  }

  static var fillerDot: Symbol {
    Symbol(
      weight: 2,
      collider: .shape(.circle(center: .zero, radius: 6)),
    ) {
      Circle()
        .fill(DemoPalette.teal.opacity(0.85))
        .frame(width: 10, height: 10)
    }
  }

  static var fillerRing: Symbol {
    Symbol(
      weight: 1,
      collider: .shape(.circle(center: .zero, radius: 9)),
    ) {
      Circle()
        .stroke(DemoPalette.strokePrimary.opacity(0.75), lineWidth: 2)
        .frame(width: 16, height: 16)
    }
  }

  static var plaidDiamond: Symbol {
    Symbol(
      collider: .shape(.circle(center: .zero, radius: 18)),
    ) {
      RoundedRectangle(cornerRadius: 4, style: .continuous)
        .fill(DemoPalette.blue.opacity(0.32))
        .frame(width: 26, height: 26)
        .rotationEffect(.degrees(45))
    }
  }

  static var plaidAccentCross: Symbol {
    Symbol(
      collider: .shape(.circle(center: .zero, radius: 10)),
    ) {
      ZStack {
        Capsule().fill(DemoPalette.amber).frame(width: 16, height: 2.5)
        Capsule().fill(DemoPalette.amber).frame(width: 2.5, height: 16)
      }
      .rotationEffect(.degrees(45))
    }
  }
}

// MARK: - Geometric Vector Motifs

private struct QuarterArcMotif: View {
  let primary: Color
  let accent: Color

  var body: some View {
    Canvas { context, size in
      var outerArc = Path()
      outerArc.addArc(
        center: CGPoint(x: 0, y: size.height),
        radius: size.width * 0.85,
        startAngle: .degrees(-90),
        endAngle: .degrees(0),
        clockwise: false,
      )
      context.stroke(outerArc, with: .color(primary), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))

      var innerArc = Path()
      innerArc.addArc(
        center: CGPoint(x: 0, y: size.height),
        radius: size.width * 0.45,
        startAngle: .degrees(-90),
        endAngle: .degrees(0),
        clockwise: false,
      )
      context.stroke(innerArc, with: .color(accent), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
    }
  }
}

private struct CornerLeafMotif: View {
  let color: Color
  let highlight: Color

  var body: some View {
    Canvas { context, size in
      var path = Path()
      path.move(to: CGPoint(x: size.width * 0.12, y: size.height * 0.88))
      path.addQuadCurve(
        to: CGPoint(x: size.width * 0.88, y: size.height * 0.12),
        control: CGPoint(x: size.width * 0.12, y: size.height * 0.12),
      )
      path.addQuadCurve(
        to: CGPoint(x: size.width * 0.12, y: size.height * 0.88),
        control: CGPoint(x: size.width * 0.88, y: size.height * 0.88),
      )
      context.fill(path, with: .color(color.opacity(0.32)))
      context.stroke(path, with: .color(color), lineWidth: 2)

      var vein = Path()
      vein.move(to: CGPoint(x: size.width * 0.18, y: size.height * 0.82))
      vein.addLine(to: CGPoint(x: size.width * 0.78, y: size.height * 0.22))
      context.stroke(vein, with: .color(highlight), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
    }
  }
}

private struct GeometricWedgeMotif: View {
  let primary: Color
  let accent: Color

  var body: some View {
    Canvas { context, size in
      var wedge = Path()
      wedge.move(to: CGPoint(x: 2, y: size.height - 2))
      wedge.addLine(to: CGPoint(x: size.width - 2, y: 2))
      wedge.addLine(to: CGPoint(x: size.width - 2, y: size.height * 0.55))
      wedge.closeSubpath()
      context.fill(wedge, with: .color(primary.opacity(0.85)))

      let dotRect = CGRect(x: size.width * 0.18, y: size.height * 0.18, width: 5, height: 5)
      context.fill(Path(ellipseIn: dotRect), with: .color(accent))
    }
  }
}

private struct TruchetArcTile: View {
  let stroke: Color
  let accent: Color

  var body: some View {
    Canvas { context, size in
      let radius = size.width * 0.5
      var arc1 = Path()
      arc1.addArc(
        center: .zero,
        radius: radius,
        startAngle: .degrees(0),
        endAngle: .degrees(90),
        clockwise: false,
      )
      var arc2 = Path()
      arc2.addArc(
        center: CGPoint(x: size.width, y: size.height),
        radius: radius,
        startAngle: .degrees(180),
        endAngle: .degrees(270),
        clockwise: false,
      )

      let strokeStyle = StrokeStyle(lineWidth: 6, lineCap: .round)
      context.stroke(arc1, with: .color(stroke), style: strokeStyle)
      context.stroke(arc2, with: .color(accent), style: strokeStyle)
    }
  }
}

private struct HexagonMedallion: View {
  let stroke: Color
  let fill: Color

  var body: some View {
    Canvas { context, size in
      let center = CGPoint(x: size.width * 0.5, y: size.height * 0.5)
      let radius = min(size.width, size.height) * 0.45
      var path = Path()
      for index in 0..<6 {
        let angle = CGFloat(index) * .pi / 3 - .pi / 6
        let pt = CGPoint(x: center.x + cos(angle) * radius, y: center.y + sin(angle) * radius)
        if index == 0 {
          path.move(to: pt)
        } else {
          path.addLine(to: pt)
        }
      }
      path.closeSubpath()
      context.fill(path, with: .color(fill))
      context.stroke(path, with: .color(stroke), lineWidth: 2)
    }
  }
}

private struct IsometricTriangleMotif: View {
  let fill: Color
  let stroke: Color

  var body: some View {
    Canvas { context, size in
      var path = Path()
      path.move(to: CGPoint(x: size.width * 0.5, y: 2))
      path.addLine(to: CGPoint(x: size.width - 2, y: size.height - 2))
      path.addLine(to: CGPoint(x: 2, y: size.height - 2))
      path.closeSubpath()
      context.fill(path, with: .color(fill))
      context.stroke(path, with: .color(stroke), lineWidth: 2)
    }
  }
}

private struct DiagonalSlashTile: View {
  let color: Color
  let lineWidth: CGFloat

  var body: some View {
    Canvas { context, size in
      var path = Path()
      path.move(to: CGPoint(x: 2, y: size.height - 2))
      path.addLine(to: CGPoint(x: size.width - 2, y: 2))
      context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
    }
  }
}

private struct FlowArrowMotif: View {
  let color: Color
  let tipColor: Color

  var body: some View {
    Canvas { context, size in
      var shaft = Path()
      shaft.move(to: CGPoint(x: 2, y: size.height * 0.5))
      shaft.addLine(to: CGPoint(x: size.width - 5, y: size.height * 0.5))
      context.stroke(shaft, with: .color(color), style: StrokeStyle(lineWidth: 2.5, lineCap: .round))

      var tip = Path()
      tip.move(to: CGPoint(x: size.width - 7, y: 1.5))
      tip.addLine(to: CGPoint(x: size.width - 1.5, y: size.height * 0.5))
      tip.addLine(to: CGPoint(x: size.width - 7, y: size.height - 1.5))
      context.stroke(tip, with: .color(tipColor), style: StrokeStyle(lineWidth: 2.5, lineCap: .round, lineJoin: .round))
    }
  }
}
