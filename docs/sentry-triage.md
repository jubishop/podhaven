---
status: current
---

# Sentry triage

What the `analyze-sentry-issue`, `analyze-sentry-feedback`, and
`analyze-sentry-logs` skills need to know about PodHaven beyond the `ios-app`
bundle's [Sentry intake and triage](../.agents/scripts/sentry-cli/README.md).
The app reports to the Sentry project `podhaven` in the organization
`artisanal-software` through
[AppTelemetry](../Packages/AppTelemetry/README.md), which sends no IP address.
Sentry also drops the city, region, and country it derives from an event's
connection, but only since 2026-12-23, so earlier events can hold them.
This repository is public, so nothing that identifies a person goes into its
issues.

## Builds and known fixes

Release `com.artisanalsoftware.PodHaven@<version>+<build>` maps to Git tag
`v<version>b<build>`, such as `v1.7.1b595`; prefer the event's
`git-commit-hash` tag when present. The MetricKit events PodHaven sends take
that tag from the later launch that sent them. Sentry's own carry no launch's
tags, though in older builds they took that launch's tag and release. So take a
MetricKit event's build from the diagnostic's metadata: the `metrickit_crash`
context or the raw payload attachment.

## Attachments and logs

Every event attaches the device's bounded `recent-log.ndjson` and
`recent-widget-log.ndjson`. Don't substitute this Mac's logs unless the
event's user is proven to be the same device. Analyze the logs with the
`analyze-logs` skill, starting with the warnings and errors around the Sentry
timestamp in the launch whose `sessionID` is the event's `log-session-id` tag,
and add the widget log when widget behavior is plausible.

MetricKit diagnostics arrive on a launch after the incident, which is the
launch a MetricKit event's `log-session-id` names when it has one. A
`metrickit_crash` event whose `launch_timeline` context has `attribution`
`pid_match` names the failing launch's `sessionID` and `gitCommitHash`;
otherwise look for that launch among the attachment's earlier launches by the
diagnostic's build and period. Search the whole attachment by the `MetricKit`
category rather than only around the Sentry timestamp. The [termination
diagnostics](sentry-termination-diagnostics.md) and [recovered-hang
diagnostics](sentry-recovered-hang-diagnostics.md) pages describe these events.

## Feedback

PodHaven's feedback form links no error event and records no breadcrumbs, so
the attachments and the errors near the report carry the evidence. Beside the
recent logs, a report attaches the device's full `log.ndjson` and
`widget-log.ndjson`, and `screenshot.jpg` or `screenshot-<n>.jpg` for each
photo the reporter added. The report is almost always about the launch its
`log-session-id` names. A reporter's contact address, when given, stays in
Sentry.

## Structured logs

Use PodHaven's structured logs when an event has `user.id` or a trace ID and
the timeline can add evidence that its attachments lack. Fetch them by
`user.id` with `.agents/scripts/sentry-cli/fetch_sentry_logs.sh`, falling back
to the trace ID when that returns nothing; its `--help` says why not to query
by environment. Filter them to a window centered on the event with
`.agents/scripts/sentry-cli/filter_sentry_logs.py`, widening a sparse window
to about half an hour each side. A result far from the event time means the
correlation failed. The live test
`.agents/scripts/sentry-cli/test_sentry_skills.sh` covers both.

## Controlled probes

The `bin/integration` probes behind the `bin/sentry-*-smoke` commands report
to the production Sentry project, so the smokes can verify delivery end to
end. Each probe tags its events `diagnostic-run`, and one that sends logs
gives them a `diagnostic-run` attribute; `bin/tests/test_sentry_smoke.py`
requires both. The intake, the triage commands, and the helpers leave tagged
events and logs out. A probe event still joins any issue that shares its
fingerprint and can regress it once resolved: Sentry compares release versions
without the bundle ID, so a probe built from a newer marketing version sorts
after the resolution's release. The intake restores such a resolution instead
of filing a recurrence.

## Tracking issues

- Give each analyzed issue the priority its findings support, from `p1` to
  `p3`; the intake files every issue at `p2` and never changes one.
- Until jubishop/podhaven#1264, PodHaven's own checkers filed the intake, with
  the same markers and labels. Closeout lines written then name
  `close_sentry_issue.sh`, which `close_sentry_issue.py` replaced with the
  same modes.

## Intake token

The internal integration "podhaven GitHub Sentry intake", slug
`podhaven-github-sentry-intake-1d9f4b`, has the scopes `event:read`,
`event:write`, `org:read`, and `project:read`. Its token, ID `11193353`, is
the `SENTRY_AUTH_TOKEN` secret of this repository's GitHub `sentry`
environment, which accepts only `main`; no other copy exists. It was verified
on 2026-12-21, when the project's feedback spam detection, which the intake
requires off, already was.

Sentry mints tokens only for a signed-in session, so the token came from the
owner's signed-in browser, through Sentry's
`POST /api/0/sentry-apps/<slug>/api-tokens/`. To replace it, mint a new one
the same way, store it with
`gh secret set SENTRY_AUTH_TOKEN --env sentry -R jubishop/podhaven`, and
delete the old one.
