# PodHaven - Your Personal Podcast Hub

[![Swift Version](https://img.shields.io/badge/Swift-6.4-orange.svg)](https://swift.org)
[![Xcode Version](https://img.shields.io/badge/Xcode-27-blue.svg)](https://developer.apple.com/xcode/)
[![Platform](https://img.shields.io/badge/iOS-26-lightblue.svg)](https://developer.apple.com/ios/)
[![License](https://img.shields.io/badge/License-Source%20Available-lightgrey.svg)](LICENSE)

PodHaven is a modern podcast application for iOS, built with Swift and SwiftUI. It provides a clean and intuitive interface for discovering, subscribing to, and listening to your favorite podcasts.

Website: [artisanalsoftware.com/podhaven](https://artisanalsoftware.com/podhaven)

## Features

- **Discover & Search**: Find new podcasts powered by the [iTunes Search API](https://developer.apple.com/library/archive/documentation/AudioVideo/Conceptual/iTuneSearchAPI/).
- **Trending Podcasts**: Browse top podcasts across 18 genre categories using Apple's rankings.
- **Subscribe & Manage**: Easily subscribe to your favorite podcasts and manage your library.
- **Tags**: Organize podcasts and episodes with custom tags.
- **Episode Playback**: A modern audio player with background playback, lock screen controls, and playback position tracking.
- **Playback Queue**: Manage a queue of upcoming episodes.
- **Download for Offline**: Save episodes to your device to listen without an internet connection.
- **OPML Import/Export**: Import your existing podcast subscriptions from another app, or export your library from PodHaven.
- **Share Extension**: Add new podcasts directly from Safari or other apps using the share sheet.
- **Widgets**: Home screen widgets for quick access to your podcasts.
- **New Episode Notifications**: Get notified when subscribed podcasts publish new episodes, with per-podcast control and rich artwork attachments.
- **Background Refresh**: Automatic feed updates in the background.

## Getting Started

### Prerequisites

- macOS 27 or later with Xcode 27 or later
- Swift 6.4 or later

### Installation

1.  **Clone the repository:**
    ```sh
    git clone https://github.com/jubishop/podhaven.git
    ```
2.  **Navigate to the project directory:**
    ```sh
    cd podhaven
    ```
3.  **Set up repository tooling:**
    ```sh
    bin/setup
    bin/check --full
    ```
4.  **Open the project in Xcode:**
    ```sh
    open PodHaven.xcodeproj
    ```
5.  **Build the project:**
    Press `Cmd+R` in Xcode to build and run the app in the simulator.

## Build & Test Commands

For more advanced users, here are the commands to build and test from the command line.

Use `bin/check --documents-only` for Markdown edits and `bin/check` for fast
static checks. Use focused Swift and tooling checks during development.
Before pushing, merging, or releasing functionally material changes, run
`bin/test-all --ensure --revision <sha>` for the final clean revision. It
requires the full app, macro, tooling, and skill suites to pass without skipped
tests or Swift warnings. Documentation, comments, and formatting-only changes
use relevant focused checks. GitHub does not run test CI. Follow the
[validation policy](docs/foundation/engineering-policy.md#checks)
and [test workflow](docs/foundation/engineering-policy.md#test-driven-development).

<details>
<summary>Click to expand Build & Test Commands</summary>

### Build for Testing
```sh
env -u SDKROOT xcodebuild build-for-testing -hideShellScriptEnvironment -project PodHaven.xcodeproj -scheme PodHaven -destination 'platform=macOS,name=My Mac' -skipMacroValidation LM_FORCE_LINK_GENERATION=YES
```

### Run All Tests
Run the complete local validation from the repository root:
```sh
bin/test-all
```

Logs, the Xcode result bundle, and the tested checkout are recorded under
`.cache/test-all/`. A clean checkout's run goes to the
[second Mac](docs/development-workflow.md#second-mac) when one is configured
and its lane is free.

### Run a Specific Test Suite
Swift Testing filters must stay at suite level; method-level filters can report success while
running zero tests.
```sh
bin/with-my-mac-lock env -u SDKROOT xcodebuild test -hideShellScriptEnvironment -project PodHaven.xcodeproj -scheme PodHaven -destination 'platform=macOS,name=My Mac' -skipMacroValidation -only-testing:PodHavenTests/SomeSuite -resultBundlePath .cache/FocusedTests.xcresult LM_FORCE_LINK_GENERATION=YES > .cache/focused-tests.log 2>&1
bin/check-swift-results .cache/FocusedTests.xcresult --build-log .cache/focused-tests.log
```
Use a new result-bundle path for each run. `bin/with-my-mac-lock` waits for any
other My Mac test run on this Mac to finish first, and for a free
[validation slot](docs/development-workflow.md#validation-slots).
</details>

## App Version and TestFlight

Print the current app version:

```sh
bin/version
```

Set the next app version across all targets and build configurations:

```sh
bin/version 1.0.1
```

This changes the app version (`MARKETING_VERSION`). The command rejects invalid
or older versions. Use `bin/version --help` for usage.

Commit and push your changes, then test, archive, upload, and distribute a build
to the external Everyone group:

```sh
bin/shipit
```

Before any version change or build, the command writes TestFlight "What to Test"
notes with `llm`: one or two plain sentences about the app changes since the
newest build testers already have. In a terminal it shows the notes and lets
you use them, edit them in your editor, or stop. If that newest build is the one this run would distribute,
the command publishes its missing Git tag or GitHub release, if any, and stops. Supply your own notes instead with:

```sh
bin/shipit --notes "Improved playback reliability."
```

The command checks the existing external Everyone group before building. After
upload, it checks processing every 30 seconds for up to two hours, or for
`PODHAVEN_TESTFLIGHT_TIMEOUT_SECONDS`, adds the notes, submits for beta review
when needed, and verifies the group assignment. Testers are notified when Apple
makes the build available. Apple beta review can remain pending after the
command finishes. Notes must be nonblank and at most 4000 bytes.

If processing times out or distribution fails after upload, rerun the same command
from the same clean commit. It reuses the uploaded build. A single local upload
receipt in Git's metadata directory supports retries; each new upload replaces it.

`bin/shipit` increments the build number automatically. If Apple closes a version
for external beta review, use `bin/version` to set a higher app version, commit it,
and upload a new build. Each upload publishes its Git tag and GitHub release
before distribution, with the notes as the tag message; after upload, a failure
prints the exact command that retries without another upload. Each build's
archive and logs stay in `build/release/<tag>/`, which keeps the newest three.

Other options:

| Option | Behavior |
| --- | --- |
| `-h`, `--help` | Show usage without building or uploading. |
| `--distribute-only` | Distribute the newest uploaded TestFlight build with its tag's notes, without building. `--reuse` is an alias. |
| `--add-tester EMAIL`, `--remove-tester EMAIL`, `--testers` | Add, remove, or list the testers in Everyone, without a release. |
| `-f`, `--force` | Allow a branch other than `main`. A clean working tree is still required. |
| `--api-key PATH --api-key-id ID --api-issuer-id ID` | The App Store Connect API key. Supply all three options together. |

Every App Store Connect request uses an API key, from those options or from
`ASC_KEY_PATH`, `ASC_KEY_ID`, and `ASC_ISSUER_ID`; there is no Apple ID login.
Keep private keys outside the repository. An App Manager or Admin role is needed
for external distribution. Only one release command runs at a time in a clone.
Fastlane is required; see the
[pinned version](docs/releases.md#release-tooling).

`bin/shipit` and `bin/deploy.sh` are aliases and accept the same options.

## App Store Releases

Release the next minor version with generated "What's New" notes:

```sh
bin/appstore
```

The command requires clean `main`. It increments the minor version (`2.1.2`
becomes `2.2`), commits and pushes the version change, tests, archives, uploads,
waits for that exact build to finish processing, and submits for App Review.
Apple releases it automatically after approval.

Override the release number or public "What's New" notes when needed:

```sh
bin/appstore --notes "Improved playback reliability."
bin/appstore --release 3 --notes "A new major release."
```

`--release` must be strictly greater than the current version and have zero or
one dot. Without `--notes`, the command writes a few plain-language bullets with
`llm` about the app changes since the live App Store build, before changing
anything. In a terminal you can use, edit, or decline them. Public notes must
contain 1 to 4000 characters and are used for every existing listing language.

First, the command checks for app commits that the newest build in testing for
Everyone lacks. It shows when that build went out, when the newer commits
landed, and what they change, then asks whether to release anyway. Without a
terminal, it stops instead; run `bin/shipit` first to give testers those
changes.

Show the live version, pending versions and reviews, uploaded builds for the
current local app version, and the TestFlight build testers in Everyone have,
with any newer build's beta review state, without releasing:

```sh
bin/appstore --status
```

To submit an exact existing build, use `--release VERSION --build NUMBER`.
This skips the version change and upload. The build must match that version.

The description, screenshots, and other listing metadata carry over. Only the
build, release setting, and "What's New" text are updated. The command verifies
Apple's saved build, notes, release setting, and submission state before
reporting success. It does not wait for Apple to complete App Review.

The build must be App Store eligible with export compliance already complete.
Apple can still require changes to listing or review information before accepting
a submission; the command reports those errors.

If a run stops, use `bin/appstore --status` to inspect the state, then retry the
same command. It retains the chosen version, notes, and exact build across
retries, including after a failed version push. See
[Versioning and releases](docs/releases.md) for the complete workflow and retry rules.

Fastlane is required. Authentication uses the same API key options and `ASC_*`
environment variables described above, and processing has the same two-hour
wait. Use `bin/appstore --help` for all options.

## Project Architecture

PodHaven is built using modern Swift practices and a clean, modular architecture.

- **UI Layer:** Built entirely with **SwiftUI** for a declarative and responsive user interface.
- **State Management:** Uses Swift's **Observation** framework (`@Observable`) with **Factory** for dependency injection.
- **Database:** Uses **GRDB.swift** for fast and safe access to the local SQLite database, preferring the QueryInterface API over raw SQL.
- **Networking:** Leverages **URLSession** with the **iTunes Search API** for podcast discovery, and **XMLCoder** for parsing RSS feeds.
- **Image Handling:** **Nuke** for efficient image loading and caching.
- **Concurrency:** Built from the ground up with Swift's modern structured concurrency (`async/await`).
- **Macros:** Custom Swift macros for `ReadableError` conformance and state management.
- **Error Handling:** Structured approach using `ReadableError` protocol and `ErrorKit`, with **Sentry** integration for production error reporting.
- **Logging:** Centralized logging via Apple's `OSLog` with structured file logging and Sentry forwarding.

### Targets

| Target | Description |
|--------|-------------|
| **PodHaven** | Main iOS app |
| **PodhavenShare** | Share extension for adding podcasts from other apps |
| **PodHavenWidget** | Home screen widget extension |
| **PodHavenMacros** | Swift macro compilation target |
| **PodHavenTests** | Parallelized test suite |

### Dependencies

| Package | Purpose |
|---------|---------|
| [GRDB.swift](https://github.com/groue/GRDB.swift) | SQLite database management |
| [XMLCoder](https://github.com/CoreOffice/XMLCoder) | RSS feed parsing |
| [Nuke](https://github.com/kean/Nuke) | Image loading and caching |
| [Factory](https://github.com/hmlongco/Factory) | Dependency injection |
| [Tagged](https://github.com/pointfreeco/swift-tagged) | Type-safe identifiers |
| [Sentry](https://github.com/getsentry/sentry-cocoa) | Error reporting and crash analytics |
| [IdentifiedCollections](https://github.com/pointfreeco/swift-identified-collections) | Collection utilities |
| [OrderedCollections](https://github.com/apple/swift-collections) | Ordered sets and dictionaries |
| [Semaphore](https://github.com/groue/Semaphore) | Concurrency utilities |
| [swift-concurrency-extras](https://github.com/pointfreeco/swift-concurrency-extras) | Sendable wrappers for system types |
| [swift-log](https://github.com/apple/swift-log) | Structured logging |
| [swift-navigation](https://github.com/pointfreeco/swift-navigation) | Navigation utilities |
| [swift-algorithms](https://github.com/apple/swift-algorithms) | Algorithm utilities |
| [swift-syntax](https://github.com/swiftlang/swift-syntax) | Implementations of the app's Swift macros |

### Testing

Tests use the **Swift Testing** framework with the `@Suite` / `#expect` DSL. The test plan runs all suites in parallel. An in-memory GRDB database (`AppDB.inMemory()`) powers repository tests, and Factory overrides with `.context(.test)` provide test fakes.

## Contributing

Contributions are welcome! If you have a feature request, bug report, or want to contribute to the code, please feel free to open an issue or submit a pull request.

## License

This project is licensed under a **Source Available License**. You are free to view, study, and contribute to the code, but commercial use, redistribution, and derivative works (outside of contributions) are not permitted. See the [LICENSE](LICENSE) file for full details.

Copyright (c) 2026 Justin Bishop. All rights reserved.
