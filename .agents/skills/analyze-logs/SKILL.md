---
name: analyze-logs
description: Reconstruct what PodHaven did from its local logs, such as to diagnose a warning or error or explain what happened around a given time or Sentry event. Use to read log.ndjson, widget-log.ndjson, or a Sentry event's recent-log attachments, or to read or capture the OS unified log (os_log, Console) from the Simulator or a My Mac build.
disable-model-invocation: false
---

# Analyze Logs

Reconstruct what happened from PodHaven's local logs: the NDJSON file logs and the OS unified log. Sentry's structured logs belong to `analyze-sentry-logs`.

Make each script call as this skill gives it, and don't read the script's help or source first. Read its `--help` only once you need a form or status that neither this skill nor its output gives. A `TIME` is a Sentry timestamp or a date and time as the scripts print them, Pacific unless it names a zone; `--oneline` lines omit the date, so add it.

## The user names the source

Never infer or auto-select a log. Ask which run the user reproduced, such as the Simulator, My Mac, a device export, or a Sentry or feedback attachment, and whether they want the file log, the unified log, or both, and get a concrete file path before analyzing a file. `scripts/locate_logs.py [--widget]` lists the usual locations to help them find it but chooses none. A path an invoking skill passes, such as an attachment `analyze-sentry-issue` or `analyze-sentry-feedback` downloaded, counts as the user's.

## NDJSON file logs

These calls keep a multi-megabyte file out of your context:

- `scripts/log_summary.py LOG` gives its time range, level counts, and most repeated warnings and errors.
- `scripts/log_summary.py LOG --sessions` lists its launches, each with its time, build, commit, and problem counts. All Development runs on one destination, from every worktree, share one rolling file, so find the user's launch here.
- `scripts/log_summary.py LOG --session <number or sessionID> --oneline --limit 200` prints a launch's timeline, such as that of a Sentry event's `log-session-id` tag. Narrow it with `--around TIME`, `--window-ms`, `--after TIME`, `--before TIME`, `--min-level warning`, `--subsystem`, `--category`, `--file`, or `--function`, before `--match TEXT`. Omit `--oneline` for whole messages and metadata.
- `scripts/log_summary.py LOG --call-sites` counts entries by call site, finding storms that never reach warning level.
- `scripts/log_summary.py LOG --session <number or sessionID> --compare-other WIDGET_LOG` compares the logs over an app launch, once you have analyzed each alone.
- `scripts/metrickit_entries.py LOG` prints its MetricKit diagnostics with symbolicated call stacks, each at the time the app received it, usually a later launch than the incident's.

[The log format](references/podhaven-log-format.md) gives the entry fields, how each file is truncated and rate-limited, and MetricKit entries.

## OS unified log

Every build mirrors each swift-log entry here, among the system and framework events, such as XPC, AVFoundation, and networking, that the file log never captures: use it when the OS is in the failure path. It isn't rate-limited, but carries only each entry's message, without metadata or call site.

- `scripts/unified_log.py show --around TIME --system` prints past entries around a time, or in a window that `--after TIME` and `--before TIME` give.
- `scripts/unified_log.py stream --system` prints entries as they come, until you stop it.

Omit `--system` to leave out Apple's frameworks. Both read a My Mac build's entries, or the booted Simulator's with `--simulator`; narrow them with `--min-level`, `--process PodHavenWidget`, or `--where 'category == "AppLauncher"'`.

Only a `stream` running as the app logs gets `Debug` entries, most of PodHaven's: `show`, like a `log collect` archive, never has them, and has `Info` entries only until the memory buffer rolls. So for a past failure, triage the file log, then `show` the same window for its OS events; to see PodHaven's debug entries among them, `stream` while the user reproduces.

- The share and intents extensions log only here.
- Subsystems share no prefix: each is a `LogSubsystem` type's name, such as `App`, `Feed`, or `Play`, `PodHaven` for the file log writer's own notices, or `PodHavenShare` for the share extension.
- Messages are public, never `<private>`.

## Reporting

State the log path and run context as given, the time range and its zone, observations apart from inferred root cause, and any lead-up lost to truncation.
