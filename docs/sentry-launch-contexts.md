---
status: current
---

# Launch contexts in Sentry triage

How to read the two contexts that say what an earlier launch was doing when it
ended: `launch_timeline`, on an `MXCrashDiagnostic` event, and
`background_executions`, on an assertion timeout's exit summary. How PodHaven
records and sends them is in
[termination diagnostics](sentry-termination-diagnostics.md#launch-timeline).
The issue digest leaves out their nested values:

```sh
jq '.contexts | .launch_timeline, .background_executions | values' <dir>/issue/event_<event-id>.json
```

Each launch keeps its record in a file. In both contexts, `retainedLaunches`
counts the earlier launches whose files could be read, and `unreadableLaunches`
those whose files couldn't.

## Launch timeline

- `attribution`: `pid_match`, `not_retained`, `missing_pid` when MetricKit's
  report named no process to look for, or `unavailable` when the files can't be
  listed. `not_retained` means no retained earlier launch has the
  diagnostic's `pid`. That launch may have run a build without launch timelines,
  been killed before `loggingStarted`, failed to create its file, or been
  pruned.
- For a match, the launch's `prewarmed` flag, `sessionID`, `appVersion`,
  `appBuild`, `gitCommitHash`, and `lastMilestone`.
- For a match, `millisecondsAfterOrigin` maps each reached milestone to its
  milliseconds after `origin`. The origin is the process start, or the first
  milestone when the start time was unavailable, and `originTimestamp` gives
  its time.

The milestones follow the launch path:

| Milestone | Recorded |
| --- | --- |
| `didFinishLaunching` | On entering `application(_:didFinishLaunchingWithOptions:)` |
| `loggingStarted` | After swift-log is bootstrapped, before the first record opens the log files |
| `logsOpened`, `logsFlushed` | After that first record, then after the explicit pre-Sentry flush |
| `sentryStarted` | After `SentrySDK.start` returns |
| `databaseOpened` | After `initializeAppDB` opens the database, which migrates it through `Schema.lastSettingsMigration` and starts any later pending migrations |
| `databaseMigrated` | When those later migrations finish on the database writer, before any write they hold runs |
| `backgroundTasksRegistered` | After every background task is registered |
| `audioConfigured` | After the synchronous audio session setup, or after scheduling its asynchronous retry when that setup fails |
| `bootstrapReturned` | At the end of `AppLauncher.bootstrap` |
| `firstScenePhase`, `firstScenePhaseHandled` | Around `PhoneSceneView`'s handling of its first scene phase |
| `siriCatalogPublicationStarted`, `siriCatalogPublicationFinished` | From the launch Siri catalog check on the database writer until it keeps the catalog or the republication it hands off the writer installs or fails |

Read a matched timeline against the termination reason's allowance:

- A late `didFinishLaunching` means time before PodHaven's launch code ran,
  such as pre-main loading and UIKit's launch work.
- When `prewarmed` is true, iOS started the process ahead of its launch and
  paused it before `UIApplicationMain`. A late `didFinishLaunching` then
  includes that pause, which the allowance doesn't count, so read the gaps
  after it.
- A late `loggingStarted` after a prompt `didFinishLaunching` points at the
  start of `bootstrap`: environment detection, swift-log's bootstrap, or
  creating this launch's timeline file.
- A late gap between later milestones names the slow bootstrap step.
- A prompt `bootstrapReturned` with a late or missing `firstScenePhase` points
  at UIKit and SwiftUI scene setup.
- The Siri publication milestones show whether that publication overlapped the
  slow window.

## Background executions

An assertion timeout is iOS killing a process that still held a
background-execution assertion after its time ran out. The context names the
launches in the summary's period that could be the one killed:

- `coverage`: `complete` when a retained launch started by the period's start,
  so every launch in the period was retained; `partial` when the oldest one,
  `oldestRetainedLaunch`, started later; `none` without earlier launches; and
  `unavailable` when the files can't be listed.
- `launchesInPeriod`: the launches whose recorded times overlap the period.
- `launchesWithExecutions`: those of them that exited holding an execution, saw
  one expire, or dropped an event.
- `launches`: the newest `LaunchTimeline.reportedLaunchLimit` of those, each
  with its `sessionID`, `appBuild`, `gitCommitHash`, `processStart`,
  `lastActivity` (the latest time it recorded), and `executions`. Any
  `droppedExecutions` counts the events it had no slot left to record.

Each execution has a `name`, a `kind`, how many were `heldAtExit`, its
`expirations`, and its `lastBegan`, `lastExpired`, and `lastEnded` times. The
kind is `uiApplication` for a `BackgroundTask`, or `bgTaskScheduler` for a
`BackgroundTaskScheduler` run, which is named by its identifier's last
component.

Read a reported launch whose `lastActivity` falls near the kill:

- A `bgTaskScheduler` execution held after an expiration: that run's work
  outlived the time left after its cooperative cancellation.
- A `uiApplication` execution held with no expiration: its handler never ran.
  If it began within seconds after another execution's `lastExpired`, or within
  seconds of the kill, it began too late for iOS to call its handler, as in
  [#1410](https://github.com/jubishop/podhaven/issues/1410).
  `BackgroundTask.start` now
  [begins none then](sentry-termination-diagnostics.md#background-executions),
  so only an earlier build should show this. Otherwise it points at a blocked
  main thread: look for an App Hang event with the launch's `sessionID`.
- A `uiApplication` execution held after an expiration: the handler stalled
  before ending the task, or, when `lastExpired` precedes `lastBegan`, iOS
  called it before `beginBackgroundTask` returned, which `BackgroundTask.start`
  logs as a warning.
- No execution held in the period: an assertion PodHaven doesn't record. In a
  build whose `AppDB.makeConfiguration` turns off GRDB's
  `automaticMemoryManagement`, no known code begins one: `databaseMaintenance`
  releases the pool's memory on backgrounding inside its `BackgroundTask`, so
  look for a framework or dependency that began one. Earlier builds, which the
  launch's `gitCommitHash` identifies, kept GRDB's own release, whose
  `DatabasePool` task has no expiration handler and ends from the writer. A
  `databaseMaintenance` expiration in such a launch, which queues on the same
  writer at the same moment, points at that task behind a busy writer.
