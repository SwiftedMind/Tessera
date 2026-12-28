// By Dennis Müller

import CoreGraphics
import Foundation
import SwiftUI
import TesseraCore

/// The part of a finished Fit independent of its inks. Never retain a field, artwork builder
/// or drawing context here. Partial compositions, slider refits and motion keep their own field.
struct FitOutlines: Sendable {
  struct Paths: Sendable {
    let panes: [Path?]
    let leads: [Path?]?

    init(_ outlines: (panes: [CGPath?], leads: [CGPath?]?)) {
      panes = outlines.panes.map { $0.map(Path.init) }
      leads = outlines.leads?.map { $0.map(Path.init) }
    }
  }

  let paths: Paths
  let growth: CGFloat
  let dots: FitField.Dots?

  /// Same fields, in placement order, give the same paths. Each measurement has its own identity,
  /// independent of the app's symbol IDs. A changed alpha sample always creates a new measurement.
  struct Key: Hashable, Sendable {
    private struct Site: Hashable, Sendable {
      let measurement: UUID
      let x, y, scaleX, scaleY, handicap: CGFloat
      let rotation: Double
      let clip: CGRect?
      let set: Int?

      init(_ placement: FitField.Placement) {
        measurement = placement.shape.samples.id
        x = placement.center.x
        y = placement.center.y
        scaleX = placement.scaleX
        scaleY = placement.scaleY
        handicap = placement.handicap
        rotation = placement.rotation
        clip = placement.clip
        set = placement.set
      }

      func hash(into hasher: inout Hasher) {
        hasher.combine(measurement)
        hasher.combine(x)
        hasher.combine(y)
        hasher.combine(rotation)
        hasher.combine(scaleX)
        hasher.combine(scaleY)
      }
    }

    private let sites: [Site]
    private let width, height, tileWidth, tileHeight, samples, gap: CGFloat
    private let wraps: Bool
    private let look: PatternFit.Look
    private let amount: Double

    init(_ placements: [FitField.Placement], size: CGSize, tileSize: CGSize, wraps: Bool,
         samples: CGFloat, fit: PatternFit) {
      sites = placements.map(Site.init)
      width = size.width
      height = size.height
      tileWidth = tileSize.width
      tileHeight = tileSize.height
      self.wraps = wraps
      self.samples = samples
      gap = fit.gap
      // Paper, Grow and Glass trace identical panes. Glass also traces the lead around each pane.
      look = fit.look == .grow || fit.look == .glass ? .paper : fit.look
      amount = fit.amount
    }
  }

  static let cache = GeometryCache<Key, FitOutlines>(bytes: 8 * 1024 * 1024, count: 16)

  /// A dense print can contain many more Bézier segments than a plain tile with the same dimensions.
  func store(for key: Key) {
    var bytes = paths.panes.count * 256
    for collection in [paths.panes, paths.leads ?? []] {
      for case let path? in collection {
        path.cgPath.applyWithBlock { _ in bytes += 64 }
      }
    }
    Self.cache.store(self, for: key, bytes: bytes)
  }
}
