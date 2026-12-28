// By Dennis Müller

import CoreGraphics
import SwiftUI

/// Primary region API alias.
public typealias Region = TesseraCanvasRegion
/// Primary alpha-mask API alias.
public typealias AlphaMask = TesseraAlphaMaskRegion
/// Primary region-rendering API alias.
public typealias RegionRendering = TesseraRegionRendering
/// Primary edge-behavior API alias.
public typealias EdgeBehavior = TesseraEdgeBehavior

/// Type-erased, sendable cache key for region rendering and luminance fields.
public struct TesseraRegionID: Hashable, @unchecked Sendable {
  private var rawValue: AnyHashable

  public init(_ value: some Hashable & Sendable) {
    rawValue = AnyHashable(value)
  }
}

package extension TesseraRegionID {
  var deterministicFingerprintComponent: String {
    let base = rawValue.base
    return "\(String(reflecting: type(of: base))):\(String(reflecting: base))"
  }
}

extension TesseraRegionID: ExpressibleByStringLiteral {
  public init(stringLiteral value: StringLiteralType) {
    self.init(value)
  }
}

/// Defines the drawable region used by a tessera canvas.
public enum TesseraCanvasRegion: Sendable, Hashable {
  /// A full rectangular region that matches the canvas bounds.
  case rectangle
  /// A polygonal region defined by points in an arbitrary source space.
  case polygon(points: [CGPoint], mapping: TesseraPolygonMapping, padding: CGFloat)
  /// An alpha mask that defines the allowed placement region.
  case alphaMask(TesseraAlphaMaskRegion)
}

public extension Region {
  typealias Mapping = TesseraPolygonMapping
  typealias FitMode = TesseraPolygonFitMode

  static func polygon(
    _ points: [CGPoint],
    mapping: TesseraPolygonMapping = .fit(mode: .aspectFit, alignment: .center),
    padding: CGFloat = 0,
  ) -> TesseraCanvasRegion {
    .polygon(points: points, mapping: mapping, padding: padding)
  }

  static func polygon(
    _ path: CGPath,
    flatness: CGFloat = 1,
    mapping: TesseraPolygonMapping = .fit(mode: .aspectFit, alignment: .center),
    padding: CGFloat = 0,
  ) -> TesseraCanvasRegion {
    let points = TesseraPathFlattening.largestClosedPolygonPoints(from: path, flatness: flatness)
    return .polygon(points: points, mapping: mapping, padding: padding)
  }

  static func alphaMask(
    cacheKey: TesseraRegionID,
    pixelScale: CGFloat = 2,
    alphaThreshold: CGFloat = 0.5,
    sampling: TesseraAlphaMaskRegion.Sampling = .nearest,
    invert: Bool = false,
    mapping: TesseraPolygonMapping = .fit(mode: .aspectFit, alignment: .center),
    padding: CGFloat = 0,
    @ViewBuilder content: @escaping () -> some View,
  ) -> TesseraCanvasRegion {
    .alphaMask(
      TesseraAlphaMaskRegion(
        cacheKey: cacheKey,
        source: .view { AnyView(content()) },
        mapping: mapping,
        padding: padding,
        pixelScale: pixelScale,
        alphaThreshold: alphaThreshold,
        sampling: sampling,
        invert: invert,
      ),
    )
  }

  static func alphaMask(
    cacheKey: TesseraRegionID,
    image: CGImage,
    pixelScale: CGFloat = 2,
    alphaThreshold: CGFloat = 0.5,
    sampling: TesseraAlphaMaskRegion.Sampling = .nearest,
    invert: Bool = false,
    mapping: TesseraPolygonMapping = .fit(mode: .aspectFit, alignment: .center),
    padding: CGFloat = 0,
  ) -> TesseraCanvasRegion {
    .alphaMask(
      TesseraAlphaMaskRegion(
        cacheKey: cacheKey,
        source: .cgImage(image),
        mapping: mapping,
        padding: padding,
        pixelScale: pixelScale,
        alphaThreshold: alphaThreshold,
        sampling: sampling,
        invert: invert,
      ),
    )
  }
}

