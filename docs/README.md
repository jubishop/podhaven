# Design Docs

Architecture, initiatives, and research. Use [`memory/`](../memory/README.md) for captured notes and GitHub issues for TODOs.

Every doc starts with:

```yaml
---
status: draft | current | superseded | archived
---
```

Status describes document authority, not implementation progress. Use `draft` or `current` for active docs and `superseded` or `archived` under `docs/archive/`. Use GitHub issues for tracked work, scope, and acceptance criteria. Put multi-PR build plans in `docs/initiatives/` and decision surveys in `docs/research/`. Update the lists below when adding/removing docs.

Keep each page focused on one topic or reader task. Review long pages before
extending them, and move independent topics into linked pages when useful.
Preserve decision reasons and evidence. Follow the
[Markdown guidance](foundation/engineering-policy.md#markdown-pages).

## Development

- [Project Starter foundation](foundation/README.md): shared engineering and knowledge search policy.
- [Development workflow](development-workflow.md): setup, toolchain versions, package dependencies, and which checks a change needs
- [Worktrees and Xcode caches](xcode-caches.md): per-checkout build output and packages, automatic cleanup, and the compilation cache
- [Writing tests](writing-tests.md): regression tests, test cost and coverage, and hosted view tests on My Mac
- [Swift validation](swift-validation.md): full and focused Swift runs, PodHaven's own phases, warnings, validation slots, and the second Mac
- [Simulator checks](simulator-checks.md): checking the running app in the iOS Simulator with a throwaway UI test driver
- [Tooling tests and the push gate](tooling-tests.md): what the tooling suites cover, their guards, and when a push runs them
- [The ios-app bundle](ios-app/README.md): Project Starter's shared iOS checks, releases, Sentry start-up, and their settings
- [Versioning and releases](releases.md): the version convention, PodHaven's release settings, and nonfunctional changes
- [Sentry triage](sentry-triage.md): what the Sentry issue and feedback skills need to know about PodHaven
- [Hang events in Sentry triage](sentry-hang-events.md): what PodHaven records around a hang, and how to read its operation history, first activation, and layout loops
- [MetricKit events in Sentry triage](sentry-metrickit-events.md): which build, time, and launch a MetricKit event describes
- [Launch contexts in Sentry triage](sentry-launch-contexts.md): how to read the launch timeline on a crash event and the background executions on an assertion timeout's exit summary
- [Problem reports switch](problem-reports-switch.md): what PodHaven leaves out of Sentry when someone turns its reports off, and why it doesn't ask first
- [Sentry tooling](sentry-tooling.md): the structured log helpers, controlled probes, and the intake token
- [Universal Links](universal-links.md): associated domains, website fallback, private feed links, and coordinated app rollout
- [Files app access](files-app-access.md): why `Documents` stays visible in the Files app on every build, and the live database risk
- [CarPlay scene lifecycle](carplay-lifecycle.md): startup ownership, connection cleanup, Sentry app-hang gating, protected storage audit, and validation boundaries
- [CarPlay browsing and playback](carplay-playback.md): live Up Next rows, bounded paging, shared selection ownership, and Now Playing controls
- [CarPlay MVP automated acceptance](carplay-validation.md): integration evidence matrix, signed builds, reproducible checks, and native/device limits
- [Siri media playback](siri-media-playback.md): SiriKit and App Intents routes, extension catalog, playback ownership, assistant cells, and request records
- [Silence diagnostics](silence-diagnostics.md): local telemetry fields, notice bounds, and the real-world assessment that found pacing unsupported
- [Foreground termination diagnostics](sentry-termination-diagnostics.md): prior-session log retention, MetricKit exit summaries and crash events, how launches record their timelines, attribution, and validation limits
- [Recovered-hang diagnostic delivery](sentry-recovered-hang-diagnostics.md): bounded attachments, the App Hang tracking deprecation, and the controlled probe
- [OPML import diagnostics](opml-import-diagnostics.md): parse-failure event fields, the attached import file, and the capture limit

## Initiatives

- [ML Recommendations](initiatives/ml-recommendations.md): on-device ML recommendations with `NLContextualEmbedding`
- [Episode Transcription](initiatives/manual-transcripts.md): current user-directed transcription, publisher imports, durable queues, timed segments, and transcript UI
- [Smart Lists](initiatives/smart-lists.md): editable nested episode-list filters with persisted ordering
- [Search Recommendations](initiatives/search-recommendations.md): rank unsubscribed-podcast episodes in search/trending with existing similarity scoring
- [Freshness Cadence Cache](initiatives/freshness-cadence-cache.md): cache auto-inferred `FreshnessCadence` in a column so scoring stops re-deriving it from episode pubDates
- [Auto-Skip Silence](initiatives/auto-skip-silence.md): agreed AVPlayer precise-seek plan, speed-scaled presets, setting overrides, and later sound-quality follow-up work

## Research

- [File logging cost and admission](research/logging-cost.md): measured caller blocking, bounded admission, crash evidence, and playback-timing limits.
- [Deferred transcription research](research/transcription-futures.md): autonomous work, speaker diarization, global search, summaries, and locale support

- [Siri requests through App Intents](research/siri-app-intents.md): why iOS 27's audio actions go beside the Intents extension, what the Simulator showed, and what TestFlight must log
- [UserDefaults Storage Audit](research/userdefaults-storage-audit.md): key-by-key standard/app-group inventory, measured size and cadence, wrapper policy, and deferred transcription-queue follow-up
- [Background inference on iOS 27](research/background-inference.md): whether background transcription and embeddings need the Background Inference entitlement, and how to read their speed summaries
- [Embedding Model Alternatives](research/embedding-model-alternatives.md): on-device replacements for `NLContextualEmbedding`, and the held-out test that chose BGE-small and the Focused default
- [SQLite Smart List Optimizer Maintenance](research/sqlite-smart-list-optimizer-maintenance.md): SQLite `PRAGMA optimize`, planner stats, and GRDB connection behavior behind Smart List performance maintenance
- [Swift Backtrace API for Telemetry](research/swift-backtrace-telemetry.md): SE-0419 `Backtrace` for logs
