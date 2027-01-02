---
status: current
---

# Hang events in Sentry triage

What PodHaven records around a hang, and how to read it, for an event with the
mechanism `AppHang`. A hang that MetricKit reports is one of the
[MetricKit events](sentry-metrickit-events.md) instead. How the evidence
reaches Sentry, and the probe that checks it, are in
[recovered-hang diagnostics](sentry-recovered-hang-diagnostics.md).

The launch that hung sends a recovered hang itself, with the contexts
`process_activation` and `podcast_detail_performance`, taken when Sentry
captured the event, not when the hang began. The issue digest leaves out most
of their values:

```sh
jq -c '.contexts | .process_activation.milestones[]?, .podcast_detail_performance.samples[]?' <dir>/issue/event_<event-id>.json
```

A `Fatal App Hang` is sent by the next launch, so it has neither context; its
recent log can hold the same milestones and operations.

## Operation history

The recent log has a marker as each of these starts and ends, whose whole entry
gives its kind, ID, uptime, elapsed time, and thread. Print a launch's with
`--match 'Operation '`, without `--oneline`:

- A `DefaultsStorable` write, never naming its setting: `started`, `encoded`
  with the byte count, then `completed`, or `failed` when encoding fails. A
  removal has no `encoded`.
- A podcast detail phase, `detail.*`, with the episode count. Phases past their
  warning threshold also log a `podcastDetailPerf` warning.
- A foreground, playback, or background feed-refresh startup step, `startup.*`.
  Foreground startup doesn't wait for `startup.userNotificationManager`, which
  can still be pending after the first screen appears.

A `started` marker that nothing ends shows work still pending when the log was
attached, or an end that was rate-limited or outside the retained history. It
doesn't prove that the operation caused the hang, so weigh it with the thread
flags, the hang interval, and the stack. Each call site has its own rate limit,
and an `admission limit` entry shows what one dropped. Compare uptimes only
within one `sessionID`.

## First-activation timeline

A process that iOS launches in the background builds its phone UI only at its
first phone-scene activation: `PhoneSceneView` swaps in `ContentView` there,
while the once-per-process foreground startup runs. `process_activation` gives
the launch state, the prewarm flag, and the first `launched`, `activated`,
`contentInserted`, and `contentAppeared` milestones, each also logged once.
Compare the hang's start with them and with the operation markers:

- A main-thread marker that covers the hang points to our own work, except a
  `startup.*` one, whose flag shows where the startup task recorded it, not
  where the step's awaited work ran. One of those that overlaps the hang points
  to contention or to main-actor work it awaits.
- Restoring persisted episodes has no startup marker. It runs after
  `startup.foreground` completes, with `PlayManager`'s own log lines, and shares
  the gap before `contentInserted` with the return to the main actor.
- Time between `contentInserted` and `contentAppeared` with little attributed
  work points to first-use UI construction.

In a build whose `AppLauncher.telemetryHooks` doesn't turn on
`enableUIUpdateLinkFramesTracking`, first rule out
[a false hang](sentry-recovered-hang-diagnostics.md#how-the-tracker-measures-a-hang):
the tracker counted time from before the app was open. Subtract the
`app.lifecycle` breadcrumb with the state `foreground` from the event's
timestamp, which is when Sentry detected the hang. Two seconds or less means
that the hang includes such time. At almost exactly two seconds, with an idle
main-thread stack, there was no hang at all.

Uptime counts only time the device is awake, so `secondsBeforeCapture`
understates the age of a milestone from before the device slept, such as
`launched` after a background launch. Use the timestamps for longer gaps.
Available memory reads zero on the Simulator.

## Navigation layout loops

A layout feedback loop re-runs layout without the main run loop turning. Its
stack shows only UIKit and SwiftUI layout, as in the pop-transition hang of
[#1146](https://github.com/jubishop/podhaven/issues/1146), and one sample can't
show what keeps re-dirtying the layout. So `NavStack` has `LayoutLoopDetector`
count the changes to its root's and each destination's size and safe-area insets
within one run-loop turn. At `changeThreshold` it logs one
`Layout feedback loop detected` error, and when the turn ends, a
`Layout feedback loop ended` warning, which a loop that never ends lacks. Look
for them in the recent log, and in the structured logs, which release builds
send while the loop still runs. This call gives their fields; `<session-id>` is
the hung launch's, from `log-session-id`, or for a watchdog kill that MetricKit
reports, from its `launch_timeline` context:

```sh
sentry log list artisanal-software/podhaven --period 30d --json --query 'logSessionID:<session-id> message:"Layout feedback loop*"' --fields timestamp,message,layoutLoop.role,layoutLoop.tab,layoutLoop.stackDepth,layoutLoop.changes,layoutLoop.elapsedMs,layoutLoop.geometries
```

`layoutLoop.geometries` holds the last few distinct ones, oldest first, each as
`WxH safe(top,leading,bottom,trailing)`. Compare them:

- **Alternating top insets** point at the navigation bar, large title, or
  search bar.
- **Alternating bottom insets** point at the tab bar, the search tab's field,
  or the play bar accessory.
- **No record**, for a hang inside a navigation transition, means that the
  content's geometry never changed, so the loop was content-state churn or
  inside UIKit or SwiftUI. That holds only when the record would have arrived:
  from a release build whose hang outlasted the up to
  [five seconds](https://github.com/getsentry/sentry-cocoa/blob/5c9d0765385bf762c0f99ab1a502c6ec71c6f1d2/Sources/Swift/Tools/TelemetryProcessor/TelemetryProcessor.swift#L96-L104)
  Sentry holds a log batch, or with a recent log that still reaches back past
  the hang's start, such as to its `Path popped` record. Background logging
  during a long hang can push the record out of that log.

## Keyboard deadlock

iOS 26 and 27 can deadlock an app whose keyboard lays out for a text field
inside a SwiftUI `ScrollView` while SwiftUI animates, as when UIKit restores
the keyboard behind a closing sheet or a popped screen. It is reported to Apple
as [FB22832280](http://openradar.appspot.com/FB22832280). The hang never
recovers, and two threads of its event show it:

- the main thread waits below the keyboard's input assistant
- `com.apple.SwiftUI.AsyncRenderer` waits in
  `-[CALayer addPresentationModifier:]`

A keyboard breadcrumb or a first-keyboard setup hang, as in
[#1333](https://github.com/jubishop/podhaven/issues/1333), isn't it. PodHaven
ends editing through `KeyboardSafetyModifiers.swift` before a sheet, alert,
dialog, or popover opens, and as a context menu opens, and through
`Navigation.endEditing` before a new screen does, so for a match, look first
for one that opens another way.

UIKit leaves a text field first responder under a context menu, and so brings
the keyboard back as the menu closes. SwiftUI has no callback as a menu opens,
so `MenuTouchRecognizer` ends editing when the keyboard hides during a touch on
the row, or just after it. On iOS 27.3 on 2026-12-30, other signs of an opening
menu fell short:

- **`onAppear` in the menu's items, or their `body`:** each ran only the first
  time a row's menu opened.
- **UIKit cancelling the touch:** it did so only while the finger stayed down.
  A finger that lifted 0.4 to 0.65 seconds into its press opened the menu too.
- **A simultaneous `UILongPressGestureRecognizer`** of 0.3 seconds: it never
  recognized.

A toolbar's `Menu` keeps the keyboard up while it is open, so it needs no guard.
