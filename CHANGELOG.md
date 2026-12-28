## [6.4.0]

### Added
- `adjustingPlacements` on `makeSnapshot` and `makeSnapshotEvents` applies edits before Fit runs. Choose `.base` to let later layers respond to the edits, or `.all` to edit the finished arrangement.
- Live canvases and previews can share a bounded `TesseraRenderer.FitMeasurements` store. Opt individual symbols and pins into reuse by Fit and `TravelReader` with `cachingArtwork(naturalSize:by:)`. Use `beforePreviewBatch` to give interactive drawing priority.
- `preparingArtwork` on both snapshot methods lets clients prepare the resolved variants and pins before Fit records them.
- `TesseraSnapshot.hasFit` identifies edits that need new tiles. `replayingBasePlacements` applies replacements, copies and moves in one Fit pass.
- Live canvases and previews can draw existing bitmaps directly with `providingImage` and `TesseraSnapshotView.usingSymbolImages(at:)`. Each missing image falls back to its original view.
- `VectorGraphic.prepareTrace(of:colorScheme:)` captures a SwiftUI view and lets a worker read its paths and colors.

### Changed
- Fit measures drawings while the next view renders and stops work on canceled snapshots sooner. Related renders reuse matching outlines, distance samples and organic layouts. Moving placements measures borders and tile bounds together. New inks still come from the current drawing.
- A canvas resolves its active symbols once per layout and skips unused copies when drawing. Placements already in drawing order skip sorting.
- Star layouts reuse measurements across matching spots. Shift prepares independent steps in parallel, keeps just the moving placements and searches nearby spots across tile edges. A live loop can share the canvas’s `fitMeasurements`.
- Traveling shapes limit simultaneous recordings and finish writing paths on workers. Artwork comparison and symmetry checks skip redundant edge and overlap tests.

### Fixed
- Shift keeps a valid drawing when a control settles exactly halfway between two steps.
- Connect keeps links between open neighbors when other shapes overlap. Deep overlaps could send a link to the far edge of the pattern or crash the renderer.
- Moving a shape owned by a nested grid preserves its clipping mask on later layers. Fit retains the right artwork when a placement changes variant.

## [6.3.0]

### Added
- Keep lettering legible in reflected patterns with `Symbol.allowsMirroring(false)`. Each drawing keeps its own setting when you swap shapes in a finished pattern.

### Fixed
- Fractional tile sizes keep hard edges in SVG, PDF and ink plates. A rounding error could expose extra ink and force a bitmap export.

## [6.2.1]

### Changed
- Fit measures shapes several times faster, with the same tiles as before. Preparing a pattern with cut paper or stained glass takes less processor time and leaves more of it for the screen.

## [6.2.0]

### Added
- **Live view.** `TesseraLiveView` plays a `PatternMotion`, or draws whatever snapshot you return for each moment. It pictures each distinct shape once and moves the pictures, so thousands of detailed shapes stay smooth, with up to 120 frames per second on iPhone. Paused, it draws exactly what `TesseraSnapshotView` draws.
- **Poses.** `TesseraSnapshot.posed(_:)` moves, turns, scales, fades and morphs single shapes without placing the pattern again, fast enough to follow a finger.
- **Travel between patterns.** `PatternTravel` moves every shape of one pattern to its place in any other, even when their shapes, counts, layers and repeats differ. A shape that becomes another gathers into a round drop and opens as the new one. Leftover shapes slip under a neighbor. Symmetries both patterns share hold all the way. Progress can follow a finger, turn around or be cut short by the next journey, and both ends are the exact patterns. `TravelReader` reads snapshots in the background and remembers their drawings.

### Changed
- Looping MP4 exports of a snapshot or a star layout picture each shape once. A video of shapes with fine detail or soft shadows finishes several times faster.

### Deprecated
- `TesseraSnapshotTransition`. Use `PatternTravel`, which also handles different shapes, layers and repeats.

### Fixed
- `PatternMotion.bloomWave` and `.colorTide` now reach symbols made of SwiftUI views. Only vector symbols followed them before.

## [6.1.0]

