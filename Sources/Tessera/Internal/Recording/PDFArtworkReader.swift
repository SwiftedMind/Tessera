// By Dennis Müller

import CoreGraphics
import CoreText
import Foundation
import TesseraCore
import TesseraPlacementEngines

/// Reads the drawing on a one-page PDF written by CoreGraphics as `VectorGraphic` elements centered on zero.
///
/// Understands what SwiftUI writes for shapes, symbols, gradients, blending and Latin text. Anything else, such as an
/// image or a soft mask, makes the whole read fail so callers never receive half a drawing.
final class PDFArtworkReader {
  /// How many numbers describe a color, and what they mean. No profile stands for plain sRGB, usable as it is.
  private struct ColorFormat {
    var components = 3
    var profile: CGColorSpace?
  }

  private struct State {
    var transform = CGAffineTransform.identity
    var fillFormat = ColorFormat()
    var strokeFormat = ColorFormat()
    var fill = VectorGraphic.RGBA(red: 0, green: 0, blue: 0)
    var stroke = VectorGraphic.RGBA(red: 0, green: 0, blue: 0)
    var fillAlpha = 1.0
    var strokeAlpha = 1.0
    var blendMode = TesseraBlendMode.normal
    var lineWidth: CGFloat = 1
    var lineCap = CGLineCap.butt
    var lineJoin = CGLineJoin.miter
    var miterLimit: CGFloat = 10
    var dash: [CGFloat] = []
    var dashPhase: CGFloat = 0
    /// Indices into `clips`, outermost first.
    var clips: [Int] = []
    var font: PDFGlyphs?
    var fontSize: CGFloat = 1
    var characterSpacing: CGFloat = 0
    var wordSpacing: CGFloat = 0
  }

  private var state = State()
  private var stack: [State] = []
  private var path = CGMutablePath()
  private var pendingClip: CGPathFillRule?
  private var clips: [CGPath] = []
  private var painted: [(clips: [Int], element: VectorGraphic.Element)] = []
  private var isComplete = true
  private(set) var hasText = false
  private var textTransform = CGAffineTransform.identity
  private var lineTransform = CGAffineTransform.identity
  private let page: CGRect
  /// PDF points up from the bottom left. Graphics point down from the center.
  private let centering: CGAffineTransform

  init(size: CGSize, pointsPerUnit: CGFloat) {
    page = CGRect(x: -size.width / 2, y: -size.height / 2, width: size.width, height: size.height)
    centering = CGAffineTransform(a: 1 / pointsPerUnit, b: 0, c: 0, d: -1 / pointsPerUnit,
                                  tx: -size.width / 2, ty: size.height / 2)
  }

  func read(_ page: CGPDFPage) -> [VectorGraphic.Element]? {
    let stream = CGPDFContentStreamCreateWithPage(page)
    scan(stream)
    CGPDFContentStreamRelease(stream)
    guard isComplete, !painted.isEmpty else { return nil }

    return Self.nested(painted[...], depth: 0, clips: clips)
  }

  private func scan(_ stream: CGPDFContentStreamRef) {
    guard let operators = Self.operators else { isComplete = false; return }

    let scanner = CGPDFScannerCreate(stream, operators, Unmanaged.passUnretained(self).toOpaque())
    if !CGPDFScannerScan(scanner) { isComplete = false }
    CGPDFScannerRelease(scanner)
  }

  /// Neighbors sharing a clip belong to one group.
  private static func nested(
    _ items: ArraySlice<(clips: [Int], element: VectorGraphic.Element)>,
    depth: Int,
    clips: [CGPath],
  ) -> [VectorGraphic.Element] {
    var result: [VectorGraphic.Element] = []
    var index = items.startIndex
    while index < items.endIndex {
      guard items[index].clips.count > depth else {
        result.append(items[index].element)
        index += 1
        continue
      }

      let clip = items[index].clips[depth]
      let end = items[index...].firstIndex { $0.clips.count <= depth || $0.clips[depth] != clip } ?? items.endIndex
      result.append(.group(
        clipPath: .init(cgPath: clips[clip]),
        children: nested(items[index..<end], depth: depth + 1, clips: clips),
      ))
      index = end
    }
    return result
  }

