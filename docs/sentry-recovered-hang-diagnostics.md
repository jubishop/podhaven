---
status: current
---

# Recovered-hang diagnostic delivery

Sentry Cocoa 9.28.0 reports recovered AppHang events with an empty explicit
scope. That path bypasses the initial scope's recent-log attachments.
The event still needs the same bounded app and widget history as other errors.
See [foreground termination diagnostics](sentry-termination-diagnostics.md)
for record attribution, retention, file-status context, and payload limits.

## Temporary hint callback

Use `Options.beforeSendWithHint` to run the existing event filter and enrichment,
then add each missing recent-tail attachment to the outgoing hint. Keep the
initial-scope attachments for ordinary events. Since 9.29.2, the SDK sends no
scope attachments with native crashes and other fatal events from a previous
run, such as fatal App Hangs, so those events get the tails only from this
callback. Deduplicate automatic attachments by their stable filename. Preserve
feedback's full logs and photos. A missing file must not prevent the remaining
envelope from being sent.

Sentry introduced this callback in 9.28.0 as a transitional API and marked its
setter deprecated immediately. Both 9.28.0 and 9.29.0 retain that declaration.
The callback takes precedence over `beforeSend`, so installing both callbacks
does not preserve the old filter automatically.

On September 21, 2026, the user approved this specific deprecation exception
for [#644](https://github.com/jubishop/podhaven/issues/644). Compiler diagnostics
remain enabled. The validation gate accepts only the exact setter diagnostic
at the production callback configuration; all other build and runtime warnings
remain failures. This exception does not authorize private SDK APIs, runtime
workarounds, or broad warning suppression.

## Migration to beforeSend

The SDK's deprecation message says its next major version, v10, passes the
hint to `beforeSend` and removes this callback. Since November 30, 2026,
sentry-cocoa's `main` holds only v10, and 9.x releases, which keep the
deprecated setter, come from its `v9.x` branch. PodHaven tracks `v9.x` until a
final 10.x release ships, as the
[package policy](development-workflow.md#package-dependencies) describes, so
this migration comes with the v10 migration.
[#1249](https://github.com/jubishop/podhaven/issues/1249) checks monthly for
that release, and its pull request does
[#1006](https://github.com/jubishop/podhaven/issues/1006)'s work and closes it.
Check the actual API then: adopt v10's public, non-deprecated way for the
event callback to add attachments to SDK-captured events, most likely
`beforeSend` receiving the hint, and remove `beforeSendWithHint`.

Last checked December 9, 2026: neither the 9.37.0 release nor `main` at
[`c9e2b294`](https://github.com/getsentry/sentry-cocoa/blob/c9e2b29439b644eae49ac16fe3d3048fd954fa8a/Sources/Swift/Options.swift#L137-L150)
offers it. `beforeSend` still takes only the event, and the
`beforeSendWithHint` setter is still deprecated.

At migration, remove the function's `@diagnose` annotation, the matching validation
exception, its tests, and the exception's mentions in `AGENTS.md` and the
[development workflow](development-workflow.md). Retain
coverage of the final outgoing envelope, filtering and enrichment, duplicate
prevention, feedback photos/full logs, missing widget files, and the actual iOS
recovered-hang path. Keep the app and widget tail bounds at 128 KiB and 32 KiB.

## App Hang tracking deprecation

Sentry 9.29 deprecates its legacy hang detector in favor of MetricKit, with
`SentrySDK.pauseAppHangTracking()` and `resumeAppHangTracking()`, until v10
removes the detector. The
[phone-scene gate](carplay-lifecycle.md#sentry-app-hang-reporting) calls both.

On November 24, 2026, the user approved a second deprecation exception for
those two calls in `PodHaven/Logging/AppHangReportingGate.swift`, for
[#1065](https://github.com/jubishop/podhaven/issues/1065), on the same terms as
the hint callback's: `@diagnose` on each calling function only, and a
validation gate that accepts only those exact diagnostics at those calls. It
lasts until Sentry v10 removes legacy App Hang tracking. Moving to MetricKit hang
reports alone was rejected because it needs its own diagnostics review and
loses recovered-hang context, and staying on 9.28.0 was rejected because it
keeps a transport race that delays envelopes.

PodHaven already enables MetricKit. sentry-cocoa's v10-only `main` has already
removed the detector, so replacing it comes with the v10 migration in
[#1249](https://github.com/jubishop/podhaven/issues/1249), once a final 10.x
release ships. That migration must explicitly review diagnostic timing,
operation-history retention, and coverage, apart from the event callback's
migration, though both land in one pull request. At that migration, remove
both `@diagnose` annotations, their validation exceptions and tests, and the
exception's mentions in `AGENTS.md` and the
[development workflow](development-workflow.md).

## Operation history

Recent NDJSON files retain operation markers within the existing byte limits.
`DefaultsStorable` records the start, successful encoding, and completion of a
write, or an encoding failure. Optional-value removal has start/completion
markers. Detail phases record their start and completion even when they stay
below the performance-warning threshold. Existing navigation messages identify
tab and destination changes.

Each operation has a random ID, a fixed kind, process uptime, elapsed
milliseconds, and a main-thread flag. Detail markers include the episode count;
persistence markers include encoded byte counts. They do not include setting
keys, values, titles, or URLs. Record-level session, build, and timestamp fields
identify the process and revision. Compare uptime only within that session.

Markers retain their operation's caller location, so each detail call site and
persistence boundary has its own existing file-log rate limit. Busy work at one
site does not consume another site's allowance. Repeated work at the same site
can still be suppressed; rate-limit summaries identify that loss.

A `started` marker followed by `failed` is a terminal encoding failure; no
`completed` marker is expected. A start without either terminal marker in the
uploaded tail shows work still pending at the attachment snapshot, a terminal
marker outside the retained history, or a suppressed terminal marker. It does
not prove that operation caused the hang. Use encoded/completed/failed
transitions, thread flags, timestamps, the hang interval, and the captured stack
together.
Current-process context describes capture time and must not be relabeled as
hang-time context.

## First-activation timeline

A process that iOS launches in the background builds its phone UI only at its
first phone-scene activation. `PhoneSceneView` swaps in `ContentView` there,
while the once-per-process foreground startup runs. Hangs at that moment need
the process's own launch and activation timeline, which the recent-log tail
can lose after hours of background work.

Recovered App Hang events therefore carry a `process_activation` context. It
gives the launch application state and the prewarm flag. It also gives the
first `launched`, `activated`, `contentInserted`, and `contentAppeared`
milestones, each with wall-clock time, uptime, seconds before capture,
main-thread flag, available memory, and thermal pressure. Fatal App Hangs and
MetricKit hangs omit it because a later process sends them. Each milestone is
also logged once to the recent log. The foreground, playback, and background
feed-refresh startup steps record `startup.*` operation markers.

Compare the hang start with these milestones and markers. Main-thread
operation markers that cover the hang point to our own work. The startup steps
run inside the once-per-process startup task, so a startup marker's main-thread
flag shows where that task recorded it, not where the step's awaited work ran.
Startup markers that overlap the hang point to contention or to main-actor work
they await. Persisted-episode restoration has no startup marker. It runs after
`startup.foreground` completes, with `PlayManager`'s own log lines, and it
shares the gap before `contentInserted` with the return to the main actor.
Time between `contentInserted` and `contentAppeared` with little attributed
work points to first-use UI construction.

Uptime counts only time the device is awake, so `secondsBeforeCapture`
understates the age of a milestone recorded before the device slept, such as
`launched` after a background launch. Use uptime within the hang's window and
the timestamps for longer gaps. Available memory reads zero on the Simulator.

## Navigation layout loops

A layout feedback loop re-runs layout without the main run loop turning. Its
hang stack shows only UIKit and SwiftUI layout, as in the pop-transition hang
of [#1146](https://github.com/jubishop/podhaven/issues/1146). One sample can't
show what keeps re-dirtying the layout.

`NavStack` therefore applies `layoutLoopDetection` to its root content and to
every destination. `LayoutLoopDetector` counts changes to the content's size
and safe-area insets within one main run-loop turn. When the count reaches
`changeThreshold`, it logs one `Layout feedback loop detected` error. When the
turn ends, it logs a `Layout feedback loop ended` warning. Both carry these
`layoutLoop.*` fields:

- `role`: `root` or `destination`.
- `tab` and `stackDepth`: the current tab and the stack's depth when the loop
  was detected, which the end record repeats.
- `changes`: the number of changes so far.
- `elapsedMs`: the time since the turn's first change.
- `geometries`: the last few distinct geometries, oldest first, each written as
  `WxH safe(top,leading,bottom,trailing)`.

A loop that never ends leaves only the detection record. Release builds send
both records to Sentry Logs with their `layoutLoop.*` fields as attributes,
each value capped at 256 characters. Find them in Sentry's Logs explorer by
message and by the hung process's session, which each log carries as
`logSessionID`, such as
`logSessionID:<id> message:"Layout feedback loop detected"`. An App Hang
event's `log-session-id` tag names that session; a MetricKit watchdog event
names it in its `launch_timeline` context's `sessionID`, since its own tag is
the delivering launch's. Sentry Cocoa
sends its log batch from a background queue at most
[five seconds](https://github.com/getsentry/sentry-cocoa/blob/5c9d0765385bf762c0f99ab1a502c6ec71c6f1d2/Sources/Swift/Tools/TelemetryProcessor/TelemetryProcessor.swift#L96-L104)
after the batch's first record, so a hang that lasts longer still delivers the
record, as the [controlled verification](#controlled-ios-verification) checks.

The file log's background writer also saves the record while the main thread
spins, and the next launch's fatal App Hang or MetricKit watchdog event
attaches it in `recent-log.ndjson`. That tail keeps only the hung session's
[newest records](sentry-termination-diagnostics.md#recent-history-and-attribution),
so background logging during a long hang can push the record out of it.

To read the record, compare its geometries:

- **Alternating top insets** point at the navigation bar, large title, or
  search bar.
- **Alternating bottom insets** point at the tab bar, the search tab's field,
  or the play bar accessory.
- **No record**, for a hang inside a navigation transition, means the loop never
  changed the content's geometry, but only when the record would have reached
  Sentry Logs, from a release build whose hang outlasted the log batch's
  delay, or when the hung session's tail still reaches back past
  the hang's start, such as to its `Path popped` record. The loop was then
  content-state churn or inside UIKit or SwiftUI. A shorter hang without such
  a tail proves nothing.

## Controlled iOS verification

Run `bin/sentry-hang-smoke --device <available-iOS-Simulator-UDID>` with the
authenticated Sentry CLI. It builds an isolated app from the current sources,
using the production Sentry configuration and bounded NDJSON writer, with a
seeded widget-tail fixture. A separate
entry point starts real navigation/detail/persistence work and delays one
main-thread persistence call so the SDK detects and reports a recovered hang.
A background persistence call remains pending when the attachment is captured.
Deliberate delays exist only in this integration harness.

The helper downloads attachments from that SDK-generated event and checks exact
download sizes, valid NDJSON, individual/combined bounds, session/build fields,
pre-hang navigation and detail work, the completed foreground write, and the
pending background write. It also checks that the event's `process_activation`
milestones and the recent log's activation markers are present and ordered.
Before the hang, the probe runs a bounded layout feedback loop around a
`NavStack` root, and it starts the hang once the loop ends. The helper checks
the loop's detection record, with its two alternating geometries, and its end
record. The probe also sends warnings and errors to Sentry Logs, and its hang
outlasts the log batch's delay. The helper reads the detection log back from
Sentry Logs and requires its `layoutLoop.*` fields and a Sentry receipt time,
`observed_timestamp`, after the hang's start and before its end.
Evidence stays under ignored `.cache/sentry-hang-smoke/`, one directory per run.
A new run keeps only the newest run directories, up to `RETAINED_RUNS` in
`bin/_sentry_smoke.py` (three, counting itself), and removes older ones. It
leaves the generated probe project alone, and the `build` directory, where a
`--build-only` run's log and result bundle replace the previous one's. The
probe's reused DerivedData lives outside the checkout, as
[the probe phase](development-workflow.md#current-revision-swift-validation)
describes. The other Sentry smoke helpers share this bound.
The probe starts with hang reporting paused and resumes it through the
[phone-scene gate](carplay-lifecycle.md#sentry-app-hang-reporting), so a passing
run also covers the phone-foreground path.
The probe uses its own app container, omits the app's configured device identity, and
tags the diagnostic run. It never installs onto a physical device.
A probe that runs the app's Sentry options must also override `siriCatalogFile`,
as the other probes do. `beforeSendWithHint` resolves
`SiriResolutionDiagnostics`, which reads the catalog location when first created.
Without the override, the default factory asserts when the app-group container is
unavailable, and the probe fails on the first event (`PodHaven/AppLauncher.swift`,
`PodHaven/Siri/SiriCatalogPublisher.swift`).

Controlled Simulator readback verified the completed foreground persistence
operation, preceding detail phase, and background operation still pending in
the uploaded file. This establishes diagnostic delivery for the controlled
hang. On December 1, 2026, Sentry received the layout-loop detection log 5.4
seconds into the probe's 20-second hang.

The historical recursive-property-list hang's caller remains unknown. Its
missing history cannot be restored retroactively. A recurrence should now
provide the same-event files, matching session/build, operation transitions,
thread flags, sizes, timing, and stack needed to distinguish persistence work
from nearby detail/navigation or background activity. This change makes that
evidence available; it does not claim to fix an identified hang cause.

References: [9.28 release](https://github.com/getsentry/sentry-cocoa/releases/tag/9.28.0),
[9.29 callback declaration](https://github.com/getsentry/sentry-cocoa/blob/9.29.0/Sources/Swift/Options.swift#L168-L181),
[9.29 detector deprecation](https://github.com/getsentry/sentry-cocoa/releases/tag/9.29.0).
