<img width="100" height="100" alt="Tessera Logo" src="https://github.com/user-attachments/assets/78c89bdb-6dfe-4f2a-b628-082cfc8d3328" />

# Tessera

Tessera is a Swift package for building seamless, repeating patterns from regular SwiftUI views.

<p align="center">
<img alt="TEST 1" src="https://github.com/user-attachments/assets/6b7e9519-5182-4063-b067-b4c853d5c4be" />
</p>

## Features

- Build repeatable patterns from standard SwiftUI views.
- Configure symbols and placement declaratively, then provide a size at render time.
- Use organic placement for shape-aware spacing that avoids clustering.
- Use grid placement for regular layouts with configurable offsets.
- Control deterministic overlap with per-symbol `zIndex`.
- Let a single symbol resolve to multiple child variants with choice symbols.
- Modulate spacing, scale, and rotation from position-based steering fields.
- Wrap tile edges toroidally for seamless repetition.
- Set a seed for deterministic output, or omit it for randomized layouts.
- Fill polygon regions or alpha-mask regions.
- Define native mosaics with collision-shape-derived masks.
- Reuse precomputed snapshots across multiple renders and exports.
- Reframe a repeat for a specific output and adjust individual copies around content.
- Export to PNG or vector-friendly PDF.

## Table of Contents

