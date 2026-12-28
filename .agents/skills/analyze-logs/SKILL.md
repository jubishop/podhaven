---
name: analyze-logs
description: Reconstruct what PodHaven did from its local logs. Use to diagnose a warning or error, explain what happened around a time or Sentry event, read log.ndjson, widget-log.ndjson, or a Sentry event's recent-log attachments, or read or capture the OS unified log (os_log, Console) of a Simulator or My Mac build.
disable-model-invocation: false
---

# Analyze Logs

Reconstruct what happened from PodHaven's local logs: the NDJSON file logs and the OS unified log. Sentry's structured logs belong to `analyze-sentry-logs`.

Make each script call as this skill gives it, and don't read the script's help or source first. Read its `--help` only once you need a form or status that neither this skill nor its output gives. A `TIME` is a Sentry timestamp or a date and time as the scripts print them, Pacific unless it names a zone; `--oneline` lines omit the date, so add it.

## The user names the source

Never infer or auto-select a log. Ask which run the user reproduced, such as the Simulator, My Mac, a device export, or a Sentry or feedback attachment, and whether they want the file log, the unified log, or both, and get a concrete file path before analyzing a file. `scripts/locate_logs.py [--widget]` lists the usual locations, with each booted Simulator's name and UDID, to help them find it but chooses none. A path an invoking skill passes, such as a Sentry attachment it downloaded, or the log of a run you made yourself counts as the user's.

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

Every build mirrors each swift-log entry here, among the system and framework events, such as XPC, AVFoundation, and networking, that the file log never captures. Follow [the unified log](references/unified-log.md) when the OS is in the failure path of a My Mac or Simulator run, or to read the share or intents extension's entries, which go only here.

## Reporting

State the log path and run context as given, the time range and its zone, observations apart from inferred root cause, and any lead-up lost to truncation.
