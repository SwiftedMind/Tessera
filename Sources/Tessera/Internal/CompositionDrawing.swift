// By Dennis Müller

import SwiftUI

extension TesseraComposition {
  /// Work from the ordered logical placements, never from the tile renderer's clipped wrap fragments.
  func draw(
    in context: GraphicsContext,
    entries: [SnapshotRenderEntry],
    resolve: (SnapshotRenderEntry) -> GraphicsContext.ResolvedSymbol?,
  ) {
    let period = CGSize(width: snapshot.size.width * scale, height: snapshot.size.height * scale)
    let bounds = CGRect(origin: .zero, size: size)
    var occurrences: [TesseraOccurrence] = []
    let sources = entries.map { entry in
      resolve(entry).map { Source(entry, symbol: $0, composition: self) }
    }
    // Estimate packing once from the entire repeat. Counting on-screen copies would change it during a pan.
    let coverage = effect == nil ? 0 : sources.reduce(CGFloat.zero) { total, source in
      guard let source, !source.isPinned, source.opacity > 0 else { return total }

      let alignment = max(0, 1 - abs(sin(2 * source.rotation.radians)) * 3)
      return total + source.size.width * source.size.height * alignment
    } / (period.width * period.height)
    for (index, source) in sources.enumerated() {
      guard let source, source.opacity > 0 else { continue }

      let margin = source.radius + (effect?.maximumDisplacement ?? 0)
      guard let columns = repeats(around: source.anchor.x, period: period.width, length: size.width, margin: margin),
            let rows = repeats(around: source.anchor.y, period: period.height, length: size.height, margin: margin)
      else { continue }

      for row in rows {
        for column in columns {
          let center = CGPoint(
            x: source.anchor.x + CGFloat(column) * period.width,
            y: source.anchor.y + CGFloat(row) * period.height,
          )
          guard effect != nil else {
            source.draw(in: context, at: center, adjustment: .init())
            continue
          }

          occurrences.append(TesseraOccurrence(
            id: .init(placement: index, column: column, row: row),
            symbolID: source.id,
            center: center,
            size: source.size,
            rotation: source.rotation,
            isPinned: source.isPinned,
            alignedCoverage: coverage,
          ))
        }
      }
    }

    guard let effect else { return }

    let changes = effect.adjustments(occurrences)
    for occurrence in occurrences {
      guard let source = sources[occurrence.id.placement] else { continue }

      let change = occurrence.isPinned ? nil : changes[occurrence.id]
      let adjustment = change?.bounded(by: effect.maximumDisplacement) ?? .init()
      guard adjustment.scale > 0, adjustment.opacity > 0 else { continue }

      let center = CGPoint(
        x: occurrence.center.x + adjustment.translation.width,
        y: occurrence.center.y + adjustment.translation.height,
      )
      let radius = source.radius * adjustment.scale
      guard bounds.insetBy(dx: -radius, dy: -radius).contains(center) else { continue }

      source.draw(in: context, at: center, adjustment: adjustment)
    }
  }

  private func repeats(around center: CGFloat, period: CGFloat, length: CGFloat, margin: CGFloat) -> ClosedRange<Int>? {
    guard let first = Int(exactly: ceil((-margin - center) / period)),
          let last = Int(exactly: floor((length + margin - center) / period)),
          first <= last else { return nil }

    return first...last
  }

  private struct Source {
    let symbol: GraphicsContext.ResolvedSymbol
    let id: UUID
    let isPinned: Bool
    let opacity: Double
    let anchor: CGPoint
    let rotation: Angle
    let scaleX: CGFloat
    let scaleY: CGFloat
    let size: CGSize
    let radius: CGFloat

    init(_ entry: SnapshotRenderEntry, symbol: GraphicsContext.ResolvedSymbol, composition: TesseraComposition) {
      self.symbol = symbol
      let position: CGPoint
      switch entry {
      case let .generated(placement, _):
        let offset = composition.snapshot.renderModel.baseOffset
        position = CGPoint(x: placement.position.x + offset.width, y: placement.position.y + offset.height)
        id = placement.renderSymbolId
        isPinned = false
        opacity = placement.opacity
        rotation = .radians(placement.rotationRadians)
        scaleX = placement.scale * placement.scaleX * composition.scale
        scaleY = placement.scale * placement.scaleY * composition.scale
      case let .pinned(pin, _):
        position = pin.resolvedPosition(in: composition.snapshot.size)
        id = pin.id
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
      size = CGSize(width: symbol.size.width * abs(scaleX), height: symbol.size.height * abs(scaleY))
      radius = hypot(size.width, size.height) / 2 + 2
    }

    func draw(in context: GraphicsContext, at center: CGPoint, adjustment: TesseraOccurrence.Adjustment) {
      var layer = context
      layer.opacity *= max(0, min(1, opacity)) * adjustment.opacity
      layer.translateBy(x: center.x, y: center.y)
      layer.rotate(by: rotation + adjustment.rotation)
      layer.scaleBy(x: scaleX * adjustment.scale, y: scaleY * adjustment.scale)
      layer.draw(symbol, at: .zero, anchor: .center)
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
