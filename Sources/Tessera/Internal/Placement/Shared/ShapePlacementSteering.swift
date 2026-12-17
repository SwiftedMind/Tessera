// By Dennis Müller

import CoreGraphics
import Foundation

/// Evaluates value-based steering fields in normalized tile space.
enum ShapePlacementSteering {
  /// Prepared evaluator for repeated sampling of a steering field on a fixed canvas.
  struct Evaluator {
    private enum PreparedShape {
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
    }

    private var preparedShape: PreparedShape
    private var lower: Double
    private var upper: Double
    private var easing: PlacementModel.SteeringField.Easing
    private var canvasSize: CGSize
    private var defaultValue: Double
    private let transformSymbolIDs: Set<UUID>?

    fileprivate init(
      field: PlacementModel.SteeringField,
      canvasSize: CGSize,
      defaultValue: Double,
    ) {
      let lower = ShapePlacementSteering.sanitize(field.values.lowerBound, fallback: defaultValue)
      let upper = ShapePlacementSteering.sanitize(field.values.upperBound, fallback: defaultValue)

      self.lower = lower
      self.upper = upper
      easing = field.easing
      self.canvasSize = canvasSize
      self.defaultValue = defaultValue
      transformSymbolIDs = field.transformSymbolIDs

      switch field.shape {
      case let .linear(from: from, to: to):
        let normalizedFrom = ShapePlacementSteering.normalizedFieldPoint(from)
        let normalizedTo = ShapePlacementSteering.normalizedFieldPoint(to)
        let axisX = normalizedTo.x - normalizedFrom.x
        let axisY = normalizedTo.y - normalizedFrom.y
        let axisLengthSquared = axisX * axisX + axisY * axisY
        preparedShape = .linear(
          from: normalizedFrom,
          axisX: axisX,
          axisY: axisY,
          axisLengthSquared: axisLengthSquared,
        )
      case let .radial(center: center, radius: radius):
        let normalizedCenter = ShapePlacementSteering.normalizedFieldPoint(center)
        let centerPoint = ShapePlacementSteering.pointFromNormalized(
          normalizedCenter,
          canvasSize: canvasSize,
        )
        let radiusPoints = ShapePlacementSteering.resolvedRadius(
          radius,
          center: centerPoint,
          canvasSize: canvasSize,
        )
        preparedShape = .radial(center: centerPoint, radius: radiusPoints)
      case let .wave(frequencyX, frequencyY, phase):
        preparedShape = .wave(
          frequencyX: ShapePlacementSteering.sanitize(frequencyX, fallback: 0),
          frequencyY: ShapePlacementSteering.sanitize(frequencyY, fallback: 0),
          phase: ShapePlacementSteering.sanitize(phase, fallback: 0),
        )
      case let .checker(columns, rows):
        preparedShape = .checker(columns: max(1, columns), rows: max(1, rows))
      case let .seamlessNoise(frequency, seed, octaves):
        preparedShape = .seamlessNoise(
          frequency: max(0.01, ShapePlacementSteering.sanitize(frequency, fallback: 1)),
          seed: seed,
          octaves: max(1, min(4, octaves)),
        )
      }
    }

    func transformValue(at position: CGPoint, for symbolID: UUID) -> Double {
      if let transformSymbolIDs, !transformSymbolIDs.contains(symbolID) { return defaultValue }

      return value(at: position)
    }

    func value(at position: CGPoint) -> Double {
      let progress: Double = switch preparedShape {
      case let .linear(from: from, axisX: axisX, axisY: axisY, axisLengthSquared: axisLengthSquared):
        linearProgress(
          position: position,
          from: from,
          axisX: axisX,
          axisY: axisY,
          axisLengthSquared: axisLengthSquared,
        )
      case let .radial(center: center, radius: radius):
        radialProgress(
          position: position,
          center: center,
          radius: radius,
        )
      case let .wave(frequencyX, frequencyY, phase):
        waveProgress(
          position: position,
          frequencyX: frequencyX,
          frequencyY: frequencyY,
          phase: phase,
        )
      case let .checker(columns, rows):
        checkerProgress(
          position: position,
          columns: columns,
          rows: rows,
        )
      case let .seamlessNoise(frequency, seed, octaves):
        seamlessNoiseProgress(
          position: position,
          frequency: frequency,
          seed: seed,
          octaves: octaves,
        )
      }

      let eased = ShapePlacementSteering.easedProgress(progress, easing: easing)
      let interpolated = lower + (upper - lower) * eased
      return ShapePlacementSteering.sanitize(interpolated, fallback: defaultValue)
    }

