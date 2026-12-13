#!/bin/bash
# Close a PodHaven Sentry error issue or feedback item once its tracking work
# is done, then read it back and fail unless Sentry recorded the closure.
#
# Usage:
#   close_sentry_issue.sh ISSUE_ID (--commit SHA | --release VERSION | --next | --archive | --resolve)
#
#   ISSUE_ID           The numeric Sentry issue ID.
#   --commit SHA       A merged commit, given as its full SHA, fixes the error:
#                      resolve the issue in it, so only builds that contain the
#                      fix regress it. An already resolved issue is reopened
#                      first, since Sentry ignores the request otherwise. When a
#                      release already contains the commit, Sentry records the
#                      first such release instead, which the issue's newest
#                      resolution activity must attribute to the commit. If
#                      Sentry rejects the commit, the issue is resolved in the
#                      next release.
#   --release VERSION  Resolve the issue in that Sentry release, so only later
#                      releases regress it, such as to restore a resolution an
#                      event regressed. An already resolved issue is reopened
#                      first, as for --commit.
#   --next             The work closes without a fix commit, such as a
#                      stale-build recurrence: resolve the issue in the next
#                      release.
#   --archive          The error is accepted as expected behavior: archive the
#                      issue until it escalates, so the daily intake ignores it.
#   --resolve          Resolve the issue plainly, guarding no release: a
#                      feedback item whose work is done, since a feedback
#                      submission gets no later events, or a plain resolution
#                      being restored.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib.sh
source "${SCRIPT_DIR}/lib.sh"

USAGE="Usage: close_sentry_issue.sh ISSUE_ID (--commit SHA | --release VERSION | --next | --archive | --resolve)"
ISSUE_ID=""
MODE=""
COMMIT=""
RELEASE=""

usage_error() {
  echo "Error: $1" >&2
  echo "$USAGE" >&2
  exit 1
}

set_mode() {
  [[ -z "$MODE" ]] || usage_error "give exactly one of --commit, --release, --next, --archive, or --resolve."
  MODE="$1"
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --commit)
      [[ $# -ge 2 ]] || usage_error "--commit needs the merge commit's SHA."
      set_mode commit
      COMMIT="$2"
      shift 2
      ;;
    --release)
      [[ $# -ge 2 ]] || usage_error "--release needs the release version."
      set_mode release
      RELEASE="$2"
      shift 2
      ;;
    --next | --archive | --resolve)
      set_mode "${1#--}"
      shift
      ;;
    -h | --help)
      sed -n '2,30p' "$0"
      exit 0
      ;;
    -*)
      usage_error "unknown argument: $1"
      ;;
    *)
      [[ -z "$ISSUE_ID" ]] || usage_error "give one issue ID."
      ISSUE_ID="$1"
      shift
      ;;
  esac
done

[[ "$ISSUE_ID" =~ ^[0-9]+$ ]] || usage_error "give the numeric Sentry issue ID."
[[ -n "$MODE" ]] || usage_error "give exactly one of --commit, --release, --next, --archive, or --resolve."
if [[ "$MODE" == commit && ! "$COMMIT" =~ ^[0-9a-f]{40}$ ]]; then
  usage_error "--commit needs the full 40-character lowercase commit SHA."
fi
if [[ "$MODE" == release && ! "$RELEASE" =~ ^[^@[:space:]/-][^[:space:]/]*$ ]]; then
  usage_error "--release needs a release version without spaces or slashes that starts with neither @ nor -."
fi

require_sentry_auth
ISSUE="${SENTRY_ORG}/${ISSUE_ID}"

# Prints the issue's status, resolving commit, and resolving release, each of
# the last two "-" when Sentry recorded none.
read_status() {
  local issue_json
  issue_json="$(sentry_cmd issue view "$ISSUE" --fresh --json --fields id,status,statusDetails)" || {
    echo "Error: could not read Sentry issue ${ISSUE_ID}." >&2
    return 1
  }
  python3 -c '
import json, sys
try:
    issue = json.loads(sys.argv[1])
    status = issue["status"]
    details = issue.get("statusDetails") or {}
    commit = (details.get("inCommit") or {}).get("id") or "-"
    release = details.get("inRelease")
    print(status, commit, release if isinstance(release, str) and release else "-")
except (ValueError, KeyError, TypeError, AttributeError):
    sys.exit("Error: Sentry returned unreadable data for the issue.")
' "$issue_json"
}