  // MARK: - Painting

  private func paint(fill: CGPathFillRule? = nil, stroke: Bool = false) {
    defer { finishPath() }
    guard !path.isEmpty else { return }

    var transform = state.transform.concatenating(centering)
    guard let shape = path.copy(using: &transform) else { return }

    var fillPaint: VectorGraphic.Paint?
    if fill != nil {
      var color = state.fill
      color.alpha *= state.fillAlpha
      fillPaint = .solid(color)
    }
    var strokePaint = state.stroke
    strokePaint.alpha *= state.strokeAlpha
    let unevenlyScaled = abs(hypot(transform.a, transform.b) - hypot(transform.c, transform.d)) > 0.001
      || abs(transform.a * transform.c + transform.b * transform.d) > 0.001
    if stroke, unevenlyScaled {
      // The line itself is stretched, so its width can't be one number.
      if let fillPaint { add(shape, fill: fillPaint, evenOdd: fill == .evenOdd) }
      let dashed = state.dash.isEmpty ? path : path.copy(dashingWithPhase: state.dashPhase, lengths: state.dash)
      let line = dashed.copy(
        strokingWithWidth: state.lineWidth, lineCap: state.lineCap, lineJoin: state.lineJoin,
        miterLimit: state.miterLimit,
      )
      if let line = line.copy(using: &transform) { add(line, fill: .solid(strokePaint)) }
      return
    }
    let scale = hypot(transform.a, transform.b)
    add(shape, fill: fillPaint, evenOdd: fill == .evenOdd, stroke: !stroke ? nil : .init(
      paint: .solid(strokePaint),
      lineWidth: state.lineWidth * scale,
      lineCap: state.lineCap.vectorCap,
      lineJoin: state.lineJoin.vectorJoin,
      miterLimit: state.miterLimit,
      dash: state.dash.map { $0 * scale },
      dashPhase: state.dashPhase * scale,
    ))
  }

  private func add(
    _ shape: CGPath,
    fill: VectorGraphic.Paint?,
    evenOdd: Bool = false,
    stroke: VectorGraphic.Stroke? = nil,
  ) {
    let reach = (stroke?.lineWidth ?? 0) * (stroke?.lineJoin == .miter ? 2 : 0.5)
    let bounds = shape.boundingBoxOfPath.insetBy(dx: -reach, dy: -reach)
    // Most clips are the frame around the artwork. Keep the ones that cut something.
    let cutting = state.clips.filter { index in
      var rect = CGRect.zero
      return !(clips[index].isRect(&rect) && rect.insetBy(dx: -0.01, dy: -0.01).contains(bounds))
    }
    painted.append((cutting, .shape(
      path: .init(cgPath: shape), fill: fill, eoFill: evenOdd, stroke: stroke, blendMode: state.blendMode,
    )))
  }

  private func finishPath() {
    if let rule = pendingClip {
      var transform = state.transform.concatenating(centering)
      if let clip = path.copy(using: &transform) {
        clips.append(rule == .evenOdd ? clip.normalized(using: .evenOdd) : clip)
        state.clips.append(clips.count - 1)
      }
      pendingClip = nil
    }
    path = CGMutablePath()
  }

  // MARK: - Gradients

