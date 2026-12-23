#!/bin/bash
# Integration test for PodHaven's Sentry structured-log helpers.
# Requires Sentry auth (~/.sentryclirc or SENTRY_AUTH_TOKEN) and network.

set -euo pipefail

SENTRY_CLI="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FETCH_LOGS="${SENTRY_CLI}/fetch_sentry_logs.sh"
FILTER_LOGS="${SENTRY_CLI}/filter_sentry_logs.py"

TMP="$(mktemp -d /tmp/podhaven_sentry_test.XXXXXX)"
trap 'rm -rf "$TMP"' EXIT

echo "=== fetch_sentry_logs ==="
bash "$FETCH_LOGS" 7d --out "$TMP/logs" --query 'severity:[warn,error]' >/dev/null
test -f "$TMP/logs/detail.json"
python3 -c "import json; coverage = json.load(open('$TMP/logs/coverage.json')); assert coverage['probes'] == 'excluded' and type(coverage['probe_logs_left_out']) is int"
python3 -c "import json; pattern = json.load(open('$TMP/logs/patterns.json'))['data'][0]; assert pattern['users'] and pattern['releases'] and pattern['last']"
AROUND_MS="$(python3 -c "import json; row=json.load(open('$TMP/logs/detail.json'))['data'][0]; print(int(float(row['timestamp_precise']) // 1_000_000))")"
python3 "$FILTER_LOGS" --input "$TMP/logs/detail.json" \
  --output "$TMP/logs/filtered.json" --around-ms "$AROUND_MS" \
  --window-ms 1200000 --oneline >/dev/null
python3 -c "import json; assert json.load(open('$TMP/logs/filtered.json'))['data']"
echo "PASS: fetch_sentry_logs"
