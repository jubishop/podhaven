"""The Sentry API calls that .agents/scripts/sentry-cli/collect_sentry_logs.py and the bin/sentry-*-smoke commands
share, made through the sentry CLI."""

import json
import os
import subprocess
import sys
from urllib.parse import urlencode


def api(endpoint, *, sentry="sentry"):
    """Return the body of Sentry's answer, never a cached one, or fail with its reason."""
    # The CLI exits nonzero for an HTTP error, after printing the response.
    result = subprocess.run([sentry, "api", endpoint, "--json"], capture_output=True, text=True, check=False,
                            env={**os.environ, "SENTRY_NO_CACHE": "1"})
    if result.stderr:
        print(result.stderr, file=sys.stderr, end="")
    try:
        response = json.loads(result.stdout)
        status, body = response["status"], response["body"]
    except (ValueError, KeyError, TypeError):
        raise ValueError(f"sentry api failed (exit {result.returncode})") from None
    if status != 200:
        reason = body.get("detail") if isinstance(body, dict) else None
        raise ValueError(f"Sentry returned HTTP {status}: {reason or 'no reason given'}")
    return body


def search_logs(target, start, end, query, fields, *, sort=None, offset=0, sentry="sentry"):
    """Return up to 1000 rows, from offset on, of an organization/project target's logs that match the query between
    two ISO times, or fail when Sentry may have searched only a sample of them."""
    organization, project = target.split("/")
    parameters = {
        "dataset": "logs", "projectSlug": project, "start": start, "end": end, "query": query, "field": fields,
        "per_page": 1000, "cursor": f"0:{offset}:0",
        # Otherwise Sentry may sample any window. `sentry explore` can't ask for this or tell.
        "sampling": "HIGHEST_ACCURACY",
    }
    if sort:
        parameters["sort"] = sort
    body = api(f"organizations/{organization}/events/?{urlencode(parameters, doseq=True)}", sentry=sentry)
    try:
        rows, scanned = body["data"], body["meta"].get("dataScanned")
    except (KeyError, TypeError, AttributeError):
        rows = scanned = None
    if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
        raise ValueError("Sentry returned an invalid data envelope")
    if scanned == "partial":
        raise ValueError("Sentry scanned only a sample of this window's logs, so it may have missed some, and its "
                         "counts would be estimates. It always does when a window starts more than 30 days back; "
                         "otherwise, try again later.")
    if scanned != "full":
        raise ValueError("Sentry didn't say whether it sampled this window's logs")
    return rows