  /// A gradient fills whatever is currently clipped, so the innermost clip becomes the shape.
  private func paintShading(_ dictionary: CGPDFDictionaryRef) {
    var type: CGPDFInteger = 0
    var coordinates: CGPDFArrayRef?
    var function: CGPDFStreamRef?
    guard CGPDFDictionaryGetInteger(dictionary, "ShadingType", &type),
          CGPDFDictionaryGetArray(dictionary, "Coords", &coordinates), let coordinates,
          CGPDFDictionaryGetStream(dictionary, "Function", &function), let function,
          let stops = gradientStops(function, format: colorFormat(in: dictionary)) else { isComplete = false; return }

    let transform = state.transform.concatenating(centering)
    let values = coordinates.numbers
    let paint: VectorGraphic.Paint
    switch (type, values.count) {
    case (2, 4):
      paint = .linearGradient(
        stops: stops,
        start: CGPoint(x: values[0], y: values[1]).applying(transform),
        end: CGPoint(x: values[2], y: values[3]).applying(transform),
      )
    case (3, 6) where values[0] == values[3] && values[1] == values[4]:
      let scale = hypot(transform.a, transform.b)
      paint = .radialGradient(
        stops: stops,
        center: CGPoint(x: values[0], y: values[1]).applying(transform),
        startRadius: values[2] * scale,
        endRadius: values[5] * scale,
      )
    default:
      isComplete = false
      return
    }
    let innermost = state.clips.popLast()
    add(innermost.map { clips[$0] } ?? CGPath(rect: page, transform: nil), fill: paint)
    if let innermost { state.clips.append(innermost) }
  }

  /// CoreGraphics samples a gradient into a long color table. Keep the few colors that rebuild it.
  private func gradientStops(
    _ function: CGPDFStreamRef,
    format colorFormat: ColorFormat?,
  ) -> [VectorGraphic.Paint.GradientStop]? {
    guard let dictionary = CGPDFStreamGetDictionary(function) else { return nil }

    var type: CGPDFInteger = -1, bits: CGPDFInteger = 0
    var format = CGPDFDataFormat.raw
    guard let colorFormat, colorFormat.components == 3,
          CGPDFDictionaryGetInteger(dictionary, "FunctionType", &type), type == 0,
          CGPDFDictionaryGetInteger(dictionary, "BitsPerSample", &bits), bits == 8,
          let table = CGPDFStreamCopyData(function, &format) as Data?, table.count >= 6 else { return nil }

    let count = table.count / 3
    func sample(_ index: Int) -> SIMD3<Double> {
      SIMD3(Double(table[index * 3]), Double(table[index * 3 + 1]), Double(table[index * 3 + 2]))
    }
    var kept: Set<Int> = [0, count - 1]
    var spans = [(0, count - 1)]
    while let (start, end) = spans.popLast() {
      guard end - start > 1 else { continue }

      let first = sample(start), last = sample(end)
      var farthest = start, distance = 2.5
      for index in (start + 1)..<end {
        let straight = first + (last - first) * (Double(index - start) / Double(end - start))
        let difference = sample(index) - straight
        let error = max(abs(difference.x), abs(difference.y), abs(difference.z))
        if error > distance { (farthest, distance) = (index, error) }
      }
      if farthest != start {
        kept.insert(farthest)
        spans += [(start, farthest), (farthest, end)]
      }
    }
    return kept.sorted().map { index in
      let value = sample(index) / 255
      var color = color([value.x, value.y, value.z], profile: colorFormat.profile)
        ?? .init(red: value.x, green: value.y, blue: value.z)
      color.alpha = state.fillAlpha
      return .init(color: color, location: Double(index) / Double(count - 1))
    }
  }

  // MARK: - Colors

  private func color(_ components: [CGFloat], profile: CGColorSpace? = nil) -> VectorGraphic.RGBA? {
    func clamped(_ value: CGFloat) -> Double { Double(max(0, min(1, value))) }
    if let profile,
       let sRGB = CGColorSpace(name: CGColorSpace.sRGB),
       let converted = CGColor(colorSpace: profile, components: components + [1])?
         .converted(to: sRGB, intent: .relativeColorimetric, options: nil)?.components, converted.count >= 3 {
      return .init(red: clamped(converted[0]), green: clamped(converted[1]), blue: clamped(converted[2]))
    }
    switch components.count {
    case 1: return .init(red: clamped(components[0]), green: clamped(components[0]), blue: clamped(components[0]))
    case 3: return .init(red: clamped(components[0]), green: clamped(components[1]), blue: clamped(components[2]))
    default: return nil
    }
  }

