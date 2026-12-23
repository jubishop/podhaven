---
status: current
---

# MetricKit events in Sentry triage

Which build, time, and launch a MetricKit event describes. MetricKit usually
reports an incident to a later launch, which sends the event with some fields
of its own. The [termination diagnostics](sentry-termination-diagnostics.md) and
[recovered-hang diagnostics](sentry-recovered-hang-diagnostics.md) pages
describe the events themselves.

## Exit summaries

An event tagged `metrickit-exit` counts about a day's exits. It has no
exception or raw diagnostic, and its timestamp, release, tags, stack, and
breadcrumbs are the sending launch's. Read its `metrickit_exit` context
instead:

- The exits fell between `metricKit.periodStart` and `metricKit.periodEnd`, in
  build `metricKit.payloadBuild`, or in other versions too when
  `metricKit.multipleVersions` is true.
- The counts name no launch. An `MXCrashDiagnostic` event from the same device
  in that period can be the exit counted, as for
  [PODHAVEN-7C](https://github.com/jubishop/podhaven/issues/1240). Since build
  600, an assertion timeout's `background_executions` context
  [names the launches to suspect](sentry-termination-diagnostics.md#background-executions).

## Crashes

An `MXCrashDiagnostic` event's timestamp, release, and dist are the failing
launch's, but its `git-commit-hash`, `log-session-id`, and breadcrumbs are the
sending launch's. A `launch_timeline` context with `attribution` `pid_match`
names the failing launch's `gitCommitHash` and `sessionID`. PodHaven sends the
event itself, with the device's `user.id`, so its issue's user count holds,
unlike that of Sentry's own events from an earlier launch.

## Hangs and CPU exceptions

Sentry's own `mx_hang_diagnostic` and `mx_cpu_exception` events take their
timestamp and release from the diagnostic. One with a `log-session-id` was
recorded by the launch that sent it, so its tags are right; one without came
from an earlier launch, and its `user.id`, if any, is Sentry's installation ID,
not the device's, so find its structured logs by `logSessionID`. Builds up to
595 always sent their own release and tags, so for an event with such a
release, take the build from its raw diagnostic.

## Logs

The attached logs are the sending launch's, with some earlier launches'
records. Search them whole for the `MetricKit` category, not around the
timestamp, and find the failing launch by its `sessionID`, or else by the
diagnostic's build and period. When they start after the incident, as an exit
summary's often do, fetch the
[structured logs](sentry-triage.md#structured-logs) of its period.
