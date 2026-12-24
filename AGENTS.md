# AGENTS.md

Tessera is a Swift package that turns a single generated tile composed of arbitrary SwiftUI views into an endlessly repeating, seamlessly wrapping pattern.

This document gives a high-level view of how the project is structured and how it is intended to evolve, so that contributors can extend it without breaking the overall design.

---

## How to work in this repo

These are the defaults and conventions that keep changes consistent and easy to review.

### Expectations

- **After code changes:** build the app to make sure it still compiles.
- **After test changes:** run the relevant unit/UI tests (and the suite when appropriate).
- **Text & localization:** use the repo’s SwiftUI localization approach (String Catalog with plain `Text` / `LocalizedStringKey`).
- **Commits:** only commit when you’re explicitly asked to.

### Rendering invariants

- Prepare immutable placement order and variant data once per snapshot layer. Drawing and hit testing must agree on which overlapping motif is on top, including pins, wrapped copies and clipped mosaics.
- Resolve SwiftUI symbols inside their graphics context. Keep mutable positions and effects specific to the current composition. When optimizing Flow, include stationary shapes as obstacles and check both the drag and the settled result.
- Profile dense and sparse patterns through planning and repeated drawing. Compare the same inputs and watch memory as well as time. Check that the exported frame matches the settled preview.

### Destination composition

- [AdaptiveBoundary.swift](Sources/Tessera/AdaptiveBoundary.swift) owns output-space clearance, repeat sites, edge crossings and layer roles. Keep product names, destination controls and artwork colors in the client. A normal symbol defaults to an independent motif. Register structure with `TesseraSymbol.adapting` when the placement is created, including the resolver for contextual symbols.
- Keep positions and widths in logical points. Tile planners receive a 100 × 100 local square with mirror, rotation, scale and layer offsets already represented by the distance query. Sample the same edge from both cells. Never derive crossings from a mutable neighbor, a screen pixel or a random draw. A nil drawing reuses the original symbol. An empty drawing omits the copy.
- Determine Make Room support from placed leaves across the visible layers. A fixed field stays in the original drawing order, independent of any responding leaves. Keep the connected pitch local to the layer when available. An accent-only layer can borrow the base pitch or the first connected layer’s pitch. Verify that pins stay put.
- For straight segments use [LineClearance.swift](Sources/Tessera/LineClearance.swift). Supply a conservative signed distance in output points and a stroke allowance in normalized tile coordinates. A segment can enter and leave more than one opening. Preserve the direction of the original path and the dash offset for each surviving interval.
- Build role membership and canonical variant buckets once for each immutable snapshot layer. Keep SwiftUI symbol resolution inside the drawing context. Do not retain contexts in cached frames. When changing a solver input, update its cache identity. Check that stationary groups do not enter the moving batch and that pinned copies remain obstacles for ordinary motifs.
- For changes used by Tessera Designer, exercise that checkout’s Visual Inspection fixtures for open and framed areas, attached accents, repeated and finite sources, mixed layers and overlapping contours. Check preview and export at the same size, with a fractional pan and at rest. The app’s [Make Room guide](../Tessera-Designer/DEVELOPMENT.md#make-room-geometry) describes the client contract.

### Before you wrap up

- Always build the project for all supported platforms (and run tests if your changes touch them or could reasonably affect them).
- If you changed Swift files, always run: `swiftformat --config ".swiftformat" {files}`

---

## Code Review

- Check for unnecessary complexity in every code review.

## Code Readability Skill

- Optimize for readability and traceability before cleverness or DRY in non-performance-critical paths.
- Keep behavior-defining logic explicit and centralized so case behavior is visible in one obvious place.
- Keep indirection shallow; avoid registry/flag/dispatch patterns for simple mappings.
- Allow small duplication when it improves local reasoning; abstractions must improve readability, correctness, testability, or proven reuse.

---

## Project guidelines

### Swift & file conventions

- Prefer descriptive, English-like names (skip abbreviations unless they’re truly standard).
- If a file is getting large or multi-purpose, feel free to split it into reusable components when that improves clarity.

### SwiftUI view organization

- Prefer composition; keep views small and focused.
- Avoid “actions” extensions on views; keep `@State` private. If logic grows, split into subviews or helper types instead of moving long functions into `extension SomeView`
- Apply local conventions: prefer SwiftUI-native state, keep state local when possible, and use environment injection for shared dependencies.
- Prefer a shared `@Observable` session/model injected via `@Environment` for heavily shared state to keep view initializers compact.
- Use `#Preview(traits: .tesseraDesigner)` for previews.
- For state-driven animation, prefer `.animation(.default, value: ...)` over scattered `withAnimation`.
- Prefer `$`-derived bindings (`$state`, `$binding`, `@Bindable` projections).
  - Prefer state-derived bindings + `onChange` side effects; use IdentifiedCollections for ID-based access instead of index-based bindings.
- Prefer `.onChange(of: value) { ... }` with no closure arguments; read `value` inside the closure.
- Use async/await with .task and explicit loading/error states.

---

## Build & test commands

- Follow the shared `swiftedmind-apple` skill. Use MobileBuildMCP with `Tessera.xcworkspace` so package schemes are visible. Check session defaults before building. Use T3’s Device panel and its bound command for simulator interaction, including launches. Keep device IDs local to the session.
- Build the `Tessera` library on Mac. The `ExampleApp` demo targets iOS only. If the [profile](.mobilebuildmcp/config.yaml) model is missing, use `mobilebuildmcp simulator list` to choose another iPhone on the newest available runtime. Pass its ID with `--simulator-id` or session-only `session_set_defaults`.
- Use the same derived data folder when resolving packages and building. Keep separate folders for concurrent builds and tests. When tests are requested, use the workspace’s `TesseraTests` scheme.

```sh
mobilebuildmcp macos list-schemes --workspace-path Tessera.xcworkspace
mobilebuildmcp macos build --workspace-path Tessera.xcworkspace --scheme Tessera --derived-data-path .xcode-deriveddata/macos
mobilebuildmcp simulator build --profile iphone-simulator
mobilebuildmcp simulator test --workspace-path Tessera.xcworkspace --scheme TesseraTests --simulator-id "$SIMULATOR_ID" --derived-data-path .xcode-deriveddata/tesseratests-ios
```
