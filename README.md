# PodHaven - Your Personal Podcast Hub

[![Swift Version](https://img.shields.io/badge/Swift-6.4-orange.svg)](https://swift.org)
[![Xcode Version](https://img.shields.io/badge/Xcode-27-blue.svg)](https://developer.apple.com/xcode/)
[![Platform](https://img.shields.io/badge/iOS-27-lightblue.svg)](https://developer.apple.com/ios/)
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
`bin/check --full` for the final clean revision. It requires the full app,
macro, tooling, and skill suites to pass without skipped tests or Swift
warnings. Documentation, comments, and formatting-only changes
use relevant focused checks. GitHub does not run test CI. Follow the
[validation policy](docs/development-workflow.md#checks-and-project-extensions)
and [test workflow](docs/writing-tests.md#test-driven-development).

<details>
<summary>Click to expand Build & Test Commands</summary>

### Build for Testing
```sh
env -u SDKROOT xcodebuild build-for-testing -hideShellScriptEnvironment -project PodHaven.xcodeproj -scheme PodHaven -destination 'platform=macOS,name=My Mac' -skipMacroValidation
```

### Run All Tests
Run the complete local validation from the repository root:
```sh
bin/check --full
```

Its output names the folders under `.build/xcode/` that hold the logs and Xcode
result bundles. A commit's app tests run on the
[second Mac](docs/swift-validation.md#second-mac) when one is configured
and has a free lane.

### Run a Specific Test Suite
Swift Testing filters must stay at suite level; method-level filters can report success while
running zero tests.
```sh
bin/with-my-mac-lock env -u SDKROOT xcodebuild test -hideShellScriptEnvironment -project PodHaven.xcodeproj -scheme PodHaven -destination 'platform=macOS,name=My Mac' -skipMacroValidation -only-testing:PodHavenTests/SomeSuite -resultBundlePath .cache/FocusedTests.xcresult > .cache/focused-tests.log 2>&1
bin/check-swift-results .cache/FocusedTests.xcresult --build-log .cache/focused-tests.log
```
Use a new result-bundle path for each run. `bin/with-my-mac-lock` waits for any
other My Mac test run on this Mac to finish first, and for a free
[validation slot and build slot](docs/swift-validation.md#validation-slots-and-the-my-mac-test-lock).

On an iPhone Simulator, use [`bin/test-ios`](docs/ios-app/README.md#focused-runs) instead. It makes
its own Simulator, checks the results itself, and uses the second Mac when a lane there is free:
```sh
bin/test-ios -only-testing:PodHavenTests/SomeSuite
```
</details>

## Releases

```sh
bin/version             # Print the app version; bin/version 1.0.1 sets it.
bin/shipit              # Release the next TestFlight build to the Everyone group.
bin/appstore            # Release the next App Store version.
bin/appstore --status   # Show App Store and TestFlight status, changing nothing.
```

Releases run from a clean, pushed `main`, pass `bin/check --full` first, and
draft their notes with `llm` unless `--notes` gives them. If one stops, run the
same command again; it reuses a completed upload. Each command's `--help` gives
its options and requirements, such as the App Store Connect API key in
`ASC_KEY_PATH`, `ASC_KEY_ID`, and `ASC_ISSUER_ID`. See
[Versioning and releases](docs/releases.md) for PodHaven's version convention.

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
| [Sentry](https://github.com/getsentry/sentry-cocoa) | Error reporting and crash analytics, through Project Starter's [AppTelemetry](Packages/AppTelemetry/README.md) |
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
