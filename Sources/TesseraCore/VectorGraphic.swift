// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI

/// Pure-Sendable Vector Scene IR for zero-quantization rendering, native `<defs>`/`<use>` SVG export,
/// direct CoreGraphics PDF rendering, color-separated ink plates, and automatic collision geometry.
///
/// Coordinates are centered at `(0, 0)` within `bounds` (matching `CollisionShape` local space).
public struct VectorGraphic: Hashable, Sendable {
  /// Semantic ink role enabling instant palette recoloring, Light/Dark CSS tokens, and ink-plate separation.
  public enum InkRole: Hashable, Codable, Sendable {
    case primary
    case secondary
    case tertiary
    case accent(Int)
    case background
    case custom(String)

    public var cssVariableName: String {
      switch self {
      case .primary: "--tessera-ink-1"
      case .secondary: "--tessera-ink-2"
      case .tertiary: "--tessera-ink-3"
      case let .accent(index): "--tessera-accent-\(index)"
      case .background: "--tessera-paper"
      case let .custom(name): "--tessera-\(name)"
      }
    }
  }

  /// Immutable, `Hashable` RGBA color in sRGB space (`0...1`).
  public struct RGBA: Hashable, Codable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
      self.red = red
      self.green = green
      self.blue = blue
      self.alpha = alpha
    }

    public init(_ resolved: Color.Resolved) {
      red = Double(resolved.red)
      green = Double(resolved.green)
      blue = Double(resolved.blue)
      alpha = Double(resolved.opacity)
    }

    public var swiftUIColor: Color {
      Color(.sRGB, red: red, green: green, blue: blue, opacity: alpha)
    }

    public var cgColor: CGColor {
      CGColor(
        colorSpace: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
        components: [CGFloat(red), CGFloat(green), CGFloat(blue), CGFloat(alpha)],
      ) ?? CGColor(red: CGFloat(red), green: CGFloat(green), blue: CGFloat(blue), alpha: CGFloat(alpha))
    }

    public var hexString: String {
      let r = Int(max(0, min(255, (red * 255).rounded())))
      let g = Int(max(0, min(255, (green * 255).rounded())))
      let b = Int(max(0, min(255, (blue * 255).rounded())))
      return String(format: "#%02x%02x%02x", r, g, b)
    }
  }

  /// Fill or stroke paint description.
  public enum Paint: Hashable, Codable, Sendable {
    case solid(RGBA, role: InkRole? = nil)
    case linearGradient(stops: [GradientStop], start: CGPoint, end: CGPoint)
    case radialGradient(stops: [GradientStop], center: CGPoint, startRadius: CGFloat, endRadius: CGFloat)

    public struct GradientStop: Hashable, Codable, Sendable {
      public var color: RGBA
      public var location: Double
      public var role: InkRole?

      public init(color: RGBA, location: Double, role: InkRole? = nil) {
        self.color = color
        self.location = location
        self.role = role
      }
    }

    /// Primary ink role associated with this paint, if any.
    public var inkRole: InkRole? {
      switch self {
      case let .solid(_, role): role
      case let .linearGradient(stops, _, _): stops.first?.role
      case let .radialGradient(stops, _, _, _): stops.first?.role
      }
    }

    package var isVisible: Bool {
      switch self {
      case let .solid(color, _): color.alpha > 0.01
      case let .linearGradient(stops, _, _): stops.contains { $0.color.alpha > 0.01 }
      case let .radialGradient(stops, _, _, _): stops.contains { $0.color.alpha > 0.01 }
      }
    }

    /// Returns a recolored copy using a palette mapping by `InkRole`.
    public func recolored(using palette: [InkRole: RGBA]) -> Self {
      switch self {
      case let .solid(color, role):
        if let role, let replacement = palette[role] {
          return .solid(
            RGBA(red: replacement.red, green: replacement.green, blue: replacement.blue,
                 alpha: color.alpha * replacement.alpha),
            role: role,
          )
        }
        return self
      case let .linearGradient(stops, start, end):
        return .linearGradient(
          stops: stops.map { stop in
            if let role = stop.role, let rep = palette[role] {
              return GradientStop(
                color: RGBA(red: rep.red, green: rep.green, blue: rep.blue, alpha: stop.color.alpha * rep.alpha),
                location: stop.location,
                role: role,
              )
            }
            return stop
          },
          start: start,
          end: end,
        )
      case let .radialGradient(stops, center, startRadius, endRadius):
        return .radialGradient(
          stops: stops.map { stop in
            if let role = stop.role, let rep = palette[role] {
              return GradientStop(
                color: RGBA(red: rep.red, green: rep.green, blue: rep.blue, alpha: stop.color.alpha * rep.alpha),
                location: stop.location,
                role: role,
              )
            }
            return stop
          },
          center: center,
          startRadius: startRadius,
          endRadius: endRadius,
        )
      }
    }
  }

  /// Stroke style parameters.
  public struct Stroke: Hashable, Codable, Sendable {
    public enum LineCap: String, Hashable, Codable, Sendable {
      case butt
      case round
      case square
      package var cgCap: CGLineCap {
        switch self {
        case .butt: .butt
        case .round: .round
        case .square: .square
        }
      }
    }

    public enum LineJoin: String, Hashable, Codable, Sendable {
      case miter
      case round
      case bevel
      package var cgJoin: CGLineJoin {
        switch self {
        case .miter: .miter
        case .round: .round
        case .bevel: .bevel
        }
      }
    }

    public var paint: Paint
    public var lineWidth: CGFloat
    public var lineCap: LineCap
    public var lineJoin: LineJoin
    public var miterLimit: CGFloat
    public var dash: [CGFloat]
    public var dashPhase: CGFloat

    public init(
      paint: Paint,
      lineWidth: CGFloat = 1,
      lineCap: LineCap = .round,
      lineJoin: LineJoin = .round,
      miterLimit: CGFloat = 10,
      dash: [CGFloat] = [],
      dashPhase: CGFloat = 0,
    ) {
      self.paint = paint
      self.lineWidth = lineWidth
      self.lineCap = lineCap
      self.lineJoin = lineJoin
      self.miterLimit = miterLimit
      self.dash = dash
      self.dashPhase = dashPhase
    }
  }

  /// Value-semantic, `Codable` & `Hashable` vector path representation.
  public struct VectorPath: Hashable, Codable, Sendable {
    public enum Command: Hashable, Codable, Sendable {
      case moveTo(CGPoint)
      case lineTo(CGPoint)
      case quadCurve(to: CGPoint, control: CGPoint)
      case cubicCurve(to: CGPoint, control1: CGPoint, control2: CGPoint)
      case close
    }

    /// Keep a detailed drawing in a single representation. Replaying all of its
    /// curves on every appearance is expensive, especially on repeated artwork.
    private enum Storage: Sendable {
      case commands([Command])
      case drawing(Path)
    }

    private var storage: Storage
    public var commands: [Command] {
      get {
        switch storage {
        case let .commands(list): list
        case let .drawing(path): Self.commands(of: path.cgPath)
        }
      }
      set { storage = .commands(newValue) }
      _modify {
        // Transfer the buffer for in-place edits. Repeated appends must not copy it.
        var list = commands
        storage = .commands([])
        defer { storage = .commands(list) }
        yield &list
      }
    }

    private enum CodingKeys: CodingKey { case commands }

    public init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      try self.init(commands: container.decode([Command].self, forKey: .commands))
    }

    public func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(commands, forKey: .commands)
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
      if case let .drawing(a) = lhs.storage, case let .drawing(b) = rhs.storage { return a.cgPath == b.cgPath }
      return lhs.commands == rhs.commands
    }

    public func hash(into hasher: inout Hasher) { hasher.combine(commands) }

    public init(commands: [Command] = []) {
      storage = .commands(commands)
    }

    /// Creates a `VectorPath` from any `CGPath`.
    public init(cgPath: CGPath) {
      let list = Self.commands(of: cgPath)
      // Some native shapes carry special geometry that differs from a path
      // rebuilt using the very same commands. Preserve command semantics.
      if list.count >= 64, !cgPath.isEmpty, let immutable = cgPath.copy(), immutable == Self.build(list) {
        storage = .drawing(Path(immutable))
      } else {
        storage = .commands(list)
      }
    }

    private static func commands(of cgPath: CGPath) -> [Command] {
      var list: [Command] = []
      cgPath.applyWithBlock { elementPointer in
        let element = elementPointer.pointee
        switch element.type {
        case .moveToPoint:
          list.append(.moveTo(element.points[0]))
        case .addLineToPoint:
          list.append(.lineTo(element.points[0]))
        case .addQuadCurveToPoint:
          list.append(.quadCurve(to: element.points[1], control: element.points[0]))
        case .addCurveToPoint:
          list.append(.cubicCurve(to: element.points[2], control1: element.points[0], control2: element.points[1]))
        case .closeSubpath:
          list.append(.close)
        @unknown default:
          break
        }
      }
      return list
    }

    /// Creates a `VectorPath` from a SwiftUI `Path`.
    public init(_ path: Path) {
      self.init(cgPath: path.cgPath)
    }

    /// Convenience ellipse path.
    public static func ellipse(in rect: CGRect) -> Self {
      Self(cgPath: CGPath(ellipseIn: rect, transform: nil))
    }

    /// Convenience rounded rectangle path.
    public static func roundedRect(_ rect: CGRect, cornerRadius: CGFloat) -> Self {
      let r = max(0, min(cornerRadius, min(rect.width, rect.height) * 0.5))
      return Self(cgPath: CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil))
    }

    /// Convenience closed polygon path.
    public static func polygon(_ points: [CGPoint]) -> Self {
      guard let first = points.first else { return Self() }

      var cmds: [Command] = [.moveTo(first)]
      for pt in points.dropFirst() { cmds.append(.lineTo(pt)) }
      cmds.append(.close)
      return Self(commands: cmds)
    }

    /// Converts back to a `CGPath`.
    public func makeCGPath() -> CGPath {
      switch storage {
      case let .commands(list): Self.build(list)
      case let .drawing(path): path.cgPath
      }
    }

    private static func build(_ commands: [Command]) -> CGPath {
      let mutable = CGMutablePath()
      for command in commands {
        switch command {
        case let .moveTo(p): mutable.move(to: p)
        case let .lineTo(p): mutable.addLine(to: p)
        case let .quadCurve(to, control): mutable.addQuadCurve(to: to, control: control)
        case let .cubicCurve(to, c1, c2): mutable.addCurve(to: to, control1: c1, control2: c2)
        case .close: mutable.closeSubpath()
        }
      }
      return mutable
    }

    /// Converts to a SwiftUI `Path`.
    public func makeSwiftUIPath() -> Path {
      if case let .drawing(path) = storage { return path }
      return Path(makeCGPath())
    }

    /// Serializes to an SVG `d="..."` attribute string with compact formatting.
    public func svgPathData(precision: Int = 2) -> String {
      func fmt(_ value: CGFloat) -> String { SVGNumber.format(value, precision: precision) }
      var parts: [String] = []
      let commands = commands
      parts.reserveCapacity(commands.count)
      for command in commands {
        switch command {
        case let .moveTo(p): parts.append("M\(fmt(p.x)) \(fmt(p.y))")
        case let .lineTo(p): parts.append("L\(fmt(p.x)) \(fmt(p.y))")
        case let .quadCurve(to, c): parts.append("Q\(fmt(c.x)) \(fmt(c.y)) \(fmt(to.x)) \(fmt(to.y))")
        case let .cubicCurve(to, c1, c2): parts
          .append("C\(fmt(c1.x)) \(fmt(c1.y)) \(fmt(c2.x)) \(fmt(c2.y)) \(fmt(to.x)) \(fmt(to.y))")
        case .close: parts.append("Z")
        }
      }
      return parts.joined(separator: " ")
    }
  }

  /// Drawable node inside a `VectorGraphic`.
  public indirect enum Element: Hashable, Codable, Sendable {
    case shape(
      path: VectorPath,
      fill: Paint? = nil,
      eoFill: Bool = false,
      stroke: Stroke? = nil,
      opacity: Double = 1,
      blendMode: TesseraBlendMode = .normal,
    )
    case group(
      translation: CGPoint = .zero,
      rotationRadians: Double = 0,
      scaleX: CGFloat = 1,
      scaleY: CGFloat = 1,
      opacity: Double = 1,
      blendMode: TesseraBlendMode = .normal,
      clipPath: VectorPath? = nil,
      children: [Element],
    )

    public func recolored(using palette: [InkRole: RGBA]) -> Self {
      switch self {
      case let .shape(path, fill, eoFill, stroke, opacity, blendMode):
        let newStroke = stroke.map { s in
          Stroke(
            paint: s.paint.recolored(using: palette),
            lineWidth: s.lineWidth,
            lineCap: s.lineCap,
            lineJoin: s.lineJoin,
            miterLimit: s.miterLimit,
            dash: s.dash,
            dashPhase: s.dashPhase,
          )
        }
        return .shape(
          path: path,
          fill: fill?.recolored(using: palette),
          eoFill: eoFill,
          stroke: newStroke,
          opacity: opacity,
          blendMode: blendMode,
        )
      case let .group(tx, rot, sx, sy, opacity, blendMode, clip, children):
        return .group(
          translation: tx,
          rotationRadians: rot,
          scaleX: sx,
          scaleY: sy,
          opacity: opacity,
          blendMode: blendMode,
          clipPath: clip,
          children: children.map { $0.recolored(using: palette) },
        )
      }
    }
  }

  /// Visual size of the graphic in local points (centered at `.zero`).
  public var size: CGSize
  /// Ordered back-to-front vector drawing commands.
  public var elements: [Element]
  /// Optional local anchors / negative-space openings exposed to attached companion layers.
  public var anchors: [SymbolAnchor]

  public init(
    size: CGSize,
    elements: [Element],
    anchors: [SymbolAnchor] = [],
  ) {
    self.size = size
    self.elements = elements
    self.anchors = anchors
  }

  /// Returns a recolored copy without modifying geometry.
  public func recolored(using palette: [InkRole: RGBA]) -> Self {
    Self(
      size: size,
      elements: elements.map { $0.recolored(using: palette) },
      anchors: anchors,
    )
  }

  /// Collects all distinct ink roles (or fallback hex strings) present in this graphic for ink-plate separation.
  public func inkRoles() -> [InkRole] {
    var seen: Set<InkRole> = []
    var ordered: [InkRole] = []
    func visit(_ element: Element) {
      switch element {
      case let .shape(_, fill, _, stroke, _, _):
        if let role = fill?.inkRole, seen.insert(role).inserted { ordered.append(role) }
        if let role = stroke?.paint.inkRole, seen.insert(role).inserted { ordered.append(role) }
      case let .group(_, _, _, _, _, _, _, children):
        for child in children { visit(child) }
      }
    }
    for el in elements { visit(el) }
    return ordered
  }

  /// Extracts a combined `CGPath` of all elements in local symbol space (used for clip-to-previous-layer and
  /// auto-colliders).
  public func combinedCGPath() -> CGPath {
    let combined = CGMutablePath()
    func append(_ element: Element, transform: CGAffineTransform) {
      switch element {
      case let .shape(path, _, _, _, _, _):
        var t = transform
        if let transformed = path.makeCGPath().copy(using: &t) {
          combined.addPath(transformed)
        }
      case let .group(translation, rotation, sx, sy, _, _, _, children):
        let childTransform = transform
          .translatedBy(x: translation.x, y: translation.y)
          .rotated(by: rotation)
          .scaledBy(x: sx, y: sy)
        for child in children { append(child, transform: childTransform) }
      }
    }
    for el in elements { append(el, transform: .identity) }
    return combined
  }

  /// The area this graphic paints, which can reach past `size`.
  public func inkBounds() -> CGRect {
    func bounds(_ element: Element) -> CGRect {
      switch element {
      case let .shape(path, _, _, stroke, _, _):
        let reach = (stroke?.lineWidth ?? 0) * (stroke?.lineJoin == .miter ? 2 : 0.71)
        return path.makeCGPath().boundingBoxOfPath.insetBy(dx: -reach, dy: -reach)
      case let .group(translation, rotation, scaleX, scaleY, _, _, clipPath, children):
        var area = children.map(bounds).reduce(CGRect.null) { $0.union($1) }
        if let clipPath { area = area.intersection(clipPath.makeCGPath().boundingBoxOfPath) }
        return area.applying(
          CGAffineTransform(translationX: translation.x, y: translation.y).rotated(by: rotation)
            .scaledBy(x: scaleX, y: scaleY),
        )
      }
    }
    return elements.map(bounds).reduce(CGRect.null) { $0.union($1) }
  }

  /// Everything this graphic paints as one filled shape, including the width of its lines. Every outer edge winds the
  /// same way, so overlapping outlines can be joined without cancelling each other out.
  public func inkOutline() -> CGPath? {
    func outline(_ elements: [Element]) -> CGMutablePath {
      let ink = CGMutablePath()
      for element in elements {
        switch element {
        case let .shape(vectorPath, fill, eoFill, stroke, opacity, _):
          guard opacity > 0.01 else { continue }

          let path = vectorPath.makeCGPath()
          if let fill, fill.isVisible { ink.addPath(path.normalized(using: eoFill ? .evenOdd : .winding)) }
          if let stroke, stroke.lineWidth > 0, stroke.paint.isVisible {
            let dashed = stroke.dash.isEmpty ? path : path.copy(
              dashingWithPhase: stroke.dashPhase,
              lengths: stroke.dash,
            )
            ink.addPath(dashed.copy(
              strokingWithWidth: stroke.lineWidth,
              lineCap: stroke.lineCap.cgCap,
              lineJoin: stroke.lineJoin.cgJoin,
              miterLimit: stroke.miterLimit,
            ).normalized(using: .winding))
          }
        case let .group(translation, rotation, scaleX, scaleY, opacity, _, clipPath, children):
          guard opacity > 0.01 else { continue }

          var content: CGPath = outline(children)
          if let clipPath { content = content.intersection(clipPath.makeCGPath(), using: .winding) }
          let transform = CGAffineTransform(translationX: translation.x, y: translation.y)
            .rotated(by: rotation)
            .scaledBy(x: scaleX, y: scaleY)
          ink.addPath(content, transform: transform)
        }
      }
      return ink
    }
    let ink = outline(elements)
    return ink.isEmpty ? nil : ink
  }

  /// Returns a copy with every color replaced, without modifying geometry.
  package func mappingColors(_ transform: (RGBA, InkRole?) -> RGBA) -> Self {
    func mapped(_ paint: Paint) -> Paint {
      switch paint {
      case let .solid(color, role):
        .solid(transform(color, role), role: role)
      case let .linearGradient(stops, start, end):
        .linearGradient(stops: stops.map(mapped), start: start, end: end)
      case let .radialGradient(stops, center, startRadius, endRadius):
        .radialGradient(stops: stops.map(mapped), center: center, startRadius: startRadius, endRadius: endRadius)
      }
    }
    func mapped(_ stop: Paint.GradientStop) -> Paint.GradientStop {
      .init(color: transform(stop.color, stop.role), location: stop.location, role: stop.role)
    }
    func mapped(_ element: Element) -> Element {
      switch element {
      case let .shape(path, fill, eoFill, stroke, opacity, blendMode):
        var stroke = stroke
        if let paint = stroke?.paint { stroke?.paint = mapped(paint) }
        return .shape(
          path: path, fill: fill.map(mapped), eoFill: eoFill, stroke: stroke, opacity: opacity, blendMode: blendMode,
        )
      case let .group(translation, rotation, scaleX, scaleY, opacity, blendMode, clipPath, children):
        return .group(
          translation: translation, rotationRadians: rotation, scaleX: scaleX, scaleY: scaleY, opacity: opacity,
          blendMode: blendMode, clipPath: clipPath, children: children.map(mapped),
        )
      }
    }
    return Self(size: size, elements: elements.map(mapped), anchors: anchors)
  }

  /// Automatically derives a tight convex-hull `CollisionShape` from the vector paths.
  public func derivedCollisionShape(flatness: CGFloat = 1.5) -> CollisionShape {
    let points = flattenedBoundaryPoints(flatness: flatness)
    let hull = MotifFootprint.convexHull(points)
    if hull.count >= 3 {
      return .centeredPolygon(points: hull)
    }
    let radius = hypot(size.width, size.height) * 0.5
    return .circle(center: .zero, radius: max(1, radius))
  }

  /// Automatically derives a normalized directional `MotifFootprint` from the vector paths.
  public func derivedFootprint(flatness: CGFloat = 1.5) -> MotifFootprint? {
    let w = max(size.width, 0.001)
    let h = max(size.height, 0.001)
    let points = flattenedBoundaryPoints(flatness: flatness)
    let hull = MotifFootprint.convexHull(points)
    guard hull.count >= 3 else { return nil }

    return MotifFootprint(vertices: hull.map { CGPoint(x: $0.x / w, y: $0.y / h) })
  }

  private func flattenedBoundaryPoints(flatness: CGFloat) -> [CGPoint] {
    let combined = combinedCGPath()
    let polygon = TesseraPathFlattening.largestClosedPolygonPoints(from: combined, flatness: flatness)
    if polygon.count >= 3 { return polygon }
    let box = combined.boundingBoxOfPath
    guard !box.isNull, !box.isEmpty else { return [] }

    return [
      CGPoint(x: box.minX, y: box.minY),
      CGPoint(x: box.maxX, y: box.minY),
      CGPoint(x: box.maxX, y: box.maxY),
      CGPoint(x: box.minX, y: box.maxY),
    ]
  }

  /// Draws directly into a SwiftUI `GraphicsContext` centered at `(0, 0)`.
  public func draw(in context: inout GraphicsContext, filteringRole: InkRole? = nil) {
    for element in elements {
      Self.draw(element: element, in: &context, filteringRole: filteringRole)
    }
  }

  /// Draws directly into a CoreGraphics `CGContext` centered at `(0, 0)`.
  public func draw(in cgContext: CGContext, filteringRole: InkRole? = nil) {
    for element in elements {
      Self.draw(element: element, in: cgContext, filteringRole: filteringRole)
    }
  }

  private static func draw(element: Element, in context: inout GraphicsContext, filteringRole: InkRole?) {
    switch element {
    case let .shape(vPath, fill, eoFill, stroke, opacity, blendMode):
      var ctx = context
      ctx.opacity *= max(0, min(1, opacity))
      if blendMode != .normal { ctx.blendMode = blendMode.graphicsBlendMode }
      let path = vPath.makeSwiftUIPath()
      if let fill, filteringRole == nil || fill.inkRole == filteringRole {
        ctx.fill(path, with: shading(for: fill), style: FillStyle(eoFill: eoFill))
      }
      if let stroke, stroke.lineWidth > 0, filteringRole == nil || stroke.paint.inkRole == filteringRole {
        ctx.stroke(
          path,
          with: shading(for: stroke.paint),
          style: StrokeStyle(
            lineWidth: stroke.lineWidth,
            lineCap: stroke.lineCap.cgCap,
            lineJoin: stroke.lineJoin.cgJoin,
            miterLimit: stroke.miterLimit,
            dash: stroke.dash,
            dashPhase: stroke.dashPhase,
          ),
        )
      }
    case let .group(translation, rotation, sx, sy, opacity, blendMode, clipPath, children):
      var ctx = context
      ctx.opacity *= max(0, min(1, opacity))
      if blendMode != .normal { ctx.blendMode = blendMode.graphicsBlendMode }
      ctx.translateBy(x: translation.x, y: translation.y)
      ctx.rotate(by: .radians(rotation))
      ctx.scaleBy(x: sx, y: sy)
      if let clipPath { ctx.clip(to: clipPath.makeSwiftUIPath()) }
      if children.count > 1, opacity < 1 || blendMode != .normal {
        // Fade or blend the finished group, so overlapping children don't show through each other.
        ctx.drawLayer { layer in
          for child in children { draw(element: child, in: &layer, filteringRole: filteringRole) }
        }
      } else {
        for child in children { draw(element: child, in: &ctx, filteringRole: filteringRole) }
      }
    }
  }

  package static func shading(for paint: Paint) -> GraphicsContext.Shading {
    switch paint {
    case let .solid(rgba, _):
      .color(rgba.swiftUIColor)
    case let .linearGradient(stops, start, end):
      .linearGradient(
        Gradient(stops: stops.map { Gradient.Stop(color: $0.color.swiftUIColor, location: $0.location) }),
        startPoint: start,
        endPoint: end,
      )
    case let .radialGradient(stops, center, startRadius, endRadius):
      .radialGradient(
        Gradient(stops: stops.map { Gradient.Stop(color: $0.color.swiftUIColor, location: $0.location) }),
        center: center,
        startRadius: startRadius,
        endRadius: endRadius,
      )
    }
  }

  private static func draw(element: Element, in cg: CGContext, filteringRole: InkRole?) {
    switch element {
    case let .shape(vPath, fill, eoFill, stroke, opacity, blendMode):
      cg.saveGState()
      if opacity < 1 { cg.setAlpha(CGFloat(max(0, min(1, opacity)))) }
      if blendMode != .normal { cg.setBlendMode(blendMode.cgBlendMode) }
      let cgPath = vPath.makeCGPath()
      if let fill, filteringRole == nil || fill.inkRole == filteringRole {
        drawFill(cgPath, paint: fill, eoFill: eoFill, in: cg)
      }
      if let stroke, stroke.lineWidth > 0, filteringRole == nil || stroke.paint.inkRole == filteringRole {
        cg.setLineWidth(stroke.lineWidth)
        cg.setLineCap(stroke.lineCap.cgCap)
        cg.setLineJoin(stroke.lineJoin.cgJoin)
        cg.setMiterLimit(stroke.miterLimit)
        if !stroke.dash.isEmpty { cg.setLineDash(phase: stroke.dashPhase, lengths: stroke.dash) }
        switch stroke.paint {
        case let .solid(rgba, _):
          cg.addPath(cgPath)
          cg.setStrokeColor(rgba.cgColor)
          cg.strokePath()
        case .linearGradient, .radialGradient:
          let stroked = cgPath.copy(
            strokingWithWidth: stroke.lineWidth,
            lineCap: stroke.lineCap.cgCap,
            lineJoin: stroke.lineJoin.cgJoin,
            miterLimit: stroke.miterLimit,
          )
          drawFill(stroked, paint: stroke.paint, eoFill: false, in: cg)
        }
      }
      cg.restoreGState()
    case let .group(translation, rotation, sx, sy, opacity, blendMode, clipPath, children):
      cg.saveGState()
      if opacity < 1 { cg.setAlpha(CGFloat(max(0, min(1, opacity)))) }
      if blendMode != .normal { cg.setBlendMode(blendMode.cgBlendMode) }
      cg.translateBy(x: translation.x, y: translation.y)
      cg.rotate(by: rotation)
      cg.scaleBy(x: sx, y: sy)
      if let clipPath {
        cg.addPath(clipPath.makeCGPath())
        cg.clip()
      }
      let isLayer = children.count > 1 && (opacity < 1 || blendMode != .normal)
      if isLayer { cg.beginTransparencyLayer(auxiliaryInfo: nil) }
      for child in children { draw(element: child, in: cg, filteringRole: filteringRole) }
      if isLayer { cg.endTransparencyLayer() }
      cg.restoreGState()
    }
  }

  private static func drawFill(_ path: CGPath, paint: Paint, eoFill: Bool, in cg: CGContext) {
    switch paint {
    case let .solid(rgba, _):
      cg.addPath(path)
      cg.setFillColor(rgba.cgColor)
      if eoFill { cg.fillPath(using: .evenOdd) } else { cg.fillPath() }
    case let .linearGradient(stops, start, end):
      guard let gradient = makeCGGradient(stops: stops) else { return }

      cg.saveGState()
      cg.addPath(path)
      if eoFill { cg.clip(using: .evenOdd) } else { cg.clip() }
      cg.drawLinearGradient(
        gradient,
        start: start,
        end: end,
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation],
      )
      cg.restoreGState()
    case let .radialGradient(stops, center, startRadius, endRadius):
      guard let gradient = makeCGGradient(stops: stops) else { return }

      cg.saveGState()
      cg.addPath(path)
      if eoFill { cg.clip(using: .evenOdd) } else { cg.clip() }
      cg.drawRadialGradient(
        gradient,
        startCenter: center,
        startRadius: startRadius,
        endCenter: center,
        endRadius: endRadius,
        options: [.drawsBeforeStartLocation, .drawsAfterEndLocation],
      )
      cg.restoreGState()
    }
  }

  private static func makeCGGradient(stops: [Paint.GradientStop]) -> CGGradient? {
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let colors = stops.map(\.color.cgColor) as CFArray
    let locations = stops.map { CGFloat($0.location) }
    return CGGradient(colorsSpace: space, colors: colors, locations: locations)
  }
}

/// SwiftUI view rendering a `VectorGraphic` (used for previews and legacy SwiftUI view contexts).
public struct VectorGraphicView: View {
  public var graphic: VectorGraphic

  public nonisolated init(graphic: VectorGraphic) {
    self.graphic = graphic
  }

  public var body: some View {
    Canvas { context, size in
      var centered = context
      centered.translateBy(x: size.width * 0.5, y: size.height * 0.5)
      graphic.draw(in: &centered)
    }
    .frame(width: max(1, graphic.size.width), height: max(1, graphic.size.height))
  }
}
