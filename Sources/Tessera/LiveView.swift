// By Dennis Müller

import SwiftUI
import TesseraCore

/// Draws a pattern that moves.
///
/// While the pattern moves, each distinct shape is drawn to a picture once and only the pictures move. Thousands of
/// shapes stay smooth this way, however detailed they are. Paused, the view draws exactly what ``TesseraSnapshotView``
/// draws.
///
/// ```swift
/// @Environment(\.accessibilityReduceMotion) private var reduceMotion
///
/// TesseraLiveView(snapshot: snapshot, motion: .sway(), isPaused: reduceMotion)
/// ```
///
/// Symbols read the environment as usual. Views inside a symbol that animate on their own stand still while the pattern
/// moves. Let them follow `SymbolPlacementContext` instead.
public struct TesseraLiveView: View {
  @Environment(\.self) private var environment
  @State private var pictures = LivePictureStore()
  @State private var clock = LiveClock()

  private let isPaused: Bool
  private let zoom: CGFloat
  private let snapshot: (TimeInterval) -> TesseraSnapshot

  /// Repeats a motion.
  ///
  /// - Parameters:
  ///   - snapshot: The pattern at rest.
  ///   - motion: How its shapes move.
  ///   - loopDuration: The seconds one run of the motion takes.
  ///   - isPaused: Holds the pattern where it is. It moves on from there.
  ///   - zoom: How much larger than its own size the view is shown, for example by a scale effect around it.
  public init(
    snapshot: TesseraSnapshot,
    motion: PatternMotion,
    loopDuration: TimeInterval = 4,
    isPaused: Bool = false,
    zoom: CGFloat = 1,
  ) {
    let duration = max(0.1, loopDuration) * Double(snapshot.loops(of: motion))
    self.init(isPaused: isPaused, zoom: zoom) { snapshot.at(time: $0 / duration, motion: motion) }
  }

  /// Draws whatever `snapshot` returns for each moment, such as shapes that follow a finger or a transition.
  ///
  /// Move an existing snapshot with ``TesseraSnapshot/posed(_:)`` or ``TesseraSnapshot/at(time:motion:)``. Placing
  /// shapes
  /// again takes too long for a single frame.
  ///
  /// - Parameters:
  ///   - isPaused: Stops asking for new moments. The view then updates like any other.
  ///   - zoom: How much larger than its own size the view is shown, for example by a scale effect around it.
  ///   - snapshot: The pattern after the given number of seconds in motion.
  public init(
    isPaused: Bool = false,
    zoom: CGFloat = 1,
    snapshot: @escaping (_ time: TimeInterval) -> TesseraSnapshot,
  ) {
    self.isPaused = isPaused
    self.zoom = zoom.isFinite && zoom > 0 ? zoom : 1
    self.snapshot = snapshot
  }

  public var body: some View {
    LiveTimeline(isPaused: isPaused) { date in
      let time = clock.time(at: date, isPaused: isPaused)
      let frame = SnapshotFit.$detail.withValue(isPaused ? 1 : 0.25) { snapshot(time) }
      TesseraSnapshotView(snapshot: frame, pictures: isPaused ? [:] : pictures.pictures)
        .onChange(of: date, initial: true) {
          if !isPaused { pictures.prepare(for: frame, in: environment, zoom: zoom) }
        }
    }
  }
}

/// Draws its content for every frame of the display.
private struct LiveTimeline<Content: View>: View {
  let isPaused: Bool
  @ViewBuilder let content: (Date) -> Content

  #if os(macOS)
  var body: some View {
    TimelineView(.animation(paused: isPaused)) { content($0.date) }
  }
  #else
  @State private var frames = DisplayFrames()

  var body: some View {
    content(frames.date)
      .onAppear { frames.isRunning = !isPaused }
      .onChange(of: isPaused) { frames.isRunning = !isPaused }
      .onDisappear { frames.isRunning = false }
  }
  #endif
}

#if !os(macOS)
/// `TimelineView` never asks an iPhone for more than 60 frames per second.
@MainActor @Observable
private final class DisplayFrames: NSObject {
  private(set) var date = Date.now
  @ObservationIgnored private var link: CADisplayLink?

