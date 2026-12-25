// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore
import TesseraPlacementEngines

/// Exact toroidal negative-space and clearance queries backed by the Felzenszwalb-Huttenlocher EDT.
///
/// Retires rasterized 192 px bitmap proof scanning for accent placement, Surprise Me gap analysis, and Remix scoring.
public struct TesseraOpening: Hashable, Sendable {
  /// Center of the open pocket in snapshot points.
  public var center: CGPoint
  /// Normalized center (`0...1`) in tile/canvas space.
  public var normalizedCenter: CGPoint
  /// Inscribed clearance radius in snapshot points from `center` to the nearest placed collider.
  public var radius: CGFloat
  /// Outward angle (radians) pointing away from the closest obstacle (useful for orienting loose accents).
  public var openDirectionRadians: Double

  public init(center: CGPoint, normalizedCenter: CGPoint, radius: CGFloat, openDirectionRadians: Double) {
    self.center = center
    self.normalizedCenter = normalizedCenter
    self.radius = radius
    self.openDirectionRadians = openDirectionRadians
  }
}

/// Precomputed toroidal or finite Euclidean clearance field over a `TesseraSnapshot`.
public struct TesseraClearanceField: Sendable {
  public let size: CGSize
  public let wraps: Bool
  private let width: Int
  private let height: Int
  private let clearances: [Float] // in snapshot points
  private let cellW: CGFloat
  private let cellH: CGFloat

  init(snapshot: TesseraSnapshot, layerIDs: Set<UUID?>?, resolution: Int) {
    let snapSize = snapshot.size
    let doesWrap = snapshot.wrapsPlacements
    let safeRes = max(16, min(192, resolution))
    let aspect = snapSize.width / max(snapSize.height, 1)
    let gridWidth: Int
    let gridHeight: Int
    if aspect >= 1 {
      gridWidth = safeRes
      gridHeight = max(16, Int((CGFloat(safeRes) / aspect).rounded()))
    } else {
      gridHeight = safeRes
      gridWidth = max(16, Int((CGFloat(safeRes) * aspect).rounded()))
    }
    let cW = snapSize.width / CGFloat(gridWidth)
    let cH = snapSize.height / CGFloat(gridHeight)

    // Collect occupied cells across requested layers.
    var occupied = [Bool](repeating: false, count: gridWidth * gridHeight)
    let model = snapshot.renderModel

    func markLayer(_ drawing: SnapshotLayerDrawing, offset: CGSize) {
      let leaves = drawing.sourceSymbols.renderableLeafLookupByID
      for placement in drawing.placements where placement.opacity > 0 {
        guard let leaf = leaves[placement.renderSymbolId] else { continue }

        let r = leaf.collisionShape.boundingRadius(atScale: abs(placement.scale) * max(
          abs(placement.scaleX),
          abs(placement.scaleY),
        ))
        guard r > 0 else { continue }

        let cx = placement.position.x + offset.width
        let cy = placement.position.y + offset.height
        let minCol = Int(floor((cx - r) / cW))
        let maxCol = Int(floor((cx + r) / cW))
        let minRow = Int(floor((cy - r) / cH))
        let maxRow = Int(floor((cy + r) / cH))
        let rSq = r * r
        for row in minRow...maxRow {
          let wr: Int
          if doesWrap {
            wr = ((row % gridHeight) + gridHeight) % gridHeight
          } else {
            guard row >= 0, row < gridHeight else { continue }

            wr = row
          }
          let sy = (CGFloat(row) + 0.5) * cH
          let dy = sy - cy
          for col in minCol...maxCol {
            let wc: Int
            if doesWrap {
              wc = ((col % gridWidth) + gridWidth) % gridWidth
            } else {
              guard col >= 0, col < gridWidth else { continue }

              wc = col
            }
            let sx = (CGFloat(col) + 0.5) * cW
            let dx = sx - cx
            if dx * dx + dy * dy <= rSq {
              occupied[wr * gridWidth + wc] = true
            }
          }
        }
      }
      for pin in drawing.pinnedSymbols {
        let p = pin.resolvedPosition(in: snapSize)
        let r = pin.collisionShape.boundingRadius(atScale: pin.scale)
        let minCol = max(0, Int(floor((p.x - r) / cW)))
        let maxCol = min(gridWidth - 1, Int(floor((p.x + r) / cW)))
        let minRow = max(0, Int(floor((p.y - r) / cH)))
        let maxRow = min(gridHeight - 1, Int(floor((p.y + r) / cH)))
        let rSq = r * r
        if minRow <= maxRow, minCol <= maxCol {
          for row in minRow...maxRow {
            let sy = (CGFloat(row) + 0.5) * cH
            let dy = sy - p.y
            for col in minCol...maxCol {
              let sx = (CGFloat(col) + 0.5) * cW
              let dx = sx - p.x
              if dx * dx + dy * dy <= rSq { occupied[row * gridWidth + col] = true }
            }
          }
        }
      }
    }

    if layerIDs == nil || layerIDs?.contains(nil) == true {
      markLayer(model.baseDrawing, offset: model.baseOffset)
    }
    for layer in model.additionalLayers where layer.opacity > 0 {
      if layerIDs == nil || layerIDs?.contains(layer.id) == true {
        markLayer(layer.drawing, offset: layer.offset)
      }
    }
    if let pins = model.pinOverlay {
      markLayer(pins, offset: .zero)
    }

    // Toroidal 2D EDT via 3x3 periodic lift (or direct 1x1 when finite).
    let unit = Float((cW + cH) * 0.5)
    let resolvedClearances: [Float]
    if doesWrap {
      let w3 = gridWidth * 3, h3 = gridHeight * 3
      var tiled = [Bool](repeating: false, count: w3 * h3)
      for ty in 0..<3 {
        for tx in 0..<3 {
          for y in 0..<gridHeight {
            let dstRow = (ty * gridHeight + y) * w3 + tx * gridWidth
            let srcRow = y * gridWidth
            for x in 0..<gridWidth {
              tiled[dstRow + x] = occupied[srcRow + x]
            }
          }
        }
      }
      let dist3 = Self.edt2D(width: w3, height: h3, occupied: tiled)
      var out = [Float](repeating: 0, count: gridWidth * gridHeight)
      for y in 0..<gridHeight {
        let srcRow = (gridHeight + y) * w3 + gridWidth
        let dstRow = y * gridWidth
        for x in 0..<gridWidth {
          out[dstRow + x] = dist3[srcRow + x] * unit
        }
      }
      resolvedClearances = out
    } else {
      let dist = Self.edt2D(width: gridWidth, height: gridHeight, occupied: occupied)
      resolvedClearances = dist.map { $0 * unit }
    }

    size = snapSize
    wraps = doesWrap
    width = gridWidth
    height = gridHeight
    cellW = cW
    cellH = cH
    clearances = resolvedClearances
  }

