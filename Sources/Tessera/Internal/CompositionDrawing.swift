// By Dennis Müller

import os
import SwiftUI
import TesseraCore
import TesseraPlacementEngines

extension TesseraComposition {
  func draw(
    in context: GraphicsContext,
    cache: GeometryCache?,
    asynchronous: Bool,
    resolve: (SnapshotRenderEntry) -> GraphicsContext.ResolvedSymbol?,
  ) {
    let drawing = snapshot.renderModel.baseDrawing
    let symbols = drawing.entries.map(resolve)
    if effect != nil, drawsBorder, let outline = boundary?.outline, let draw = drawing.border {
      var background = context
      draw(&background, outline)
    }
    forEachCopy(sizes: symbols.map { $0?.size }, cache: cache, asynchronous: asynchronous) { copy in
      guard copy.isVisible, let symbol = symbols[copy.index] else { return }

      copy.source.draw(symbol, in: context, at: copy.center, adjustment: copy.adjustment, drawing: copy.transition)
    }
  }

  /// One copy as it appears in the frame.
  struct PlacedCopy {
    let index: Int
    fileprivate let source: Source
    let center: CGPoint
    var adjustment = TesseraOccurrence.Adjustment()
    /// Connected artwork that reroutes around an area.
    var transition: TesseraTile.Drawing?
    /// Whether it reaches into the frame and belongs to the part that shows.
    let isVisible: Bool

    var id: UUID { source.id }
    var opacity: Double { max(0, min(1, source.opacity)) * adjustment.opacity }
    var rotation: Angle { source.rotation + adjustment.rotation }
    var scaleX: CGFloat { source.scaleX * adjustment.scale }
    var scaleY: CGFloat { source.scaleY * adjustment.scale }
    var radius: CGFloat { source.radius }
    /// How far it is from where the source tile puts its first copy.
    var travel: CGSize { CGSize(width: center.x - source.anchor.x, height: center.y - source.anchor.y) }
  }

