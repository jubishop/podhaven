---
status: current
---

# Recovered-hang diagnostic delivery

Sentry Cocoa 9.28.0 reports recovered AppHang events with an empty explicit
scope. That path bypasses whatever the initial scope holds.
The event still needs the same bounded app and widget history as other errors.
See [foreground termination diagnostics](sentry-termination-diagnostics.md)
for record attribution, retention, file-status context, and payload limits.
[Hang events in Sentry triage](sentry-hang-events.md) says what PodHaven records
around a hang and how to read it.

## Attachments on every event

The [ios-app bundle](ios-app/README.md)'s
[AppTelemetry](../Packages/AppTelemetry/README.md) starts Sentry and adds the
files that its `attachments` hook returns to every outgoing event, a fatal event
from a previous run included, unless the event already holds a file of that
name. PodHaven's hook in `PodHaven/AppLauncher.swift` returns the recent app and
widget tails and the Siri diagnostics, and `SentryEventProcessor` filters and
enriches each event through the `processEvent` hook. Sentry sends feedback
without that path, so the feedback form attaches the tails itself. The initial
scope holds none: its attachments would go with events too, past what the hook
[leaves out](problem-reports-switch.md). Keep the tails' bounds at
128 KiB for the app and 32 KiB for the widget. `AppLauncherTests` covers the hook
and the scope, and AppTelemetry's tests in Project Starter cover the callback.

The app's file-log writer runs at background priority, so on a busy device it
can lag seconds behind the records, and Sentry reads the file as soon as the
hooks return. `SentryEventProcessor` therefore first waits for the writer, up to
`logFlushTimeout`. The wait lends the writer the capturing thread's priority, so
it usually takes milliseconds even when background work gets no CPU time. The
bound keeps a stuck writer from holding Sentry's queue, or the main thread that
some events are captured on. When it runs out, the event goes anyway, and its
`recent_log_files` context says `app.flushed: false`: the attached log may lack
the newest records, or all of the process's. Feedback flushes both app logs
before it's sent. The app can't wait for the widget's writer, which runs in the
widget's process.

Before the wait was added in
[#1271](https://github.com/jubishop/podhaven/issues/1271), a recovered hang's
event on December 22, 2026, at a 1-minute load above 400 on 18 cores, carried an
empty app log: the writer had saved none of the process's records, some of them
20 seconds old.

AppTelemetry uses `beforeSendWithHint`, which sentry-cocoa 9 deprecates in favor
of a hint on version 10's `beforeSend`. That call, its silenced warning, and its
migration belong to Project Starter. PodHaven's own use of the callback, which
the owner approved on September 21, 2026
([#644](https://github.com/jubishop/podhaven/issues/644)), ended on December 21,
2026 ([#1264](https://github.com/jubishop/podhaven/issues/1264)).

## How the tracker measures a hang

By default, Sentry 9's hang tracker adds up the gaps between the callbacks of a
display link, whatever the main thread was doing. It starts with the process
and starts over only when the app stops being active, so when someone first
opens an app that iOS launched in the background, it counts time from before
then. [#1331](https://github.com/jubishop/podhaven/issues/1331) traced three
hangs of "2.0 to 2.8 seconds" to this, each detected two seconds after the app
entered the foreground while the main thread was free.

**Decision — December 26, 2026:** `AppLauncher.telemetryHooks` turns on
`options.experimental.enableUIUpdateLinkFramesTracking`, so the tracker times
the main run loop's work instead, and idle or suspended time counts as none.
Sentry v10 removes the option along with this tracker.

- **Trade-off:** the tracker reports fewer hangs made of many separate pieces of
  work, since each piece may take one frame's time before it counts as a delay.
  In a test app, seven 0.6-second pieces in a row went unreported, while one
  3-second block and two 1.5-second pieces were reported. MetricKit's hang
  reports don't use this tracker.
- **Rejected:** dropping reports from the first seconds after opening, which also
  hides real slow openings, and `enableReportNonFullyBlockingAppHangs = false`,
  under which a false hang still keeps the tracker from detecting a real one.
- **Set here, not in AppTelemetry:** only PodHaven sends recovered hangs.

## App Hang tracking deprecation

Sentry 9.29 deprecates its legacy hang detector in favor of MetricKit, with
`SentrySDK.pauseAppHangTracking()` and `resumeAppHangTracking()`, until v10
removes the detector. The
[phone-scene gate](carplay-lifecycle.md#sentry-app-hang-reporting) calls both.

**Decision — December 21, 2026:** The owner chose, in
[#1264](https://github.com/jubishop/podhaven/issues/1264), to silence that
warning in the source, with
`@diagnose(DeprecatedDeclaration, as: ignored, reason:)` on only the two
functions in `PodHaven/Logging/AppHangReportingGate.swift` that make those calls,
until Sentry v10. It replaces the November 24, 2026 terms of
[#1065](https://github.com/jubishop/podhaven/issues/1065), which kept the
warnings and had the validation gate accept those two alone: the bundle's
checks accept no warning. A list of approved warnings in the bundle was
rejected, as was dropping the pause while only CarPlay is in the foreground,
which would bring back the false hang reports of
[#738](https://github.com/jubishop/podhaven/issues/738). The decision doesn't
cover private SDK APIs, runtime workarounds, or silencing any other warning.

#1065 also rejected moving to MetricKit hang reports alone, because that needs
its own diagnostics review and loses recovered-hang context. So PodHaven sets
AppTelemetry's `hangReporting` to `.all`, which keeps the detector's recovered
hangs beside MetricKit's.

sentry-cocoa's v10-only `main` has already removed the detector.
[#1249](https://github.com/jubishop/podhaven/issues/1249) replaces PodHaven's two
calls once a final 10.x release ships and AppTelemetry adopts it. That migration
must explicitly review diagnostic timing, operation-history retention, and
coverage, and remove both `@diagnose` annotations.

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
pending background write. When the event's context says the log writer didn't
catch up, it fails before those checks and says so. It also checks that the
event's `process_activation` milestones and the recent log's activation markers
are present and ordered.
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
`--build-only` run's log and result bundle replace the previous one's unless
its `--evidence` option names another folder. The probe's reused DerivedData
lives outside the checkout, as
[the probe phase](swift-validation.md#podhavens-own-swift-phases)
describes. The other Sentry smoke helpers share this bound.
The probe starts with hang reporting paused and resumes it through the
[phone-scene gate](carplay-lifecycle.md#sentry-app-hang-reporting), so a passing
run also covers the phone-foreground path.
The probe uses its own app container, omits the app's configured device identity, and
tags the diagnostic run. It never installs onto a physical device.
A probe that runs the app's Sentry options must also override `siriCatalogFile`,
as the other probes do. `AppLauncher.telemetryHooks` resolves
`SiriResolutionDiagnostics`, which reads the catalog location when first created.
Without the override, the default factory asserts when the app-group container is
unavailable, and the probe fails before Sentry starts (`PodHaven/AppLauncher.swift`,
`PodHavenKit/Sources/PodHavenData/Siri/SiriCatalogPublisher.swift`).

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
[9.29 detector deprecation](https://github.com/getsentry/sentry-cocoa/releases/tag/9.29.0).