  private func colorFormat(from object: CGPDFObjectRef?) -> ColorFormat? {
    var array: CGPDFArrayRef?, name: UnsafePointer<CChar>?, stream: CGPDFStreamRef?
    var format = CGPDFDataFormat.raw
    guard let object else { return nil }

    if CGPDFObjectGetValue(object, .name, &name), let name { return Self.deviceFormats[String(cString: name)] }
    guard CGPDFObjectGetValue(object, .array, &array), let array,
          CGPDFArrayGetName(array, 0, &name), let name, String(cString: name) == "ICCBased",
          CGPDFArrayGetStream(array, 1, &stream), let stream,
          let data = CGPDFStreamCopyData(stream, &format), let space = CGColorSpace(iccData: data) else { return nil }

    let isPlain = data == CGColorSpace(name: CGColorSpace.sRGB)?.copyICCData()
    return ColorFormat(components: space.numberOfComponents, profile: isPlain ? nil : space)
  }

  private func colorFormat(in dictionary: CGPDFDictionaryRef) -> ColorFormat? {
    var object: CGPDFObjectRef?
    return CGPDFDictionaryGetObject(dictionary, "ColorSpace", &object) ? colorFormat(from: object) : nil
  }

  private static let deviceFormats = ["DeviceGray": ColorFormat(components: 1), "DeviceRGB": ColorFormat()]

  // MARK: - Text

  private func show(_ codes: [UInt8]) {
    guard let font = state.font else { isComplete = false; return }

    hasText = true
    let letters = CGMutablePath()
    for code in codes {
      let size = CGAffineTransform(scaleX: state.fontSize, y: state.fontSize).concatenating(textTransform)
      if let outline = font.outline(for: code) { letters.addPath(outline, transform: size) }
      let advance = font.advance(for: code) * state.fontSize + state.characterSpacing
        + (code == 32 ? state.wordSpacing : 0)
      textTransform = CGAffineTransform(translationX: advance, y: 0).concatenating(textTransform)
    }
    let drawing = path
    path = letters
    paint(fill: .winding)
    path = drawing
  }

  // MARK: - Groups

  private func drawForm(_ stream: CGPDFStreamRef, parent: CGPDFContentStreamRef) {
    guard stack.count < 64, let dictionary = CGPDFStreamGetDictionary(stream) else { isComplete = false; return }

    var resources: CGPDFDictionaryRef?, group: CGPDFDictionaryRef?, matrix: CGPDFArrayRef?, box: CGPDFArrayRef?
    CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources)
    CGPDFDictionaryGetDictionary(dictionary, "Group", &group)
    let outer = state
    let before = painted
    if CGPDFDictionaryGetArray(dictionary, "Matrix", &matrix), let m = matrix?.numbers, m.count == 6 {
      state.transform = CGAffineTransform(a: m[0], b: m[1], c: m[2], d: m[3], tx: m[4], ty: m[5])
        .concatenating(state.transform)
    }
    if CGPDFDictionaryGetArray(dictionary, "BBox", &box), let b = box?.numbers, b.count == 4 {
      path.addRect(CGRect(x: b[0], y: b[1], width: b[2] - b[0], height: b[3] - b[1]))
      pendingClip = .winding
      finishPath()
    }
    if group != nil {
      painted = []
      state.fillAlpha = 1
      state.strokeAlpha = 1
      state.blendMode = .normal
    }
    let depth = stack.count
    let content = CGPDFContentStreamCreateWithStream(stream, resources ?? dictionary, parent)
    scan(content)
    CGPDFContentStreamRelease(content)
    stack.removeLast(max(0, stack.count - depth))
    state = outer
    if group != nil {
      let children = Self.nested(painted[...], depth: 0, clips: clips)
      painted = before
      if !children.isEmpty {
        painted.append(([], .group(opacity: outer.fillAlpha, blendMode: outer.blendMode, children: children)))
      }
    }
  }

  private func apply(_ settings: CGPDFDictionaryRef) {
    var value: CGPDFReal = 0, mode: UnsafePointer<CChar>?, mask: CGPDFDictionaryRef?
    if CGPDFDictionaryGetNumber(settings, "ca", &value) { state.fillAlpha = value }
    if CGPDFDictionaryGetNumber(settings, "CA", &value) { state.strokeAlpha = value }
    if CGPDFDictionaryGetDictionary(settings, "SMask", &mask) { isComplete = false }
    if CGPDFDictionaryGetName(settings, "BM", &mode), let mode {
      let name = String(cString: mode)
      guard let blendMode = Self.blendModes[name] else { isComplete = false; return }

      state.blendMode = blendMode
    }
  }

  private static let blendModes: [String: TesseraBlendMode] = [
    "Normal": .normal, "Compatible": .normal, "Multiply": .multiply, "Screen": .screen, "Overlay": .overlay,
    "Darken": .darken, "Lighten": .lighten, "ColorBurn": .colorBurn, "SoftLight": .softLight,
    "Difference": .difference,
  ]
}

