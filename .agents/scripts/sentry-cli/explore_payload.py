#!/usr/bin/env python3

"""Validate a sentry explore --json response and emit one issue bundle file's payload.

Kind `tags_<key>` groups by the tag and emits its values and counts. Any other
kind is an aggregate over the matched events and emits their events, users,
and first and last seen.
"""

import json
import sys


def payload(response, kind):
    rows = response.get("data") if isinstance(response, dict) else None
    if not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows):
        raise ValueError("expected a data list of objects")
    if any(type(row.get("count()")) is not int for row in rows):
        raise ValueError("expected an integer count()")
    if kind.startswith("tags_"):
        key = kind.removeprefix("tags_")
        if any(key not in row or not isinstance(row[key], (str, type(None))) for row in rows):
            raise ValueError(f"expected a {key} value in each row")
        return [{"value": row[key], "count": row["count()"]} for row in rows if row.get(key)]
    if len(rows) > 1:
        raise ValueError("expected one aggregate row")
    row = rows[0] if rows else {"count()": 0, "count_unique(user)": 0}
    if type(row.get("count_unique(user)")) is not int:
        raise ValueError("expected an integer count_unique(user)")
    seen = [row.get("min(timestamp)"), row.get("max(timestamp)")] if row["count()"] else [None, None]
    if row["count()"] and not all(isinstance(value, str) for value in seen):
        raise ValueError("expected first and last seen timestamps")
    return {"events": row["count()"], "users": row["count_unique(user)"],
            "firstSeen": seen[0], "lastSeen": seen[1]}


def main():
    kind = sys.argv[1]
    try:
        body = payload(json.load(sys.stdin), kind)
    except (json.JSONDecodeError, UnicodeDecodeError):
        print(f"Error: {kind}: invalid JSON in Sentry explore response", file=sys.stderr)
        return 1
    except ValueError as error:
        print(f"Error: {kind}: {error}", file=sys.stderr)
        return 1
    print(json.dumps(body, indent=2))
    return 0


if __name__ == "__main__":
    sys.exit(main())