- [Get Started](#get-started)
  - [Requirements](#requirements)
  - [Add Tessera via Swift Package Manager](#add-tessera-via-swift-package-manager)
  - [Configuration Basics](#configuration-basics)
  - [Quickstart: Render a tiled background](#quickstart-render-a-tiled-background)
  - [Which mode should I use?](#which-mode-should-i-use)
  - [Render a finite canvas](#render-a-finite-canvas)
  - [Next steps](#next-steps)
- [Advanced guides](#advanced-guides)
  - [Polygon regions](#polygon-regions)
  - [Alpha mask regions](#alpha-mask-regions)
  - [Mosaics](#mosaics)
  - [Grid placement](#grid-placement)
  - [Choice symbols](#choice-symbols)
  - [Spatial steering](#spatial-steering)
  - [Pinned symbols](#pinned-symbols)
  - [Snapshot-first rendering](#snapshot-first-rendering)
  - [Patterns that move](#patterns-that-move)
  - [Make room in a repeating pattern](#make-room-in-a-repeating-pattern)
  - [Travel between patterns](#travel-between-patterns)
  - [Exporting](#exporting)
  - [Collision Shape Editor](#collision-shape-editor)
- [Reference](#reference)
  - [Terminology](#terminology)
  - [Determinism](#determinism)
  - [Performance notes](#performance-notes)
  - [Migration Guide](MIGRATION.md)
- [Tessera app](#tessera-app)
- [License](#license)
- [Acknowledgments](#acknowledgments)

## Get Started

### Requirements

- iOS 17+ / macOS 14+

### Add Tessera via Swift Package Manager

In Xcode: **File → Add Package Dependencies…** and add this repository.

In `Package.swift`:

```swift
dependencies: [
  .package(url: "https://github.com/SwiftedMind/Tessera.git", from: "6.4.0"),
]
```

### Configuration Basics

- `Pattern` describes symbols, placement, and pattern offset.
- `Symbol` wraps a SwiftUI view, collision behavior, and optional overlap order via `zIndex`.
- `Tessera` renders using mode/seed/region modifiers.

### Quickstart: Render a tiled background

```swift
import SwiftUI
import Tessera

struct PatternBackground: View {
  var body: some View {
    Tessera(pattern)
      .mode(.tiled(tileSize: CGSize(width: 256, height: 256)))
      .seed(.fixed(20))
      .ignoresSafeArea()
  }

  var pattern: Pattern {
    Pattern(
      symbols: symbols,
      placement: .organic(minimumSpacing: 10, density: 0.6, scale: 0.9...1.15),
    )
  }

  var symbols: [Symbol] {
    [
      Symbol(collider: .automatic(size: CGSize(width: 30, height: 30))) {
        Image(systemName: "sparkle")
          .font(.system(size: 24, weight: .semibold))
          .foregroundStyle(.primary.opacity(0.9))
      },
      Symbol(collider: .automatic(size: CGSize(width: 30, height: 30))) {
        Image(systemName: "circle.grid.cross")
          .font(.system(size: 24, weight: .semibold))
          .foregroundStyle(.primary.opacity(0.7))
      },
      Symbol(
        weight: 0.5,
        rotation: .degrees(-15)...(.degrees(15)),
        collider: .automatic(size: CGSize(width: 36, height: 36))
      ) {
        Image(systemName: "bolt.fill")
          .font(.system(size: 28, weight: .bold))
          .foregroundStyle(.yellow)
      },
    ]
  }
}
```

### Which mode should I use?

| Use case | Mode |
| --- | --- |
| Endless background | `.mode(.tiled(tileSize: ...))` |
| Single seamless tile | `.mode(.tile(size: ...))` |
| Finite composition | `.mode(.canvas(edgeBehavior: .finite))` |

### Render a finite canvas

Use `.mode(.canvas(...))` when you want one non-repeating composition for UI or export.

```swift
import SwiftUI
import Tessera

struct Poster: View {
  var body: some View {
    Tessera(pattern)
      .mode(.canvas(edgeBehavior: .finite))
      .frame(width: 600, height: 400)
  }

  var pattern: Pattern {
    Pattern(
      symbols: symbols,
      placement: .organic(minimumSpacing: 10, density: 0.65),
    )
  }

  var symbols: [Symbol] {
    [
      Symbol(collider: .automatic(size: CGSize(width: 34, height: 34))) {
        Image(systemName: "scribble.variable")
          .font(.system(size: 28, weight: .semibold))
          .foregroundStyle(.primary.opacity(0.8))
      }
    ]
  }
}
```

### Next steps

- Run the sample app: [`Examples/README.md`](Examples/README.md)
- Review migration notes: [`MIGRATION.md`](MIGRATION.md)
- Jump to advanced guides: [Polygon regions](#polygon-regions), [Grid placement](#grid-placement), [Spatial steering](#spatial-steering)

## Advanced guides

### Polygon regions

- Place symbols inside arbitrary polygons rather than rectangles.
- Points can be defined in source space and mapped into the resolved canvas size.
- Use `.canvasCoordinates` when points are already in canvas space.
- Use `.regionRendering(.unclipped)` to let symbols extend beyond the region while still constraining placement.

```swift
let outlinePoints: [CGPoint] = [
  CGPoint(x: 0, y: 0),
  CGPoint(x: 160, y: 20),
  CGPoint(x: 140, y: 180),
  CGPoint(x: 0, y: 160)
]

let region = Region.polygon(outlinePoints)

Tessera(pattern)
  .mode(.canvas(edgeBehavior: .finite))
  .region(region)
  .frame(width: 400, height: 400)
```

If you already have a `CGPath` (for example from a vector editor or by building it in code), Tessera can flatten it into
polygon points:

```swift
let path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 200, height: 120), transform: nil)
let region = Region.polygon(path, flatness: 2)
```

#### Mapping modes

| Mapping | Behavior |
| --- | --- |
| `.fit(mode: .aspectFit, alignment: .center)` | Fits the polygon inside the canvas while preserving aspect ratio. |
| `.fit(mode: .aspectFill, alignment: .center)` | Fills the canvas while preserving aspect ratio, cropping overflow. |
| `.fit(mode: .stretch, alignment: .center)` | Stretches independently on each axis to fill the canvas. |
| `.canvasCoordinates` | Treats points as canvas coordinates with no additional mapping. |

### Alpha mask regions

- Constrain placement using the alpha channel from a SwiftUI view or image.
- Tessera samples the mask at `pixelScale` and treats alpha ≥ `alphaThreshold` as inside.
- Use `.regionRendering(.unclipped)` to draw outside the mask while keeping placement constrained.

```swift
let region = Region.alphaMask(cacheKey: "logo-mask") {
  Image("Logo")
    .resizable()
    .aspectRatio(contentMode: .fit)
}

Tessera(pattern)
  .mode(.canvas(edgeBehavior: .finite))
  .region(region)
  .frame(width: 400, height: 400)
```

If you already have a `CGImage`, pass it directly:

```swift
let region = Region.alphaMask(
  cacheKey: "mask",
  image: cgImage,
  pixelScale: 2,
  alphaThreshold: 0.4,
  sampling: .bilinear
)
```

> Note: For view-based masks, the view is sized by the mapping; use view modifiers such as `.aspectRatio` to preserve
> the shape’s proportions. Increase `pixelScale` when you need sharper edges at the cost of extra placement work.

### Mosaics

A mosaic carves out an area with a mask symbol, fills that area with its own symbols, and leaves the remaining area to the base pattern.

```swift
let mosaicMask = MosaicMask(
  symbol: Symbol(collider: .automatic(size: CGSize(width: 180, height: 180))) {
    Image(systemName: "star.fill")
      .font(.system(size: 180))
      .foregroundStyle(.white)
  },
  position: .centered()
)

let mosaic = Mosaic(
  mask: mosaicMask,
  symbols: [
    Symbol(collider: .automatic(size: CGSize(width: 24, height: 24))) {
      Circle().fill(.yellow).frame(width: 24, height: 24)
    }
  ],
  placement: .grid(columns: 8, rows: 8),
  rendering: .clipped
)

let pattern = Pattern(
  symbols: baseSymbols,
  placement: .organic(minimumSpacing: 10, density: 0.7),
  mosaics: [mosaic]
)
```

### Dense organic placement

Organic placement defaults to the original rejection sampler. For more filled decorative patterns, opt into the dense
strategy. It keeps the same collision rules, but samples and scores more valid candidates before accepting each symbol,
uses a short large-to-small placement bias, and gives missed slots a final small-filler recovery pass. This works best
with a mixed symbol set, for example large motifs plus smaller filler shapes.

```swift
let pattern = Pattern(
  symbols: ornamentalSymbols,
  placement: .organic(
    minimumSpacing: 4,
    density: 1,
    maximumCount: 900,
    fillStrategy: .dense
  )
)
```

### Grid placement

Use grid placement when you want regular, repeatable patterns with optional row/column offsets. `symbolOrder` controls
how cells are traversed (defaults to row-major `.rowMajor`), and cell size comes from the configured row and column
counts. Some seamless wrapping modes with non-zero offsets require even row/column counts, so Tessera rounds up when
needed. Offsets are expressed in cell units, so `2.5` shifts by two and a half cells. Use `.columnMajor` to traverse
top-to-bottom before moving to the next column.

```swift
let pattern = Pattern(
  symbols: symbols,
  placement: .grid(
    columns: 8,
    rows: 6,
    offset: .rowShift(fraction: 0.5),
    symbolOrder: .randomWeightedPerCell,
    seed: 42,
    showsGridOverlay: true
  )
)
```

Use `symbolPhases` to shift specific symbol IDs in cell units when you need interleaved lattices:

```swift
let primaryID = UUID()
let secondaryID = UUID()

let pattern = Pattern(
  symbols: [
    Symbol(id: primaryID) { Circle() },
    Symbol(id: secondaryID) { Circle() },
  ],
  placement: .grid(
    columns: 8,
    rows: 8,
    symbolOrder: .diagonal,
    symbolPhases: [secondaryID: .init(x: 0.5, y: 0.5)]
  )
)
```

`symbolPhases` is a dictionary keyed by each symbol's `id`:

- Key (`UUID`): the `id` of the symbol to shift.
- Value (`SymbolPhase`): `x` and `y` phase in cell units (`0.5` = half a cell).
- Application order: base cell center -> `offsetStrategy` -> matching `symbolPhases` entry.

Typical uses:

- Interleaving two symbol families with stable phase offsets.
- Nudging only one symbol family without changing all grid cells.
- Building offset motifs while keeping deterministic assignment via `seed`.

Use `subgrids` to define rectangular areas that use dedicated symbol pools:

```swift
let hero = Symbol(collider: .automatic(size: CGSize(width: 60, height: 60))) {
  Image(systemName: "sparkles")
}

let pattern = Pattern(
  symbols: regularSymbols,
  placement: .grid(
    columns: 10,
    rows: 10,
    subgrids: [
      .init(
        at: .init(row: 4, column: 3),
        spanning: .init(rows: 2, columns: 2),
        symbols: [hero],
        symbolOrder: .columnMajor,
        seed: 9001
      ),
      .init(
        at: .init(row: 4, column: 5),
        spanning: .init(rows: 2, columns: 1),
        symbols: [hero]
      ),
    ]
  )
)
```

`subgrids` behavior:

- Coordinate space: zero-based base grid row/column indices.
- Rectangle shape: `origin` + `span` (`rows x columns`).
- Symbols: each subgrid owns a dedicated `symbols` list.
- `symbolOrder`: applies locally within the subgrid bounds.
- `seed`: optional subgrid-local seed for random-based orders (`shuffle`, `randomWeightedPerCell`).
- Validation: invalid or overlapping subgrids are ignored; first valid subgrid wins.
- Subgrid symbols are dedicated to subgrids and are excluded from regular-cell assignment.
- In debug builds, Tessera asserts if a subgrid references unknown symbol IDs.
- For seamless wrapping + non-zero offset strategies, Tessera may resolve to adjusted row/column counts (for example
  rounding to even counts). Subgrid validation is performed against those resolved counts.

Use `showsGridOverlay: true` while iterating on layouts to render a debug grid overlay.

Important: a single grid pass still places one symbol per resolved placement cell.
If you need two complete lattices overlaid (both fully populated), render two Tessera layers (one per symbol family)
and phase-shift one of the layers.

### Lettering in reflected patterns

Use `.allowsMirroring(false)` on a symbol containing words or numbers. The layout reflects positions and keeps the same sizes and rotations. The lettering reads in its original direction on both sides of the axis. Give this artwork a centered, symmetric collider such as a rectangle or circle. For a choice, put the modifier on each child that needs it. A drawing substituted at the same spot follows its own mirroring setting.

### Choice symbols

Choice symbols let one top-level `Symbol` resolve one child symbol per accepted placement.

- `.weightedRandom`: pick a child by child `weight`.
- `.sequence`: cycle children deterministically (`first`, `second`, ... then wrap).
- `.indexSequence([Int])`: resolve child indices in caller-defined order (`indices[0]`, `indices[1]`, ... then wrap).
- `zIndex` lives on both top-level generated symbols and pinned symbols and controls how accepted placements overlap when they draw.
- Lower `zIndex` values render behind higher values.
- When two generated symbols share the same `zIndex`, Tessera falls back to the source `symbols` array order, then to placement sequence.
- When a generated symbol and a pinned symbol share the same `zIndex`, the generated symbol draws first and the pinned symbol draws above it.
- When two pinned symbols share the same `zIndex`, Tessera falls back to the source `pinnedSymbols` array order.
- Snapshot renders that include mosaics still composite mosaic layers separately, so pinned symbols draw above those mosaic layers even when their `zIndex` is lower.
- Child `weight` values are relative probabilities for `.weightedRandom`.
- `.indexSequence` normalizes each provided index modulo child count (supports negative/out-of-range values).
- `.indexSequence([])` emits an assertion-style warning in debug builds and falls back to `.sequence`.
- `choiceSeed` is an optional per-symbol seed salt mixed with the placement seed.
- Keep `choiceSeed` as `nil` to use only the global seed, or set it for stable per-symbol variation control.

```swift
let sparkle = Symbol(
  id: UUID(uuidString: "80A33AD9-7BC5-4C69-A0A0-511DD6CBEE71")!,
  weight: 2,
  collider: .automatic(size: CGSize(width: 26, height: 26))
) {
  Image(systemName: "sparkles")
}

let slashedCircle = Symbol(
  id: UUID(uuidString: "4D51AD6A-0B07-478C-B053-95B380EC2EA4")!,
  weight: 1,
  collider: .automatic(size: CGSize(width: 26, height: 26))
) {
  Image(systemName: "circle.slash")
}

let choice = Symbol(
  id: UUID(uuidString: "F9514DB4-50B4-4F17-8BE3-26E2A48D6C38")!,
  zIndex: 2,
  choiceStrategy: .indexSequence([0, 1, 0, 1, 1]),
  choiceSeed: 302,
  choices: [sparkle, slashedCircle]
)

let pattern = Pattern(
  symbols: [choice],
  placement: .grid(columns: 8, rows: 8, seed: 42)
)
```

When using grid `symbolPhases` with choice symbols, phase keys should reference the resolved child symbol IDs:

```swift
let pattern = Pattern(
  symbols: [choice],
  placement: .grid(
    columns: 8,
    rows: 8,
    seed: 42,
    symbolPhases: [
      slashedCircle.id: .init(x: 0.5, y: 0.5)
    ]
  )
)
```

### Spatial steering

Spatial steering modulates placement from position using a `SteeringField`.

Key `SteeringField` properties:
- `values`: interpolation range.
- `shape`: `.linear(from:to:)` or `.radial(center:radius:)`.
- `radius` (radial): `.autoFarthestCorner` or `.shortestSideFraction(Double)`.
- `easing`: `linear`, `smoothStep`, `easeIn`, `easeOut`, `easeInOut`.
- Organic steering fields: `minimumSpacingMultiplier`, `scaleMultiplier`, `rotationMultiplier`, `rotationOffsetDegrees`.
- Grid steering fields: `scaleMultiplier`, `rotationMultiplier`, `rotationOffsetDegrees`.

Effective transforms are applied as:

```swift
minimumSpacing = baseMinimumSpacing * minimumSpacingMultiplier  // organic only
scale = baseScale * scaleMultiplier                             // organic + grid
rotation = baseRotation * rotationMultiplier + rotationOffset   // organic + grid
```

#### Organic steering example

```swift
let pattern = Pattern(
  symbols: symbols,
  placement: .organic(
    minimumSpacing: 8,
    density: 0.8,
    scale: 0.85...1.15,
    steering: .init(
      minimumSpacingMultiplier: .init(
        values: 0.3...2.0,
        from: .top,
        to: .bottom,
        easing: .smoothStep
      ),
      scaleMultiplier: .init(
        values: 0.7...1.4,
        from: .leading,
        to: .trailing,
        easing: .easeInOut
      ),
      rotationOffsetDegrees: .init(
        values: 0...180,
        from: .topLeading,
        to: .bottomTrailing,
        easing: .linear
      )
    )
  )
)
```

#### Grid steering example

```swift
let pattern = Pattern(
  symbols: symbols,
  placement: .grid(
    columns: 8,
    rows: 6,
    symbolOrder: .randomWeightedPerCell,
    seed: 42,
    steering: .init(
      scaleMultiplier: .init(
        values: 0.6...1.3,
        from: .topLeading,
        to: .bottomTrailing
      ),
      rotationMultiplier: .init(
        values: 0.5...1.5,
        from: .leading,
        to: .trailing,
        easing: .linear
      ),
      rotationOffsetDegrees: .init(
        values: -20...20,
        from: .top,
        to: .bottom,
        easing: .smoothStep
      )
    )
  )
)
```

#### Radial variants

Organic radial:

```swift
let pattern = Pattern(
  symbols: symbols,
  placement: .organic(
    minimumSpacing: 8,
    density: 0.8,
    scale: 0.85...1.15,
    steering: .init(
      scaleMultiplier: .radial(
        values: 0.65...1.6,
        center: .center,
        radius: .shortestSideFraction(0.55),
        easing: .smoothStep
      )
    )
  )
)
```

Grid radial:

```swift
let pattern = Pattern(
  symbols: symbols,
  placement: .grid(
    columns: 9,
    rows: 9,
    seed: 303,
    steering: .init(
      rotationOffsetDegrees: .radial(
        values: 0...42,
        center: .center,
        radius: .autoFarthestCorner,
        easing: .easeInOut
      )
    )
  )
)
```

> Notes:
> - Steering is evaluated in local tile/canvas space.
> - Radial distance is measured in canvas points after mapping `center` from unit space.
> - In tiled/seamless modes (`.tile` / `.tiled`), gradients repeat per tile.
> - This repeating reset is often most visible with grid scale/rotation steering and is expected.
> - Steering multipliers are clamped to `>= 0` before application.
> - Grid placement does not reject overlaps between generated grid symbols; it only enforces collisions against pinned symbols.
> - For a single non-repeating gradient across the whole output, use `.mode(.canvas(edgeBehavior: .finite))`.

### Pinned symbols

Pinned symbols let you place fixed content (like a logo or headline) on a finite canvas while Tessera fills the
surrounding space with generated symbols. Pinned symbols participate in collision checks so generated symbols keep
their distance, and they share the same `zIndex` ordering system as generated symbols.

```swift
import SwiftUI
import Tessera

struct HeroCard: View {
  var body: some View {
    Tessera(pattern)
      .mode(.canvas(edgeBehavior: .finite))
      .pinnedSymbols([logo])
      .frame(width: 600, height: 360)
      .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
  }

  var pattern: Pattern {
    Pattern(
      symbols: generatedSymbols,
      placement: .organic(minimumSpacing: 10, density: 0.7),
    )
  }

  var generatedSymbols: [Symbol] {
    [
      Symbol(collider: .automatic(size: CGSize(width: 28, height: 28))) {
        Image(systemName: "hexagon.fill")
          .font(.system(size: 22, weight: .bold))
          .foregroundStyle(.blue.opacity(0.55))
      }
    ]
  }

  var logo: PinnedSymbol {
    PinnedSymbol(
      position: .init(.center),
      collider: .automatic(size: CGSize(width: 160, height: 160))
    ) {
      Image(systemName: "t.square.fill")
        .font(.system(size: 120, weight: .heavy))
        .foregroundStyle(.primary)
    }
  }
}
```

### Snapshot-first rendering

Use `TesseraRenderer` when you want one deterministic placement pass that you can render or export multiple times:

```swift
let renderer = TesseraRenderer(pattern)
let snapshot = try await renderer.makeSnapshot(
  mode: .canvas(size: CGSize(width: 600, height: 400), edgeBehavior: .finite),
  seed: .fixed(42)
)

let view = TesseraSnapshotView(snapshot: snapshot)

// Optional: visualize effective mosaic masks below symbols.
let debugView = TesseraSnapshotView(
  snapshot: snapshot,
  debugOverlay: .mosaicMasks(opacity: 0.22)
)
```

To stream progress:

```swift
for try await event in renderer.makeSnapshotEvents(
  mode: .tile(size: CGSize(width: 256, height: 256))
) {
  print(event)
}
```

#### Editing placements before Fit

When a move, copy or swap should change the space between shapes, pass the edit into the snapshot request. Fit then sees the edited arrangement on its first pass. Use `.base` when later layers should avoid or attach to the edited base. Use `.all` to edit an already placed set of layers. Both options also work with `makeSnapshotEvents`.

```swift
let edited = try await renderer.makeSnapshot(
  mode: .tile(size: CGSize(width: 256, height: 256)),
  seed: .fixed(42),
  adjustingPlacements: .base { snapshot in
    guard let first = snapshot.originalBasePlacements.first, first.isEditable else { return snapshot }
    let point = CGPoint(x: first.center.x + 12, y: first.center.y)
    return snapshot.editingBasePlacements([0: .init(center: point)])
  }
)
```

The closure runs on the placement worker. Capture immutable values and use only indices from the snapshot it receives.

When editing an existing snapshot, check `snapshot.hasFit`. If true, moving one placement can rebuild every surrounding tile. Use a worker and keep just the latest pending input while the current frame finishes. Discard its result if the gesture is canceled or superseded. To replay a whole set of edits, use `snapshot.replayingBasePlacements { generated in … }`. Apply the structural changes and the transforms to the supplied base. Tessera grows Fit once around the result. Rebuild dependent layers with the renderer when committing the pattern.

If a symbol needs expensive drawing work, pass `preparingArtwork:` to `makeSnapshot` or `makeSnapshotEvents`. It runs once on the main actor after placement edits and before Fit reads any views. The supplied snapshot includes the chosen variants and pins. Use its `symbolViews` to identify the work, prepare paths on workers and return when the artwork is ready. Check for cancellation between batches. Fit and the final snapshot wait for this step.

#### Sharing Fit measurements across previews

Create one `TesseraRenderer.FitMeasurements()` on the main actor per drawing environment. Pass `fitMeasurements: .canvas(store)` for live edits. The store keeps weak references to measurements from up to three recent canvases. Two visible documents can share a store without keeping old snapshots alive. Each canvas measures new drawings independently of any previews. Related previews can read both the live measurements and a bounded preview cache with `fitMeasurements: .reuse(store)`. An optional `beforePreviewBatch` closure can wait for an interactive edit before the next short batch of SwiftUI recordings. The canvas never waits on this closure.

When scrubbing a star layout, give `TesseraShiftLoop` the canvas’s `fitMeasurements: .canvas(store)` to reuse its unchanged shapes. Prepare the loop once for the gesture and call `snapshot(at:settled:)` off the main actor as the control moves. Use `settled: 1` for the landing. Omit the store when preparing a loop for export.

Only SwiftUI artwork that supplies a key participates. For example, `symbol.cachingArtwork { context in … }` can return a hashable description of the resolved drawing for that placement. A pinned symbol takes a closure without a context. The same key lets `TravelReader` recognize an unchanged drawing across snapshots.

If each drawing has a fixed frame, `symbol.cachingArtwork(naturalSize: { _ in size }) { _ in key }` can avoid an extra SwiftUI layout pass on the canvas and when preparing a journey. Supply the exact unpadded size in points that the view reports with no proposed size. Scaling, clipping and shadows can change the visible ink while leaving the layout size unchanged. Return `nil` for any copy that needs automatic measurement.

Include everything that can change the pixels or size in that value, including any external state, colors and placement variants. Keep it small. If the view depends on unknown state, omit the key. A symbol ID alone cannot distinguish different drawings. Leave out `fitMeasurements:` when making the final print to measure every view afresh. Cache eviction only affects performance.

#### Drawing previews and live canvases from existing images

When a view already displays a centered bitmap, a snapshot can draw the same image directly. Use this only for the equivalent of `Image(decorative: image, scale: 1).resizable().frame(width: size.width, height: size.height).opacity(opacity)`. Keep the original symbol builder for all other uses.

```swift
let ready = symbol.providingImage { context, pixelsPerPoint in
  guard let image = cachedImage(context, pixelsPerPoint) else { return nil }
  return TesseraSymbolImage(image, size: size, opacity: opacity)
}
```

Include `ready` in the pattern. Opt in on the snapshot view with `TesseraSnapshotView(snapshot: snapshot).usingSymbolImages(at: pixelsPerPoint)`. Pass the absolute resolution the original symbol would request, including display scale and zoom. Supply the original frame size in points and just the view's opacity. Tessera applies placement opacity, rotation and mirroring. A pin's provider takes only the resolution.

The provider runs on the main actor during drawing. Look up the exact copy and its current inks in an existing cache. During a pinch, return `nil` when the view would request sharper artwork. This keeps the original view active until it can show the new resolution. Return `nil` for a miss or if the view adds effects, clipping, labels or other content. Vector graphics, snapshots with debug highlights, and copies that need non-normal blending keep their usual drawing. Fit and export use the original artwork independently.

#### Tracing SwiftUI artwork off the main actor

Use `VectorGraphic.prepareTrace(of:colorScheme:)` on the main actor to capture a view at its current size and appearance. Hand the returned function to a worker to read the paths, text and colors. This has the same limits as `VectorGraphic(tracing:colorScheme:)`. A photo or emoji can return `nil` because those pixels have no vector paths.

### Patterns that move

`TesseraLiveView` plays a motion over a snapshot. It draws each distinct shape to a picture once and then only moves the pictures, so thousands of shapes stay smooth however detailed they are. Paused, it draws exactly what `TesseraSnapshotView` draws.

```swift
struct LivingPattern: View {
  @Environment(\.accessibilityReduceMotion) private var reduceMotion
  let snapshot: TesseraSnapshot

  var body: some View {
    TesseraLiveView(snapshot: snapshot, motion: .sway(angleDegrees: 12), loopDuration: 6, isPaused: reduceMotion)
  }
}
```

For a finger or a transition, return the pattern for each moment yourself. `posed(_:)` changes single shapes without placing them again:

```swift
TesseraLiveView { time in
  snapshot.posed { shape in
    let distance = hypot(shape.center.x - finger.x, shape.center.y - finger.y)
    let pull = max(0, 1 - distance / 140)
    return TesseraShapePose(rotation: .degrees(40 * pull * sin(time * 3)), scale: 1 + 0.3 * pull)
  }
}
```

- To reach 120 frames per second on iPhone, add `CADisableMinimumFrameDurationOnPhone` to your app's Info.plist and set it to `YES`.
- Pass `zoom` when the view is shown larger than its own size, so the pictures stay sharp.
- Views inside a symbol that animate on their own stand still while the pattern moves. Let them follow `SymbolPlacementContext` instead.
- Connected shapes grow their links again in every frame, which is the most expensive part of a moving pattern. Other Fit tiles stay in place.

### Make room in a repeating pattern

Use a composition to frame an existing repeat for a finite output. Moving one copy of a motif leaves all its other copies and the source tile intact. Preview and export share the same logical frame.

```swift
let renderer = TesseraRenderer(pattern)
let tile = try await renderer.makeSnapshot(
  mode: .tile(size: CGSize(width: 256, height: 232)),
  seed: .fixed(42)
)
let composition = try TesseraComposition(
  snapshot: tile,
  size: CGSize(width: 393, height: 852),
  scale: 1,
  origin: CGPoint(x: -12, y: 8),
  effect: .flow(around: CGRect(x: 80, y: 67, width: 233, height: 194))
)

let preview = TesseraCompositionView(composition)
let url = try renderer.exportPNG(
  composition: composition,
  options: .init(
    directory: FileManager.default.temporaryDirectory,
    fileName: "composition",
    render: .init(scale: 3)
  )
)
```

- Supply the origin and protected area in output points. Here the PNG measures 1179 × 2556 pixels. Fit the preview after layout and keep the same framing when the available space changes.
- Use `.shrink(around:amount:)` to keep centers fixed, or `.flow(around:amount:movement:bend:keepingUpright:)` for a curved sweep with local spacing correction. The rectangle describes a rounded area. Include padding for corners, shadows and wide text. Amount zero preserves the artwork. Use 1 for the standard effect. Between 1 and 2, the influence extends farther and leaves more space around the contour. At 2, tightly packed grids fade completely in the interior. Animate movement from zero to one to travel from Shrink to Flow at a fixed amount. Rebuild the effect from each interpolated value using the same snapshot. Pinned symbols always stay in place relative to the tile.
- For several protected areas, use `.flow(around: [TesseraComposition.Effect.FlowRegion(around: areaRects, reach: 96, amount: areaStrength), .init(around: dockRects, reach: 140, amount: dockStrength)])`. Supply rectangles and reach in output points. Each region uses the same 0...2 amount range. Group neighboring rectangles together so their contours and spacing blend. Use separate regions for distant areas that animate independently. If both affect a copy, the tighter fit wins. Reach controls the distance over which the sweep falls away, independently of the length of a row. While dragging a region or panning the pattern, set `previewingDrag: true` to skip spacing corrections between neighboring motifs. Use the default on release and for exports to restore full spacing.
- Make Room estimates how tightly aligned symbols fit using the bounds and rotation of visible, unpinned symbols across one full repeat. As those bounds fill the tile, Flow keeps centers and orientations stable and sweeps a gradual change of scale and opacity around the protected area. Shrink keeps centers fixed and reduces size more strongly. This is a geometric estimate. Transparent padding, sparse artwork inside large bounds or rotated grids can change the result.
- Individual adjustments can also lower opacity. An opacity of 1 keeps the original alpha, including any placement opacity. Tiny copies fade as they shrink.
- To follow a boundary with whole shapes, set `composition.includesCenter` to a predicate such as `{ path.contains($0) }`. It receives the final center in output points after movement. This also filters pinned shapes. The output frame still clips at its outer edges.
- To adjust individual copies, create a `TesseraComposition.Effect(maximumDisplacement:)`. The closure receives all occurrences in draw order, including nearby offscreen copies. Return adjustments keyed by occurrence ID. A custom effect can call another effect’s `adjustments` on a subset of copies and reuse its `maximumDisplacement`. Occurrences expose the original tile position, axis reflections and opacity. Check the symbol and source position as well as the Codable occurrence ID before reusing a selection after regeneration. Translation is limited to the declared distance, rotation is relative and the scale and opacity multipliers are clamped to 0...1. Capture immutable values. Keep the origin unwrapped across periods to maintain the same IDs while panning.
- Use a rectangular, unclipped snapshot. Finite canvases draw each placement once. Tiles repeat across the output. SwiftUI reuses built-in room adjustments while the geometry and effect stay unchanged. With asynchronous rendering, the preview keeps the last resolved placements and their adjustments together until the next layout is ready. Masked regions, clipped subgrids, mosaics and extra layers throw `TesseraComposition.Error.unsupportedSnapshot`. Invalid geometry and excessive repetition are rejected up front. Measure and draw each symbol inside its own SwiftUI frame, including any visual bleed. Hit testing on the original snapshot continues to use source coordinates.

### Travel between patterns

`PatternTravel` takes every shape of one pattern to its place in another. The two can differ in everything: shapes, counts, colors, layers and the size of the repeat.

```swift
@State private var reader = TravelReader()

func prepare(_ before: TesseraSnapshot, _ after: TesseraSnapshot) async -> PatternTravel? {
  guard let old = await reader.scene(of: before),
        let new = await reader.scene(of: after),
        let travel = PatternTravel(from: old, to: new),
        travel.objection() == nil else { return nil }
  return travel
}

Canvas { context, size in
  travel.draw(in: context, size: size, at: progress, pace: .wave(origin: .zero, share: 0.34))
}
```

- Draw your own background below it. A journey only moves the shapes.
- Progress 0 and 1 are exactly the two patterns, and each picture depends on nothing but its progress. Drive it with a clock or a finger, or play it backwards for Undo.
- To change course, call `interrupted(at:pace:speed:)` and start a new journey from the scene it returns. Shapes carry on at the speed they have.
- `objection(zoom:)` tells when a crossfade suits a change better, for example when only colors change or a pattern is too fine to follow.
- Keep one `TravelReader` per drawing environment. It captures SwiftUI in short turns on the main thread and finishes reading the artwork on workers. It checks an identified drawing's key, symbol, variant, placement tint and color scheme before skipping capture. Views without a key are still compared by their rendered pixels. Cancel an obsolete read to stop scheduling more work.
- `scene(of:)` returns `nil` for artwork that only makes sense in place: connected symbols, Fit, mosaics, masked or clipped regions, and more than 1,500 shapes in one repeat.

### Exporting

Use the built-in exporter (powered by `ImageRenderer`) to render a tile or tiled canvas to PNG or vector-friendly PDF.

```swift
import Foundation
import SwiftUI
import Tessera

let symbols: [Symbol] = [
  Symbol(collider: .automatic(size: CGSize(width: 30, height: 30))) {
    Image(systemName: "sparkle").font(.system(size: 24, weight: .semibold))
  },
  Symbol(collider: .automatic(size: CGSize(width: 30, height: 30))) {
    Image(systemName: "circle.grid.cross").font(.system(size: 24, weight: .semibold))
  },
  Symbol(
    rotation: .degrees(-10)...(.degrees(10)),
    collider: .automatic(size: CGSize(width: 36, height: 36))
  ) {
    Image(systemName: "bolt.fill").font(.system(size: 28, weight: .bold))
  },
]

let pattern = Pattern(
  symbols: symbols,
  placement: .organic(minimumSpacing: 10, density: 0.8, scale: 0.5...1.2)
)

let outputDirectory = FileManager.default.temporaryDirectory
let tessera = Tessera(pattern).mode(.tile(size: CGSize(width: 256, height: 256)))

let pngURL = try tessera.export(
  .png,
  options: .init(
    directory: outputDirectory,
    fileName: "tessera",
    render: .init(targetPixelSize: CGSize(width: 2000, height: 2000))
  )
)

let whiteBackgroundPNGURL = try tessera.export(
  .png,
  options: .init(
    directory: outputDirectory,
    fileName: "tessera-white-background",
    backgroundColor: .white,
    render: .init(targetPixelSize: CGSize(width: 2000, height: 2000))
  )
)

let pdfURL = try tessera.export(
  .pdf,
  options: .init(
    directory: outputDirectory,
    fileName: "tessera",
    pageSize: CGSize(width: 256, height: 256)
  )
)

let pngURLAt3x = try tessera.export(
  .png,
  options: .init(
    directory: outputDirectory,
    fileName: "tessera@3x",
    render: .init(scale: 3)
  )
)
```

Rendering options (`RenderOptions`):

- `targetPixelSize`: Desired output size in pixels (derives scale from content size).
- `scale`: Explicit render scale when `targetPixelSize` is `nil` (defaults to 2).
- `showsCollisionOverlay`: Whether to draw collision overlays while exporting (defaults to `false`).
- `isOpaque`, `colorMode`: Forwarded to `ImageRenderer`.
- `backgroundColor` (export function parameter): Optional fill rendered behind the export (defaults to none).

### Collision Shape Editor

Use `Symbol.collisionShapeEditor()` to open an interactive editor and export collision geometry for reuse.

## Reference

### Terminology

- `Pattern` - Describes how symbols are generated.
- `TesseraPlacement` - Defines organic or grid placement behavior.
- `Symbol` - A drawable symbol used to fill a repeatable tile or a finite canvas.
- `CollisionShape` - Approximate local-space geometry used for collision checks of symbols.
- `Tessera` - Primary rendering entry point with progressive modifiers (`mode`, `seed`, `region`, `pinnedSymbols`).
- `CollisionShapeEditor` - An interactive editor that lets you visually build and export a collision shape for your symbols.

### Determinism

Tessera is deterministic when you provide a fixed seed:

```swift
Tessera(pattern)
  .mode(.tiled(tileSize: CGSize(width: 256, height: 256)))
  .seed(.fixed(123))
```

To "move" a pattern without changing the layout, modify `offset`:

```swift
var pattern = Pattern(
  symbols: symbols,
  placement: .organic(minimumSpacing: 44, density: 0.6)
)
pattern.offset = CGSize(width: 40, height: 0)
```

### Performance notes

- Tessera uses `Canvas` symbols for performance; keep symbol views lightweight.
- Canvas rendering defaults to synchronous updates to keep interactive transforms in sync. Use
  `.rendersAsynchronously(true)` on `Tessera` when you prefer async drawing.
- Collision geometry is intentionally approximate; use `collisionShape` when a symbol needs a more accurate footprint.
  Complex polygons and multi-polygon shapes can dramatically reduce placement performance.
- `TesseraPlacement.Organic.maximumCount` is a safety cap. If you crank up `density` on large canvases, you may want to raise it.

## Tessera app

There is also a companion app called Tessera if you prefer designing patterns in a dedicated UI instead of code.
It supports design, preview, and export workflows on iPad and macOS.

- Website: [Tessera Designer](https://swiftedmind.com/tessera/)
- App Store: [Tessera - Seamless Patterns](https://apps.apple.com/us/app/tessera-seamless-patterns/id6756501042)

If that workflow fits your project better, you can use the app and keep the package for code-based integrations.

## License

MIT License

Copyright (c) 2025 Dennis Müller

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.

## Acknowledgments

Built with Swift and the open-source community.
