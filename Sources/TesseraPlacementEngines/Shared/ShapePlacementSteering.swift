// By Dennis Müller

import CoreGraphics
import Foundation
import TesseraCore

/// Evaluates scalar and vector steering fields in normalized tile space.
package enum ShapePlacementSteering {
  /// Prepared evaluator for repeated sampling of a steering field on a fixed canvas.
  package struct Evaluator {
    private indirect enum PreparedShape {
      case linear(
        from: PlacementModel.SteeringField.Point,
        axisX: Double,
        axisY: Double,
        axisLengthSquared: Double,
      )
      case radial(center: CGPoint, radius: Double)
      case wave(frequencyX: Double, frequencyY: Double, phase: Double)
      case checker(columns: Int, rows: Int)
      case seamlessNoise(frequency: Double, seed: UInt64, octaves: Int)
      case curlNoise(frequency: Double, seed: UInt64, octaves: Int, phase: Double)
      case vortex(center: CGPoint, strength: Double, falloffRadius: Double)
      case distanceTo(boundary: BoundarySDF, range: Double)
      case imageLuminance(LuminanceField)
      case combined(PreparedShape, PreparedShape, PlacementModel.SteeringField.CombineOperation)
    }

    private var preparedShape: PreparedShape
    private var lower: Double
    private var upper: Double
    private var easing: PlacementModel.SteeringField.Easing
    private var canvasSize: CGSize
    private var defaultValue: Double
    private let transformSymbolIDs: Set<UUID>?
    private var timePhase: Double
    /// Whether the field starts over at every multiple of its size.
    private let repeats: Bool

    fileprivate init(
      field: PlacementModel.SteeringField,
      canvasSize: CGSize,
      defaultValue: Double,
      time: Double = 0,
      repeats: Bool,
    ) {
      self.repeats = repeats
      lower = ShapePlacementSteering.sanitize(field.values.lowerBound, fallback: defaultValue)
      upper = ShapePlacementSteering.sanitize(field.values.upperBound, fallback: defaultValue)
      easing = field.easing
      self.canvasSize = canvasSize
      self.defaultValue = defaultValue
      transformSymbolIDs = field.transformSymbolIDs
      timePhase = time.isFinite ? time : 0
      preparedShape = Self.prepare(field.shape, canvasSize: canvasSize)
    }

    private static func prepare(
      _ shape: PlacementModel.SteeringField.Shape,
      canvasSize: CGSize,
    ) -> PreparedShape {
      switch shape {
      case let .linear(from, to):
        let normalizedFrom = ShapePlacementSteering.normalizedFieldPoint(from)
        let normalizedTo = ShapePlacementSteering.normalizedFieldPoint(to)
        let axisX = normalizedTo.x - normalizedFrom.x
        let axisY = normalizedTo.y - normalizedFrom.y
        return .linear(
          from: normalizedFrom,
          axisX: axisX,
          axisY: axisY,
          axisLengthSquared: axisX * axisX + axisY * axisY,
        )
      case let .radial(center, radius):
        let normalizedCenter = ShapePlacementSteering.normalizedFieldPoint(center)
        let centerPoint = ShapePlacementSteering.pointFromNormalized(normalizedCenter, canvasSize: canvasSize)
        let radiusPoints = ShapePlacementSteering.resolvedRadius(radius, center: centerPoint, canvasSize: canvasSize)
        return .radial(center: centerPoint, radius: radiusPoints)
      case let .wave(frequencyX, frequencyY, phase):
        return .wave(
          frequencyX: ShapePlacementSteering.sanitize(frequencyX, fallback: 0),
          frequencyY: ShapePlacementSteering.sanitize(frequencyY, fallback: 0),
          phase: ShapePlacementSteering.sanitize(phase, fallback: 0),
        )
      case let .checker(columns, rows):
        return .checker(columns: max(1, columns), rows: max(1, rows))
      case let .seamlessNoise(frequency, seed, octaves):
        return .seamlessNoise(
          frequency: max(0.01, ShapePlacementSteering.sanitize(frequency, fallback: 1)),
          seed: seed,
          octaves: max(1, min(4, octaves)),
        )
      case let .curlNoise(frequency, seed, octaves, phase):
        return .curlNoise(
          frequency: max(0.01, ShapePlacementSteering.sanitize(frequency, fallback: 1)),
          seed: seed,
          octaves: max(1, min(4, octaves)),
          phase: ShapePlacementSteering.sanitize(phase, fallback: 0),
        )
      case let .vortex(center, strength, falloff):
        let normalizedCenter = ShapePlacementSteering.normalizedFieldPoint(center)
        let centerPoint = ShapePlacementSteering.pointFromNormalized(normalizedCenter, canvasSize: canvasSize)
        let shortest = max(1, Double(min(canvasSize.width, canvasSize.height)))
        return .vortex(
          center: centerPoint,
          strength: ShapePlacementSteering.sanitize(strength, fallback: 1),
          falloffRadius: max(1, ShapePlacementSteering.sanitize(falloff, fallback: 0.5) * shortest),
        )
      case let .distanceTo(boundary, range):
        return .distanceTo(boundary: boundary, range: max(1, ShapePlacementSteering.sanitize(range, fallback: 80)))
      case let .imageLuminance(field):
        return .imageLuminance(field)
      case let .combined(lhs, rhs, op):
        return .combined(prepare(lhs, canvasSize: canvasSize), prepare(rhs, canvasSize: canvasSize), op)
      }
    }

    package func transformValue(at position: CGPoint, for symbolID: UUID) -> Double {
      if let transformSymbolIDs, !transformSymbolIDs.contains(symbolID) { return defaultValue }
      return value(at: position)
    }

    package func value(at position: CGPoint) -> Double {
      let position = repeats ? ShapePlacementWrapping.wrappedPosition(position, in: canvasSize) : position
      let progress = evaluateProgress(preparedShape, at: position)
      let eased = ShapePlacementSteering.easedProgress(progress, easing: easing)
      let interpolated = lower + (upper - lower) * eased
      return ShapePlacementSteering.sanitize(interpolated, fallback: defaultValue)
    }

    /// Returns the local field flow direction angle in radians at `position` (tangent for curl/vortex, gradient
    /// otherwise).
    package func gradientAngle(at position: CGPoint) -> Double {
      let position = repeats ? ShapePlacementWrapping.wrappedPosition(position, in: canvasSize) : position
      switch preparedShape {
      case let .linear(_, axisX, axisY, _):
        return atan2(axisY, axisX)
      case let .radial(center, _):
        return Double(atan2(position.y - center.y, position.x - center.x))
      case let .vortex(center, strength, _):
        let dx = Double(position.x - center.x)
        let dy = Double(position.y - center.y)
        let radial = atan2(dy, dx)
        return radial + (strength >= 0 ? Double.pi * 0.5 : -Double.pi * 0.5)
      case let .curlNoise(frequency, seed, octaves, phase):
        // Divergence-free 2D curl: v = (∂ψ/∂y, -∂ψ/∂x) on the seamless 4D torus.
        let step = max(min(canvasSize.width, canvasSize.height) * 0.004, 0.5)
        let dPsiDy = seamlessNoiseProgress(
          position: CGPoint(x: position.x, y: position.y + step),
          frequency: frequency,
          seed: seed,
          octaves: octaves,
          phase: phase + timePhase,
        ) - seamlessNoiseProgress(
          position: CGPoint(x: position.x, y: position.y - step),
          frequency: frequency,
          seed: seed,
          octaves: octaves,
          phase: phase + timePhase,
        )
        let dPsiDx = seamlessNoiseProgress(
          position: CGPoint(x: position.x + step, y: position.y),
          frequency: frequency,
          seed: seed,
          octaves: octaves,
          phase: phase + timePhase,
        ) - seamlessNoiseProgress(
          position: CGPoint(x: position.x - step, y: position.y),
          frequency: frequency,
          seed: seed,
          octaves: octaves,
          phase: phase + timePhase,
        )
        guard abs(dPsiDy) > 1e-9 || abs(dPsiDx) > 1e-9 else { return 0 }

        return atan2(-dPsiDx, dPsiDy)
      case let .distanceTo(boundary, _):
        let n = boundary.gradient(at: position)
        return Double(atan2(n.x, -n.y))
      case .wave, .checker, .seamlessNoise, .imageLuminance, .combined:
        let step = max(min(canvasSize.width, canvasSize.height) * 0.004, 0.5)
        let dx = value(at: CGPoint(x: position.x + step, y: position.y)) -
          value(at: CGPoint(x: position.x - step, y: position.y))
        let dy = value(at: CGPoint(x: position.x, y: position.y + step)) -
          value(at: CGPoint(x: position.x, y: position.y - step))
        guard abs(dx) > 1e-9 || abs(dy) > 1e-9 else { return 0 }

        return atan2(dy, dx)
      }
    }

    private func evaluateProgress(_ shape: PreparedShape, at position: CGPoint) -> Double {
      switch shape {
      case let .linear(from, axisX, axisY, axisLengthSquared):
        return linearProgress(
          position: position,
          from: from,
          axisX: axisX,
          axisY: axisY,
          axisLengthSquared: axisLengthSquared,
        )
      case let .radial(center, radius):
        return radialProgress(position: position, center: center, radius: radius)
      case let .wave(frequencyX, frequencyY, phase):
        return waveProgress(
          position: position,
          frequencyX: frequencyX,
          frequencyY: frequencyY,
          phase: phase + timePhase,
        )
      case let .checker(columns, rows):
        return checkerProgress(position: position, columns: columns, rows: rows)
      case let .seamlessNoise(frequency, seed, octaves):
        return seamlessNoiseProgress(
          position: position,
          frequency: frequency,
          seed: seed,
          octaves: octaves,
          phase: timePhase,
        )
      case let .curlNoise(frequency, seed, octaves, phase):
        return seamlessNoiseProgress(
          position: position,
          frequency: frequency,
          seed: seed,
          octaves: octaves,
          phase: phase + timePhase,
        )
      case let .vortex(center, strength, falloffRadius):
        let dist = Double(hypot(position.x - center.x, position.y - center.y))
        let falloff = exp(-pow(dist / max(1, falloffRadius), 2))
        let angle = Double(atan2(position.y - center.y, position.x - center.x))
        let swirl = 0.5 + 0.5 * sin(angle * 2 + dist / max(1, falloffRadius) * strength * 4 + timePhase * 2 * .pi)
        return ShapePlacementSteering.clamp(falloff * swirl + (1 - falloff) * 0.5, min: 0, max: 1)
      case let .distanceTo(boundary, range):
        let d = Double(boundary.distance(at: position))
        return ShapePlacementSteering.clamp(d / max(1, range), min: 0, max: 1)
      case let .imageLuminance(field):
        let u = canvasSize.width > 0 ? Double(position.x / canvasSize.width) : 0.5
        let v = canvasSize.height > 0 ? Double(position.y / canvasSize.height) : 0.5
        return ShapePlacementSteering.clamp(field.sample(u: u, v: v), min: 0, max: 1)
      case let .combined(lhs, rhs, op):
        let a = evaluateProgress(lhs, at: position)
        let b = evaluateProgress(rhs, at: position)
        let combined: Double = switch op {
        case .add: (a + b) * 0.5
        case .multiply: a * b
        case let .mix(t): a + (b - a) * ShapePlacementSteering.clamp(t, min: 0, max: 1)
        case .max: max(a, b)
        case .min: min(a, b)
        }
        return ShapePlacementSteering.clamp(combined, min: 0, max: 1)
      }
    }

    private func waveProgress(position: CGPoint, frequencyX: Double, frequencyY: Double, phase: Double) -> Double {
      let u = canvasSize.width > 0 ? Double(position.x / canvasSize.width) : 0
      let v = canvasSize.height > 0 ? Double(position.y / canvasSize.height) : 0
      let angle = 2 * Double.pi * (frequencyX * u + frequencyY * v + phase)
      return 0.5 + 0.5 * sin(angle)
    }

    private func checkerProgress(position: CGPoint, columns: Int, rows: Int) -> Double {
      let u = canvasSize.width > 0 ? Double(position.x / canvasSize.width) : 0
      let v = canvasSize.height > 0 ? Double(position.y / canvasSize.height) : 0
      let col = Int(floor(u * Double(columns)))
      let row = Int(floor(v * Double(rows)))
      return (col + row).isMultiple(of: 2) ? 0 : 1
    }

    /// Evaluates seamless 4D-torus fractal value noise (`0...1`) with optional periodic time `phase`.
    private func seamlessNoiseProgress(
      position: CGPoint,
      frequency: Double,
      seed: UInt64,
      octaves: Int,
      phase: Double = 0,
    ) -> Double {
      let u = canvasSize.width > 0 ? Double(position.x / canvasSize.width) : 0
      let v = canvasSize.height > 0 ? Double(position.y / canvasSize.height) : 0
      let phaseRad = 2 * Double.pi * phase
      let twoPiU = 2 * Double.pi * u + phaseRad
      let twoPiV = 2 * Double.pi * v - phaseRad
      let cosU = cos(twoPiU), sinU = sin(twoPiU)
      let cosV = cos(twoPiV), sinV = sin(twoPiV)

      var sum = 0.0
      var amplitude = 1.0
      var amplitudeTotal = 0.0
      var currentFrequency = frequency

      for octave in 0..<octaves {
        let radius = currentFrequency / (2 * Double.pi)
        let x = cosU * radius
        let y = sinU * radius
        let z = cosV * radius
        let w = sinV * radius
        let octaveSeed = seed &+ UInt64(octave) &* 0x9E37_79B9_7F4A_7C15
        sum += Self.valueNoise4D(x: x, y: y, z: z, w: w, seed: octaveSeed) * amplitude
        amplitudeTotal += amplitude
        amplitude *= 0.5
        currentFrequency *= 2
      }

      guard amplitudeTotal > 0 else { return 0.5 }

      return ShapePlacementSteering.clamp(sum / amplitudeTotal, min: 0, max: 1)
    }

    private static func valueNoise4D(x: Double, y: Double, z: Double, w: Double, seed: UInt64) -> Double {
      let x0 = Int(floor(x)), y0 = Int(floor(y)), z0 = Int(floor(z)), w0 = Int(floor(w))
      let fx = quinticFade(x - Double(x0))
      let fy = quinticFade(y - Double(y0))
      let fz = quinticFade(z - Double(z0))
      let fw = quinticFade(w - Double(w0))

      var accumulator = 0.0
      for dw in 0...1 {
        let ww = dw == 0 ? (1 - fw) : fw
        let wz = w0 + dw
        for dz in 0...1 {
          let wzWeight = ww * (dz == 0 ? (1 - fz) : fz)
          let zz = z0 + dz
          for dy in 0...1 {
            let wzyWeight = wzWeight * (dy == 0 ? (1 - fy) : fy)
            let yy = y0 + dy
            let c0 = hash4D(x: x0, y: yy, z: zz, w: wz, seed: seed)
            let c1 = hash4D(x: x0 + 1, y: yy, z: zz, w: wz, seed: seed)
            accumulator += wzyWeight * (c0 + (c1 - c0) * fx)
          }
        }
      }
      return accumulator
    }

    @inline(__always)
    private static func quinticFade(_ t: Double) -> Double {
      t * t * t * (t * (t * 6 - 15) + 10)
    }

    @inline(__always)
    private static func hash4D(x: Int, y: Int, z: Int, w: Int, seed: UInt64) -> Double {
      var h = seed
      h ^= UInt64(bitPattern: Int64(x)) &* 0x9E37_79B9_7F4A_7C15
      h ^= UInt64(bitPattern: Int64(y)) &* 0xBF58_476D_1CE4_E5B9
      h ^= UInt64(bitPattern: Int64(z)) &* 0x94D0_49BB_1331_11EB
      h ^= UInt64(bitPattern: Int64(w)) &* 0xD1B5_4A32_D192_ED03
      h = (h ^ (h >> 30)) &* 0xBF58_476D_1CE4_E5B9
      h = (h ^ (h >> 27)) &* 0x94D0_49BB_1331_11EB
      h ^= h >> 31
      return Double(h >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }

    private func linearProgress(
      position: CGPoint,
      from: PlacementModel.SteeringField.Point,
      axisX: Double,
      axisY: Double,
      axisLengthSquared: Double,
    ) -> Double {
      guard axisLengthSquared > 0.000_000_1 else { return 0 }

      let normalizedPoint = ShapePlacementSteering.normalizedPosition(position, canvasSize: canvasSize)
      let projected = ((normalizedPoint.x - from.x) * axisX + (normalizedPoint.y - from.y) * axisY) / axisLengthSquared
      return ShapePlacementSteering.clamp(projected, min: 0, max: 1)
    }

    private func radialProgress(position: CGPoint, center: CGPoint, radius: Double) -> Double {
      guard radius > 0.000_000_1 else { return 0 }

      let distance = Double(hypot(position.x - center.x, position.y - center.y))
      return ShapePlacementSteering.clamp(distance / radius, min: 0, max: 1)
    }
  }

  package static func evaluator(
    for field: PlacementModel.SteeringField?,
    canvasSize: CGSize,
    defaultValue: Double = 1,
    time: Double = 0,
    repeats: Bool = false,
  ) -> Evaluator? {
    guard let field else { return nil }

    return Evaluator(field: field, canvasSize: canvasSize, defaultValue: defaultValue, time: time, repeats: repeats)
  }

  package static func value(
    for field: PlacementModel.SteeringField?,
    position: CGPoint,
    canvasSize: CGSize,
    defaultValue: Double = 1,
    time: Double = 0,
  ) -> Double {
    guard let evaluator = evaluator(for: field, canvasSize: canvasSize, defaultValue: defaultValue, time: time) else {
      return defaultValue
    }

    return evaluator.value(at: position)
  }

  package static func maximumValue(for field: PlacementModel.SteeringField?, defaultValue: Double = 1) -> Double {
    guard let field else { return defaultValue }

    let lower = sanitize(field.values.lowerBound, fallback: defaultValue)
    let upper = sanitize(field.values.upperBound, fallback: defaultValue)
    return sanitize(max(lower, upper), fallback: defaultValue)
  }

  private static func resolvedRadius(
    _ radius: PlacementModel.SteeringField.Radius,
    center: CGPoint,
    canvasSize: CGSize,
  ) -> Double {
    switch radius {
    case .autoFarthestCorner:
      return autoFarthestCornerRadius(center: center, canvasSize: canvasSize)
    case let .shortestSideFraction(fraction):
      let width = max(0, Double(canvasSize.width))
      let height = max(0, Double(canvasSize.height))
      let sanitizedFraction = sanitize(fraction, fallback: 0)
      guard sanitizedFraction > 0 else { return autoFarthestCornerRadius(center: center, canvasSize: canvasSize) }

      let resolved = sanitize(sanitizedFraction * min(width, height), fallback: 0)
      return resolved > 0 ? resolved : autoFarthestCornerRadius(center: center, canvasSize: canvasSize)
    }
  }

  private static func autoFarthestCornerRadius(center: CGPoint, canvasSize: CGSize) -> Double {
    let corners = [
      CGPoint(x: 0, y: 0),
      CGPoint(x: max(0, canvasSize.width), y: 0),
      CGPoint(x: 0, y: max(0, canvasSize.height)),
      CGPoint(x: max(0, canvasSize.width), y: max(0, canvasSize.height)),
    ]
    return corners.map { Double(hypot($0.x - center.x, $0.y - center.y)) }.max() ?? 0
  }

  private static func normalizedPosition(_ position: CGPoint, canvasSize: CGSize) -> PlacementModel.SteeringField
    .Point {
    let x = canvasSize.width > 0 ? Double(position.x / canvasSize.width) : 0
    let y = canvasSize.height > 0 ? Double(position.y / canvasSize.height) : 0
    return PlacementModel.SteeringField.Point(x: clamp(x, min: 0, max: 1), y: clamp(y, min: 0, max: 1))
  }

  private static func normalizedFieldPoint(_ point: PlacementModel.SteeringField.Point) -> PlacementModel.SteeringField
    .Point {
    PlacementModel.SteeringField.Point(
      x: clamp(sanitize(point.x, fallback: 0), min: 0, max: 1),
      y: clamp(sanitize(point.y, fallback: 0), min: 0, max: 1),
    )
  }

  private static func pointFromNormalized(_ point: PlacementModel.SteeringField.Point, canvasSize: CGSize) -> CGPoint {
    CGPoint(x: CGFloat(point.x) * max(0, canvasSize.width), y: CGFloat(point.y) * max(0, canvasSize.height))
  }

  private static func easedProgress(_ progress: Double, easing: PlacementModel.SteeringField.Easing) -> Double {
    switch easing {
    case .linear: return progress
    case .smoothStep: return progress * progress * (3 - 2 * progress)
    case .easeIn: return progress * progress
    case .easeOut: return 1 - (1 - progress) * (1 - progress)
    case .easeInOut:
      if progress < 0.5 { return 4 * progress * progress * progress }
      let v = -2 * progress + 2
      return 1 - (v * v * v) / 2
    }
  }

  private static func sanitize(_ value: Double, fallback: Double) -> Double {
    value.isFinite ? value : fallback
  }

  private static func clamp(_ value: Double, min minimum: Double, max maximum: Double) -> Double {
    Swift.max(minimum, Swift.min(maximum, value))
  }
}
