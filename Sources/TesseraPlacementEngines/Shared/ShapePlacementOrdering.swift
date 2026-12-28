// By Dennis Müller

import Foundation
import TesseraCore

package struct SymbolRenderOrderMetadata: Sendable, Hashable {
  package var zIndex: Double
  package var sourceOrder: Int

  package init(zIndex: Double, sourceOrder: Int) {
    self.zIndex = zIndex
    self.sourceOrder = sourceOrder
  }
}

package enum RenderOrderLayer: Int, Sendable, Hashable {
  case generated = 0
  case pinned = 1
}

package struct RenderOrderKey: Sendable, Hashable {
  package var zIndex: Double
  package var layerOrder: Int
  package var sourceOrder: Int
  package var placementSequence: Int

  package init(zIndex: Double, layerOrder: Int, sourceOrder: Int, placementSequence: Int) {
    self.zIndex = zIndex
    self.layerOrder = layerOrder
    self.sourceOrder = sourceOrder
    self.placementSequence = placementSequence
  }
}

package enum ShapePlacementOrdering {
  package static func ordered<Element>(
    _ elements: [Element],
    renderOrder: (Int, Element) -> RenderOrderKey,
  ) -> [Element] {
    guard elements.count > 1 else { return elements }

    // Layout, snapshot assembly and drawing can all receive the same order.
    // Resolve each key once. If anything moved, sort keys instead of copying
    // large placement records throughout the sort.
    var keys: [(index: Int, order: RenderOrderKey)] = []
    keys.reserveCapacity(elements.count)
    var sorted = true
    for (index, element) in elements.enumerated() {
      let key = renderOrder(index, element)
      if sorted, let last = keys.last, compare(lhs: key, rhs: last.order) { sorted = false }
      keys.append((index, key))
    }
    guard !sorted else { return elements }

    keys.sort { compare(lhs: $0.order, rhs: $1.order) }
    return keys.map { elements[$0.index] }
  }

  package static func normalized(
    _ placedSymbols: [ShapePlacementEngine.PlacedSymbolDescriptor],
  ) -> [ShapePlacementEngine.PlacedSymbolDescriptor] {
    ordered(placedSymbols) { placementSequence, placedSymbol in
      RenderOrderKey(
        zIndex: placedSymbol.zIndex,
        layerOrder: RenderOrderLayer.generated.rawValue,
        sourceOrder: placedSymbol.sourceOrder,
        placementSequence: placementSequence,
      )
    }
  }

  package static func normalized(
    _ placedSymbols: [SnapshotPlacementDescriptor],
    metadataBySymbolID: [UUID: SymbolRenderOrderMetadata],
  ) -> [SnapshotPlacementDescriptor] {
    ordered(placedSymbols) { fallbackSequence, placedSymbol in
      renderOrder(
        for: placedSymbol.symbolId,
        fallbackSequence: fallbackSequence,
        metadataBySymbolID: metadataBySymbolID,
      )
    }
  }

  private static func renderOrder(
    for symbolID: UUID,
    fallbackSequence: Int,
    metadataBySymbolID: [UUID: SymbolRenderOrderMetadata],
  ) -> RenderOrderKey {
    let metadata = metadataBySymbolID[symbolID] ?? SymbolRenderOrderMetadata(
      zIndex: 0,
      sourceOrder: Int.max,
    )
    return RenderOrderKey(
      zIndex: sanitizedZIndex(metadata.zIndex),
      layerOrder: RenderOrderLayer.generated.rawValue,
      sourceOrder: metadata.sourceOrder,
      placementSequence: fallbackSequence,
    )
  }

  private static func compare(
    lhs: RenderOrderKey,
    rhs: RenderOrderKey,
  ) -> Bool {
    let lhsZIndex = sanitizedZIndex(lhs.zIndex)
    let rhsZIndex = sanitizedZIndex(rhs.zIndex)

    if lhsZIndex != rhsZIndex {
      return lhsZIndex < rhsZIndex
    }
    if lhs.layerOrder != rhs.layerOrder {
      return lhs.layerOrder < rhs.layerOrder
    }
    if lhs.sourceOrder != rhs.sourceOrder {
      return lhs.sourceOrder < rhs.sourceOrder
    }
    return lhs.placementSequence < rhs.placementSequence
  }

  package static func sanitizedZIndex(_ zIndex: Double) -> Double {
    zIndex.isFinite ? zIndex : 0
  }
}

package extension Collection<TesseraSymbol> {
  var renderOrderMetadataBySymbolID: [UUID: SymbolRenderOrderMetadata] {
    enumerated().reduce(into: [UUID: SymbolRenderOrderMetadata]()) { metadataBySymbolID, entry in
      let (sourceOrder, symbol) = entry
      guard metadataBySymbolID[symbol.id] == nil else { return }

      metadataBySymbolID[symbol.id] = SymbolRenderOrderMetadata(
        zIndex: symbol.zIndex.isFinite ? symbol.zIndex : 0,
        sourceOrder: sourceOrder,
      )
    }
  }
}
