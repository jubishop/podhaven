# PodHaven Log Format

## Files

| File | Written by | Holds |
| --- | --- | --- |
| `log.ndjson` | App, at `AppInfo.logFileURL` | The newest entries across launches |
| `widget-log.ndjson` | Widget, at `WidgetInfo.logFileURL` | The same, for the widget |
| `recent-log.ndjson`, `recent-widget-log.ndjson` | App and widget, at each one's `recentLogFileURL` | A small tail of earlier launches plus the current launch's newest entries; Sentry events attach them |

## Entry Schema

Each line is a standalone JSON object with these fields:

| Field | Type | Notes |
| --- | --- | --- |
| `level`, `levelName` | number, string | `0=trace`, `1=debug`, `2=info`, `3=notice`, `4=warning`, `5=error`, `6=critical` |
| `timestamp` | number | Milliseconds since Unix epoch |
| `subsystem`, `category` | string | The logger's name. Builds through 595 logged some categories, such as `AppLauncher`, under subsystem `PodHaven`, so filter their logs by category |
| `message` | string | May decode to multiline text, such as a stack trace or state dump |
| `metadata` | object or null | Optional string key-value pairs |
| `source` | string | Module that emitted the entry, such as `PodHaven` or `PodHavenWidget`. The app and its extensions share `PodHavenKit`, so it doesn't show which process logged an entry. The app's database, feed parsing, downloads, recommendations, transcription, thermal monitoring, background task scheduling, launch timeline, and shared services, such as its settings, log as `PodHavenData` |
| `file`, `function`, `line` | string, string, number | The call site |
| `sessionID` | string | One UUID per process launch |
| `version`, `buildNumber`, `gitCommitHash` | string | The build that wrote the entry |

## Behavior

- When a file exceeds its max size, PodHaven truncates it from the top, keeping complete lines, so the rest is valid NDJSON but older context may be missing. The truncation notice goes only to the unified log. The recent-log files keep their earlier-launch tail through truncation.
- The file logs rate-limit each call site, its `file` and `line`, after a burst; the unified log gets every entry. An `info` entry, `FileLogHandler admission limit — dropped N entries from this log site`, records each drop, which only `--call-sites` counts.
- The recent-log files cap each entry's size: an oversized entry keeps a prefix of its message, and its metadata becomes `fileLog.originalRecordBytes` and `fileLog.recordLimitBytes`.

## MetricKit Diagnostic Entries

Each MetricKit diagnostic is a `notice` entry in category `MetricKit` with the message `MetricKit <category> diagnostic received` and, as a string in `metadata.metricKitDiagnostic`, the JSON of the `DiagnosticReport` that holds it, or in entries from builds that used `MXMetricManager`, the diagnostic's own `jsonRepresentation()`. Its frames carry only binary UUIDs and offsets, which `scripts/metrickit_entries.py` has the Sentry helper `summarize_metrickit_diagnostic.py` resolve; that helper reads a downloaded diagnostic file itself.

Foreground- and background-exit metrics entries, in the same category, hold per-reason counts in metadata, such as `normalAppExit`, which `scripts/log_summary.py LOG --category MetricKit` prints.

The log lacks the diagnostics and exit counts of any payload when **Settings → Privacy → Send Problem Reports** was off at some point between the start of its reporting period and its arrival, so an incident from while it was on can be missing too. In a payload's place is the `debug` entry `Skipped a MetricKit payload from a time when problem reports were off`, which `scripts/metrickit_entries.py` counts.