  /// Evaluates bilinearly interpolated clearance (points to nearest placed symbol) at `point`.
  public func clearance(at point: CGPoint) -> CGFloat {
    guard size.width > 0, size.height > 0 else { return 0 }

    var px = point.x, py = point.y
    if wraps {
      px = px.truncatingRemainder(dividingBy: size.width)
      if px < 0 { px += size.width }
      py = py.truncatingRemainder(dividingBy: size.height)
      if py < 0 { py += size.height }
    }
    let gx = max(0, min(CGFloat(width - 1), px / cellW - 0.5))
    let gy = max(0, min(CGFloat(height - 1), py / cellH - 0.5))
    let x0 = Int(floor(gx)), x1 = wraps ? (x0 + 1) % width : min(width - 1, x0 + 1)
    let y0 = Int(floor(gy)), y1 = wraps ? (y0 + 1) % height : min(height - 1, y0 + 1)
    let fx = Float(gx - CGFloat(x0)), fy = Float(gy - CGFloat(y0))
    let top = clearances[y0 * width + x0] * (1 - fx) + clearances[y0 * width + x1] * fx
    let bot = clearances[y1 * width + x0] * (1 - fx) + clearances[y1 * width + x1] * fx
    return CGFloat(top * (1 - fy) + bot * fy)
  }