### Changed
- Split the `Tessera` package into four internal targets (`TesseraCore`, `TesseraPlacementEngines`, `TesseraCollisionShapeEditor`, and the `Tessera` umbrella) with zero public API changes, cutting incremental rebuilds by ~74–79% and Release builds by ~23% while preserving exact Release placement performance.
- Simplified `FitInks` ink selection and contrast scoring to eliminate a 213 ms Swift type-checker bottleneck with identical tie-breaking and fallback behavior.

## [6.0.0]

### Breaking changes
- Replace `TesseraConfiguration` with `Pattern`, alpha mask `id:` with `cacheKey:` and grid order `.sequence` with `.rowMajor`. See the [migration guide](https://github.com/SwiftedMind/Tessera/blob/6.0.0/MIGRATION.md) for placement, hit testing and symmetry changes.

### Added
- **Read artwork as paths.** `VectorGraphic(tracing:)` returns the paths any SwiftUI view draws, so a client can restyle them. `inkOutline()` and `inkBounds()` give the painted silhouette and its size. `TesseraSnapshot.largestScale` tells how large a snapshot draws its biggest copy, and `symbolViews` which distinct views it shows, for clients that prepare pictures.
- **Fit.** `Pattern.fit` grows the space around every shape into a tile, from a loose outline to shapes that interlock completely. Choose cut paper, spreading ink, stained glass, echoing outlines, or a dot screen or lines between the shapes. It works with every placement and symmetry, keeps an even gap, leaves the artwork as drawn and follows edits, compositions and vector exports. Where Make Room moves shapes, tiles grow again and close around the cleared area. `refitted(_:)` changes tiles without placing shapes again, fast enough for a slider.
- Limit scale and rotation fields to selected leaf symbols in organic, grid and lattice placements.
- **Individual placements.** Read the original position, collider area, variant and displayed center of a generated shape. Move, scale, turn, tint, copy and replace individual placements across repeats, compositions and exports.
- **Symmetric copies.** `BasePlacement.symmetryCopy` tells which placements are copies of one motif and carries a movement from one to the others, so an edit can keep the layout symmetric.
- **Stable weighted choices.** Opt in to independent scores at each site so changing one weight keeps the other shapes in the same relative order.
- **Lattice rhythms.** Arrange independently chosen motifs in clusters, currents, bouquets, constellations or drifting rows. Use the same sites for illustrations and final placement.
- **Star layouts.** `LatticeGeometry.star` arranges symbols in stars with 5, 7, 8 or 12 points. A finite canvas gets a layout that never repeats, and a seamless tile the closest one that joins at its edges. The `.spots` symbol order gives every shape the spot its outline fits best.
- **Shift.** Move a star layout through its rearrangements with `shift`. A whole pass ends where it began. `TesseraShiftLoop` prepares the states in between for looping videos, or follows a control and settles on the exact layout.
- **Varied repeats.** `TesseraRenderer.varyingRepeats(in:covering:)` gives every repeat of a seamless tile its own arrangement, so a large picture never shows the tile. The first repeat stays as it is where the layout allows it, shapes join across every edge, and symmetries, layers and Fit carry on. It returns `nil` when every shape has a fixed place. `TesseraSnapshot.repeats` and `tileSize` describe the result, and `TesseraShiftLoop` takes the same size as `varyingRepeats`.
- Looping MP4 exports can draw any content at every moment and keep its proportions.
- **Finite compositions.** Frame a fixed or repeating snapshot and adjust individual placements. Keep whole shapes along a boundary by filtering their final centers. Interactive Flow can defer spacing corrections while dragging a region or pattern. During a pan, the preview keeps each set of adjustments with its matching placements. Snapshots prepare base draw order and symbol variants once. Flow skips collision checks between stationary shapes. SwiftUI reuses unchanged room adjustments and can calculate new ones asynchronously. Shrink and Flow make space around content while preserving the original tile. Tightly packed, aligned repeats gradually shift toward fading in place. Inspect source positions and reflections, save occurrence IDs and compose effects over a subset of copies. Preview the composition in SwiftUI and export it as a PNG.
- **Vector exports for any SwiftUI symbol.** `TesseraVectorExporter` writes SVG, PDF and one plate per ink. `TesseraKineticExporter` writes animated SVG and Lottie. Each symbol is recorded as vectors and compared with its real view. A symbol vectors can’t match, such as a photo or a soft shadow, is embedded as a sharp picture. Exports keep the canvas’s drawing order, pins, mosaics, tints and wrapped copies.
- **Repeats on a printed page.** Set `tile` on `ExportOptions` or `InkPlateOptions` to cover a PDF page with a seamless pattern. Every shape is drawn whole, so no line shows between repeats and files stay small.
- `WallpaperSymmetry.requiredCellAspectRatio` returns the cell proportions a symmetry needs. Three- and six-fold symmetries need `.hexagonal` cells.

### Fixed
- **Wallpaper symmetries.** Ten of the 17 lattice symmetries placed copies without the symmetry they name. All 17 are now exact, so patterns that use glide, centered, kaleidoscope, three-fold or six-fold symmetries look different. Symmetric scatter gives every symbol, including each member of a choice, a turn before it fills up at random. On tiles without a symmetry’s natural proportions, copies now spread over the whole tile.
- Overlapping grid cells now keep their drawing order across repeat edges. Hit testing follows the visible stacking order.

## [5.1.0]

### Added
- **Snapshot Hit Testing**: Added `TesseraSnapshot.hitTest(_:)` and `symbolHit(at:)`, which return the topmost symbol drawn at a point in snapshot space, using collision shapes, placement transforms, render clipping, and wrapped copies in repeating tiles. `TesseraSymbolHit` also reports the placed choice symbol and the layer (base, pattern layer, mosaic, or pinned).
- **Symbol Emphasis**: Added `TesseraSnapshotView.emphasizingSymbols(_:dimmedOpacity:)`, which keeps the given symbols at full opacity and dims all others.
- **Layout Metrics**: Added `TesseraLayoutMetrics` with `TesseraSnapshot.layoutMetrics(...)` and the off-main `computeLayoutMetrics(...)`, reporting placed counts per symbol, coverage, exact overlap detection across wrapped and clipped copies, spacing uniformity, placement success rate, saturation, and computation time.
- **Lattice & Symmetry Sizing Helpers**: Added `LatticeGeometry.sitesPerCell` and `naturalCellAspectRatio`, plus `WallpaperSymmetry.copyCount` and `suggestedScale(...)`, which estimates a collision-safe symmetry scale from the minimum periodic distance between copies.
- **Instance-Aware Symbol Variants & Morph Steering**: Added `SymbolPlacementContext`, `variantCount`, and context-aware `Symbol`/`TesseraSymbol` initializers for per-variant palette cycling, procedural seed variation, and Flow Morphing, plus `morphProgress` steering fields on `OrganicSteering`, `GridSteering`, and `LatticeSteering`.

## [5.0.0]

### Added
- **Generalized Lattice Placement**: Added `TesseraPlacement.lattice(...)` with `LatticeGeometry` (`.square`, `.brick`, `.halfDrop`, `.diamond`, `.hexagonal`, `.triangular`, `.herringbone`, `.basketweave`, `.custom`), all 17 `WallpaperSymmetry` crystallographic groups (`p1`–`p6m` with design aliases), `LatticeRotationRule` (including `.discrete`, `.quarterTurns`, `.halfTurns`, `.sixthTurns`, `.stepped`, `.checkerboard`, `.rowAlternating`, `.columnAlternating`, and `.alignToField`), `LatticeFlipRule`, `LatticeSubdivision.quadtree`, `LatticeSymbolOrder` (including `.matrix([[Int]])`), and `LatticeSteering` with per-instance `opacityMultiplier`.
- **Seamless Periodic Steering Fields**: Added `.wave`, `.checker`, and `.seamlessNoise` (4D-torus periodic fractal noise) to `TesseraPlacement.SteeringField.Shape`, ensuring zero-seam continuity across repeating tile boundaries and enabling flow-aligned symbol orientation.
- **Multi-Layer Pattern Composition**: Added `PatternLayer` (`Pattern.additionalLayers` and `Pattern(layers:)`) with `.independent` and `.avoidPreviousLayers` cross-layer collision interaction for hero + filler or multi-family compositions.
- **Blue-Noise & Relaxed Organic Packing**: Added `TesseraPlacement.OrganicFillStrategy.blueNoise` (Bridson advancing-front annulus sampling) and `relaxationIterations` (toroidal repulsion relaxation) for evenly spaced, low-discrepancy organic fills.
- **Dense Organic Placement**: Added `TesseraPlacement.OrganicFillStrategy.dense` for richer organic fills that score multiple candidates, bias from larger motifs toward smaller fillers, and recover missed spots with compact symbols.
- **Fixed-Cell Grid Sizing & Subgrid Clipping**: Added fixed-cell grid sizing and subgrid bounds clipping for deterministic local subgrid layouts.
- **Per-Symbol & Pinned Draw Order**: `TesseraSymbol` / `Symbol` and `TesseraPinnedSymbol` / `PinnedSymbol` now include `zIndex`, so lower values render behind higher values for deterministic overlap ordering.
- **Example App Showcases**: Added 8 new interactive demos in `ExampleApp` covering lattice geometries, all 17 wallpaper symmetries, Truchet / Bauhaus tiles, quadtree subdivisions, seamless wave/noise flow fields, blue-noise relaxed packing, and multi-layer hero + filler compositions, alongside dense organic comparisons.

### Performance
- **Collision & Geometry Fast Paths**: Precomputed world-space collision geometry, shared trig basis caching, Hertel-Mehlhorn convex polygon merging after ear-clipping, antiparallel SAT axis deduplication, and analytic `circle × OBB`, `OBB × OBB`, and `circle × convex polygon` fast paths.
- **Multi-Cell Spatial Grid & Clearance Field**: Replaced single-cell spatial hashing with a multi-cell intrusive spatial grid (with pinned symbols isolated so large motifs never degrade grid resolution) and a coarse clearance field with exact Felzenszwalb-Huttenlocher Euclidean Distance Transform (EDT) for alpha-mask placement.
- **Rendering & Mask Optimizations**: Switched `TesseraAlphaMask` to 1-byte `.alphaOnly` storage (4× less memory), fixed an empty-cell broad-phase fallback in `MosaicShapeMask`, hoisted grid steering evaluators, cached resolved SwiftUI symbols per descriptor, and added 3×3 wrap-offset visibility culling in `SnapshotRenderViews`.
- **Measured Speedups (`-O` Benchmarks)**: Up to **11.0× faster** on dense wrapping tiles (`155.5 ms → 14.2 ms`, +40.6% placed symbols), **9.5× faster** on dense concave polygons (`132.8 ms → 14.0 ms`, +11.7% symbols), **2.4× faster** on contained alpha-mask mosaics (`50.8 ms → 21.6 ms`, +17.2% symbols), and **2.7× faster** on wallpaper + pinned logo layouts (`8.7 ms → 3.2 ms`).

### Changed
- **Deterministic Overlap Ordering**: Canvas rendering and snapshot rendering now normalize generated symbol draw order by `zIndex`, then source symbol order, then placement sequence. Pinned symbols share the same `zIndex` system, and equal values still keep pinned symbols above generated symbols.
- **Snapshot Mosaic Layering Policy**: Snapshot renders that include mosaics keep pinned symbols in a final overlay layer, so pinned symbols still draw above mosaic content instead of participating in one global mosaic/base/pinned sort.

### Breaking Changes
- **Legacy Canvas API Removed**: Removed `TesseraCanvas`, `TesseraTiledCanvas`, placement-snapshot exports, and the old sync `renderPNG` / `renderPDF` entry points. Use `Tessera.export(...)`, `TesseraRenderer`, and `TesseraSnapshotView` instead.
- **New Enum Cases**: Exhaustive `switch` statements over `TesseraPlacement`, `PlacementModel`, `TesseraPlacement.OrganicFillStrategy`, and `TesseraPlacement.SteeringField.Shape` must handle the new `.lattice`, `.blueNoise`, `.wave`, `.checker`, and `.seamlessNoise` cases.

## [4.0.1]

### Fixed
- **Snapshot Collision Overlays**: `TesseraSnapshotView` now renders collision overlays again for generated symbols,
  pinned symbols, and mosaic-backed snapshots.
- **Collision Overlay Exports**: `RenderOptions.showsCollisionOverlay` now affects v4 PNG and PDF exports again.

## [4.0.0]

### Added
- **Grid Subgrids**: Grid placement now supports rectangular `subgrids` with dedicated symbol pools, per-subgrid
  `symbolOrder`, and optional per-subgrid `seed`.
- **Grid Symbol Orders**: `TesseraPlacement.GridSymbolOrder` now supports `.randomWeightedPerCell`, `.shuffle`,
  `.diagonal`, and `.snake` with canonical traversal cases `.rowMajor` and `.columnMajor`.
- **Grid Seed**: `TesseraPlacement.Grid` now includes `seed` to drive deterministic grid symbol assignment.
- **Per-Symbol Grid Phases**: `TesseraPlacement.Grid.symbolPhases` allows deterministic per-symbol phase offsets in
  grid cell units (for interleaved lattices and phase-shifted symbol families).
- **Merged Grid Cells**: Grid placement now supports rectangular merged cells (`mergedCells`) with deterministic
  resolution, optional merged-cell symbol overrides, and `.fitMergedCell` sizing behavior.
- **Grid Debug Overlay**: Added `showsGridOverlay` for visualizing resolved grid lines and merged-cell bounds in
  canvas/tile rendering.
- **Choice Symbols**: `TesseraSymbol`/`Symbol` now support nested `choices` plus `choiceStrategy`
  (`.weightedRandom`, `.sequence`, `.indexSequence([Int])`) so one top-level symbol can resolve controlled
  per-placement variation while staying seed-stable.
- **Choice Index Sequences**: `TesseraSymbolChoiceStrategy` now supports `.indexSequence([Int])` for deterministic
  caller-defined child index placement with repeating sequences.
- **Spatial Steering Fields**: Added `TesseraPlacement.SteeringField` with value range, easing
  (`linear`, `smoothStep`, `easeIn`, `easeOut`, `easeInOut`), and shape selection (`linear`, `radial`) for
  position-based interpolation.
- **Radial Steering Fields**: `TesseraPlacement.SteeringField` now supports radial shape steering via
  `.radial(center:radius:)`, with `.autoFarthestCorner` and `.shortestSideFraction(Double)` radius options.
- **Organic Steering Controls**: `TesseraPlacement.OrganicSteering` now supports
  `minimumSpacingMultiplier`, `scaleMultiplier`, `rotationMultiplier`, and `rotationOffsetDegrees`.
- **Grid Steering Controls**: `TesseraPlacement.GridSteering` now supports `scaleMultiplier`, `rotationMultiplier`, and
  `rotationOffsetDegrees`.
- **API v4 Progressive Facade**: New Apple-style primary surface with `Tessera`, `Pattern`, `Symbol`, `PinnedSymbol`,
  `TesseraPlacement`, `Region`, `Seed`, `Mode`, and unified `export(...)` options.
- **Migration Documentation**: Added/expanded `3.x -> 4.0` migration guidance and before/after snippets in
  [MIGRATION.md](MIGRATION.md).

### Changed
- **Grid Sequence Naming**: Grid order now uses `.rowMajor` as the canonical sequence naming; existing `.sequence`
  usage maps to row-major behavior.
- **Seed Override Applies To Grid**: `Tessera.seed(.fixed(...))` now overrides grid placement seeding in all render
  modes (`.tile`, `.tiled`, `.canvas`).
- **Pairwise Organic Spacing**: Organic spacing checks now use per-symbol pairwise buffers (`max(lhs, rhs)`) so
  position-steered minimum spacing remains symmetric and collision-safe.
- **Steering Space**: Spatial steering is evaluated in local tile/canvas coordinates. In tiled modes (`.tile` / `.tiled`),
  steering gradients repeat per tile by design.

### Enhanced
- **Docs + Onboarding**: README quickstart now leads with the v4 single-entry API and progressive disclosure path.
- **Example App Refresh**: Example app and examples docs now use the v4 surface and naming.
- **Steering Demos**: Example app now includes dedicated spatial steering demos for organic spacing, and organic/grid
  scale + rotation gradients, plus radial scale/rotation demos.
- **Steering Documentation**: README now documents steering transform semantics (multiplier vs offset) and
  linear/radial field usage with tile-repeat behavior guidance for grid steering.

### Breaking Changes
- **Primary API Renames**: Core public types now use concise names (`Pattern`, `Symbol`, `PinnedSymbol`, `TesseraPlacement`,
  `Region`, `RenderOptions`, `RenderError`) with `Tessera` as the main entry view.
- **Placement Naming Finalized**: The v4 placement surface is now `TesseraPlacement`; the intermediate `Placement`
  facade and related compatibility shims were removed before release.
- **Mode Consolidation**: `TesseraTile`, `TesseraCanvas`, and `TesseraTiledCanvas` are superseded by
  `Tessera.mode(.tile|.canvas|.tiled)`.



## [3.0.0]

### Added
- **Grid Placement Mode**: Added `TesseraPlacement.grid` with offset strategies for seamless grid-based patterns.
- **Polygon Canvas Regions**: `TesseraCanvas` can now clip and place symbols inside polygonal regions mapped into the
  resolved canvas size (polygon regions always use finite edges).
- **Alpha Mask Regions**: `TesseraCanvas` can now place symbols inside alpha masks derived from views or images, with
  optional clipping and thresholded sampling.
- **Async Canvas Toggle**: `TesseraTile` now exposes `rendersAsynchronously` (default `false`) and forwards it into
  exports.

### Enhanced
- **Grid Offset Strategies**: Grid offset fractions now represent cell units, so values greater than 1 shift by whole cells
  (for example `2.5` shifts by 2½ cells), and `1.0` no longer aliases `0.0`.

### Fixed
- **Grid Rotation Range**: Grid placement now respects each symbol’s allowed rotation range with deterministic variation per cell.
- **Canvas Placement Computation**: `TesseraCanvas` now computes placements reliably on first render (avoids missing the
  initial layout size during view creation / restoration).
- **Pinned Symbol Render Order**: Pinned symbols now always render above generated symbols in `TesseraCanvas` (including exports).
- **Grid Count Rounding**: Seamless wrapping no longer forces even row/column counts when a grid offset strategy's fraction is zero.

### Breaking Changes
- **TesseraCanvasRegion**: Added `.alphaMask`, so exhaustive `switch` statements must handle the new case.
- **Migration Guide**: See [MIGRATION.md](MIGRATION.md) for 2.0.0 → 3.0.0 upgrade steps.
- **Placement Configuration Refactor**: `TesseraConfiguration` now takes a `TesseraPlacement` with per-mode settings
  (for example `TesseraPlacement.Organic`), moving organic-only properties out of the top-level configuration.
- **Grid Placement Counts**: `TesseraPlacement.Grid` now uses `columnCount` and `rowCount`, and the grid cell size is
  derived from the tile size instead of being configured directly.

## [2.0.0]

### Added
- **Collision Overlay Debugging**: `TesseraConfiguration.showsCollisionOverlay` draws collision shapes on canvas views,
  and `TesseraRenderOptions.showsCollisionOverlay` opt-in enables overlays for exports.
- **Compound Collision Shapes**: `CollisionShape.polygons(pointSets:)` and `CollisionShape.anchoredPolygon(pointSets:anchor:size:)` let a single symbol use multiple polygons.
  for collision checks; complex shapes can dramatically reduce placement performance.
- **Collision Shape Previews**: `TesseraSymbol.collisionShapeEditor()` returns a SwiftUI view with a fully-working editor that lets you build and export collision shapes visually. 

### Enhanced
- **Items Renamed To Symbols**: `TesseraItem` and `TesseraFixedItem` have been renamed to `TesseraSymbol` and `TesseraPinnedSymbol`
- **Faster Collision Placement**: Improves `ShapePlacementEngine` collision checks by caching polygon axes, avoiding per-test world-polygon allocations, and using a nearest-image torus offset (with a safe fallback) for seamless wrapping.
- **Concave Polygon Collisions**: Concave polygons are decomposed into convex pieces for more accurate collisions, at a
  higher placement cost for complex shapes.
- **Per-Polygon Broad Phase**: Adds per-piece bounding circle checks to skip expensive narrow-phase tests when compound
  shapes are far apart.

### Fixed

### Breaking Changes
- **Items Renamed To Symbols**: `TesseraItem` and `TesseraFixedItem` have been renamed to `TesseraSymbol` and `TesseraPinnedSymbol`
- **Offset Collision Shapes**: `CollisionShape.circle(center:radius:)` and `CollisionShape.rectangle(center:size:)` add a local-space `center`, so colliders are no longer forced to be centered at the origin.
- **View-Space Polygon Defaults**: `CollisionShape.polygon(points:)` and `CollisionShape.polygons(points:)` now interpret
  points as anchored to the top leading edge of the view, instead of the center.
- **Expanded CollisionShape Cases**: `CollisionShape` adds new polygon variants, so exhaustive `switch` statements must
  handle centered and anchored polygons.