/// Describes how polygon points map into the canvas coordinate space.
public enum TesseraPolygonMapping: Sendable, Hashable {
  case fit(mode: TesseraPolygonFitMode, alignment: UnitPoint)
  case canvasCoordinates
}

/// Defines how polygon bounds scale into the canvas when using a fit mapping.
public enum TesseraPolygonFitMode: Sendable, Hashable {
  case aspectFit
  case aspectFill
  case stretch
}

public extension TesseraPolygonMapping {
  static func == (lhs: TesseraPolygonMapping, rhs: TesseraPolygonMapping) -> Bool {
    switch (lhs, rhs) {
    case let (.fit(lhsMode, lhsAlignment), .fit(rhsMode, rhsAlignment)):
      lhsMode == rhsMode && lhsAlignment.x == rhsAlignment.x && lhsAlignment.y == rhsAlignment.y
    case (.canvasCoordinates, .canvasCoordinates):
      true
    default:
      false
    }
  }

  func hash(into hasher: inout Hasher) {
    switch self {
    case let .fit(mode, alignment):
      hasher.combine(0)
      hasher.combine(mode)
      hasher.combine(alignment.x)
      hasher.combine(alignment.y)
    case .canvasCoordinates:
      hasher.combine(1)
    }
  }
}

/// An alpha mask used to constrain symbol placement.
public struct TesseraAlphaMaskRegion: Hashable, Sendable {
  public enum Sampling: Sendable, Hashable {
    case nearest
    case bilinear
  }

  public enum Source: Hashable, @unchecked Sendable {
    case cgImage(CGImage)
    case view(() -> AnyView)

    public static func == (lhs: Source, rhs: Source) -> Bool {
      switch (lhs, rhs) {
      case let (.cgImage(lhsImage), .cgImage(rhsImage)):
        lhsImage === rhsImage
      case (.view, .view):
        true
      default:
        false
      }
    }

    public func hash(into hasher: inout Hasher) {
      switch self {
      case let .cgImage(image):
        hasher.combine(ObjectIdentifier(image))
      case .view:
        hasher.combine(0)
      }
    }
  }

  public var cacheKey: TesseraRegionID
  public var source: Source
  public var mapping: TesseraPolygonMapping
  public var padding: CGFloat
  public var pixelScale: CGFloat
  public var alphaThreshold: CGFloat
  public var sampling: Sampling
  public var invert: Bool

  public init(
    cacheKey: TesseraRegionID,
    source: Source,
    mapping: TesseraPolygonMapping = .fit(mode: .aspectFit, alignment: .center),
    padding: CGFloat = 0,
    pixelScale: CGFloat = 2,
    alphaThreshold: CGFloat = 0.5,
    sampling: Sampling = .nearest,
    invert: Bool = false,
  ) {
    self.cacheKey = cacheKey
    self.source = source
    self.mapping = mapping
    self.padding = padding
    self.pixelScale = pixelScale
    self.alphaThreshold = alphaThreshold
    self.sampling = sampling
    self.invert = invert
  }

  public init(
    cacheKey: some Hashable & Sendable,
    image: CGImage,
    mapping: Region.Mapping = .fit(mode: .aspectFit, alignment: .center),
    padding: CGFloat = 0,
    pixelScale: CGFloat = 2,
    alphaThreshold: CGFloat = 0.5,
    sampling: Sampling = .nearest,
    invert: Bool = false,
  ) {
    self.init(
      cacheKey: TesseraRegionID(cacheKey),
      source: .cgImage(image),
      mapping: mapping,
      padding: padding,
      pixelScale: pixelScale,
      alphaThreshold: alphaThreshold,
      sampling: sampling,
      invert: invert,
    )
  }

  public init(
    cacheKey: some Hashable & Sendable,
    mapping: Region.Mapping = .fit(mode: .aspectFit, alignment: .center),
    padding: CGFloat = 0,
    pixelScale: CGFloat = 2,
    alphaThreshold: CGFloat = 0.5,
    sampling: Sampling = .nearest,
    invert: Bool = false,
    @ViewBuilder view: @escaping () -> some View,
  ) {
    self.init(
      cacheKey: TesseraRegionID(cacheKey),
      source: .view { AnyView(view()) },
      mapping: mapping,
      padding: padding,
      pixelScale: pixelScale,
      alphaThreshold: alphaThreshold,
      sampling: sampling,
      invert: invert,
    )
  }