  /// Work from the ordered logical placements, never from the tile renderer's clipped wrap fragments.
  /// `sizes` are the resolved sizes of the layer's entries. Copies that disappeared are visited too, as invisible ones.
  ///
  /// Returns the area these places were solved for, which trails behind the current one during a fast drag.
  @discardableResult
  func forEachCopy(
    sizes: [CGSize?], cache: GeometryCache?, asynchronous: Bool, _ visit: (PlacedCopy) -> Void,
  ) -> Effect.RoomKey? {
    let entries = snapshot.renderModel.baseDrawing.entries, gridBands = snapshot.renderModel.baseDrawing.gridBands
    let period = CGSize(width: snapshot.size.width * scale, height: snapshot.size.height * scale)
    let bounds = CGRect(origin: .zero, size: size)
    let leavesByID = snapshot.renderModel.baseDrawing.symbols.reduce(into: [UUID: Symbol]()) { $0[$1.id] = $1 }
    let sources = entries.indices.map { index in
      sizes[index].map {
        Source(
          entries[index], size: $0, tileRadius: tiles[index]?.radius ?? 0, composition: self,
          leavesByID: leavesByID, variant: snapshot.renderModel.baseDrawing.context(for: entries[index]),
        )
      }
    }
    let drawing = snapshot.renderModel.baseDrawing
    var stationary = boundary == nil ? [] : drawing.stationary
    if boundary != nil, pitch > 0 { stationary.formUnion(drawing.accents) }
    let fixedGrid = !stationary.isEmpty && stationary.count == drawing.artwork.count
    let displacement = fixedGrid ? 0 : effect?.maximumDisplacement ?? 0
    let geometry = Geometry(
      origin: origin,
      period: period,
      size: size,
      displacement: displacement,
      sources: sources,
      gridBands: gridBands,
      wraps: snapshot.renderModel.edgeBehavior == .seamlessWrapping,
    )
    guard let originalEffect = effect else {
      geometry.forEachCopy { copy in
        guard let source = sources[copy.id.placement] else { return }

        visit(PlacedCopy(
          index: copy.id.placement, source: source, center: copy.center,
          isVisible: includesCenter?(copy.center) != false,
        ))
      }
      return nil
    }

    let protected = stationary.isEmpty ? nil : protectedArea
    if fixedGrid, let protected {
      // A wholly connected grid has no moving neighbors or overscan. Redraw it
      // directly at the current origin without waiting for a previous drag frame.
      let copies = cache?.lookup(geometry) ?? geometry.occurrences()
      for copy in copies {
        let index = copy.id.placement
        guard let source = sources[index] else { continue }

        visit(PlacedCopy(
          index: index, source: source, center: copy.center,
          transition: drawing.transition(copy, origin: origin, boundary: protected, styles: variants, pitch: pitch),
          isVisible: includesCenter?(copy.center) != false,
        ))
      }
      return originalEffect.roomKey
    }
    let effect = originalEffect.excluding(stationary)
    let copies = cache?.lookup(geometry) ?? geometry.occurrences()
    let frame = cache?.frame(geometry, effect, copies, asynchronous)
      ?? GeometryCache.Frame(geometry, effect, copies)
    for occurrence in frame.copies {
      let index = occurrence.id.placement
      guard let source = frame.geometry.sources[index] else { continue }

      let change = occurrence.isPinned ? nil : frame.changes[occurrence.id]
      var adjustment = change?.bounded(by: frame.geometry.displacement) ?? .init()
      if snapshot.renderModel.fit?.interlocks == true {
        // A shape this small has handed its tile to its neighbors, so it leaves with it instead of littering their
        // gaps.
        let presence = max(0, min(1, (adjustment.scale - 0.3) / 0.3))
        adjustment.opacity *= presence * presence * (3 - 2 * presence)
      }
      let isGone = adjustment.scale <= 0 || adjustment.opacity <= 0
      let center = CGPoint(
        x: occurrence.center.x + adjustment.translation.width,
        y: occurrence.center.y + adjustment.translation.height,
      )
      let radius = source.radius * adjustment.scale
      let isVisible = !isGone && bounds.insetBy(dx: -radius, dy: -radius).contains(center)
        && includesCenter?(center) != false
      let transition = isVisible ? protected
        .flatMap { drawing.transition(
          occurrence,
          origin: frame.geometry.origin,
          boundary: $0,
          styles: variants,
          pitch: pitch,
        ) } : nil
      visit(PlacedCopy(
        index: index, source: source, center: center, adjustment: adjustment, transition: transition,
        isVisible: isVisible,
      ))
    }
    return frame.key
  }

  /// Keep one layout per canvas. Resolved symbols belong to their drawing context and never enter the cache.
  final class GeometryCache: Sendable {
    typealias Changes = [TesseraOccurrence.ID: TesseraOccurrence.Adjustment]
    fileprivate struct Frame: Sendable {
      let geometry: Geometry
      let key: Effect.RoomKey?
      let copies: [TesseraOccurrence]
      let changes: Changes

      init(_ geometry: Geometry, _ effect: Effect, _ copies: [TesseraOccurrence]) {
        self.geometry = geometry
        key = effect.roomKey
        self.copies = copies
        changes = effect.adjustments(copies)
      }
    }

    @MainActor @Observable final class Signal {
      nonisolated init() {}
      var revision = 0
    }

    let signal = Signal()
    private let result = OSAllocatedUnfairLock<(last: Frame?, busy: Bool)>(initialState: (nil, false))
    private let entry = OSAllocatedUnfairLock<(Geometry, [TesseraOccurrence])?>(initialState: nil)