// MARK: - Operators

private extension PDFArtworkReader {
  static func reader(_ info: UnsafeMutableRawPointer?) -> PDFArtworkReader {
    Unmanaged<PDFArtworkReader>.fromOpaque(info!).takeUnretainedValue()
  }

  static func number(_ scanner: CGPDFScannerRef) -> CGFloat {
    var value: CGPDFReal = 0
    return CGPDFScannerPopNumber(scanner, &value) ? value : 0
  }

  /// Operands come off a stack, last one first.
  static func numbers(_ scanner: CGPDFScannerRef, _ count: Int) -> [CGFloat] {
    (0..<count).map { _ in number(scanner) }.reversed()
  }

  static func resource(_ scanner: CGPDFScannerRef, _ category: String) -> CGPDFObjectRef? {
    var name: UnsafePointer<CChar>?
    guard CGPDFScannerPopName(scanner, &name), let name else { return nil }

    return CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), category, name)
  }

  static func dictionary(_ object: CGPDFObjectRef?) -> CGPDFDictionaryRef? {
    var value: CGPDFDictionaryRef?
    guard let object, CGPDFObjectGetValue(object, .dictionary, &value) else { return nil }

    return value
  }

  /// Selects a color space. Named resources aren't needed for the device spaces.
  private static func setFormat(
    _ scanner: CGPDFScannerRef,
    _ reader: PDFArtworkReader,
    _ format: WritableKeyPath<State, ColorFormat>,
  ) {
    var name: UnsafePointer<CChar>?
    guard CGPDFScannerPopName(scanner, &name), let name else { return }

    let resource = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "ColorSpace", name)
    guard let value = deviceFormats[String(cString: name)] ?? reader.colorFormat(from: resource) else {
      reader.isComplete = false
      return
    }

    reader.state[keyPath: format] = value
  }

  private static func setColor(
    _ scanner: CGPDFScannerRef,
    _ reader: PDFArtworkReader,
    _ color: WritableKeyPath<State, VectorGraphic.RGBA>,
    format: ColorFormat,
  ) {
    guard let value = reader.color(numbers(scanner, format.components), profile: format.profile) else {
      reader.isComplete = false
      return
    }

    reader.state[keyPath: color] = value
  }

  static func moveLine(_ reader: PDFArtworkReader, x: CGFloat, y: CGFloat) {
    reader.lineTransform = CGAffineTransform(translationX: x, y: y).concatenating(reader.lineTransform)
    reader.textTransform = reader.lineTransform
  }

  static func bytes(_ string: CGPDFStringRef) -> [UInt8] {
    guard let pointer = CGPDFStringGetBytePtr(string) else { return [] }

    return Array(UnsafeBufferPointer(start: pointer, count: CGPDFStringGetLength(string)))
  }

  nonisolated(unsafe) static let operators: CGPDFOperatorTableRef? = {
    guard let table = CGPDFOperatorTableCreate() else { return nil }

    func on(_ name: String, _ callback: @escaping CGPDFOperatorCallback) {
      CGPDFOperatorTableSetCallback(table, name, callback)
    }

    // State
    on("q") { _, info in let r = reader(info); r.stack.append(r.state) }
    on("Q") { _, info in let r = reader(info); if let last = r.stack.popLast() { r.state = last } }
    on("cm") { scanner, info in
      let n = numbers(scanner, 6), r = reader(info)
      r.state.transform = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
        .concatenating(r.state.transform)
    }
    on("w") { scanner, info in reader(info).state.lineWidth = number(scanner) }
    on("J") { scanner, info in reader(info).state.lineCap = CGLineCap(rawValue: Int32(number(scanner))) ?? .butt }
    on("j") { scanner, info in reader(info).state.lineJoin = CGLineJoin(rawValue: Int32(number(scanner))) ?? .miter }
    on("M") { scanner, info in reader(info).state.miterLimit = number(scanner) }
    on("d") { scanner, info in
      let r = reader(info)
      r.state.dashPhase = number(scanner)
      var lengths: CGPDFArrayRef?
      r.state.dash = CGPDFScannerPopArray(scanner, &lengths) ? lengths?.numbers ?? [] : []
    }
    on("gs") { scanner, info in
      if let settings = dictionary(resource(scanner, "ExtGState")) { reader(info).apply(settings) }
    }

    // Paths
    on("m") { scanner, info in
      let n = numbers(scanner, 2)
      reader(info).path.move(to: CGPoint(x: n[0], y: n[1]))
    }
    on("l") { scanner, info in
      let n = numbers(scanner, 2)
      reader(info).path.addLine(to: CGPoint(x: n[0], y: n[1]))
    }
    on("c") { scanner, info in
      let n = numbers(scanner, 6)
      reader(info).path.addCurve(
        to: CGPoint(x: n[4], y: n[5]), control1: CGPoint(x: n[0], y: n[1]), control2: CGPoint(x: n[2], y: n[3]),
      )
    }
    on("v") { scanner, info in
      let n = numbers(scanner, 4), path = reader(info).path
      path.addCurve(
        to: CGPoint(x: n[2], y: n[3]), control1: path.currentPoint, control2: CGPoint(x: n[0], y: n[1]),
      )
    }
    on("y") { scanner, info in
      let n = numbers(scanner, 4), end = CGPoint(x: n[2], y: n[3])
      reader(info).path.addCurve(to: end, control1: CGPoint(x: n[0], y: n[1]), control2: end)
    }
    on("re") { scanner, info in
      let n = numbers(scanner, 4)
      reader(info).path.addRect(CGRect(x: n[0], y: n[1], width: n[2], height: n[3]))
    }
    on("h") { _, info in reader(info).path.closeSubpath() }
    on("W") { _, info in reader(info).pendingClip = .winding }
    on("W*") { _, info in reader(info).pendingClip = .evenOdd }
    on("n") { _, info in reader(info).finishPath() }
    for name in ["f", "F"] { on(name) { _, info in reader(info).paint(fill: .winding) } }
    on("f*") { _, info in reader(info).paint(fill: .evenOdd) }
    on("S") { _, info in reader(info).paint(stroke: true) }
    on("s") { _, info in reader(info).path.closeSubpath(); reader(info).paint(stroke: true) }
    on("B") { _, info in reader(info).paint(fill: .winding, stroke: true) }
    on("B*") { _, info in reader(info).paint(fill: .evenOdd, stroke: true) }
    on("b") { _, info in reader(info).path.closeSubpath(); reader(info).paint(fill: .winding, stroke: true) }
    on("b*") { _, info in reader(info).path.closeSubpath(); reader(info).paint(fill: .evenOdd, stroke: true) }

    // Colors
    on("cs") { scanner, info in setFormat(scanner, reader(info), \.fillFormat) }
    on("CS") { scanner, info in setFormat(scanner, reader(info), \.strokeFormat) }
    for name in ["sc", "scn"] {
      on(name) { scanner, info in
        let r = reader(info)
        setColor(scanner, r, \.fill, format: r.state.fillFormat)
      }
    }
    for name in ["SC", "SCN"] {
      on(name) { scanner, info in
        let r = reader(info)
        setColor(scanner, r, \.stroke, format: r.state.strokeFormat)
      }
    }
    on("g") { scanner, info in setColor(scanner, reader(info), \.fill, format: .init(components: 1)) }
    on("G") { scanner, info in setColor(scanner, reader(info), \.stroke, format: .init(components: 1)) }
    on("rg") { scanner, info in setColor(scanner, reader(info), \.fill, format: .init()) }
    on("RG") { scanner, info in setColor(scanner, reader(info), \.stroke, format: .init()) }
    for name in ["k", "K"] { on(name) { _, info in reader(info).isComplete = false } }

    // Gradients, groups and images
    on("sh") { scanner, info in
      let r = reader(info)
      guard let shading = dictionary(resource(scanner, "Shading")) else { r.isComplete = false; return }

      r.paintShading(shading)
    }
    on("Do") { scanner, info in
      let r = reader(info)
      var stream: CGPDFStreamRef?, subtype: UnsafePointer<CChar>?
      guard let object = resource(scanner, "XObject"), CGPDFObjectGetValue(object, .stream, &stream), let stream,
            let dictionary = CGPDFStreamGetDictionary(stream),
            CGPDFDictionaryGetName(dictionary, "Subtype", &subtype), let subtype,
            String(cString: subtype) == "Form" else { r.isComplete = false; return }

      r.drawForm(stream, parent: CGPDFScannerGetContentStream(scanner))
    }
    on("BI") { _, info in reader(info).isComplete = false }

    // Text
    on("BT") { _, info in
      let r = reader(info)
      r.textTransform = .identity
      r.lineTransform = .identity
    }
    on("Tf") { scanner, info in
      let r = reader(info)
      r.state.fontSize = number(scanner)
      r.state.font = dictionary(resource(scanner, "Font")).flatMap(PDFGlyphs.init)
    }
    on("Tm") { scanner, info in
      let n = numbers(scanner, 6), r = reader(info)
      r.lineTransform = CGAffineTransform(a: n[0], b: n[1], c: n[2], d: n[3], tx: n[4], ty: n[5])
      r.textTransform = r.lineTransform
    }
    on("Td") { scanner, info in let n = numbers(scanner, 2); moveLine(reader(info), x: n[0], y: n[1]) }
    on("Tc") { scanner, info in reader(info).state.characterSpacing = number(scanner) }
    on("Tw") { scanner, info in reader(info).state.wordSpacing = number(scanner) }
    on("Tj") { scanner, info in
      var string: CGPDFStringRef?
      if CGPDFScannerPopString(scanner, &string), let string { reader(info).show(bytes(string)) }
    }
    on("TJ") { scanner, info in
      let r = reader(info)
      var items: CGPDFArrayRef?
      guard CGPDFScannerPopArray(scanner, &items), let items else { return }

      for index in 0..<CGPDFArrayGetCount(items) {
        var string: CGPDFStringRef?, adjustment: CGPDFReal = 0
        if CGPDFArrayGetString(items, index, &string), let string {
          r.show(bytes(string))
        } else if CGPDFArrayGetNumber(items, index, &adjustment) {
          r.textTransform = CGAffineTransform(translationX: -adjustment / 1000 * r.state.fontSize, y: 0)
            .concatenating(r.textTransform)
        }
      }
    }
    for name in ["TD", "T*", "Tz", "TL", "Ts", "Tr", "'", "\""] {
      on(name) { _, info in reader(info).isComplete = false }
    }
    return table
  }()
}

