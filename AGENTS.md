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

- Use the FlowDeck skill and CLI for all iOS/macOS build, run, test, and debug tasks.
- Always point FlowDeck at the repo workspace, `Tessera.xcworkspace`, for repo build and test commands. Do not target `Examples/ExampleApp.xcodeproj` when you need package schemes.
- The primary build scheme is `ExampleApp`. It builds the demo app and the SDK together.
- The primary test scheme is `TesseraTests`.
- Reuse the agent-owned derived data folders `.xcode-deriveddata/ios`, `.xcode-deriveddata/tesseratests-ios`, and `.xcode-deriveddata/macos` for incremental work. These folders are reserved for coding-agent work in this repo and are not shared with other users.
- When updating, resolving, or clearing Swift packages, always target the same `--derived-data-path` as the build or test root you will validate next. Otherwise FlowDeck can refresh one `SourcePackages` cache while the later build or test keeps reading a different stale cache.
- If build and test may overlap, keep them on separate derived-data roots. Sharing one iOS root across concurrent FlowDeck commands can lock `Build/Intermediates.noindex/XCBuildData/build.db`.
- Do not use xcodebuild, xcrun simctl, or other Apple CLI tools unless FlowDeck is unavailable.
- If a FlowDeck command fails, troubleshoot using FlowDeck output and retry before falling back.
- Use `flowdeck context --json` to find an existing simulator on the newest compatible installed iOS runtime. Resolve its current UDID by name for each run.
- `flowdeck test discover` currently reports `No tests found` for `TesseraTests` in this workspace even though the suite runs. Treat `flowdeck test --verbose` as the source of truth for package test results here.
- If package resolution fails with `Couldn’t check out revision` / `fatal: unable to read tree`, retry on the affected root in this order: `update --derived-data-path ...`, `resolve --derived-data-path ...`, `clear --derived-data-path ...`, then rerun the same build or test command.

### Shortcuts

- Use this section to proactively and autonomously manage common flowdeck commands.
- Whenever you use a command that likely will be reused, proactively add it in this section
- Proactively keep the commands up to date, like when the scheme or devices change.

- Resolve simulators: `flowdeck context --json`
- List schemes: `flowdeck project schemes -w "$PWD/Tessera.xcworkspace"`
- Update packages for ExampleApp builds: `flowdeck project packages update -w "$PWD/Tessera.xcworkspace" -s "ExampleApp" --derived-data-path ".xcode-deriveddata/ios"`
- Resolve packages for ExampleApp builds: `flowdeck project packages resolve -w "$PWD/Tessera.xcworkspace" -s "ExampleApp" --derived-data-path ".xcode-deriveddata/ios"`
- Clear packages for ExampleApp builds: `flowdeck project packages clear -w "$PWD/Tessera.xcworkspace" --derived-data-path ".xcode-deriveddata/ios"`
- Update packages for TesseraTests runs: `flowdeck project packages update -w "$PWD/Tessera.xcworkspace" -s "TesseraTests" --derived-data-path ".xcode-deriveddata/tesseratests-ios"`
- Resolve packages for TesseraTests runs: `flowdeck project packages resolve -w "$PWD/Tessera.xcworkspace" -s "TesseraTests" --derived-data-path ".xcode-deriveddata/tesseratests-ios"`
- Clear packages for TesseraTests runs: `flowdeck project packages clear -w "$PWD/Tessera.xcworkspace" --derived-data-path ".xcode-deriveddata/tesseratests-ios"`
- Build ExampleApp: `flowdeck build -w "$PWD/Tessera.xcworkspace" -s "ExampleApp" -S "<SIMULATOR_UDID>" -d ".xcode-deriveddata/ios"`
- Run TesseraTests: `flowdeck test -w "$PWD/Tessera.xcworkspace" -s "TesseraTests" -S "<SIMULATOR_UDID>" -d ".xcode-deriveddata/tesseratests-ios" --verbose`
