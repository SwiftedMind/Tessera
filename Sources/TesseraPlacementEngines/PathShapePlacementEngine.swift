// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore

/// Places symbols along seamless periodic curves (ogees, garlands, vines, sinusoid ribbons, or custom splines).
package enum PathShapePlacementEngine {
  package typealias PlacementSymbolDescriptor = ShapePlacementEngine.PlacementSymbolDescriptor
  package typealias PinnedSymbolDescriptor = ShapePlacementEngine.PinnedSymbolDescriptor
  package typealias PlacedSymbolDescriptor = ShapePlacementEngine.PlacedSymbolDescriptor

  package static func placeSymbolDescriptors(
    in size: CGSize,
    symbolDescriptors: [PlacementSymbolDescriptor],
    pinnedSymbolDescriptors _: [PinnedSymbolDescriptor],
    edgeBehavior: TesseraEdgeBehavior,
    configuration: PlacementModel.PathPlacement,
    region: TesseraResolvedPolygonRegion? = nil,
    alphaMask: (any PlacementMask)? = nil,
  ) -> [PlacedSymbolDescriptor] {
    guard size.width > 0, size.height > 0, !symbolDescriptors.isEmpty else { return [] }

    let scaleEval = ShapePlacementSteering.evaluator(
      for: configuration.steering.scaleMultiplier,
      canvasSize: size,
      defaultValue: 1,
    )
    let rotMulEval = ShapePlacementSteering.evaluator(
      for: configuration.steering.rotationMultiplier,
      canvasSize: size,
      defaultValue: 1,
    )
    let rotOffEval = ShapePlacementSteering.evaluator(
      for: configuration.steering.rotationOffsetDegrees,
      canvasSize: size,
      defaultValue: 0,
    )
    let opacityEval = ShapePlacementSteering.evaluator(
      for: configuration.steering.opacityMultiplier,
      canvasSize: size,
      defaultValue: 1,
    )
    let maskContains = alphaMask.map { PlacementMaskContainment.containsFunction(for: $0) }

    var samples: [(position: CGPoint, tangentRadians: Double, index: Int)] = []
    let count = max(2, configuration.samplesPerCurve)

    switch configuration.curve {
    case let .ogee(columns, amplitude):
      let cols = max(1, columns)
      let colW = size.width / CGFloat(cols)
      for col in 0..<cols {
        for side in [-1.0, 1.0] {
          for i in 0..<count {
            let t = Double(i) / Double(count)
            let y = CGFloat(t) * size.height
            let wave = sin(2 * .pi * t) * amplitude * Double(colW) * side
            let dWaveDy = (2 * .pi * cos(2 * .pi * t) * amplitude * Double(colW) * side) / max(1, Double(size.height))
            let x = (CGFloat(col) + 0.5) * colW + CGFloat(wave)
            let tangent = atan2(1.0, dWaveDy)
            samples.append((CGPoint(x: x, y: y), tangent, samples.count))
          }
        }
      }

    case let .sinusoidRibbon(rows, frequency, amplitude):
      let rCount = max(1, rows)
      let rowH = size.height / CGFloat(rCount)
      let freq = max(1, frequency.rounded())
      for row in 0..<rCount {
        for i in 0..<count {
          let t = Double(i) / Double(count)
          let x = CGFloat(t) * size.width
          let yOff = sin(2 * .pi * freq * t + Double(row) * .pi) * amplitude * Double(size.height)
          let dyDx = (2 * .pi * freq * cos(2 * .pi * freq * t + Double(row) * .pi) * amplitude * Double(size.height)) /
            max(
              1,
              Double(size.width),
            )
          let y = (CGFloat(row) + 0.5) * rowH + CGFloat(yOff)
          samples.append((CGPoint(x: x, y: y), atan2(dyDx, 1), samples.count))
        }
      }

    case let .scallopGarland(rows, arches, depth):
      let rCount = max(1, rows)
      let aCount = max(1, arches)
      let rowH = size.height / CGFloat(rCount)
      for row in 0..<rCount {
        let shift = row.isMultiple(of: 2) ? 0.0 : 0.5 / Double(aCount)
        for i in 0..<count {
          let t = Double(i) / Double(count)
          let u = (t + shift).truncatingRemainder(dividingBy: 1)
          let phase = (u * Double(aCount)).truncatingRemainder(dividingBy: 1)
          let yOff = abs(sin(.pi * phase)) * depth * Double(size.height)
          let dyDx = cos(.pi * phase) * .pi * Double(aCount) * depth * Double(size.height) / max(1, Double(size.width))
          let x = CGFloat(t) * size.width
          let y = (CGFloat(row) + 0.35) * rowH + CGFloat(yOff)
          samples.append((CGPoint(x: x, y: y), atan2(dyDx, 1), samples.count))
        }
      }

    case let .meanderVine(columns, frequency, amplitude):
      let cCount = max(1, columns)
      let colW = size.width / CGFloat(cCount)
      let freq = max(1, frequency.rounded())
      for col in 0..<cCount {
        for i in 0..<count {
          let t = Double(i) / Double(count)
          let y = CGFloat(t) * size.height
          let xOff = sin(2 * .pi * freq * t + Double(col) * .pi * 0.5) * amplitude * Double(size.width)
          let dxDy =
            (2 * .pi * freq * cos(2 * .pi * freq * t + Double(col) * .pi * 0.5) * amplitude * Double(size.width)) / max(
              1,
              Double(size.height),
            )
          let x = (CGFloat(col) + 0.5) * colW + CGFloat(xOff)
          samples.append((CGPoint(x: x, y: y), atan2(1, dxDy), samples.count))
        }
      }

    case let .customSpline(points, closed):
      guard points.count >= 2 else { return [] }

      let worldPts = points.map { CGPoint(x: $0.x * size.width, y: $0.y * size.height) }
      let segCount = closed ? worldPts.count : worldPts.count - 1
      for i in 0..<count {
        let u = Double(i) / Double(closed ? count : max(1, count - 1))
        let scaled = u * Double(segCount)
        let seg = min(segCount - 1, Int(floor(scaled)))
        let lt = CGFloat(scaled - Double(seg))
        func pt(_ idx: Int) -> CGPoint {
          if closed {
            let m = ((idx % worldPts.count) + worldPts.count) % worldPts.count
            return worldPts[m]
          }
          return worldPts[max(0, min(worldPts.count - 1, idx))]
        }
        let p0 = pt(seg - 1), p1 = pt(seg), p2 = pt(seg + 1), p3 = pt(seg + 2)
        let pos = catmullRom(p0, p1, p2, p3, t: lt)
        let ahead = catmullRom(p0, p1, p2, p3, t: min(1, lt + 0.01))
        let tangent = Double(atan2(ahead.y - pos.y, ahead.x - pos.x))
        samples.append((pos, tangent, samples.count))
      }
    }

    var placed: [PlacedSymbolDescriptor] = []
    placed.reserveCapacity(samples.count)
    var choiceState = ShapePlacementEngine.ChoiceSequenceState()

    for sample in samples {
      if Task.isCancelled { return placed }
      let symIdx = sample.index % symbolDescriptors.count
      let selected = symbolDescriptors[symIdx]
      var rng = SeededGenerator(seed: configuration.seed &+ UInt64(sample.index) &* 0x9E37_79B9_7F4A_7C15)
      guard let leaf = ShapePlacementEngine.resolveLeafSymbolDescriptor(
        from: selected,
        randomGenerator: &rng,
        sequenceState: &choiceState,
      ) else { continue }

      var pos = sample.position
      var flipSign = 1.0
      if configuration.alternatingSides {
        flipSign = sample.index.isMultiple(of: 2) ? 1.0 : -1.0
        let nx = -sin(sample.tangentRadians)
        let ny = cos(sample.tangentRadians)
        pos.x += CGFloat(nx * flipSign) * configuration.lateralOffset
        pos.y += CGFloat(ny * flipSign) * configuration.lateralOffset
      }
      if edgeBehavior == .seamlessWrapping {
        pos = ShapePlacementWrapping.wrappedPosition(pos, in: size)
      }
      if let region, !region.contains(pos) { continue }
      if let maskContains, !maskContains(pos) { continue }

      let scale = max(0, leaf.resolvedScaleRange.lowerBound * (scaleEval?.transformValue(at: pos, for: leaf.id) ?? 1))
      let baseAngle = configuration.alignTangent
        ? sample.tangentRadians + configuration.tangentAngleOffset
        .radians + (configuration.alternatingSides ? flipSign * 0.45 : 0)
        : 0
      let rotMul = max(0, rotMulEval?.transformValue(at: pos, for: leaf.id) ?? 1)
      let rotOff = (rotOffEval?.transformValue(at: pos, for: leaf.id) ?? 0) * .pi / 180
      let opacity = max(0, min(1, opacityEval?.value(at: pos) ?? 1))

      placed.append(PlacedSymbolDescriptor(
        symbolId: selected.id,
        renderSymbolId: leaf.id,
        zIndex: selected.zIndex,
        sourceOrder: selected.sourceOrder,
        position: pos,
        rotationRadians: baseAngle * rotMul + rotOff,
        scale: CGFloat(scale),
        scaleX: flipSign < 0 && configuration.alternatingSides ? -1 : 1,
        scaleY: 1,
        opacity: opacity,
        clipRect: nil,
        collisionShape: leaf.collisionShape,
      ))
    }

    return placed
  }

  private static func catmullRom(_ p0: CGPoint, _ p1: CGPoint, _ p2: CGPoint, _ p3: CGPoint, t: CGFloat) -> CGPoint {
    let t2 = t * t
    let t3 = t2 * t
    let x = 0.5 *
      ((2 * p1.x) + (-p0.x + p2.x) * t + (2 * p0.x - 5 * p1.x + 4 * p2.x - p3.x) * t2 +
        (-p0.x + 3 * p1.x - 3 * p2.x + p3.x) * t3)
    let y = 0.5 *
      ((2 * p1.y) + (-p0.y + p2.y) * t + (2 * p0.y - 5 * p1.y + 4 * p2.y - p3.y) * t2 +
        (-p0.y + 3 * p1.y - 3 * p2.y + p3.y) * t3)
    return CGPoint(x: x, y: y)
  }
}
