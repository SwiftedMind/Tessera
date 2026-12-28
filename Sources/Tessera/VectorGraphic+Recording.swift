// By Dennis Müller

import os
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
    let read = Self.prepareTrace(of: view, colorScheme: colorScheme)
    guard let graphic = read() else { return nil }

    self = graphic
  }

  /// Captures the view as it looks now. Call the returned function on a worker to finish the
  /// recording and read the paths, colors and letters without returning to SwiftUI. The same limitations
  /// as `init(tracing:colorScheme:)` apply, including artwork made of pixels.
  static func prepareTrace(of view: some View, colorScheme: ColorScheme = .light) -> @Sendable () -> VectorGraphic? {
    let drawing = ArtworkRecorder.drawing(of: view, colorScheme: colorScheme)
    let trace = OSAllocatedUnfairLock(uncheckedState: Trace(drawing))
    return { trace.withLock { $0.page() }.flatMap(ArtworkRecorder.trace) }
  }
}

/// One caller finishes writing the PDF. Everyone may read the resulting data independently,
/// including a synchronous export that asks for a trace already in progress.
private final nonisolated class Trace {
  private var drawing: ArtworkRecorder.Drawing?
  private var finished: ArtworkRecorder.Page?

  init(_ drawing: consuming sending ArtworkRecorder.Drawing?) {
    self.drawing = consume drawing
  }

  func page() -> ArtworkRecorder.Page? {
    if let drawing = drawing.take() { finished = drawing.finish() }

    return finished
  }
}
