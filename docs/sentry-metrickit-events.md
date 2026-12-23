---
status: current
---

# MetricKit events in Sentry triage

Which build and launch a MetricKit event describes. The
[termination diagnostics](sentry-termination-diagnostics.md) and
[recovered-hang diagnostics](sentry-recovered-hang-diagnostics.md) pages
describe the events themselves.

## Build

The MetricKit events PodHaven sends take the `git-commit-hash` tag from the
later launch that sent them. Sentry's own carry no launch's tags, though in
older builds they took that launch's tag and release. So take a MetricKit
event's build from the diagnostic's metadata: the `metrickit_crash` context or
the raw payload attachment.

## Launch and logs

MetricKit diagnostics arrive on a launch after the incident, which is the
launch a MetricKit event's `log-session-id` names when it has one. A
`metrickit_crash` event whose `launch_timeline` context has `attribution`
`pid_match` names the failing launch's `sessionID` and `gitCommitHash`;
otherwise look for that launch among the attachment's earlier launches by the
diagnostic's build and period. Search the whole attachment by the `MetricKit`
category rather than only around the Sentry timestamp.
