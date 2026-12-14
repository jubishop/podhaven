#!/bin/bash
# Fetch issue metadata, representative events, counts, and tag distributions via
# `sentry` CLI. Events tagged diagnostic-run come from the controlled smoke
# probes, not the field; they are left out and counted unless --include-probes.
# Distributions cover environment, release, device, os, user, and each --tag KEY.
#
# Usage:
#   fetch_issue_bundle.sh <issue-ref> --out DIR [--events N] [--event-query QUERY]
#                         [--spans DEPTH] [--tag KEY]... [--include-probes]
#
# Examples:
#   fetch_issue_bundle.sh PODHAVEN-3W --out /tmp/podhaven-issue/issue
#   fetch_issue_bundle.sh 7505772270 --out /tmp/podhaven-issue/issue --events 2
#   fetch_issue_bundle.sh PODHAVEN-3W --out /tmp/podhaven-issue/issue --spans all
#   fetch_issue_bundle.sh PODHAVEN-7D --out /tmp/podhaven-issue/issue --tag siri-unsupported-options

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

ISSUE_REF=""
OUT=""
EVENTS=3
EVENT_QUERY=""
SPANS=""
INCLUDE_PROBES=false
TAG_KEYS=(environment release device os user)

while [[ $# -gt 0 ]]; do
  case "$1" in
    --out)
      OUT="$2"
      shift 2
      ;;
    --events)
      EVENTS="$2"
      shift 2
      ;;
    --event-query)
      EVENT_QUERY="$2"
      shift 2
      ;;
    --spans)
      SPANS="$2"
      shift 2
      ;;
    --tag)
      # The key names a bundle file, so it can't hold a path separator or read as an option.
      if [[ ! "${2:-}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]]; then
        echo "Error: --tag needs a tag key of letters, digits, '.', '_', and '-' that starts with a letter or digit." >&2
        exit 1
      fi
      if [[ " ${TAG_KEYS[*]} " != *" $2 "* ]]; then
        TAG_KEYS+=("$2")
      fi
      shift 2
      ;;
    --include-probes)
      INCLUDE_PROBES=true
      shift
      ;;
    -h | --help)
      sed -n '1,16p' "$0"
      exit 0
      ;;
    *)
      if [[ -z "$ISSUE_REF" ]]; then
        ISSUE_REF="$1"
        shift
      else
        echo "Unexpected argument: $1" >&2
        exit 1
      fi
      ;;
  esac
done

if [[ -z "$ISSUE_REF" || -z "$OUT" ]]; then
  echo "Usage: fetch_issue_bundle.sh <issue-ref> --out DIR [--events N] [--event-query QUERY] [--spans DEPTH] [--tag KEY]... [--include-probes]" >&2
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

require_sentry_auth
mkdir -p "$OUT"

ISSUE_ID="$(
  python3 - "$ISSUE_REF" <<'PY'
import re
import sys

ref = sys.argv[1].strip()
match = re.search(r"/issues/(?P<id>\d+)(?:/|$|\?)", ref)
if match:
    print(match.group("id"))
    raise SystemExit
if ref.isdigit():
    print(ref)
    raise SystemExit
print(ref)
PY
)"

VIEW_ARGS=(issue view "$ISSUE_ID" --fresh --json)
if [[ -n "$SPANS" ]]; then
  VIEW_ARGS+=(--spans "$SPANS")
fi
sentry_cmd "${VIEW_ARGS[@]}" >"${OUT}/issue.json"

IFS=$'\t' read -r NUMERIC_ID SHORT_ID ISSUE_ORG ISSUE_PROJECT FIRST_SEEN < <(
  python3 - "${OUT}/issue.json" <<'PY'
import json
import sys

issue = json.load(open(sys.argv[1]))
project = issue.get("project") or {}
print(
    issue.get("id", ""),
    issue.get("shortId", ""),
    issue.get("org", ""),
    project.get("slug", ""),
    issue.get("firstSeen", ""),
    sep="\t",
)
PY
)

if [[ "$ISSUE_ORG" != "artisanal-software" || "$ISSUE_PROJECT" != "podhaven" ]]; then
  echo "Error: ${SHORT_ID:-issue} is not a PodHaven issue (${ISSUE_ORG}/${ISSUE_PROJECT})." >&2
  exit 1
fi
if [[ -z "$FIRST_SEEN" ]]; then
  echo "Error: ${SHORT_ID} has no firstSeen timestamp." >&2
  exit 1
fi

# explore_evidence <name> <query> <explore option>...
# Saves an errors-dataset query over the issue's lifetime as <name>.json in the
# shape the README gives it, or warns that it is unavailable.
explore_evidence() {
  local name="$1" query="$2" response
  shift 2
  response="$(mktemp)" || return
  if sentry_cmd explore "$SENTRY_TARGET" --dataset errors --query "$query" \
    --period ">=${FIRST_SEEN}" --fresh --json "$@" >"$response" &&
    python3 "${SCRIPT_DIR}/explore_payload.py" "$name" <"$response" >"${OUT}/${name}.json"; then
    rm -f "$response"
    return
  fi
  rm -f "$response" "${OUT}/${name}.json"
  echo "Warning: ${name} unavailable; no file was saved." >&2
  return 1
}