    /// Bound preview work to one solve at a time. Completion invalidates just this canvas,
    /// which requests the newest inputs. Exports never use an approximate frame.
    fileprivate func frame(_ geometry: Geometry, _ effect: Effect, _ copies: [TesseraOccurrence],
                           _ asynchronous: Bool) -> Frame {
      guard let key = effect.roomKey, copies.count <= 16384 else { return Frame(geometry, effect, copies) }

      let (last, busy) = result.withLock { $0 }
      if let last, last.key == key, last.geometry == geometry { return last }

      // An adjustment is only valid for the positions it was computed from. While panning,
      // even the same occurrence ID may have moved inside a protected area or wrapped a tile.
      guard asynchronous, let last, last.geometry.size == geometry.size,
            last.geometry.sources.count == geometry.sources.count,
            zip(last.geometry.sources, geometry.sources).allSatisfy({ $0?.id == $1?.id }) else {
        let frame = Frame(geometry, effect, copies)
        result.withLock { $0.last = frame }
        return frame
      }

      if !busy, result.withLock({ state in
        guard !state.busy else { return false }

        state.busy = true
        return true
      }) {
        Task.detached(priority: .userInitiated) { [self] in
          let computed = Frame(geometry, effect, copies)
          result.withLock { $0 = (computed, false) }
          await MainActor.run { signal.revision &+= 1 }
        }
      }
      return last
    }

    fileprivate func lookup(_ geometry: Geometry) -> [TesseraOccurrence] {
      if let cached = entry.withLock({ $0 }), cached.0 == geometry { return cached.1 }
      let copies = geometry.occurrences()
      // Avoid retaining large export buffers between frames.
      if copies.count <= 16384 { entry.withLock { $0 = (geometry, copies) } }
      return copies
    }
  }

  fileprivate struct Geometry: Equatable, Sendable {
    let origin: CGPoint
    let period: CGSize
    let size: CGSize
    let displacement: CGFloat
    let sources: [Source?]
    let gridBands: [Int]
    let wraps: Bool

    func occurrences() -> [TesseraOccurrence] {
      var result: [TesseraOccurrence] = []
      enumerateCopies { result.append($0) }
      if !gridBands.isEmpty, wraps {
        result.sort { (gridBands[$0.id.placement], $0.center.y, $0.center.x) < (
          gridBands[$1.id.placement],
          $1.center.y,
          $1.center.x,
        ) }
      }
      return result
    }

    func forEachCopy(_ visit: (TesseraOccurrence) -> Void) {
      if gridBands.isEmpty || !wraps { enumerateCopies(visit) }
      else { occurrences().forEach(visit) }
    }

    private func enumerateCopies(_ visit: (TesseraOccurrence) -> Void) {
      // Estimate packing once from the entire repeat. Counting on-screen copies would change it during a pan.
      let coverage = sources.reduce(CGFloat.zero) { total, source in
        guard let source, !source.isPinned, source.opacity > 0 else { return total }

        let alignment = max(0, 1 - abs(sin(2 * source.rotation.radians)) * 3)
        return total + source.size.width * source.size.height * alignment
      } / (period.width * period.height)
      for (index, source) in sources.enumerated() {
        guard let source, source.opacity > 0 else { continue }

        let margin = source.radius + displacement
        guard let columns = repeats(around: source.anchor.x, period: period.width, length: size.width, margin: margin),
              let rows = repeats(around: source.anchor.y, period: period.height, length: size.height, margin: margin)
        else { continue }

        for row in rows {
          for column in columns {
            let center = CGPoint(
              x: source.anchor.x + CGFloat(column) * period.width,
              y: source.anchor.y + CGFloat(row) * period.height,
            )
            visit(TesseraOccurrence(
              id: .init(placement: index, column: column, row: row),
              symbolID: source.id,
              tilePosition: source.position,
              isMirroredX: source.scaleX < 0,
              isMirroredY: source.scaleY < 0,
              opacity: source.opacity,
              center: center,
              size: source.size,
              rotation: source.rotation,
              isPinned: source.isPinned,
              layerID: nil,
              footprint: source.footprint,
              variant: source.variant,
              alignedCoverage: coverage,
            ))
          }
        }
      }
    }

    private func repeats(around center: CGFloat, period: CGFloat, length: CGFloat,
                         margin: CGFloat) -> ClosedRange<Int>? {
      if !wraps { return center >= -margin && center <= length + margin ? 0...0 : nil }
      guard let first = Int(exactly: ceil((-margin - center) / period)),
            let last = Int(exactly: floor((length + margin - center) / period)),
            first <= last else { return nil }

      return first...last
    }
  }

