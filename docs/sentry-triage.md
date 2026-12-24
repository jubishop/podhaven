---
status: current
---

# Sentry triage

What the `analyze-sentry-issue` and `analyze-sentry-feedback` skills need to
know about PodHaven, which reports to the Sentry project `podhaven` in the
organization `artisanal-software`. [Sentry tooling](sentry-tooling.md) covers
the project's setup, controlled probes, and the intake's token.

- PodHaven has no accounts: an event's `user.id` is its device's vendor
  identifier. It has no user when iOS gave its launch no identifier, as between
  a restart and the first unlock.
- Sentry keeps events, attachments, and logs for
  [30 days](https://docs.sentry.io/security-legal-pii/security/data-retention-periods/),
  but their issue or feedback item for about 90 after its last event. On
  2026-12-23, feedback sent 2026-11-03 still had its message and activity, but
  no event or attachments, and feedback sent by 2026-09-22 was gone.

## Builds and known fixes

Release `com.artisanalsoftware.PodHaven@<version>+<build>` maps to Git tag
`v<version>b<build>`, such as `v1.7.1b595`, and an event's commit tag is
`git-commit-hash`. A MetricKit event can carry another launch's build, time,
and tags, so read [MetricKit events](sentry-metrickit-events.md) before using
those or its logs.

## Attachments and logs

Every event attaches the device's bounded `recent-log.ndjson` and
`recent-widget-log.ndjson`. Don't substitute this Mac's logs unless the
event's user is proven to be the same device. Analyze the logs with the
`analyze-logs` skill, starting with the warnings and errors around the Sentry
timestamp in the launch whose `sessionID` is the event's `log-session-id` tag,
and add the widget log when widget behavior is plausible.

## Feedback

A report also attaches `screenshot.jpg` or `screenshot-<n>.jpg` for each photo
the reporter added, and the device's full `log.ndjson` and `widget-log.ndjson`:
read those, since the recent logs are cut-down copies. The report is almost
always about the launch its `log-session-id` names.

PodHaven's form links no error event, but the report's own event carries up to
100 breadcrumbs that Sentry recorded before it: screens shown, taps, app
lifecycle and connectivity changes, and HTTP requests with their statuses.

## Structured logs

Use PodHaven's structured logs when the timeline can add evidence that an
event's attachments lack. Fetch them by `user.id` with
`.agents/scripts/sentry-cli/fetch_sentry_logs.sh`, or by trace ID when that
returns nothing. Filter them to a window centered on the event with
`.agents/scripts/sentry-cli/filter_sentry_logs.py`, widening a sparse window
to about half an hour each side. A result far from the event time means the
correlation failed.
