---
name: "sentry-log-sampling"
description: "Sentry may answer a log query from a sample, so a missing log or low count proves nothing unless the query asked for sampling=HIGHEST_ACCURACY and meta.dataScanned is full; fetch logs with fetch_sentry_logs.sh, which requires both."
type: "reference"
---

# Sentry log sampling

Sentry may answer any log query from a 1-in-8 sample, even for a one-hour
window, and `sentry explore`'s table results don't show it. On December 23,
2026, one `sentry explore --dataset logs` query returned 5 of 38 probe logs,
while the events API with `sampling=HIGHEST_ACCURACY` returned all 38 (#1296).
Sampling comes and goes: later that day, default queries over windows from an
hour to just under 30 days scanned every log. Never conclude from a sampled
answer that a log didn't arrive, or how often it did.

## Getting a full answer

Fetch logs with `.agents/scripts/sentry-cli/fetch_sentry_logs.sh`, whose
`--help` gives its query and outputs. It asks for a full scan and fails when
Sentry doesn't report one, but leaves out logs below warning, such as the
[Siri request records](../docs/siri-media-playback.md#request-records), unless
the query names a severity. The smokes share its query, in
`bin/_sentry_api.py`.

For fields or aggregates the helper doesn't return, query the events API:

```sh
SENTRY_NO_CACHE=1 sentry api "organizations/artisanal-software/events/?dataset=logs&projectSlug=podhaven&field=timestamp&field=message&query=<query>&sort=-timestamp&per_page=1000&start=<iso>&end=<iso>&sampling=HIGHEST_ACCURACY" --json
```

The answer is complete only when `.body.meta.dataScanned` is `full` and it has
fewer rows than `per_page`; fetch further rows with `cursor=0:<offset>:0`.
Ignore `.body.meta.accuracy`, which can rate a sampled count's confidence
`high`.

## Limits

- **Older windows:** a window that starts more than 30 days back can't get a
  full answer, even when it ends more recently and asks for
  `HIGHEST_ACCURACY` (#1295). Start it later.
- **CLI 4.9.0:** neither `sentry explore` nor `sentry log list` can ask for a
  full scan, and only `sentry explore --time-series` says when it got a
  partial one.
