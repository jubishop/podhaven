---
status: current
---

# Problem reports switch

What PodHaven leaves out of Sentry when someone turns problem reports off, and
once they turn them on again.

In builds after 600, **Settings → Privacy → Send Problem Reports**, on by default,
lets someone turn off everything PodHaven sends by itself. AppTelemetry's
[report choice](../Packages/AppTelemetry/README.md#decisions) does the work, and
`PodHaven/Logging/ProblemReports.swift` keeps the choice and logs each change, as
`Problem reports are off` or `Problem reports are on`.

- **While it is off,** a device sends only feedback, which has its logs but no
  breadcrumbs, and no error event, hang, or structured log to match. MetricKit
  payloads that arrive then are skipped, so feedback's logs don't hold them.
- **Once it is on again,** nothing from before then goes, except launch times in
  a MetricKit report's `launch_timeline` and `background_executions`. An event's
  recent logs and Siri diagnostics start at that time, a Siri
  [request record](siri-media-playback.md#request-records) goes only for a request
  made since, and a recovered hang's
  performance samples and activation milestones can be missing. MetricKit
  payloads whose period began earlier are skipped.

**Decision — 2026-12-23:** The owner chose this switch, with the privacy policy
linked beside it, over asking at first launch, which would interrupt everyone
and lose most reports. Add a question only if App Review asks for one
([#1301](https://github.com/jubishop/podhaven/issues/1301)).