# Prints the commit that the issue's newest resolution activity resolved it in,
# or nothing when that activity is no commit resolution.
last_commit_resolution() {
  local activity commit
  activity="$(mktemp)" || return
  if ! sentry_api_json "organizations/${SENTRY_ORG}/issues/${ISSUE_ID}/activities/" activity "$activity"; then
    rm -f "$activity"
    return 1
  fi
  commit="$(python3 -c '
import json, sys
with open(sys.argv[1]) as stream:
    rows = json.load(stream)["activity"]
states = {"set_resolved", "set_resolved_in_release", "set_resolved_in_commit",
          "set_resolved_by_age", "set_unresolved", "set_regression", "set_ignored"}
latest = next((row for row in rows if row.get("type") in states), {})
if latest.get("type") == "set_resolved_in_commit":
    print(((latest.get("data") or {}).get("commit") or {}).get("id") or "")
' "$activity")" || {
    rm -f "$activity"
    return 1
  }
  rm -f "$activity"
  echo "$commit"
}

STATE="$(read_status)"
read -r STATUS _ <<<"$STATE"
EXPECTED_COMMIT=""
REJECTED=0

if [[ "$STATUS" == resolved && ("$MODE" == commit || "$MODE" == release) ]]; then
  sentry_cmd issue unresolve "$ISSUE" >/dev/null
fi

case "$MODE" in
  commit)
    if sentry_cmd issue resolve "$ISSUE" --in "@commit:jubishop/podhaven@${COMMIT}" >/dev/null; then
      EXPECTED_COMMIT="$COMMIT"
    else
      echo "Sentry rejected commit ${COMMIT}; resolving in the next release instead." >&2
      REJECTED=1
      sentry_cmd issue resolve "$ISSUE" --in @next >/dev/null
    fi
    EXPECTED=resolved
    ;;
  release)
    sentry_cmd issue resolve "$ISSUE" --in "$RELEASE" >/dev/null
    EXPECTED=resolved
    ;;
  next)
    sentry_cmd issue resolve "$ISSUE" --in @next >/dev/null
    EXPECTED=resolved
    ;;
  archive)
    sentry_cmd issue archive "$ISSUE" --until auto >/dev/null
    EXPECTED=ignored
    ;;
  resolve)
    sentry_cmd issue resolve "$ISSUE" >/dev/null
    EXPECTED=resolved
    ;;
esac

STATE="$(read_status)"
read -r STATUS RECORDED_COMMIT RECORDED_RELEASE <<<"$STATE"
RECORDED_COMMIT="${RECORDED_COMMIT#-}"
RECORDED_RELEASE="${RECORDED_RELEASE#-}"
RESOLVED_RELEASE=""
if [[ -n "$EXPECTED_COMMIT" && "$STATUS" == resolved && "$RECORDED_COMMIT" != "$EXPECTED_COMMIT" && -n "$RECORDED_RELEASE" ]]; then
  if [[ "$(last_commit_resolution)" == "$EXPECTED_COMMIT" ]]; then
    RESOLVED_RELEASE="$RECORDED_RELEASE"
  fi
fi
if [[ "$STATUS" != "$EXPECTED" || (-n "$EXPECTED_COMMIT" && "$RECORDED_COMMIT" != "$EXPECTED_COMMIT" && -z "$RESOLVED_RELEASE") ||
  (-n "$RELEASE" && "$RECORDED_RELEASE" != "$RELEASE") ]]; then
  echo "Error: Sentry did not record the closure: issue ${ISSUE_ID} reads status ${STATUS}${RECORDED_COMMIT:+ in commit ${RECORDED_COMMIT}}${RECORDED_RELEASE:+ in release ${RECORDED_RELEASE}}." >&2
  exit 1
fi

case "$MODE" in
  commit)
    if [[ "$REJECTED" == 1 ]]; then
      echo "Sentry issue ${ISSUE_ID} is resolved in the next release, because Sentry rejected commit ${COMMIT}."
    elif [[ -n "$RESOLVED_RELEASE" ]]; then
      echo "Sentry issue ${ISSUE_ID} is resolved in release ${RESOLVED_RELEASE}, the first release that contains commit ${COMMIT}."
    else
      echo "Sentry issue ${ISSUE_ID} is resolved in commit ${COMMIT}."
    fi
    ;;
  release) echo "Sentry issue ${ISSUE_ID} is resolved in release ${RELEASE}." ;;
  next) echo "Sentry issue ${ISSUE_ID} is resolved in the next release." ;;
  archive) echo "Sentry issue ${ISSUE_ID} is archived until it escalates." ;;
  resolve) echo "Sentry issue ${ISSUE_ID} is resolved." ;;
esac
