// By Dennis Müller

import CoreGraphics

/// Tessera rendering output mode.
public enum Mode: Hashable, Sendable {
  /// Generate one seamless tile and repeat it to fill available space.
  case tiled(tileSize: CGSize = CGSize(width: 256, height: 256))
  /// Generate exactly one seamless tile at a fixed size.
  case tile(size: CGSize)
  /// Generate one finite canvas composition.
  ///
  /// Pass `size` when using snapshot APIs directly.
  /// In live SwiftUI rendering, `nil` size resolves from layout.
  case canvas(size: CGSize? = nil, edgeBehavior: EdgeBehavior = .finite)
}

/// Seed behavior used for deterministic pattern generation.
public enum Seed: Hashable, Sendable {
  /// Use placement-provided seed when available, otherwise generate one automatically.
  case automatic
  /// Force a specific seed value.
  case fixed(UInt64)
}
