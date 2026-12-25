// By Dennis Müller

import TesseraCore
import TesseraPlacementEngines

extension Pattern {
  var placementSeed: UInt64? {
    TesseraPlacementResolver.resolve(
      symbols: symbols,
      placement: placement,
    ).placementSeed
  }
}
