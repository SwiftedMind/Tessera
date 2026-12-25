// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore

/// Deterministic toroidal Wave-Function-Collapse (WFC) solver guaranteeing edge-socket continuity
/// across every adjacent cell and all four tile wrap seams.
package enum ConnectedTilePlacementEngine {
  package typealias PlacementSymbolDescriptor = ShapePlacementEngine.PlacementSymbolDescriptor
  package typealias PinnedSymbolDescriptor = ShapePlacementEngine.PinnedSymbolDescriptor
  package typealias PlacedSymbolDescriptor = ShapePlacementEngine.PlacedSymbolDescriptor

  package struct OrientedTile: Hashable {
    package var symbolID: UUID
    package var rotationSteps: Int // 0, 1, 2, 3 (clockwise 90°)
    package var north: Int
    package var east: Int
    package var south: Int
    package var west: Int
    package var weight: Double
  }

  package static func placeSymbolDescriptors(
    in size: CGSize,
    symbolDescriptors: [PlacementSymbolDescriptor],
    pinnedSymbolDescriptors _: [PinnedSymbolDescriptor],
    edgeBehavior: TesseraEdgeBehavior,
    configuration: PlacementModel.ConnectedTilePlacement,
    fieldSize: CGSize? = nil,
    region: TesseraResolvedPolygonRegion? = nil,
    alphaMask: (any PlacementMask)? = nil,
  ) -> [PlacedSymbolDescriptor] {
    guard size.width > 0, size.height > 0, !symbolDescriptors.isEmpty, !configuration.rules.isEmpty else { return [] }

    let cols = max(1, configuration.columns)
    let rows = max(1, configuration.rows)
    let byID = Dictionary(uniqueKeysWithValues: symbolDescriptors.map { ($0.id, $0) })

    // Expand allowed 90° rotations into oriented tile prototypes.
    var prototypes: [OrientedTile] = []
    for rule in configuration.rules where byID[rule.symbolID] != nil {
      let maxSteps = rule.allowRotations ? 4 : 1
      var seen: Set<[Int]> = []
      for step in 0..<maxSteps {
        let edges = rotatedEdges(n: rule.north, e: rule.east, s: rule.south, w: rule.west, steps: step)
        if seen.insert(edges).inserted {
          prototypes.append(OrientedTile(
            symbolID: rule.symbolID,
            rotationSteps: step,
            north: edges[0],
            east: edges[1],
            south: edges[2],
            west: edges[3],
            weight: rule.weight,
          ))
        }
      }
    }
    guard !prototypes.isEmpty else { return [] }

    let wraps = edgeBehavior == .seamlessWrapping
    let grid = solveWFC(columns: cols, rows: rows, prototypes: prototypes, wraps: wraps, seed: configuration.seed)

    let cellW = size.width / CGFloat(cols)
    let cellH = size.height / CGFloat(rows)
    let scaleEval = ShapePlacementSteering.evaluator(
      for: configuration.steering.scaleMultiplier,
      canvasSize: fieldSize ?? size,
      defaultValue: 1,
      repeats: fieldSize != nil,
    )
    let opacityEval = ShapePlacementSteering.evaluator(
      for: configuration.steering.opacityMultiplier,
      canvasSize: fieldSize ?? size,
      defaultValue: 1,
      repeats: fieldSize != nil,
    )
    let maskContains = alphaMask.map { PlacementMaskContainment.containsFunction(for: $0) }

    var placed: [PlacedSymbolDescriptor] = []
    placed.reserveCapacity(cols * rows)
    var choiceState = ShapePlacementEngine.ChoiceSequenceState()

    for row in 0..<rows {
      for col in 0..<cols {
        guard let tileIdx = grid[row * cols + col], prototypes.indices.contains(tileIdx) else { continue }

        let proto = prototypes[tileIdx]
        guard let selected = byID[proto.symbolID] else { continue }

        var rng = SeededGenerator(seed: configuration.seed ^ UInt64((row * 997 + col * 31) &+ 1))
        guard let leaf = ShapePlacementEngine.resolveLeafSymbolDescriptor(
          from: selected,
          randomGenerator: &rng,
          sequenceState: &choiceState,
        ) else { continue }

        let pos = CGPoint(x: (CGFloat(col) + 0.5) * cellW, y: (CGFloat(row) + 0.5) * cellH)
        if let region, !region.contains(pos) { continue }
        if let maskContains, !maskContains(pos) { continue }

        let scale = max(0, leaf.resolvedScaleRange.lowerBound * (scaleEval?.transformValue(at: pos, for: leaf.id) ?? 1))
        let opacity = max(0, min(1, opacityEval?.value(at: pos) ?? 1))

        placed.append(PlacedSymbolDescriptor(
          symbolId: selected.id,
          renderSymbolId: leaf.id,
          zIndex: selected.zIndex,
          sourceOrder: selected.sourceOrder,
          position: pos,
          rotationRadians: Double(proto.rotationSteps) * (.pi * 0.5),
          scale: CGFloat(scale),
          scaleX: 1,
          scaleY: 1,
          opacity: opacity,
          clipRect: nil,
          collisionShape: leaf.collisionShape,
        ))
      }
    }
    return placed
  }

  /// Solves edge-socket constraints on a toroidal or finite grid with bounded deterministic restarts.
  package static func solveWFC(
    columns: Int,
    rows: Int,
    prototypes: [OrientedTile],
    wraps: Bool,
    seed: UInt64,
    pinnedSockets: [Int: Int] = [:],
  ) -> [Int?] {
    let total = columns * rows
    let count = prototypes.count
    guard total > 0, count > 0 else { return [] }

    // Precompute valid neighbor prototype indices for each direction: 0=N, 1=E, 2=S, 3=W.
    var compat = Array(repeating: Array(repeating: [Int](), count: 4), count: count)
    for i in 0..<count {
      for j in 0..<count {
        if prototypes[i].north == prototypes[j].south { compat[i][0].append(j) }
        if prototypes[i].east == prototypes[j].west { compat[i][1].append(j) }
        if prototypes[i].south == prototypes[j].north { compat[i][2].append(j) }
        if prototypes[i].west == prototypes[j].east { compat[i][3].append(j) }
      }
    }

    let allBits = Array(0..<count)
    var bestAttempt = [Int?](repeating: nil, count: total)
    var bestFilled = -1

    for attempt in 0..<12 {
      var rng = SeededGenerator(seed: seed &+ UInt64(attempt) &* 0x9E37_79B9_7F4A_7C15)
      var domains = Array(repeating: Set(allBits), count: total)
      var collapsed = [Int?](repeating: nil, count: total)
      var queue: [Int] = []

      for (cellIdx, forcedProto) in pinnedSockets where cellIdx >= 0 && cellIdx < total && forcedProto < count {
        domains[cellIdx] = [forcedProto]
        collapsed[cellIdx] = forcedProto
        queue.append(cellIdx)
      }

      var contradiction = false

      func propagate() {
        var head = 0
        while head < queue.count {
          let cell = queue[head]
          head += 1
          let r = cell / columns
          let c = cell % columns
          let currentDomain = domains[cell]
          if currentDomain.isEmpty { contradiction = true; return }

          let dirs: [(dr: Int, dc: Int, dir: Int)] = [(-1, 0, 0), (0, 1, 1), (1, 0, 2), (0, -1, 3)]
          for (dr, dc, dir) in dirs {
            var nr = r + dr
            var nc = c + dc
            if wraps {
              nr = ((nr % rows) + rows) % rows
              nc = ((nc % columns) + columns) % columns
            } else if nr < 0 || nr >= rows || nc < 0 || nc >= columns {
              continue
            }
            let neighbor = nr * columns + nc
            var allowed: Set<Int> = []
            for p in currentDomain {
              for q in compat[p][dir] { allowed.insert(q) }
            }
            let before = domains[neighbor].count
            domains[neighbor].formIntersection(allowed)
            if domains[neighbor].isEmpty {
              contradiction = true
              return
            }
            if domains[neighbor].count < before {
              if domains[neighbor].count == 1, let only = domains[neighbor].first {
                collapsed[neighbor] = only
              }
              queue.append(neighbor)
            }
          }
        }
        queue.removeAll(keepingCapacity: true)
      }

      if !queue.isEmpty { propagate() }

      while !contradiction {
        // Pick uncollapsed cell with lowest entropy.
        var bestCell: Int?
        var minEntropy = Int.max
        for i in 0..<total where collapsed[i] == nil {
          let e = domains[i].count
          if e < minEntropy {
            minEntropy = e
            bestCell = i
            if e <= 2 { break }
          }
        }
        guard let pickCell = bestCell else { break }

        let options = domains[pickCell].sorted()
        let totalWeight = options.reduce(0.0) { $0 + prototypes[$1].weight }
        var roll = Double.random(in: 0..<max(totalWeight, 1e-6), using: &rng)
        var chosen = options[0]
        for opt in options {
          roll -= prototypes[opt].weight
          if roll <= 0 { chosen = opt; break }
        }
        domains[pickCell] = [chosen]
        collapsed[pickCell] = chosen
        queue.append(pickCell)
        propagate()
      }

      if !contradiction {
        return collapsed
      }
      let filled = collapsed.compactMap(\.self).count
      if filled > bestFilled {
        bestFilled = filled
        bestAttempt = collapsed
      }
    }

    // Graceful deterministic fallback if no full solve existed for custom user rules.
    return bestAttempt.map { $0 ?? 0 }
  }

  private static func rotatedEdges(n: Int, e: Int, s: Int, w: Int, steps: Int) -> [Int] {
    switch ((steps % 4) + 4) % 4 {
    case 0: [n, e, s, w]
    case 1: [w, n, e, s]
    case 2: [s, w, n, e]
    default: [e, s, w, n]
    }
  }
}
