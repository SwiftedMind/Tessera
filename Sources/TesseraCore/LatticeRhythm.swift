// By Dennis Müller

import Foundation

/// A basis of independent sites. Each site gets its own symbol choice, unlike a symmetry copy.
public enum LatticeRhythm: Int, Hashable, Sendable {
  case clusters
  case currents
  case bouquets
  case constellation
  case drift

  /// Leave room between waves so the curve reads even with circular motifs.
  public var naturalCellAspectRatio: Double { self == .currents ? 0.62 : 1 }

  public var sitesPerCell: Int {
    switch self {
    case .clusters: 3
    case .bouquets: 5
    case .constellation: 6
    case .currents, .drift: 1
    }
  }

  /// Emits the index, center-relative offsets in cell units, angle in degrees and relative scale.
  /// Preview illustrations can sample the same geometry without creating a pattern.
  public func forEachSite(row: Int, column: Int, columns: Int, rows: Int, amount: Double, cellAspectRatio: Double = 1,
                          _ emit: (Int, Double, Double, Double, Double) -> Void) {
    let t = amount.isFinite ? min(1, max(0, amount)) : 0.5
    let turn = 2 * Double.pi
    let u = (Double(column) + 0.5) * turn / Double(max(1, columns))
    let v = (Double(row) + 0.5) * turn / Double(max(1, rows))
    switch self {
    case .clusters:
      let phase = Double(row) * 2.4 + Double(column) * 1.7
      let radius = 0.177 + 0.10 * t
      for i in 0..<3 {
        let a = phase + Double(i) * turn / 3
        emit(i, cos(a) * radius, sin(a) * radius, 0, 0.47 - Double(i) * 0.055)
      }
    case .currents:
      // One full period across the repeat. Rotate each site along the tangent.
      let amplitude = 0.12 + t * 1.12
      let slope = amplitude * cos(u) * turn / Double(max(1, columns))
      emit(0, 0, amplitude * cellAspectRatio * sin(u), atan(slope) * 180 / .pi, 1)
    case .bouquets:
      let spread = 0.8 + t * 0.4
      let lean = sin(u + v) * 0.16
      func flower(_ index: Int, _ x: Double, _ y: Double, _ angle: Double, _ scale: Double) {
        emit(index, spread * (x * cos(lean) - y * sin(lean)), spread * (x * sin(lean) + y * cos(lean)),
             angle + lean * 180 / .pi, scale)
      }
      flower(0, 0, -0.15, 0, 0.46)
      flower(1, -0.26, 0.025, -42, 0.30)
      flower(2, 0.26, 0.025, 42, 0.30)
      flower(3, -0.11, 0.235, -19, 0.23)
      flower(4, 0.11, 0.235, 19, 0.23)
    case .constellation:
      emit(0, 0, 0, 0, 0.55)
      for i in 1...5 {
        let angle = Double(i) * turn / 5 + u + v
        let radius = 0.30 + 0.10 * t
        emit(i, radius * cos(angle), radius * sin(angle), 0, i.isMultiple(of: 2) ? 0.15 : 0.23)
      }
    case .drift:
      let wave = sin(u + 0.7 * cos(v))
      let depth = 0.15 + 0.65 * t
      emit(0, 0.25 * depth * sin(v), 0.35 * depth * cos(u), wave * depth * 65, 1 - depth * (1 - wave) / 2)
    }
  }
}
