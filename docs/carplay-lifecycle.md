---
status: current
---

# CarPlay scene lifecycle

CarPlay uses its own `CPTemplateApplicationScene`. Its `CarPlaySceneDelegate`
conforms to `CPTemplateApplicationSceneDelegate`.
The phone continues to use the SwiftUI `WindowGroup`. Automatic scene-manifest
generation overwrites the source manifest with an empty configuration map,
so it is disabled in all three build configurations. The source manifest
preserves the generated `UIApplicationSupportsMultipleScenes = true` value
and adds the CarPlay role. SwiftUI still provides the phone scene at runtime;
no phone scene delegate is replaced.

`PhoneSceneView` reads `scenePhase` inside the phone view. Reading it at the
`App` level would aggregate all scenes and could treat an active CarPlay scene
as phone foreground activity. See [SwiftUI ScenePhase](https://developer.apple.com/documentation/swiftui/scenephase).

## Startup and ownership

`AppLauncher.bootstrap(didFinishLaunchingAt:)` initializes the existing
database and registers the shared remote-command pipeline before scene
connection. CarPlay installs its native tab root directly in the connect
callback. It then calls `prepareForBrowsing()`, which starts the existing
once-only `StateManager` observers for queue, tags, and Smart Lists.

Browsing does not call `prepareForPlayback()` or `prepareForForeground()`.
It does not restore a saved media asset, activate audio, resume playback,
change the phone scene phase, request notification permission, or start
recommendation or transcription work. Playback and foreground startup keep
their existing application-owned `AsyncOnce` tasks. Concurrent callers share
those tasks; cancellation of a caller does not cancel application startup.

Each system-created scene delegate retains its own container-built
`CarPlayCoordinator`. A connection retains the interface controller and its
root. Duplicate connect notifications for the same active controller do
nothing. Disconnect clears row handlers and releases the connection. A new
connection has a new identity even when it reuses the controller. Root
completions check both connection and root identity before changing presentation.
Retry callbacks check connection identity; replacing the root clears its old
handlers. An old disconnect cannot release a newer controller.

The active connection owns Up Next observations, row artwork, selection
callbacks, session restrictions, and the shared Now Playing observer.
Disconnect cancels and invalidates this presentation work. Shared data
observers and accepted player loads outlive a CarPlay disconnect. See
[CarPlay browsing and playback](carplay-playback.md) for selection ownership
and bounded list navigation. Podcasts observes the saved library; Episodes
observes saved Smart Lists and their live definitions, episode results, and unread counts.

If root installation fails, the coordinator logs the failure and attempts a
three-tab error root with native Retry rows. Retry starts a new root attempt.
If the error root is also rejected, it logs that failure without looping;
reconnection starts a fresh attempt. No error path depends on a phone alert.

## Sentry app-hang reporting

By default, Sentry's app-hang detector measures delays between rendered frames
while the application is in the foreground. A foreground CarPlay scene keeps the
application active while the phone is locked or shows another app, so the phone
renders no PodHaven frames. The detector then reports an idle main thread as a
"Fully Blocked" hang with an inflated duration. If the phone never renders
PodHaven again before the process ends, the next launch reports it as fatal.
Issue #738 traced false `PODHAVEN-6R` and `PODHAVEN-36` events to this state.
Since #1331, the detector
[times the main run loop's work](sentry-recovered-hang-diagnostics.md#how-the-tracker-measures-a-hang)
instead, under which an idle main thread shouldn't count. The gate stays, since
no one has checked that with only CarPlay in the foreground.

`AppHangReportingGate` therefore follows the phone scene phase that
`PhoneSceneView` reports, not the application state. Sentry starts with hang
reporting paused. Reporting resumes when the phone scene reports `.active` and
pauses again for any other phase. Changing the
[problem reports switch](problem-reports-switch.md) restarts
Sentry, so the gate then pauses it again unless the phone scene is active. The
gate never reads the `.active` default
of `SharedState.scenePhase`, so a CarPlay launch whose phone scene never
reports a phase stays paused. Without CarPlay, a phone scene that is not
active also makes the application inactive, and Sentry already ignores hangs
in that state.

Pausing only ignores newly detected hangs. A hang detected while the phone
scene was active is still reported once the main thread is free while the
application is active, or as fatal on the next launch if the process ends first.
Builds from before #1331 instead report it when the phone renders PodHaven
again, so with CarPlay in the foreground, its duration includes that wait.

Trade-off: while only CarPlay is in the foreground, Sentry's detector reports
no hangs, including real main-thread stalls. MetricKit hang diagnostics remain
the evidence for that state. Sentry's `enableMetricKit` forwards them as
events, and `MetricKitMonitor` logs each one, unless
[problem reports were off](problem-reports-switch.md). A
PodHaven-owned responsiveness probe for CarPlay-only use would be separate work.

## Protected storage audit

Ordinary locked use means the user has unlocked the device at least once
since restart. Apple's default file protection permits access after that
first unlock, including after the device locks again. This does not grant
access before the first unlock. See [Encrypting your app's files](https://developer.apple.com/documentation/uikit/encrypting-your-app-s-files)
and [completeUntilFirstUserAuthentication](https://developer.apple.com/documentation/foundation/fileprotectiontype/completeuntilfirstuserauthentication).

The source audit covers the storage actually used by startup and playback:

| Storage | Creation and access | Protection behavior |
| --- | --- | --- |
| `AppInfo.documentsDirectory/db.sqlite` | `AppDB._onDisk` opens a GRDB `DatabasePool` during bootstrap, before any scene callback. | Neither AppDB nor its GRDB configuration overrides file protection. Opening, and migration through `Schema.lastSettingsMigration`, are synchronous; later migrations run on the database writer. An inaccessible database is fatal, except [before the first unlock](#before-the-first-unlock). |
| `db.sqlite-wal` and `db.sqlite-shm` | SQLite creates and manages the sidecars for the same database. | No app protection override. Verify both sidecars on hardware with the database, including a cold reopen. |
| `AppInfo.applicationSupportDirectory/episodes` | `CacheManager` creates the directory; `CacheFileStore` moves URLSession downloads into it. Playback reads through the existing cache path. | No protection override or broad directory rewrite. A move can preserve the downloaded file's attributes, so inspect an actual downloaded file on hardware. |
| `AppInfo.applicationSupportDirectory/report-choice.json` | `ProblemReports` reads it as Sentry starts and writes it when someone changes the switch. | No protection override. A launch that can't read it, as before the first unlock, sends no problem reports. |
| Standard defaults | `UserDefaults.standard` stores the current episode ID and user settings. | No keychain or custom protected-file layer is involved. |
| App-group defaults and widget snapshots | Existing app-group `UserDefaults` and `FileManaging` writes. | No protection override; CarPlay does not add another settings store or start the widget writer merely to browse. |

The entitlement file has no default-data-protection override. This change
does not lower protection or rewrite existing files. The audit found no
demonstrated need for such a change.

Simulator and My Mac evidence cannot establish the protection class or locked
access of an installed iPhone's existing files. Issue #631 documents optional real-device
checks. If separately performed, record the actual database, both sidecars, a downloaded audio
file, and required settings access on a cold launch after first unlock and
relock. Record before-first-unlock restrictions separately. If an existing
file is found to have stronger protection that blocks ordinary locked use,
address that specific path before claiming device acceptance.

### Before the first unlock

iOS mostly avoids launching an app between a restart and the first unlock, but
an Apple engineer has
[seen exceptions](https://developer.apple.com/forums/thread/760711) and advises
an app that can't work then to check a file as early as possible and either wait
or quit. Nothing found rules out a Siri request launching PodHaven then.

`AppLauncher.bootstrap` therefore starts by opening the database file when
protected data is unavailable. If iOS denies that, the app quits normally,
before logging, settings, or Sentry can replace files it can't read. That covers
every kind of launch, and the next one starts fresh. It quits rather than waits
because settings also read as empty then, and a waiting launch would keep them.
Only the phone's own system log records it, so Sentry never shows these
launches.

A missing or damaged database, or one denied while the phone is unlocked, still
goes on to open it, and a failure there is fatal and reported. A database with
stronger protection than expected would look the same as one before the first
unlock, so every launch on a locked phone would quit unreported.

## Graphical and behavioral verification

`CarPlaySceneTests` checks the built scene manifest and uses a fake at the
`CPInterfaceController` boundary. Production coordinator logic constructs
real `CPTabBarTemplate`, `CPListTemplate`, and `CPListItem` objects in tests.
Coverage includes cold connection, pending and failed restoration,
simultaneous readiness, paused and playing episodes, duplicate connections,
disconnect before completion, reuse of the same controller, release of the
controller, and failure/retry cleanup.

The user accepts automated behavioral tests and applicable signed
Simulator/configuration checks for implementation delivery.
Native template layout, visual interaction, locked access, vehicle audio,
spoken Siri, and hardware accessibility/input remain unverified unless
separately checked. These optional checks do not block merge or issue closure;
issue #631 records integrated automated coverage and validation limits.

On 2026-10-14, the iOS 27.0 Simulator with Xcode 27 did not show a usable CarPlay
display, and private CoreSimulator CarPlay setup did not change that. The user
accepted the CarPlay-display Simulator check for the app-hang gate as unverifiable
on that runtime and merged with the limitation recorded (GH #738, PR #745). Unit
tests cover the gate's pause and resume transitions, and the hang smoke probe covers
the phone-foreground resume path. The CarPlay-only no-report behavior has no Simulator
evidence.