PROBE_FILTER='!has:diagnostic-run'
COUNT_FIELDS=(--field 'count()' --field 'count_unique(user)' --field 'min(timestamp)' --field 'max(timestamp)')
SCOPE_QUERY="issue.id:${NUMERIC_ID}"
if [[ "$INCLUDE_PROBES" == false ]]; then
  SCOPE_QUERY+=" ${PROBE_FILTER}"
  EVENT_QUERY="${PROBE_FILTER}${EVENT_QUERY:+ ${EVENT_QUERY}}"
  explore_evidence probe_counts "issue.id:${NUMERIC_ID} has:diagnostic-run" "${COUNT_FIELDS[@]}" || true
fi
explore_evidence counts "$SCOPE_QUERY" "${COUNT_FIELDS[@]}" || true

EVENT_ARGS=(issue events "$ISSUE_ID" --full --fresh --json --limit "$EVENTS" --period ">=${FIRST_SEEN}")
if [[ -n "$EVENT_QUERY" ]]; then
  EVENT_ARGS+=(--query "$EVENT_QUERY")
fi
sentry_cmd "${EVENT_ARGS[@]}" >"${OUT}/events.json"

python3 - "$OUT" <<'PY'
import json
import re
import sys
from pathlib import Path

out = Path(sys.argv[1])
payload = json.loads((out / "events.json").read_text())
events = payload.get("data", [])
if not events:
    message = "Error: No representative events matched the issue and requested filters."
    try:
        probes = json.loads((out / "probe_counts.json").read_text())["events"]
    except (OSError, json.JSONDecodeError, KeyError):
        probes = 0
    if probes:
        message += (f" It left out the issue's {probes} probe event(s) tagged diagnostic-run;"
                    " pass --include-probes to inspect them.")
    print(message, file=sys.stderr)
    raise SystemExit(1)
for event in events:
    event_id = str(event.get("id") or "")
    if not re.fullmatch(r"[A-Za-z0-9_-]+", event_id):
        print(f"Error: unsafe event ID in Sentry response: {event_id!r}", file=sys.stderr)
        raise SystemExit(1)
    path = out / f"event_{event_id}.json"
    path.write_text(json.dumps(event, indent=2) + "\n")
PY

for key in "${TAG_KEYS[@]}"; do
  explore_evidence "tags_${key}" "$SCOPE_QUERY" --field "$key" --field 'count()' \
    --sort='-count()' --limit 100 || true
done

python3 - "$OUT" "$INCLUDE_PROBES" "${TAG_KEYS[@]}" <<'PY'
import json
import sys

out, include_probes, tag_keys = sys.argv[1], sys.argv[2] == "true", sys.argv[3:]


def load(name):
    try:
        return json.load(open(f"{out}/{name}.json"))
    except (OSError, json.JSONDecodeError):
        return None


issue = load("issue")
events = load("events").get("data", [])
counts = load("counts")
probes = load("probe_counts")
scope = "events, probes included" if include_probes else "field events"
label = "Events Sentry retains, probes included" if include_probes else "Field events Sentry retains"
lifetime = "Sentry's lifetime events"
if not include_probes and probes is None:
    lifetime += ", which may include probes"
elif not include_probes and probes["events"]:
    lifetime += ", probes included"
print(f"Issue {issue.get('shortId')} — {issue.get('title')}")
print(f"  Status: {issue.get('status')}  Level: {issue.get('level')}")
if counts is None:
    print(f"  {label}: unavailable")
else:
    print(f"  {label}: {counts['events']}  Users: {counts['users']}")
    print(f"    First seen: {counts['firstSeen'] or 'none'}  Last seen: {counts['lastSeen'] or 'none'}")
print(f"  {lifetime}: {issue.get('count')}  Users: {issue.get('userCount')}")
print(f"    First seen: {issue.get('firstSeen')}  Last seen: {issue.get('lastSeen')}")
if not include_probes:
    if probes is None:
        print("  Probe events left out: unavailable")
    elif probes["events"]:
        print(f"  Probe events left out: {probes['events']} tagged diagnostic-run")
    else:
        print("  Probe events left out: 0")
print(f"  Output: {out}")
print()
print("Representative events:")
for event in events:
    entries = {entry["type"]: entry for entry in event.get("entries", [])}
    exc = ((entries.get("exception") or {}).get("data") or {}).get("values") or [{}]
    top = exc[0]
    print(
        f"  - {event.get('id')}  {event.get('dateCreated')}  "
        f"{top.get('type') or event.get('title')}: {(top.get('value') or '')[:80]}"
    )
print()
print(f"Tag distribution ({scope}):")
for key in tag_keys:
    values = load(f"tags_{key}")
    if values is None:
        print(f"  {key}: unavailable")
        continue
    if not values:
        print(f"  {key}: none")
        continue
    top = ", ".join(f"{row.get('value')} ({row.get('count')})" for row in values[:5])
    print(f"  {key}: {top}")
PY
