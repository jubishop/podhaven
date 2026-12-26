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

## Apple-internal devices

An event whose JSON names a `DEVELOPMENT` kernel in
`.contexts.os.kernel_version`, which the digest leaves out, comes from a device
inside Apple, such as App Review's or a UI test fleet's, not a customer's.
Accept a hang there whose stack and logs show no PodHaven work on the main
thread as iOS's own work, as in
[#866](https://github.com/jubishop/podhaven/issues/866). Don't filter these
devices out, since they can catch the app's own failures too.

Never archive a hang, from any device, whose stack's only in-app frames are
`PodHavenApp.$main` and `main`. Sentry groups every such hang of its type
together, so #866's archive later hid
[three TestFlight hangs](https://github.com/jubishop/podhaven/issues/1331).
If no commit fixes it, close it with `--release` and the release now in the App
Store, so that a customer's next hang reopens it. The skill's `--next` would
hide hangs in the newest build.

## Attachments and logs

Every event attaches the device's bounded `recent-log.ndjson` and
`recent-widget-log.ndjson`. Don't substitute this Mac's logs unless the
event's user is proven to be the same device. Analyze the logs with the
`analyze-logs` skill, and add the widget log when widget behavior is
plausible. For an error, start with the warnings and errors around the Sentry
timestamp in the launch whose `sessionID` is the event's `log-session-id` tag.

The digest's `observationSessionID` is instead the launch that sent the event,
a later one for a crash or fatal hang. For an event with the mechanism
`AppHang`, read [hang events](sentry-hang-events.md).

## Feedback

A report also attaches `screenshot.jpg` or `screenshot-<n>.jpg` for each photo
the reporter added, and the device's full `log.ndjson` and `widget-log.ndjson`:
read those, since the recent logs are cut-down copies. The newest launch in
`log.ndjson` sent the report, but about one report in five is about an earlier
one, such as a launch that crashed or ran before an update. Find it in the
log's list of launches, and test known fixes against its build.

## Structured logs

PodHaven also sends Sentry its log entries of warning level and above. Fetch
them for a launch or a time that the attached logs miss, in a window of ISO
times with zones:

```sh
.agents/scripts/sentry-cli/fetch_sentry_logs.sh <start>..<end> --timeline --out <dir>/logs --query 'logSessionID:<log-session-id>'
```

For what the device logged in its other launches, query `user.id:<id>`.