  package func renderView(in canvasSize: CGSize) -> AnyView {
    let clampedPadding = max(padding, 0)
    let paddedSize = CGSize(
      width: max(canvasSize.width - clampedPadding * 2, 0),
      height: max(canvasSize.height - clampedPadding * 2, 0),
    )

    switch source {
    case let .cgImage(image):
      return mappedImageView(image, canvasSize: canvasSize, paddedSize: paddedSize, padding: clampedPadding)
    case let .view(builder):
      return mappedView(builder(), canvasSize: canvasSize, paddedSize: paddedSize, padding: clampedPadding)
    }
  }

  private func mappedView(_ content: AnyView, canvasSize: CGSize, paddedSize: CGSize, padding: CGFloat) -> AnyView {
    switch mapping {
    case .canvasCoordinates:
      let framed = content.frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
      guard padding > 0 else { return AnyView(framed) }

      return AnyView(framed.offset(x: padding, y: padding))
    case let .fit(mode, alignment):
      let resolvedAlignment = Alignment(
        horizontal: alignment.horizontalAlignment,
        vertical: alignment.verticalAlignment,
      )
      let mapped = switch mode {
      case .aspectFit: AnyView(content.aspectRatio(contentMode: .fit))
      case .aspectFill: AnyView(content.aspectRatio(contentMode: .fill))
      case .stretch: AnyView(content)
      }
      let framed = mapped.frame(width: paddedSize.width, height: paddedSize.height)
      let clipped = mode == .aspectFill ? AnyView(framed.clipped()) : AnyView(framed)
      return AnyView(clipped.frame(width: canvasSize.width, height: canvasSize.height, alignment: resolvedAlignment))
    }
  }

  private func mappedImageView(_ image: CGImage, canvasSize: CGSize, paddedSize: CGSize, padding: CGFloat) -> AnyView {
    let baseImage = Image(decorative: image, scale: 1, orientation: .up)
    switch mapping {
    case .canvasCoordinates:
      let framed = baseImage.frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
      guard padding > 0 else { return AnyView(framed) }

      return AnyView(framed.offset(x: padding, y: padding))
    case let .fit(mode, alignment):
      let resolvedAlignment = Alignment(
        horizontal: alignment.horizontalAlignment,
        vertical: alignment.verticalAlignment,
      )
      let resized = baseImage.resizable()
      let mapped = switch mode {
      case .aspectFit: AnyView(resized.aspectRatio(contentMode: .fit))
      case .aspectFill: AnyView(resized.aspectRatio(contentMode: .fill))
      case .stretch: AnyView(resized)
      }
      let framed = mapped.frame(width: paddedSize.width, height: paddedSize.height)
      let clipped = mode == .aspectFill ? AnyView(framed.clipped()) : AnyView(framed)
      return AnyView(clipped.frame(width: canvasSize.width, height: canvasSize.height, alignment: resolvedAlignment))
    }
  }
}

package struct TesseraResolvedPolygonRegion: Hashable, Sendable {
  package var points: [CGPoint]
  package var bounds: CGRect
  package var samplingBounds: CGRect
  package var area: CGFloat

  package func contains(_ point: CGPoint) -> Bool {
    guard points.count >= 3, bounds.contains(point) else { return false }

    var isInside = false
    var j = points.count - 1
    for i in points.indices {
      let pointA = points[i]
      let pointB = points[j]
      let intersects = ((pointA.y > point.y) != (pointB.y > point.y)) &&
        (point.x < (pointB.x - pointA.x) * (point.y - pointA.y) / (pointB.y - pointA.y) + pointA.x)
      if intersects { isInside.toggle() }
      j = i
    }
    return isInside
  }
}