private extension CGPDFArrayRef {
  var numbers: [CGFloat] {
    (0..<CGPDFArrayGetCount(self)).map { index in
      var value: CGPDFReal = 0
      CGPDFArrayGetNumber(self, index, &value)
      return value
    }
  }
}

private extension CGLineCap {
  var vectorCap: VectorGraphic.Stroke.LineCap {
    switch self {
    case .round: .round
    case .square: .square
    default: .butt
    }
  }
}

private extension CGLineJoin {
  var vectorJoin: VectorGraphic.Stroke.LineJoin {
    switch self {
    case .round: .round
    case .bevel: .bevel
    default: .miter
    }
  }
}

// MARK: - Letters

/// The letter outlines embedded for one font.
private final class PDFGlyphs {
  private let font: CTFont
  private let glyphs: [UInt8: CGGlyph]
  private let widths: [CGFloat]
  private let firstCode: Int

  init?(dictionary: CGPDFDictionaryRef) {
    var descriptor: CGPDFDictionaryRef?, file: CGPDFStreamRef?, widths: CGPDFArrayRef?
    var firstCode: CGPDFInteger = 0
    var format = CGPDFDataFormat.raw
    guard CGPDFDictionaryGetDictionary(dictionary, "FontDescriptor", &descriptor), let descriptor,
          CGPDFDictionaryGetStream(descriptor, "FontFile2", &file), let file,
          let data = CGPDFStreamCopyData(file, &format), let provider = CGDataProvider(data: data),
          let font = CGFont(provider),
          CGPDFDictionaryGetInteger(dictionary, "FirstChar", &firstCode),
          CGPDFDictionaryGetArray(dictionary, "Widths", &widths), let widths,
          let glyphs = Self.glyphs(in: data as Data) else { return nil }

    self.font = CTFontCreateWithGraphicsFont(font, 1000, nil, nil)
    self.glyphs = glyphs
    self.widths = widths.numbers
    self.firstCode = firstCode
  }

