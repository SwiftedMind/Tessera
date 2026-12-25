// By Dennis Müller

import SwiftUI
import TesseraCore
import TesseraPlacementEngines

@MainActor
public extension VectorGraphic {
  /// Reads the paths, colors and letters that `view` draws, so a client can restyle them.
  ///
  /// Artwork made of pixels, such as photos and emoji, has no paths to read and returns `nil`. Small differences from
  /// the view are possible. Exports make their own, exact recording. This takes a few milliseconds, so keep the result.
  init?(tracing view: some View, colorScheme: ColorScheme = .light) {
    guard let graphic = ArtworkRecorder.trace(view, colorScheme: colorScheme) else { return nil }

    self = graphic
  }
}
