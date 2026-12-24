#!/bin/bash
# Fetches PodHaven's Sentry structured logs via the `sentry` CLI and prints the
# patterns they form in one fixed window, most frequent first: complete counts,
# with the users, releases, and dates of the individual entries it saves.
#
# Usage:
#   fetch_sentry_logs.sh <period> --out DIR [--query QUERY] [--timeline]
#     [--include-probes]
#
#   <period> is a duration ending now (12h, 2d, 1w) or a bounded ISO range
#   with timezone offsets, START..END. It must start within the 30 days Sentry
#   keeps logs, since Sentry estimates a longer window's counts from a sample.
#   Pass an earlier coverage.json's `period` to sample again within the same
#   window. DIR must be new or empty.
#
#   --timeline prints the newest 100 entries instead of the patterns, oldest
#   first, a line each in Pacific time, under each launch that logged them.
#
# Examples:
#   fetch_sentry_logs.sh 10h --out /tmp/podhaven-logs
#   fetch_sentry_logs.sh 6h --out /tmp/podhaven-logs \
#     --query 'user.id:<uuid> severity:[warn,error]'
#   fetch_sentry_logs.sh 2026-12-13T02:00:00Z..2026-12-13T04:00:00Z --timeline \
#     --out /tmp/podhaven-logs --query 'logSessionID:<uuid>'
#
# Query notes:
#   Defaults to warnings, errors, and fatal logs, which Assert.fatal sends,
#   unless QUERY explicitly selects severity/level.
#   Use severity:* to request all levels. Scope filters preserve the default.
#   logSessionID:<uuid> — one launch, an event's log-session-id tag
#   user.id:<uuid>  — PodHaven device IDFV
#   trace:<trace_id> — logs sharing a trace with an error event
#
# PodHaven: logs sent before the app detects its environment carry
# environment:deployed. Prefer user.id (+ optional release) over environment.
#
# Logs with a diagnostic-run attribute come from the controlled
# bin/sentry-*-smoke probes, not the field. Every request leaves them out, and
# coverage.json counts them, unless --include-probes.
#
# A pattern is a severity, subsystem, category, and first message line, with
# numbers, UUIDs, URLs, and quoted text shown as #.
#
# Outputs, whose rows are in `data` and carry their `pattern` number:
#   <out>/patterns.json — each pattern's `count`, distinct `messages`, `users`,
#     entries by `releases`, `first` and `last` time, and most common message
#     in full as `example`; stdout prints the first 50 on a line each
#   <out>/summary.json  — the count of every distinct message
#   <out>/detail.json   — the newest entries, up to 1000 (may be a sample), each
#     with its time, release, environment, user.id, logSessionID, and trace
#   <out>/coverage.json — fixed `period`, effective `query`,
#     `counts_by_severity`, `summary` (complete|partial), `detail`
#     (complete|sample|unavailable), `probes` (excluded|included),
#     `probe_logs_left_out` (null when unavailable, absent when included),
#     and `error` when a request failed
#
# Exits nonzero on failure. Once fetching starts, it first writes what it
# retrieved and records the error in coverage.json.
#
# Requires: `sentry` CLI on PATH and Sentry auth.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SENTRY="${SENTRY_BIN:-$(command -v sentry || true)}"

usage() {
  awk 'NR == 1 { next } /^#/ { sub(/^# ?/, ""); print; next } { exit }' "${BASH_SOURCE[0]}"
}

if [[ "${1:-}" == "-h" || "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

STATS_PERIOD="${1:-}"
if [[ -n "$STATS_PERIOD" ]]; then
  shift
fi
OUT=""
QUERY=""
INCLUDE_PROBES=""
TIMELINE=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out)
      OUT="$2"
      shift 2
      ;;
    --query)
      QUERY="$2"
      shift 2
      ;;
    --include-probes)
      INCLUDE_PROBES="--include-probes"
      shift
      ;;
    --timeline)
      TIMELINE="--timeline"
      shift
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      echo "Unknown argument: $1" >&2
      exit 1
      ;;
  esac
done

if [[ -z "$STATS_PERIOD" || -z "$OUT" ]]; then
  echo "Usage: fetch_sentry_logs.sh <period> --out DIR [--query QUERY] [--timeline] [--include-probes]" >&2
  exit 1
fi
if [[ -L "$OUT" ]]; then
  echo "Error: output directory must not be a symbolic link: $OUT" >&2
  exit 1
fi
if [[ -d "$OUT" ]] && [[ -n "$(find "$OUT" -mindepth 1 -maxdepth 1 -print -quit)" ]]; then
  echo "Error: output directory must be empty: $OUT" >&2
  exit 1
fi

if [[ -z "$SENTRY" ]]; then
  echo "Error: the sentry CLI is required on PATH." >&2
  echo "  Install it from https://cli.sentry.dev, then run: sentry auth login" >&2
  exit 127
fi
if ! "$SENTRY" auth status >/dev/null 2>&1; then
  echo "Error: Sentry auth required. Run: sentry auth login" >&2
  echo "  (or set SENTRY_AUTH_TOKEN / ~/.sentryclirc from a prior login)" >&2
  exit 1
fi
mkdir -p "$OUT"

python3 "${SCRIPT_DIR}/collect_sentry_logs.py" \
  --sentry "$SENTRY" --target artisanal-software/podhaven \
  --period "$STATS_PERIOD" --out "$OUT" --query "$QUERY" \
  ${INCLUDE_PROBES:+"$INCLUDE_PROBES"} ${TIMELINE:+"$TIMELINE"}