  func outline(for code: UInt8) -> CGPath? {
    var size = CGAffineTransform(scaleX: 0.001, y: 0.001)
    return glyphs[code].flatMap { CTFontCreatePathForGlyph(font, $0, &size) }
  }

  func advance(for code: UInt8) -> CGFloat {
    let index = Int(code) - firstCode
    return widths.indices.contains(index) ? widths[index] / 1000 : 0
  }

  /// Reads which outline each character code draws from the font's own `cmap` table.
  private static func glyphs(in data: Data) -> [UInt8: CGGlyph]? {
    let bytes = [UInt8](data)
    func short(_ offset: Int) -> Int {
      offset >= 0 && offset + 1 < bytes.count ? Int(bytes[offset]) << 8 | Int(bytes[offset + 1]) : 0
    }
    func long(_ offset: Int) -> Int { short(offset) << 16 | short(offset + 2) }
    guard let record = (0..<short(4)).map({ 12 + $0 * 16 }).first(where: { long($0) == 0x636D_6170 })
    else { return nil }

    let table = long(record + 8)
    let subtables = (0..<short(table + 2)).map { table + 4 + $0 * 8 }
    // CoreGraphics writes one-byte codes into the Macintosh table of an embedded subset.
    guard let entry = subtables.first(where: { short($0) == 1 }) ?? subtables.first else { return nil }

    let map = table + long(entry + 4)
    var result: [UInt8: CGGlyph] = [:]
    switch short(map) {
    case 0:
      for code in 0..<256 where map + 6 + code < bytes.count { result[UInt8(code)] = CGGlyph(bytes[map + 6 + code]) }
    case 6:
      let first = short(map + 6)
      for index in 0..<short(map + 8) where first + index < 256 {
        result[UInt8(first + index)] = CGGlyph(short(map + 10 + index * 2))
      }
    default:
      return nil
    }
    return result
  }
}
