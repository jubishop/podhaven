<!-- project-starter:begin -->
Project Starter manages this block; add project rules after it. Project rules
take precedence over this block and the foundation pages wherever they differ.

- Keep durable guidance and non-derivable context in [memory](memory/README.md),
  and designs, decisions, and research in [docs](docs/README.md). Before
  non-trivial work or writing memory, look up its topic with
  `bin/knowledge query "question" --no-rerank`, or an exact name with
  `bin/knowledge search "name"`, which finds only pages that hold every word.
  Then read results with `bin/knowledge get <path> -l 80`. Markdown sources are
  authoritative.
- If configured QMD fails, follow `~/AGENTS.md` for a failed knowledge search,
  repairing it as
  [search failures](docs/foundation/knowledge-search.md#search-failures)
  describes.
- Follow the [engineering policy](docs/foundation/engineering-policy.md):
  fewer dependencies, red-green tests for behavior changes, cohesive files and
  pages, checkout-isolated validation, and the latest stable toolchains.
- Run [checks](docs/foundation/engineering-policy.md#checks) by change:
  `bin/check --documents-only` for text, the relevant checks while editing
  code, and `bin/check --full` before merging or releasing production code
  unless an enforced CI gate runs it. Reuse passing results.
- Keep accepted decisions separate from proposals, and keep generated caches
  out of Git. Keep secrets out of public repositories only; a private one may
  commit them.
- Run `bin/setup` after cloning, `bin/doctor` to diagnose setup, and
  `bin/qmd-index` after uncommitted knowledge edits. Managed files listed in
  `.project-starter.json` change only through Project Starter or a recorded
  override with its reason.

Project Starter's `ios-app` bundle gives every iOS app these rules, so improve
them there. After this block, add only the app's own rules and each deliberate
exception, with its reason; those win.

## Project

- **No Xcode:** work from the command line and the Simulator. Write no
  `#Preview` blocks or preview content.
- **Synchronized folders:** add, move, or delete files on disk, and never edit
  `project.pbxproj` to register one. Change it only for a new target,
  capability, or setting that cannot live in an `.xcconfig` file.
- **Settings:** build settings live in `Config/*.xcconfig`, a variant's in
  `Dev.xcconfig` or `Release.xcconfig`. Set a standard `Info.plist` key there
  as an `INFOPLIST_KEY_` setting when Xcode supports one.
- **Code placement:** a local Swift package, `<App>Kit`, holds the app's
  logic, `@Observable` view models included. It also builds for macOS, for
  `swift test` on the Mac, so it imports UIKit only behind
  `#if canImport(UIKit)`. The app target holds the app lifecycle and
  declarative SwiftUI views.
- **Database:** change a schema only with a new migration. Never change a
  migration once a build that ran it has shipped.

## Swift

- **Language:** Swift 6 mode, with complete strict concurrency and strict
  memory safety. Default actor isolation is MainActor in targets that show an
  interface and nonisolated in every other, packages and tests included.
- **Warnings:** warnings are errors, and every build and test run ends with
  none. Fix a warning, and silence one only when nothing can fix it.
- **Formatting:** run `bin/format-swift`. The app's build phase fails on
  unformatted Swift: 2-space indents and 100-column lines.
- **Errors:** no `try?`; use `do`/`catch`. Catch where the code can recover or
  report the failure, and otherwise propagate. Never turn an error into a
  value that looks like success. Use `fatalError()` only for states a correct
  build never reaches, with no personal data in its message.
- **Safety:** no force unwraps or `try!`; use `guard` or handle the error. Do
  not use `map` or `flatMap` to unwrap optionals. Avoid `@unchecked`,
  `@retroactive`, and `unsafe` unless they are necessary.
- **Concurrency:** no `Task.detached`; use `Task { }` and keep handles for
  long-lived tasks. Prefer `@MainActor` declarations over `MainActor.run`.
  Wait with async/await or continuations, never by polling.
- **Types:** model state as enums rather than Bool flags. Prefer `struct`;
  use a `class` only for reference identity or shared mutable state. Put
  protocol conformances on the main declaration.
- **Comments:** use `//`, not doc comments, and only when needed. Do not cite
  issues, pull requests, or repository docs in code comments.

## Interface

- **Look:** use standard iOS components, system fonts with Dynamic Type, and
  the `AccentColor` tint.
- **Icons:** SF Symbols only, through `Image(systemName:)` or
  `Label(_:systemImage:)`. Add no icon images or catalogs besides the app
  icons.
- **Accessibility:** every UI change keeps text contrast, supports Dynamic
  Type without clipping text, and keeps hit regions large enough to tap. UI
  tests audit each screen they reach with the app's `perform<App>Audit()`,
  never `performAccessibilityAudit` directly. The system's secondary and red
  text, section headers, and text toolbar buttons fail it, so use the colors
  in `TextColors.swift` and give toolbar buttons an SF Symbol.
- **Keyboards:** iOS can deadlock when a keyboard comes back during a
  transition, so end editing before a sheet opens or a screen is pushed, and
  give a text field focus as it opens, never each time its screen appears.

## Tests

- **Unit tests:** Swift Testing in the package. Give each database test its
  own database.
- **Hosted tests:** Swift Testing in `<App>AppTests`, which runs inside the
  app, only for what package tests cannot reach, such as the built app's
  settings and extensions.
- **UI tests:** an app with a real interface has XCUITest journeys in
  `<App>UITests`, against in-process fakes rather than a server. Mark test
  methods that drive the app `@MainActor`.
- **Waits:** a wait in a test or its doubles ends once its task is cancelled,
  and runs under a `.timeLimit`, so broken behavior fails its own test rather
  than hang the run. A bare continuation and `Task.value` ignore cancellation;
  wait on an `AsyncStream`.
- **Focused runs:** run part of the tests on a Simulator with `bin/test-ios`,
  which also uses the second Mac, never with `xcodebuild` directly.
- **Simulators:** never use a shared booted Simulator. `bin/check-ios` and
  `bin/test-ios` make their own; for anything else, make one with
  `bin/new-simulator`, and delete it after.
<!-- project-starter:end -->

## Exceptions to the shared iOS rules
- **Code placement:** The package's `PodHavenKit` library holds only what the extensions share. Its `PodHavenData` library, which no extension links, holds the database, its models, migrations, and repositories, feed parsing, downloads, recommendations, transcription, background task scheduling, and shared services such as `UserSettings` and `SharedState`. The rest of the app's logic stays in the app target, and its tests in `PodHavenTests`, until the stages of jubishop/podhaven#1407 move them there.
- **Isolation:** every target defaults to `nonisolated`, since much of the app runs off the main actor, such as playback on `@PlayActor`.
- **Icons:** use `AppIcon`, e.g. `AppIcon.playNow`, not `Image(systemName: "play.fill")`. It gives each action one title, symbol, and color everywhere it appears, except that the expanded player's glass, `AppIconBackdrop.playerGlass`, turns icons white in dark mode and shades those that fall short of 3:1. The user's tags and Smart Lists show `LucideIcon` images.
- **Errors:** `try?` may wrap `Task.checkCancellation()` and `sleeper.sleep()`, whose only error is cancellation, when silent failure is intentional. Use `Assert` rather than `fatalError()`, since it logs first.
- **Warnings:** in PodHaven's own code, only the two functions in `PodHaven/Logging/AppHangReportingGate.swift` that pause and resume Sentry's App Hang tracking silence one, until [Sentry v10](docs/sentry-recovered-hang-diagnostics.md#app-hang-tracking-deprecation). UI tests and the `PodHavenDatabase` plan silence one [false runtime report](docs/swift-validation.md#a-false-priority-inversion). Linker and framework runtime warnings count too, but not the app's own warning and error logs from error-path tests. Keep diagnostic reporting and App Intents extraction enabled.
- **Dynamic Type:** dense rows clamp it to `.small ... .xxxLarge` so they stay legible: list rows through `ListRowModifier`, the cards atop Up Next and the Transcription Queue, and the Podcast and Episode Detail header and metadata rows. Keep those clamps; scale fixed sizes inside them with `@ScaledMetric`. `PlayBar`, whose height the tab view fixes, stops growing at `.accessibility1`, the largest size that fits. Its expanded sheet has no limit.

## MCP Usage
- Swift/SwiftUI/iOS: consult apple-docs MCP for current info.

## Xcode Project
- `PodHavenKit`, `PodHavenMacros`, and `Packages/AppTelemetry` are local SPM packages. Code that the app and an extension share goes in `PodHavenKit`, never in the extension's `membershipExceptions` in `project.pbxproj`. The one exception is the five `PodHaven/Widget/Intents` files: App Intents needs them in both targets, and they run the app's playback.

## Shared iOS Tooling
- Project Starter's [ios-app bundle](docs/ios-app/README.md) provides the Swift checks, release commands, Sentry intake and triage, and Sentry start-up. PodHaven's own [Swift phases](docs/swift-validation.md#podhavens-own-swift-phases) and [Sentry facts](docs/sentry-triage.md) stay here.

## Release Versions
- App Store versions have zero or one dot (`2`, `2.1`); TestFlight versions have exactly two (`2.1.1`). Preserve this [deliberate convention](docs/releases.md).
- [Nonfunctional changes](docs/releases.md#nonfunctional-changes) need no version bump or upload.

## Repo Guardrails
- Public repo: no secrets, API keys, tokens, or credentials.
- Preserve user edits and never reset/revert unknown changes.
- Never install or run an Xcode-direct/debug build on @jubishop's physical iPhone. See the [device restriction](memory/device-debug-builds-break-background-scheduling.md) for context.
- The Lint Swift build phase fails before `SwiftCompile`, so a lint-only failure says nothing about whether the code compiles; rebuild after fixing it.

## Compatibility
- Use modern APIs and avoid unnecessary compatibility layers. Change deployment targets or dependency versions when the requested work requires it, or when an upgrade is explicitly requested.

## Accessibility
- PodHaven does not support VoiceOver. Add no hints, values, traits, actions, announcements, or groupings that only change what assistive technology says, and no VoiceOver tests. Add an accessibility label or identifier only for a UI test to find a control.
- UI tests [audit each screen they reach](docs/writing-tests.md#audits) with `performPodHavenAudit()`. Color gray, red, and link text `.muted`, `.danger`, and `.accentText`, title a section with `TitledSection`, and give a small control a `HitRegion`. Exempt only an element that fails on purpose or that the audit misreads, by name and with the reason.
- Every UI change must support Reduce Motion: gate motion with `.motionAnimation(_:value:)` and `.motionTransition(_:)`.
- Keep native control titles, such as `Label`, `Button`, and `AppIcon` titles, even on icon-only controls; menus, toolbar overflow, and layout use them.

## Shared Utilities & Helpers
- Use existing helpers: `ThreadSafe`/`Broadcast` for safe storage, streams, and observability; injected `Sleepable`/`sleeper` for production timing.
- `Alert`, `Sheet`, and `Navigation` end text editing before they open anything. Open any other sheet, dialog, popover, or picker through `.keyboardSafe`, add a context menu with `.keyboardSafeContextMenu`, and focus a text field from `.onFirstAppear`.

## Factories
- Inject dependencies with Factory, which the owner chose on 2026-12-29 to keep: PodHaven registers over 120 services, too many to pass by hand, and Factory's per-test containers let its tests run concurrently.
- New container-built types follow the existing factory + `fileprivate init` pattern.
- Prefer `@DynamicInjected` where possible, otherwise just use `Container.shared`, but never pass a Factory around as a parameter.

## Errors and Logging
- Log with `ErrorKit` formatting at the appropriate level; use static `Logger`s from `Log.as(LogSubsystem…)`.
- Add useful local context without hiding the failure. Ensure errors are logged before they stop propagating, except for silent cancellation checks and sleeps.
- Keep `do`/`catch` around `try` calls only.
- Caught object: `log.caughtError()`; no object: `log.error()`.
- `caughtError()` auto-downgrades unremarkable errors (`CancellationError`, cancelled/timed-out `URLError`) to `.debug` via `ErrorKit.isRemarkable`.
- Log self-contained values (counts, sizes, flags, settings) after guards/conditionals: what happened, not what might.

## Testing
- Choose checks with the [validation table](docs/development-workflow.md#checks-and-project-extensions), and read [focused tests](docs/swift-validation.md#focused-tests) before a focused Swift run or the [current-revision workflow](docs/swift-validation.md#current-revision-swift-validation) before full validation.
- Before pushing, merging, or releasing functionally material changes, run `bin/check --full` on the final clean revision; it must pass with zero skipped tests. Comments and formatting-only changes use relevant focused checks.
- Never substitute a historical revision or copy selected current files onto old source for acceptance. Label historical reproductions as diagnostic experiments.
- Swift Testing: follow existing fixtures (`@Suite("...", .container)`, `#expect`, `AppDB.inMemory()`, `Create`, `URL.valid("…")`, `PodHavenTests/Fakes`, and `PodHavenKitTesting`, which both test targets share). `.container` isolates Factory state per test, so never use `.serialized`.
- Cover a journey through the running app in `PodHavenUITests`, as [UI tests](docs/writing-tests.md#ui-tests) describes, and run one with `bin/test-ios -only-testing:PodHavenUITests/SomeTests`. Use a throwaway [Simulator check](docs/simulator-checks.md) only for what no lasting test should hold.
- Use `FactoryKit` with `scope(.cached)` and then override with `context(.test)` in `PodHavenTests/Extensions/Container.swift` for test injection, or in [`registerKitFakes()`](docs/writing-tests.md#package-tests) for a service the package declares. Reach a service's fake through a factory of its own, such as `Container.shared.fakeSleeper()`, never with `as!`.
- Every functional change requires [a regression test that fails before implementation and passes after](docs/writing-tests.md#test-driven-development).
- Always pass `-hideShellScriptEnvironment` to `xcodebuild`; the shared scheme pre-action otherwise prints inherited environment values into raw logs.
- New test waits await their event, such as `PlayHelpers.awaitStatus`, `CallHold.awaitParked`, a `Broadcast` stream, `withObservationTracking`, or an `AsyncLatch` a fake opens. As an exception to the shared rule against polling, a test may poll with [`Wait`](docs/writing-tests.md#polled-waits), only where no event exists. Never `Task.sleep` or thread blockers (`DispatchSemaphore`, `RunLoop.run`, `Thread.sleep`, `NSCondition.wait()`). Use `sleeper.sleep` only to advance production sleeps.
- Tests of a package's code belong in its own `Tests` folder, and [tooling tests](docs/tooling-tests.md) in `bin/tests` or beside a skill's scripts.
- Migration tests use raw SQL and `Container.shared.standardDefaults()` only; no model types, `Create`, or drifting constructs.
- Test observable behavior, not internals. Do not expose `private` methods, add test-only injection/accessors, or keep production API with only test callers. Delete all test-only surfaces.
- Put the test seam at the OS-integration boundary, not above our own logic. Wrap system-framework types in app-owned protocols that the real types conform to (via `extension`) and fake those, so our orchestration runs for real in tests.
- To assert on swift-log output, use `LogCapture.withSink` (per-test isolation via `@TaskLocal`).
- Put files that tests write under `TestFiles.uniqueURL()`, not `URL.temporaryDirectory`, and add no per-test cleanup for them; the test process removes that root when it exits.

## Database
- Prefer pure GRDB APIs (associations, aggregates, column expressions, `joining()`, `having()`, `filter()`, etc.) over raw SQL strings.

## Migrations
- Migration code uses only literals: table/column strings and inline allowed values; no model types/enums/drifting refs. Renames must not alter shipped behavior.
- New derived/cached columns backfill existing rows inside the same migration with raw SQL; no launch-time backfill pass.
- `CHECK` constraints pass when the expression is NULL: use `IS`, not `=`, for `json_type(col, '$.path')` guards so rows missing the key are rejected.

## Coding Standards
- Keep every Swift file under 1000 lines.
- Use `@discardableResult` when ignoring the result is a supported use of the API. Otherwise, preserve unused-result warnings and allow explicit `_ =` at individual call sites when discarding the result is intentional and safe. Do not add wrappers solely to avoid `_ =`.

### Production Only
- Choose captures based on the required lifetime. Use weak captures when stored callbacks must not retain their owner. Finite tasks may retain their owner until completion. Long-lived tasks need an explicit cancellation owner and stopping point; weak capture alone does not establish either.
- Never resume a continuation, yield to an `AsyncStream`, or cancel a task while holding a lock that a cancellation or `onTermination` handler also takes. The runtime runs those handlers under the cancelled task's lock, which resuming that task also needs, so the two deadlock.
- Keep a needed comment very succinct. It may cite a stable external URL, but never a constant's value, which drifts: name the constant instead.
- No one-call-site helper unless it earns the hop via early-exit/`guard` flow, recursion, or a clear named phase. Inline linear sequences.
- Reserve conformance extensions for constrained methods, retroactive external conformance, or `where Self == X`. Splitting a type across files with a plain `extension Foo { … }` is justified only to keep a file under that 1000-line limit (as with `PlayManager`) or to avoid awkward dependency graphs (such as `Database/` depending on `Views/`).
- Avoid `inout` or passing reference types only to be mutated and read back by the caller; return values instead.
