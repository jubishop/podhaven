---
status: current
---

# Sentry triage

What the `analyze-sentry-issue` and `analyze-sentry-feedback` skills need to
know about PodHaven. [Sentry tooling](sentry-tooling.md) covers the tools'
upkeep.

- PodHaven has no accounts: an event's `user.id` is its device's vendor
  identifier. It has no user when iOS gave its launch no identifier, as between
  a restart and the first unlock.
- PodHaven is on Sentry's Developer plan, so its events, attachments, and logs
  last 30 days.

## Problem reports switch

In builds after 600, someone can turn off everything PodHaven sends by itself.
Their device then sends only feedback, without breadcrumbs, so finding no error,
hang, or structured log near it says nothing. For feedback without breadcrumbs,
or logs with a `Problem reports are` record, read
[what the switch leaves out](problem-reports-switch.md).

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
and add the widget log when widget behavior is plausible. For an error issue,
this prints each event's ID, that tag, and its user:

```sh
jq -r '[.id, (.tags | from_entries | .["log-session-id"]), .user.id] | @tsv' <dir>/issue/event_*.json
```

The digest's `observationSessionID` is instead the launch that sent the event,
a later one for a fatal hang. For an event with the mechanism `AppHang`, read
[hang events](sentry-hang-events.md).

## Feedback

A report also attaches `screenshot.jpg` or `screenshot-<n>.jpg` for each photo
the reporter added, and the device's full `log.ndjson` and `widget-log.ndjson`:
read those, since the recent logs are cut-down copies. The report is almost
always about the launch its `log-session-id` names.

## Structured logs

PodHaven also sends Sentry its log entries of warning level and above. Fetch
them for a launch or a time that the attached logs miss, in a window of ISO
times with zones:

```sh
.agents/scripts/sentry-cli/fetch_sentry_logs.sh <start>..<end> --timeline --out <dir>/logs --query 'logSessionID:<log-session-id>'
```

For what the device logged in its other launches, query `user.id:<id>`.