package extension TesseraCanvasRegion {
  var isPolygon: Bool {
    if case .polygon = self { true } else { false }
  }

  var isAlphaMask: Bool {
    if case .alphaMask = self { true } else { false }
  }

  func resolvedPolygon(in canvasSize: CGSize) -> TesseraResolvedPolygonRegion? {
    guard canvasSize.width > 0, canvasSize.height > 0,
          case let .polygon(points, mapping, padding) = self else { return nil }

    let resolvedPoints = resolvePoints(points, mapping: mapping, canvasSize: canvasSize, padding: padding)
    guard resolvedPoints.count >= 3, let bounds = bounds(for: resolvedPoints) else {
      return TesseraResolvedPolygonRegion(points: [], bounds: .null, samplingBounds: .null, area: 0)
    }

    return TesseraResolvedPolygonRegion(
      points: resolvedPoints,
      bounds: bounds,
      samplingBounds: bounds.intersection(CGRect(origin: .zero, size: canvasSize)),
      area: polygonArea(for: resolvedPoints),
    )
  }

  func clipPath(in canvasSize: CGSize) -> Path? {
    guard let region = resolvedPolygon(in: canvasSize) else { return nil }

    return Path { path in
      guard let firstPoint = region.points.first else { return }

      path.move(to: firstPoint)
      for point in region.points.dropFirst() { path.addLine(to: point) }
      path.closeSubpath()
    }
  }

  @MainActor
  func resolvedAlphaMask(in canvasSize: CGSize) -> TesseraAlphaMask? {
    guard canvasSize.width > 0, canvasSize.height > 0, case let .alphaMask(region) = self else { return nil }

    return TesseraAlphaMaskRenderer.render(region, canvasSize: canvasSize)
  }

  private func resolvePoints(_ points: [CGPoint], mapping: TesseraPolygonMapping, canvasSize: CGSize,
                             padding: CGFloat) -> [CGPoint] {
    let clampedPadding = max(padding, 0)
    switch mapping {
    case .canvasCoordinates:
      guard clampedPadding > 0 else { return points }

      return points.map { CGPoint(x: $0.x + clampedPadding, y: $0.y + clampedPadding) }
    case let .fit(mode, alignment):
      let availableWidth = max(canvasSize.width - clampedPadding * 2, 0)
      let availableHeight = max(canvasSize.height - clampedPadding * 2, 0)
      guard availableWidth > 0, availableHeight > 0,
            let bounds = bounds(for: points), bounds.width > 0, bounds.height > 0 else { return [] }

      let sx = availableWidth / bounds.width, sy = availableHeight / bounds.height
      let (rx, ry): (CGFloat, CGFloat) = switch mode {
      case .stretch: (sx, sy)
      case .aspectFit: (min(sx, sy), min(sx, sy))
      case .aspectFill: (max(sx, sy), max(sx, sy))
      }
      let scaledW = bounds.width * rx, scaledH = bounds.height * ry
      let ox = clampedPadding + (availableWidth - scaledW) * alignment.x
      let oy = clampedPadding + (availableHeight - scaledH) * alignment.y
      return points.map { CGPoint(x: ox + ($0.x - bounds.minX) * rx, y: oy + ($0.y - bounds.minY) * ry) }
    }
  }

  private func bounds(for points: [CGPoint]) -> CGRect? {
    guard let first = points.first else { return nil }

    var minX = first.x, maxX = first.x, minY = first.y, maxY = first.y
    for p in points.dropFirst() {
      minX = min(minX, p.x); maxX = max(maxX, p.x)
      minY = min(minY, p.y); maxY = max(maxY, p.y)
    }
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }

  private func polygonArea(for points: [CGPoint]) -> CGFloat {
    guard points.count >= 3 else { return 0 }

    var sum: CGFloat = 0
    var j = points.count - 1
    for i in points.indices {
      sum += (points[j].x * points[i].y) - (points[i].x * points[j].y)
      j = i
    }
    return abs(sum) * 0.5
  }
}

private extension UnitPoint {
  var horizontalAlignment: HorizontalAlignment {
    switch x {
    case ..<0.33: .leading
    case 0.33..<0.66: .center
    default: .trailing
    }
  }

  var verticalAlignment: VerticalAlignment {
    switch y {
    case ..<0.33: .top
    case 0.33..<0.66: .center
    default: .bottom
    }
  }
}
