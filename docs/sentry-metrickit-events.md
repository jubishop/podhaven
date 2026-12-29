---
status: current
---

# MetricKit events in Sentry triage

Which build, time, and launch a MetricKit event describes. MetricKit usually
reports an incident to a later launch, which sends the event with some fields
of its own.

## Exit summaries

An event tagged `metrickit-exit` counts about a day's exits. It has no
exception or raw diagnostic, and its timestamp, release, tags, stack, and
breadcrumbs are the sending launch's. Read its `metrickit_exit` context
instead:

- The exits fell between `metricKit.periodStart` and `metricKit.periodEnd`, in
  build `metricKit.payloadBuild`, or in other versions too when
  `metricKit.multipleVersions` is true. A field is `unknown` when the report
  names no version or build.
- The counts name no launch. An `MXCrashDiagnostic` event from the same device
  in that period can be the exit counted, as for
  [PODHAVEN-7C](https://github.com/jubishop/podhaven/issues/1240). Since build
  600, an assertion timeout's `background_executions` context
  [names the launches to suspect](sentry-launch-contexts.md#background-executions).

## Crashes and memory exceptions

An `MXCrashDiagnostic` event is a crash that Sentry's in-process reporter can't
see or, tagged `metrickit-crash:memory_limit`, a memory exception: iOS ending
the app for exceeding its memory limit. Its timestamp, release, and dist are
the failing launch's, but its `git-commit-hash`, `log-session-id`, and
breadcrumbs are the sending launch's. A `launch_timeline` context with
`attribution` `pid_match` names the failing launch's `gitCommitHash` and
`sessionID`, and [its milestones](sentry-launch-contexts.md#launch-timeline)
say how far that launch got. `missing_pid` means the report named no process,
so only the event's release and `metrickit_crash` period narrow down the
launch. A watchdog kill can end a hang, whose [operations and layout
loops](sentry-hang-events.md) that launch logged. PodHaven sends the event
itself, with the device's `user.id`, so its issue's user count holds.

A watchdog or memory-limit kill in the foreground can also reach Sentry as the
SDK's own `WatchdogTermination` event. The next launch infers it from the app
state that the ended launch saved, so it has no call stack and can't tell the
two kinds of kill apart. Read the two events as one kill when their device and
time match.

Its `metrickit-crash-diagnostic.json` attachment is the `DiagnosticReport` that
MetricKit delivered, encoded as JSON. Builds that used `MXMetricManager`
attached the diagnostic's own `jsonRepresentation()` instead.
`summarize_metrickit_diagnostic.py` reads both.

## Hangs and CPU exceptions

Sentry's own `mx_hang_diagnostic` and `mx_cpu_exception` events take their
timestamp and release from the diagnostic. One with a `log-session-id` was
recorded by the launch that sent it, so its tags are right; one without came
from an earlier launch. Builds up to 595 always sent their own release and tags,
so for an event with such a release, take the build from its raw diagnostic.

One from an earlier launch has the `user.id` that the build sending it gives,
which can be newer than the build its release names:

- **Up to 595 (1.7.1), and after 600:** the device's, so its issue's user count
  holds.
- **596 (1.7.1) to 600 (1.9.1):** Sentry's installation ID, not the device's, so
  find its structured logs by `logSessionID`. Its issue can count one device
  twice, under both IDs.

## Logs

The attached logs are the sending launch's, with some earlier launches'
records. Search them whole for the `MetricKit` category, not around the
timestamp, and find the failing launch by its `sessionID`, or else by the
diagnostic's build and period. When they start after the incident, as an exit
summary's often do, fetch the
[structured logs](sentry-triage.md#structured-logs) of its period.