  fileprivate struct Source: Equatable, Sendable {
    let id: UUID
    let isPinned: Bool
    let opacity: Double
    let position: CGPoint
    let anchor: CGPoint
    let rotation: Angle
    let scaleX: CGFloat
    let scaleY: CGFloat
    let size: CGSize
    let tint: Color.Resolved?
    let blendMode: TesseraBlendMode
    let footprint: MotifFootprint?
    let variant: SymbolPlacementContext?
    let radius: CGFloat

    init(
      _ entry: SnapshotRenderEntry,
      size symbolSize: CGSize,
      tileRadius: CGFloat,
      composition: TesseraComposition,
      leavesByID: [UUID: Symbol],
      variant: SymbolPlacementContext?,
    ) {
      self.variant = variant
      switch entry {
      case let .generated(placement, _):
        let offset = composition.snapshot.renderModel.baseOffset
        position = CGPoint(x: placement.position.x + offset.width, y: placement.position.y + offset.height)
        id = placement.renderSymbolId
        tint = placement.tint
        blendMode = placement.blendMode
        footprint = leavesByID[placement.renderSymbolId]?.footprint
        isPinned = false
        opacity = placement.opacity
        rotation = .radians(placement.rotationRadians)
        scaleX = placement.scale * placement.scaleX * composition.scale
        scaleY = placement.scale * placement.scaleY * composition.scale
      case let .pinned(pin, _):
        position = pin.resolvedPosition(in: composition.snapshot.size)
        id = pin.id
        tint = nil
        blendMode = .normal
        footprint = nil
        isPinned = true
        opacity = 1
        rotation = pin.rotation
        scaleX = pin.scale * composition.scale
        scaleY = scaleX
      }
      anchor = CGPoint(
        x: composition.origin.x + position.x * composition.scale,
        y: composition.origin.y + position.y * composition.scale,
      )
      size = CGSize(width: symbolSize.width * abs(scaleX), height: symbolSize.height * abs(scaleY))
      radius = max(hypot(size.width, size.height) / 2, tileRadius * composition.scale) + 2
    }

    func draw(
      _ symbol: GraphicsContext.ResolvedSymbol,
      in context: GraphicsContext,
      at center: CGPoint,
      adjustment: TesseraOccurrence.Adjustment,
      drawing: TesseraTile.Drawing? = nil,
    ) {
      var layer = context
      if blendMode != .normal { layer.blendMode = blendMode.graphicsBlendMode }
      layer.opacity *= max(0, min(1, opacity)) * adjustment.opacity
      layer.translateBy(x: center.x, y: center.y)
      layer.rotate(by: rotation + adjustment.rotation)
      layer.scaleBy(x: scaleX * adjustment.scale, y: scaleY * adjustment.scale)
      if let tint { layer.applyPlacementTint(tint) }
      if let drawing {
        layer.translateBy(x: -symbol.size.width / 2, y: -symbol.size.height / 2)
        layer.scaleBy(x: symbol.size.width / 100, y: symbol.size.height / 100)
        drawing(&layer)
      } else {
        layer.draw(symbol, at: .zero, anchor: .center)
      }
    }
  }
}

private extension TesseraOccurrence.Adjustment {
  func bounded(by limit: CGFloat) -> Self {
    let length = hypot(translation.width, translation.height)
    guard length.isFinite, rotation.radians.isFinite, scale.isFinite, opacity.isFinite else { return .init() }

    let factor = length > limit ? limit / length : 1
    return Self(
      translation: CGSize(width: translation.width * factor, height: translation.height * factor),
      rotation: rotation,
      scale: max(0, min(1, scale)),
      opacity: max(0, min(1, opacity)),
    )
  }
}