  /// Finds up to `count` well-separated largest open pockets in the pattern.
  public func largestOpenings(
    count: Int = 8,
    minimumRadius: CGFloat = 4,
    minimumSeparation: CGFloat? = nil,
  ) -> [TesseraOpening] {
    guard count > 0, size.width > 0, size.height > 0 else { return [] }

    var candidates: [(idx: Int, r: Float)] = []
    candidates.reserveCapacity(width * height / 4)
    let minR = Float(max(0, minimumRadius))
    for i in clearances.indices where clearances[i] >= minR {
      candidates.append((i, clearances[i]))
    }
    candidates.sort { $0.r > $1.r }

    var picked: [TesseraOpening] = []
    picked.reserveCapacity(count)

    for cand in candidates {
      let col = cand.idx % width
      let row = cand.idx / width
      let cx = (CGFloat(col) + 0.5) * cellW
      let cy = (CGFloat(row) + 0.5) * cellH
      let r = CGFloat(cand.r)
      if !wraps, min(cx, size.width - cx, cy, size.height - cy) < r * 0.5 { continue }

      let sep = minimumSeparation ?? max(r * 1.4, min(size.width, size.height) * 0.14)
      let tooClose = picked.contains { other in
        var dx = abs(other.center.x - cx)
        var dy = abs(other.center.y - cy)
        if wraps {
          dx = min(dx, size.width - dx)
          dy = min(dy, size.height - dy)
        }
        return hypot(dx, dy) < sep
      }
      if tooClose { continue }

      // Gradient of clearance points away from nearest obstacle.
      let step = max(cellW, cellH)
      let gx = clearance(at: CGPoint(x: cx + step, y: cy)) - clearance(at: CGPoint(x: cx - step, y: cy))
      let gy = clearance(at: CGPoint(x: cx, y: cy + step)) - clearance(at: CGPoint(x: cx, y: cy - step))
      let dir = (abs(gx) > 1e-4 || abs(gy) > 1e-4) ? Double(atan2(gy, gx)) : 0

      picked.append(TesseraOpening(
        center: CGPoint(x: cx, y: cy),
        normalizedCenter: CGPoint(x: cx / size.width, y: cy / size.height),
        radius: r,
        openDirectionRadians: dir,
      ))
      if picked.count == count { break }
    }
    return picked
  }

  private static func edt2D(width: Int, height: Int, occupied: [Bool]) -> [Float] {
    let inf: Float = 1e12
    let n = width * height
    var f = [Float](repeating: inf, count: n)
    var anyOccupied = false
    for i in 0..<n where occupied[i] {
      f[i] = 0
      anyOccupied = true
    }
    guard anyOccupied else {
      return [Float](repeating: Float(min(width, height)) * 0.5, count: n)
    }

    let maxDim = max(width, height)
    var v = [Int](repeating: 0, count: maxDim)
    var z = [Float](repeating: 0, count: maxDim + 1)
    var d = [Float](repeating: 0, count: maxDim)
    var g = [Float](repeating: 0, count: n)

    func edt1D(_ input: [Float], offset: Int, stride: Int, length: Int, output: inout [Float]) {
      var k = 0
      v[0] = 0; z[0] = -inf; z[1] = inf
      for q in 1..<length {
        let fq = input[offset + q * stride]
        var s: Float = 0
        while true {
          let r = v[k]
          let fr = input[offset + r * stride]
          s = ((fq + Float(q * q)) - (fr + Float(r * r))) / Float(2 * (q - r))
          if s <= z[k] {
            k -= 1
            if k < 0 { k = 0; break }
          } else { break }
        }
        k += 1; v[k] = q; z[k] = s; z[k + 1] = inf
      }
      k = 0
      for q in 0..<length {
        while z[k + 1] < Float(q) { k += 1 }
        let r = v[k]
        let diff = Float(q - r)
        d[q] = diff * diff + input[offset + r * stride]
      }
      for q in 0..<length { output[offset + q * stride] = d[q] }
    }

    for x in 0..<width { edt1D(f, offset: x, stride: width, length: height, output: &g) }
    var out = [Float](repeating: 0, count: n)
    for y in 0..<height { edt1D(g, offset: y * width, stride: 1, length: width, output: &out) }
    return out.map { sqrt(max(0, $0)) }
  }
}

public extension TesseraSnapshot {
  /// Builds an exact toroidal or finite clearance field over this snapshot (no `ImageRenderer` rasterization).
  func clearanceField(
    layerIDs: Set<UUID?>? = nil,
    resolution: Int = 96,
  ) -> TesseraClearanceField {
    TesseraClearanceField(snapshot: self, layerIDs: layerIDs, resolution: resolution)
  }

  /// Finds the largest well-separated open pockets across the pattern for accent placement or Remix analysis.
  func largestOpenings(
    count: Int = 8,
    minimumRadius: CGFloat = 4,
    minimumSeparation: CGFloat? = nil,
    layerIDs: Set<UUID?>? = nil,
    resolution: Int = 96,
  ) -> [TesseraOpening] {
    clearanceField(layerIDs: layerIDs, resolution: resolution)
      .largestOpenings(count: count, minimumRadius: minimumRadius, minimumSeparation: minimumSeparation)
  }
}