  var isRunning: Bool {
    get { link != nil }
    set {
      guard newValue != isRunning else { return }

      link?.invalidate()
      link = nil
      guard newValue else { return }

      link = CADisplayLink(target: self, selector: #selector(tick))
      link?.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
      link?.add(to: .main, forMode: .common)
    }
  }

  @objc private func tick() {
    date = .now
  }
}
#endif

/// Counts the seconds in motion.
@MainActor
final class LiveClock {
  private var elapsed: TimeInterval = 0
  private var last: Date?

  func time(at date: Date, isPaused: Bool) -> TimeInterval {
    guard !isPaused else {
      last = nil
      return elapsed
    }

    // A longer gap is a break. The motion goes on from where it was when the app or view comes back.
    if let last, case let gap = date.timeIntervalSince(last), gap > 0, gap < 0.25 { elapsed += gap }
    last = date
    return elapsed
  }
}

/// A shape of a snapshot, before a pose moves it.
public struct TesseraPlacedShape: Sendable {
  /// `nil` for the base layer.
  public let layerID: UUID?
  /// The shape's place in its layer. The same as in ``TesseraSnapshot/originalPlacements(inLayer:)``.
  public let index: Int
  public let symbolID: UUID
  public let center: CGPoint
  public let rotation: Angle
  public let scale: CGFloat
}

/// How a shape differs from its place at rest.
public struct TesseraShapePose: Sendable, Hashable {
  public var offset: CGSize
  /// Added to the shape's own rotation.
  public var rotation: Angle
  public var scale: CGFloat
  public var opacity: Double
  /// The form of artwork that reads `SymbolPlacementContext.morphProgress`. `nil` leaves it as it is.
  public var morphProgress: Double?
  /// The color of artwork that reads `SymbolPlacementContext.colorProgress`. `nil` leaves it as it is.
  public var colorProgress: Double?

  public init(
    offset: CGSize = .zero,
    rotation: Angle = .zero,
    scale: CGFloat = 1,
    opacity: Double = 1,
    morphProgress: Double? = nil,
    colorProgress: Double? = nil,
  ) {
    self.offset = offset
    self.rotation = rotation
    self.scale = scale
    self.opacity = opacity
    self.morphProgress = morphProgress
    self.colorProgress = colorProgress
  }
}

public extension TesseraSnapshot {
  /// Moves every shape without placing the pattern again, fast enough for a finger or an animation.
  ///
  /// Shapes keep their drawing order and seamless tiles stay seamless. Mosaics, pins and Fit tiles stay in place. Tiles
  /// of
  /// connected shapes follow.
  func posed(_ pose: (TesseraPlacedShape) -> TesseraShapePose) -> TesseraSnapshot {
    var copy = self
    func moved(_ drawing: SnapshotLayerDrawing, layerID: UUID?) -> SnapshotLayerDrawing {
      var drawing = drawing
      var changesForm = false, changesColor = false
      drawing.updatePlacements { index, placement in
        let pose = pose(TesseraPlacedShape(
          layerID: layerID, index: index, symbolID: placement.renderSymbolId, center: placement.position,
          rotation: .radians(placement.rotationRadians), scale: placement.scale,
        ))
        if pose.offset != .zero {
          let next = CGPoint(
            x: placement.position.x + pose.offset.width, y: placement.position.y + pose.offset.height,
          )
          placement.position = wrapsPlacements ? ShapePlacementWrapping.wrappedPosition(next, in: size) : next
        }
        placement.rotationRadians += pose.rotation.radians
        placement.scale *= pose.scale
        placement.opacity *= max(0, min(1, pose.opacity))
        if let progress = pose.morphProgress {
          placement.morphProgress = max(0, min(1, progress))
          placement.hasMorphField = true
          changesForm = true
        }
        if let progress = pose.colorProgress {
          placement.colorProgress = max(0, min(1, progress))
          placement.hasColorField = true
          changesColor = true
        }
      }
      if changesForm || changesColor {
        drawing.updateVariants(formMoves: changesForm, colorMoves: changesColor, time: 0)
      }
      return drawing
    }
    copy.renderModel.baseDrawing = moved(renderModel.baseDrawing, layerID: nil)
    for index in renderModel.additionalLayers.indices {
      let layer = renderModel.additionalLayers[index]
      copy.renderModel.additionalLayers[index].drawing = moved(layer.drawing, layerID: layer.id)
    }
    if renderModel.fit?.fit.look == .connect { copy.updateFit() }
    return copy
  }
}