    /// Returns the local field gradient direction angle in radians at `position` (used for flow-aligned rotation).
    func gradientAngle(at position: CGPoint) -> Double {
      switch preparedShape {
      case let .linear(_, axisX, axisY, _):
        return atan2(axisY, axisX)
      case let .radial(center, _):
        return Double(atan2(position.y - center.y, position.x - center.x))
      case .wave, .checker, .seamlessNoise:
        let step = max(min(canvasSize.width, canvasSize.height) * 0.004, 0.5)
        let dx = value(at: CGPoint(x: position.x + step, y: position.y)) -
          value(at: CGPoint(x: position.x - step, y: position.y))
        let dy = value(at: CGPoint(x: position.x, y: position.y + step)) -
          value(at: CGPoint(x: position.x, y: position.y - step))
        guard abs(dx) > 1e-9 || abs(dy) > 1e-9 else { return 0 }

        return atan2(dy, dx)
      }
    }

    private func waveProgress(
      position: CGPoint,
      frequencyX: Double,
      frequencyY: Double,
      phase: Double,
    ) -> Double {
      let u = canvasSize.width > 0 ? Double(position.x / canvasSize.width) : 0
      let v = canvasSize.height > 0 ? Double(position.y / canvasSize.height) : 0
      let angle = 2 * Double.pi * (frequencyX * u + frequencyY * v + phase)
      return 0.5 + 0.5 * sin(angle)
    }

    private func checkerProgress(
      position: CGPoint,
      columns: Int,
      rows: Int,
    ) -> Double {
      let u = canvasSize.width > 0 ? Double(position.x / canvasSize.width) : 0
      let v = canvasSize.height > 0 ? Double(position.y / canvasSize.height) : 0
      let col = Int(floor(u * Double(columns)))
      let row = Int(floor(v * Double(rows)))
      return (col + row).isMultiple(of: 2) ? 0 : 1
    }

    /// Evaluates seamless 4D-torus fractal value noise (`0...1`) that wraps smoothly across all four tile borders.
    private func seamlessNoiseProgress(
      position: CGPoint,
      frequency: Double,
      seed: UInt64,
      octaves: Int,
    ) -> Double {
      let u = canvasSize.width > 0 ? Double(position.x / canvasSize.width) : 0
      let v = canvasSize.height > 0 ? Double(position.y / canvasSize.height) : 0
      let twoPiU = 2 * Double.pi * u
      let twoPiV = 2 * Double.pi * v
      let cosU = cos(twoPiU)
      let sinU = sin(twoPiU)
      let cosV = cos(twoPiV)
      let sinV = sin(twoPiV)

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
      let x0 = Int(floor(x))
      let y0 = Int(floor(y))
      let z0 = Int(floor(z))
      let w0 = Int(floor(w))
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
      // Map top 53 bits cleanly to [0, 1).
      return Double(h >> 11) * (1.0 / 9_007_199_254_740_992.0)
    }

    private func linearProgress(
      position: CGPoint,
      from: PlacementModel.SteeringField.Point,
      axisX: Double,
      axisY: Double,
      axisLengthSquared: Double,
    ) -> Double {
      guard axisLengthSquared > 0.000_000_1 else {
        return 0
      }

      let normalizedPoint = ShapePlacementSteering.normalizedPosition(position, canvasSize: canvasSize)
      let pointOffsetX = normalizedPoint.x - from.x
      let pointOffsetY = normalizedPoint.y - from.y
      let projected = (pointOffsetX * axisX + pointOffsetY * axisY) / axisLengthSquared
      return ShapePlacementSteering.clamp(projected, min: 0, max: 1)
    }

    private func radialProgress(
      position: CGPoint,
      center: CGPoint,
      radius: Double,
    ) -> Double {
      guard radius > 0.000_000_1 else {
        return 0
      }

      let deltaX = position.x - center.x
      let deltaY = position.y - center.y
      let distance = Double(hypot(deltaX, deltaY))
      return ShapePlacementSteering.clamp(distance / radius, min: 0, max: 1)
    }
  }

