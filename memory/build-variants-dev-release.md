---
name: "build-variants-dev-release"
description: "PodHaven's two app build variants, Development (.dev) and Release (production): their bundle IDs, isolated on-disk data directories, which scheme action builds each, and how runtime environment (separate axis) drives logging."
type: "reference"
---

# Build variants: Development / Release

The `PodHaven` Xcode scheme has two build configurations. Each produces a
distinct app with its own bundle ID and its own on-disk data directory, so the
variants never share a database. Their settings are in `Config/Dev.xcconfig` and
`Config/Release.xcconfig`.

| Config | Scheme action | Bundle ID | Data dir under `Documents/` |
|---|---|---|---|
| `Development` | Run, Test + Analyze | `com.artisanalsoftware.PodHaven.dev` | `PodHavenDev/` |
| `Release` | Profile + Archive | `com.artisanalsoftware.PodHaven` | `Documents/` (root) |

- **Development / `.dev`** — the everyday build @jubishop runs (the scheme's Run action), in the Simulator. Its SQLite DB is `Documents/PodHavenDev/db.sqlite`. It also hosts the `PodHavenTests` target, on a Simulator that each test run makes for itself.
- **Release / production** — what ships to TestFlight and the App Store, and what runs on @jubishop's iPhone. Uses root `Documents/db.sqlite` with no subdirectory (the code comment: "preserve existing data"). Bundle ID has no suffix.

**Decision — 2026-12-29:** The owner chose to drop a third variant, `Debug`,
which only hosted the tests, for parity with the other iOS apps
(jubishop/podhaven#1405). Those apps name their Dev variant's configuration
`Debug`; PodHaven's stays `Development`, under which Xcode also builds packages
for debugging.

`AppInfo.dataDirectoryName` keys off the bundle ID to pick the subdirectory; the production bundle ID returns `nil` → root `Documents`. The widget, share, and intents extensions follow the same suffixing (`<bundleID>.PodHavenWidget`, `.PodHavenShare`, `.PodHavenIntents`), with per-variant app groups `group.podhaven.shared[.dev]`.

## Runtime environment is a separate axis

`AppInfo.environment` (`EnvironmentType`) is *detected at runtime*, independent of the build config: a `.dev` build is `.simulator` in the Simulator or `.iPhoneDev` / `.macDev` on hardware; Release is `.testFlight` or `.appStore`; tests are `.testing`.

Environment — not the build config — drives logging (`AppLauncher.configureLogging`):
- `.testing` → skipped (tests bootstrap their own handlers when needed).
- `.simulator`, `.iPhoneDev`, `.macDev` → `OSLogHandler` + `FileLogHandler` only.
- Release (`.deployed` / `.testFlight` / `.appStore`) → `OSLogHandler` + `FileLogHandler` + Sentry + crash reporting. While someone has [problem reports off](../docs/problem-reports-switch.md), Sentry gets only their feedback.

## Practical notes

- Simulator container for the dev build: `xcrun simctl get_app_container <UDID> com.artisanalsoftware.PodHaven.dev data` (`booted` picks any one of several booted Simulators) → DB at `<container>/Documents/PodHavenDev/db.sqlite`, logs at `<container>/Documents/PodHavenDev/log.ndjson` (share from Settings → Debug, or copy from that path).
- To load the real device DB into the Simulator: export it on the phone via Settings → Debug → "Share Database", which a TestFlight build shows and an App Store build hides (GRDB backup into a self-contained `.sqlite` file), then drop it into the dev build's `PodHavenDev/` directory as `db.sqlite`. The path differs (production uses root `Documents`, dev uses the subdir) but the file is interchangeable. Delete any stale `db.sqlite-wal` / `db.sqlite-shm` in the destination before launching — the app recreates them.

Related: [device-debug-builds-break-background-scheduling](device-debug-builds-break-background-scheduling.md)
