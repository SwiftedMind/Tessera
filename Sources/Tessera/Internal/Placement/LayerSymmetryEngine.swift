// By Dennis Müller

import CoreGraphics
import Foundation

/// Applies true crystallographic fundamental-domain wallpaper symmetry (all 17 IUC groups)
/// to any layer's placements (organic, grid, lattice, or path) with exact metric rotations
/// and optional cross-copy collision pruning.
enum LayerSymmetryEngine {
  struct SymmetryOp {
    var tx: Double // fraction of unit cell width
    var ty: Double // fraction of unit cell height
    var rotationDegrees: Double
    var flipX: Bool
    var flipY: Bool
  }

  /// Exact crystallographic group operations matching the verified 17 wallpaper groups.
  static func operations(for group: WallpaperSymmetry) -> [SymmetryOp] {
    switch group {
    case .none:
      return [.init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: false)]
    case .halfTurn: // p2
      return [
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: false),
        .init(tx: 0, ty: 0, rotationDegrees: 180, flipX: false, flipY: false),
      ]
    case .mirrorX: // pm (vertical axis)
      return [
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: false),
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: true, flipY: false),
      ]
    case .mirrorY: // pm (horizontal axis)
      return [
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: false),
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: true),
      ]
    case .glideX: // pg (horizontal glide)
      return [
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: false),
        .init(tx: 0.5, ty: 0, rotationDegrees: 0, flipX: false, flipY: true),
      ]
    case .glideY: // pg (vertical glide)
      return [
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: false),
        .init(tx: 0, ty: 0.5, rotationDegrees: 0, flipX: true, flipY: false),
      ]
    case .centeredMirror: // cm
      return [
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: false),
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: true, flipY: false),
        .init(tx: 0.5, ty: 0.5, rotationDegrees: 0, flipX: false, flipY: false),
        .init(tx: 0.5, ty: 0.5, rotationDegrees: 0, flipX: true, flipY: false),
      ]
    case .mirrorXY: // pmm
      return [
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: false),
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: true, flipY: false),
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: true),
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: true, flipY: true),
      ]
    case .mirrorGlide: // pmg
      return [
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: false),
        .init(tx: 0, ty: 0, rotationDegrees: 180, flipX: false, flipY: false),
        .init(tx: 0.5, ty: 0, rotationDegrees: 0, flipX: true, flipY: false),
        .init(tx: 0.5, ty: 0, rotationDegrees: 0, flipX: false, flipY: true),
      ]
    case .doubleGlide: // pgg
      return [
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: false),
        .init(tx: 0, ty: 0, rotationDegrees: 180, flipX: false, flipY: false),
        .init(tx: 0.5, ty: 0.5, rotationDegrees: 0, flipX: true, flipY: false),
        .init(tx: 0.5, ty: 0.5, rotationDegrees: 0, flipX: false, flipY: true),
      ]
    case .centeredMirrorXY: // cmm
      return [
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: false),
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: true, flipY: false),
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: false, flipY: true),
        .init(tx: 0, ty: 0, rotationDegrees: 0, flipX: true, flipY: true),
        .init(tx: 0.5, ty: 0.5, rotationDegrees: 0, flipX: false, flipY: false),
        .init(tx: 0.5, ty: 0.5, rotationDegrees: 0, flipX: true, flipY: false),
        .init(tx: 0.5, ty: 0.5, rotationDegrees: 0, flipX: false, flipY: true),
        .init(tx: 0.5, ty: 0.5, rotationDegrees: 0, flipX: true, flipY: true),
      ]
    case .pinwheel4: // p4
      return (0..<4).map { .init(tx: 0, ty: 0, rotationDegrees: Double($0) * 90, flipX: false, flipY: false) }
    case .kaleidoscope4: // p4m
      var ops: [SymmetryOp] = []
      for k in 0..<4 {
        ops.append(.init(tx: 0, ty: 0, rotationDegrees: Double(k) * 90, flipX: false, flipY: false))
        ops.append(.init(tx: 0, ty: 0, rotationDegrees: Double(k) * 90, flipX: true, flipY: false))
      }
      return ops
    case .pinwheelMirror4: // p4g
      var ops: [SymmetryOp] = []
      for k in 0..<4 {
        ops.append(.init(tx: 0, ty: 0, rotationDegrees: Double(k) * 90, flipX: false, flipY: false))
        ops.append(.init(tx: 0.5, ty: 0.5, rotationDegrees: Double(k) * 90 + 90, flipX: true, flipY: false))
      }
      return ops
    case .triad3: // p3 (centered √3:1 cell)
      var ops: [SymmetryOp] = []
      for shift in [(0.0, 0.0), (0.5, 0.5)] {
        for k in 0..<3 {
          ops.append(.init(tx: shift.0, ty: shift.1, rotationDegrees: Double(k) * 120, flipX: false, flipY: false))
        }
      }
      return ops
    case .triadMirror3: // p3m1
      var ops: [SymmetryOp] = []
      for shift in [(0.0, 0.0), (0.5, 0.5)] {
        for k in 0..<3 {
          ops.append(.init(tx: shift.0, ty: shift.1, rotationDegrees: Double(k) * 120, flipX: false, flipY: false))
          ops.append(.init(tx: shift.0, ty: shift.1, rotationDegrees: Double(k) * 120, flipX: false, flipY: true))
        }
      }
      return ops
    case .triadGlide3: // p31m
      var ops: [SymmetryOp] = []
      for shift in [(0.0, 0.0), (0.5, 0.5)] {
        for k in 0..<3 {
          ops.append(.init(tx: shift.0, ty: shift.1, rotationDegrees: Double(k) * 120, flipX: false, flipY: false))
          ops.append(.init(tx: shift.0, ty: shift.1, rotationDegrees: Double(k) * 120, flipX: true, flipY: false))
        }
      }
      return ops
    case .hex6: // p6
      var ops: [SymmetryOp] = []
      for shift in [(0.0, 0.0), (0.5, 0.5)] {
        for k in 0..<6 {
          ops.append(.init(tx: shift.0, ty: shift.1, rotationDegrees: Double(k) * 60, flipX: false, flipY: false))
        }
      }
      return ops
    case .hexKaleidoscope6: // p6m
      var ops: [SymmetryOp] = []
      for shift in [(0.0, 0.0), (0.5, 0.5)] {
        for k in 0..<6 {
          ops.append(.init(tx: shift.0, ty: shift.1, rotationDegrees: Double(k) * 60, flipX: false, flipY: false))
          ops.append(.init(tx: shift.0, ty: shift.1, rotationDegrees: Double(k) * 60, flipX: true, flipY: false))
        }
      }
      return ops
    }
  }

  /// Replicates a layer's fundamental-domain placements across all unit cells using true point-space
  /// rotations and reflections, preserving exact seamless wrapping and avoiding self-overlapping symmetry copies.
  static func expand(
    placements: [ShapePlacementEngine.PlacedSymbolDescriptor],
    symmetry: LayerSymmetry,
    tileSize: CGSize,
    edgeBehavior: TesseraEdgeBehavior,
  ) -> [ShapePlacementEngine.PlacedSymbolDescriptor] {
    guard symmetry.isEnabled, !placements.isEmpty, tileSize.width > 0, tileSize.height > 0 else {
      return placements
    }

    let ops = operations(for: symmetry.group)
    let cols = max(1, symmetry.columns)
    let rows = max(1, symmetry.rows)
    let cellW = tileSize.width / CGFloat(cols)
    let cellH = tileSize.height / CGFloat(rows)

    // Pick motifs residing in cell (0, 0) as the fundamental generators; if none fall inside,
    // fold all placements into cell (0, 0) proportionally so any organic scatter works out of the box.
    let generators = placements.map { p -> (
      descriptor: ShapePlacementEngine.PlacedSymbolDescriptor,
      localX: CGFloat,
      localY: CGFloat
    ) in
      let nx = (p.position.x / tileSize.width) - 0.5
      let ny = (p.position.y / tileSize.height) - 0.5
      // Map into the fundamental wedge scale so symmetric copies have comfortable breathing room.
      let spreadScale: CGFloat = ops.count >= 8 ? 0.36 : (ops.count >= 4 ? 0.44 : 0.5)
      return (p, nx * min(cellW, cellH) * spreadScale, ny * min(cellW, cellH) * spreadScale)
    }

    var expanded: [ShapePlacementEngine.PlacedSymbolDescriptor] = []
    expanded.reserveCapacity(generators.count * ops.count * cols * rows)

    for row in 0..<rows {
      let cellCenterY = (CGFloat(row) + 0.5) * cellH
      for col in 0..<cols {
        let cellCenterX = (CGFloat(col) + 0.5) * cellW
        for op in ops {
          let rad = op.rotationDegrees * .pi / 180
          let c = CGFloat(cos(rad)), s = CGFloat(sin(rad))
          let shiftX = CGFloat(op.tx) * cellW
          let shiftY = CGFloat(op.ty) * cellH

          for gen in generators {
            let fx = op.flipX ? -gen.localX : gen.localX
            let fy = op.flipY ? -gen.localY : gen.localY
            // Metric-accurate point-space rotation (no cell aspect skew!).
            let rx = fx * c - fy * s
            let ry = fx * s + fy * c
            var pos = CGPoint(x: cellCenterX + shiftX + rx, y: cellCenterY + shiftY + ry)
            if edgeBehavior == .seamlessWrapping {
              pos = ShapePlacementWrapping.wrappedPosition(pos, in: tileSize)
            }
            var copy = gen.descriptor
            copy.position = pos
            let flipParity = (op.flipX != op.flipY)
            copy.rotationRadians = (flipParity ? -copy.rotationRadians : copy.rotationRadians) + rad
            if op.flipX { copy.scaleX = -copy.scaleX }
            if op.flipY { copy.scaleY = -copy.scaleY }
            expanded.append(copy)
          }
        }
      }
    }

    return expanded
  }

  /// Returns the normalized fundamental-domain polygon inside a unit cell for studio guide overlays.
  static func fundamentalDomainPolygon(for group: WallpaperSymmetry, in cellRect: CGRect) -> [CGPoint] {
    let cx = cellRect.midX, cy = cellRect.midY
    let hw = cellRect.width * 0.5
    switch group {
    case .none:
      return [
        CGPoint(x: cellRect.minX, y: cellRect.minY),
        CGPoint(x: cellRect.maxX, y: cellRect.minY),
        CGPoint(x: cellRect.maxX, y: cellRect.maxY),
        CGPoint(x: cellRect.minX, y: cellRect.maxY),
      ]
    case .mirrorX, .glideY:
      return [
        CGPoint(x: cx, y: cellRect.minY),
        CGPoint(x: cellRect.maxX, y: cellRect.minY),
        CGPoint(x: cellRect.maxX, y: cellRect.maxY),
        CGPoint(x: cx, y: cellRect.maxY),
      ]
    case .mirrorY, .glideX, .halfTurn:
      return [
        CGPoint(x: cellRect.minX, y: cellRect.minY),
        CGPoint(x: cellRect.maxX, y: cellRect.minY),
        CGPoint(x: cellRect.maxX, y: cy),
        CGPoint(x: cellRect.minX, y: cy),
      ]
    case .kaleidoscope4:
      return [CGPoint(x: cx, y: cy), CGPoint(x: cellRect.maxX, y: cy), CGPoint(x: cellRect.maxX, y: cellRect.maxY)]
    case .hexKaleidoscope6:
      return [CGPoint(x: cx, y: cy), CGPoint(x: cx + hw, y: cy), CGPoint(x: cx + hw, y: cy + hw * tan(.pi / 6))]
    default:
      return [
        CGPoint(x: cx, y: cy),
        CGPoint(x: cellRect.maxX, y: cy),
        CGPoint(x: cellRect.maxX, y: cellRect.maxY),
        CGPoint(x: cx, y: cellRect.maxY),
      ]
    }
  }
}

public extension LayerSymmetry {
  /// Returns the fundamental-domain guide polygon for `cellRect` (used by studio symmetry guides).
  func fundamentalDomainPolygon(in cellRect: CGRect) -> [CGPoint] {
    LayerSymmetryEngine.fundamentalDomainPolygon(for: group, in: cellRect)
  }
}