  static func evaluator(
    for field: PlacementModel.SteeringField?,
    canvasSize: CGSize,
    defaultValue: Double = 1,
  ) -> Evaluator? {
    guard let field else { return nil }

    return Evaluator(field: field, canvasSize: canvasSize, defaultValue: defaultValue)
  }

  static func value(
    for field: PlacementModel.SteeringField?,
    position: CGPoint,
    canvasSize: CGSize,
    defaultValue: Double = 1,
  ) -> Double {
    guard let evaluator = evaluator(for: field, canvasSize: canvasSize, defaultValue: defaultValue) else {
      return defaultValue
    }

    return evaluator.value(at: position)
  }

  static func maximumValue(
    for field: PlacementModel.SteeringField?,
    defaultValue: Double = 1,
  ) -> Double {
    guard let field else { return defaultValue }

    let lower = sanitize(field.values.lowerBound, fallback: defaultValue)
    let upper = sanitize(field.values.upperBound, fallback: defaultValue)
    let maximum = max(lower, upper)
    return sanitize(maximum, fallback: defaultValue)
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
      guard sanitizedFraction > 0 else {
        return autoFarthestCornerRadius(center: center, canvasSize: canvasSize)
      }

      let resolved = sanitizedFraction * min(width, height)
      let sanitizedResolved = sanitize(resolved, fallback: 0)
      guard sanitizedResolved > 0 else {
        return autoFarthestCornerRadius(center: center, canvasSize: canvasSize)
      }

      return sanitizedResolved
    }
  }

  private static func autoFarthestCornerRadius(
    center: CGPoint,
    canvasSize: CGSize,
  ) -> Double {
    let width = max(0, Double(canvasSize.width))
    let height = max(0, Double(canvasSize.height))

    let corners = [
      CGPoint(x: 0, y: 0),
      CGPoint(x: CGFloat(width), y: 0),
      CGPoint(x: 0, y: CGFloat(height)),
      CGPoint(x: CGFloat(width), y: CGFloat(height)),
    ]

    var maximumDistance = 0.0
    for corner in corners {
      let deltaX = corner.x - center.x
      let deltaY = corner.y - center.y
      let distance = Double(hypot(deltaX, deltaY))
      maximumDistance = max(maximumDistance, distance)
    }
    return maximumDistance
  }

  private static func normalizedPosition(
    _ position: CGPoint,
    canvasSize: CGSize,
  ) -> PlacementModel.SteeringField.Point {
    let x = canvasSize.width > 0 ? Double(position.x / canvasSize.width) : 0
    let y = canvasSize.height > 0 ? Double(position.y / canvasSize.height) : 0
    return PlacementModel.SteeringField.Point(
      x: clamp(x, min: 0, max: 1),
      y: clamp(y, min: 0, max: 1),
    )
  }

  private static func normalizedFieldPoint(
    _ point: PlacementModel.SteeringField.Point,
  ) -> PlacementModel.SteeringField.Point {
    PlacementModel.SteeringField.Point(
      x: clamp(sanitize(point.x, fallback: 0), min: 0, max: 1),
      y: clamp(sanitize(point.y, fallback: 0), min: 0, max: 1),
    )
  }

  private static func pointFromNormalized(
    _ point: PlacementModel.SteeringField.Point,
    canvasSize: CGSize,
  ) -> CGPoint {
    let width = max(0, canvasSize.width)
    let height = max(0, canvasSize.height)
    return CGPoint(
      x: CGFloat(point.x) * width,
      y: CGFloat(point.y) * height,
    )
  }

  private static func easedProgress(
    _ progress: Double,
    easing: PlacementModel.SteeringField.Easing,
  ) -> Double {
    switch easing {
    case .linear:
      return progress
    case .smoothStep:
      return progress * progress * (3 - 2 * progress)
    case .easeIn:
      return progress * progress
    case .easeOut:
      return 1 - (1 - progress) * (1 - progress)
    case .easeInOut:
      if progress < 0.5 {
        return 4 * progress * progress * progress
      } else {
        let value = -2 * progress + 2
        return 1 - (value * value * value) / 2
      }
    }
  }

  private static func sanitize(_ value: Double, fallback: Double) -> Double {
    value.isFinite ? value : fallback
  }

  private static func clamp(_ value: Double, min minimum: Double, max maximum: Double) -> Double {
    Swift.max(minimum, Swift.min(maximum, value))
  }
}
