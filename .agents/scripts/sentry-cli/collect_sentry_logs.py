#!/usr/bin/env python3

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from collections import Counter
from datetime import datetime, timedelta, timezone
from pathlib import Path
from urllib.parse import urlencode

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "bin"))
import _sentry  # noqa: E402

GROUP_FIELDS = ["severity", "subsystem", "category", "message"]
DETAIL_FIELDS = [
    "timestamp",
    *GROUP_FIELDS,
    "release",
    "environment",
    "user.id",
    "logSessionID",
    "trace",
]
DEFAULT_SEVERITY = "severity:[warn,error,fatal]"
PRINTED_PATTERNS = 50
# Printed releases drop this, so one from another build, such as a probe's, shows its bundle ID.
APP_RELEASE = "com.artisanalsoftware.PodHaven@"

# What varies between messages from one log call: quoted text, URLs, UUIDs, and numbers.
VALUE = re.compile(
    r"\"[^\"]*\"|https?://\S+"
    r"|\b[0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12}\b"
    r"|0x[0-9A-Fa-f]+|\d+(?:\.\d+)*"
)

# Logs with this attribute come from the controlled bin/sentry-*-smoke probes, not the field.
PROBE_FILTER = "has:diagnostic-run"


def effective_query(query: str) -> str:
    query = query.strip()
    unquoted = re.sub(r"\"(?:\\.|[^\"\\])*\"", " ", query)
    if re.search(r"\bOR\b", unquoted, re.IGNORECASE):
        query = f"({query})"
    if re.search(r"(?:^|[\s(])!?(?:severity|level|severity_number):", unquoted):
        return query
    return f"{query} {DEFAULT_SEVERITY}".strip()


def fixed_period(value: str) -> str:
    duration = re.fullmatch(r"([1-9][0-9]*)([smhdw])", value.strip())
    if duration:
        seconds = {"s": 1, "m": 60, "h": 3600, "d": 86400, "w": 604800}
        end = datetime.now(timezone.utc)
        start = end - timedelta(seconds=int(duration[1]) * seconds[duration[2]])
    else:
        bounds = value.split("..")
        if len(bounds) != 2 or not all(bounds):
            raise ValueError(
                "Use a positive duration (12h, 2d, 1w) or a bounded ISO datetime range"
            )
        start, end = (
            datetime.fromisoformat(bound.replace("Z", "+00:00")) for bound in bounds
        )
        if start.tzinfo is None or end.tzinfo is None:
            raise ValueError(
                "ISO datetime range boundaries must include timezone offsets"
            )
        if start >= end:
            raise ValueError("The time window must end after it starts")
    return f"{start.isoformat()}..{end.isoformat()}"


def run(command: list[str]) -> object:
    result = subprocess.run(
        command,
        capture_output=True,
        text=True,
        check=False,
        env={**os.environ, "SENTRY_NO_CACHE": "1"},
    )
    if result.stderr:
        print(result.stderr, file=sys.stderr, end="")
    if result.returncode:
        raise ValueError(f"Sentry {command[1]} failed (exit {result.returncode})")
    return json.loads(result.stdout)


def request(command: list[str]) -> dict:
    payload = run(command)
    if (
        not isinstance(payload, dict)
        or not isinstance(payload.get("data"), list)
        or not all(isinstance(row, dict) for row in payload["data"])
    ):
        raise TypeError("Sentry returned an invalid data envelope")
    return payload


def require_unsampled(sentry: str, target: str, query: str, period: str) -> None:
    """Fail when Sentry would estimate the counts from a sample, which only its API says."""
    organization, project = target.split("/")
    start, end = period.split("..")
    parameters = urlencode(
        {
            "dataset": "logs",
            "field": "count()",
            "query": query,
            "projectSlug": project,
            "start": start,
            "end": end,
        }
    )
    response = run(
        [sentry, "api", f"organizations/{organization}/events/?{parameters}", "--json"]
    )
    if not isinstance(response, dict) or response.get("status") != 200:
        raise ValueError("Sentry rejected the query or window")
    try:
        scanned = response["body"]["meta"]["dataScanned"]
    except (KeyError, TypeError):
        scanned = None
    if scanned == "partial":
        raise ValueError(
            "Sentry has only a sample of this window's logs, so its counts would be"
            " estimates. It keeps logs for 30 days: start the window within them."
        )
    if scanned != "full":
        raise ValueError("Sentry didn't say whether it sampled this window's logs")


def pattern_key(row: dict) -> tuple:
    headline = (row.get("message") or "").split("\n", 1)[0]
    return (
        row.get("severity"),
        row.get("subsystem"),
        row.get("category"),
        VALUE.sub("#", headline),
    )


def number_patterns(groups: list[dict], entries: list[dict]) -> list[dict]:
    """Group the counted messages into patterns, most frequent first, and number every row's."""
    members: dict[tuple, list[dict]] = {}
    for row in groups:
        members.setdefault(pattern_key(row), []).append(row)
    seen: dict[tuple, list[dict]] = {}
    for row in entries:
        seen.setdefault(pattern_key(row), []).append(row)
    ranked = sorted(
        members.items(), key=lambda item: -sum(row["count()"] for row in item[1])
    )
    patterns = []
    for number, (key, rows) in enumerate(ranked, start=1):
        severity, subsystem, category, text = key
        found = seen.get(key, [])
        for row in [*rows, *found]:
            row["pattern"] = number
        times = sorted(row["timestamp"] for row in found if row.get("timestamp"))
        patterns.append(
            {
                "pattern": number,
                "count": sum(row["count()"] for row in rows),
                "severity": severity,
                "subsystem": subsystem,
                "category": category,
                "text": text,
                "messages": len(rows),
                "users": len({row["user.id"] for row in found if row.get("user.id")}),
                "releases": dict(
                    Counter(
                        row["release"] for row in found if row.get("release")
                    ).most_common()
                ),
                "first": times[0] if times else None,
                "last": times[-1] if times else None,
                "example": max(rows, key=lambda row: row["count()"])["message"],
            }
        )
    return patterns


def print_patterns(patterns: list[dict], coverage: dict) -> None:
    if not patterns:
        return
    source = {
        "complete": "every entry",
        "sample": f"the {coverage['detail_rows']} sampled entries",
    }.get(coverage["detail"], "no entries")
    print(f"\nPatterns, with users, releases, and dates from {source}:")
    for pattern in patterns[:PRINTED_PATTERNS]:
        releases = ",".join(
            name.removeprefix(APP_RELEASE) for name in pattern["releases"]
        )
        first, last = ((pattern[end] or "?")[:10] for end in ("first", "last"))
        line = (
            f"{pattern['pattern']}. {pattern['count']}x {pattern['severity'] or 'unknown'}"
            f" {pattern['subsystem']}/{pattern['category']}: {pattern['text'][:160]}"
            f" [messages={pattern['messages']} users={pattern['users']}"
            f" releases={releases or '?'} {first}..{last}]"
        )
        print(_sentry.oneline(line))
    if len(patterns) > PRINTED_PATTERNS:
        print(f"{len(patterns) - PRINTED_PATTERNS} more are in patterns.json")


def main() -> int:
    parser = argparse.ArgumentParser(
        description="Collect complete log counts and a detail sample"
    )
    parser.add_argument("--sentry", required=True)
    parser.add_argument("--target", required=True)
    parser.add_argument("--period", required=True)
    parser.add_argument("--out", type=Path, required=True)
    parser.add_argument("--query", default="")
    parser.add_argument("--include-probes", action="store_true")
    args = parser.parse_args()
    rows: dict[tuple, dict] = {}
    detail: dict | None = None
    query = effective_query(args.query)
    coverage = {
        "target": args.target,
        "requested_period": args.period,
        "query": query if args.include_probes else f"!{PROBE_FILTER} {query}",
        "summary": "partial",
        "detail": "unavailable",
        "summary_pages": 0,
        "detail_rows": 0,
        "probes": "included" if args.include_probes else "excluded",
    }
    if not args.include_probes:
        coverage["probe_logs_left_out"] = None
    try:
        coverage["period"] = fixed_period(args.period)
        window = ["--period", coverage["period"], "--fresh", "--json"]
        common = ["--limit", "1000", "--query", coverage["query"], *window]
        explore = [args.sentry, "explore", args.target, "--dataset", "logs"]
        require_unsampled(
            args.sentry, args.target, coverage["query"], coverage["period"]
        )
        command = [
            *explore,
            *(f"--field={field}" for field in [*GROUP_FIELDS, "count()"]),
            # Sentry's pages repeat and drop groups that tie in the order it uses otherwise.
            "--sort=message",
            *common,
        ]
        cursor = "first"
        seen_cursors = set()
        while True:
            page = request([*command, "--cursor", cursor])
            coverage["summary_pages"] += 1
            for row in page["data"]:
                if (
                    any(
                        field not in row
                        or not isinstance(row[field], (str, type(None)))
                        for field in GROUP_FIELDS
                    )
                    or type(row.get("count()")) is not int
                    or row["count()"] < 0
                ):
                    raise ValueError("Sentry returned an invalid aggregate row")
                key = tuple(row[field] for field in GROUP_FIELDS)
                if key in rows:
                    raise ValueError(
                        "Aggregate pages repeated a group; counts may have changed during retrieval"
                    )
                rows[key] = row
            if type(page.get("hasMore")) is not bool:
                raise ValueError("Sentry omitted aggregate pagination metadata")
            if not page["hasMore"]:
                coverage["summary"] = "complete"
                break
            cursor = page.get("nextCursor")
            if (
                not isinstance(cursor, str)
                or not cursor
                or cursor == "first"
                or cursor in seen_cursors
            ):
                raise ValueError(
                    "Sentry returned a missing or repeated aggregate cursor"
                )
            seen_cursors.add(cursor)

        detail = request(
            [
                *explore,
                *(f"--field={field}" for field in DETAIL_FIELDS),
                "--sort=-timestamp",
                *common,
            ]
        )
        entries = Counter(
            tuple(row.get(field) for field in GROUP_FIELDS) for row in detail["data"]
        )
        coverage["detail_rows"] = len(detail["data"])
        coverage["detail"] = (
            "complete"
            if entries == {key: row["count()"] for key, row in rows.items()}
            else "sample"
        )

        if not args.include_probes:
            probes = request(
                [
                    *explore,
                    "--field=count()",
                    "--query",
                    f"{PROBE_FILTER} {query}",
                    *window,
                ]
            )["data"]
            if (
                len(probes) != 1
                or type(probes[0].get("count()")) is not int
                or probes[0]["count()"] < 0
            ):
                raise ValueError("Sentry returned an invalid probe log count")
            coverage["probe_logs_left_out"] = probes[0]["count()"]
    except (OSError, ValueError, TypeError, OverflowError) as error:
        coverage["error"] = str(error)
        print(f"Error: {error}", file=sys.stderr)
    finally:
        counts = Counter()
        for row in rows.values():
            counts[row["severity"] or "unknown"] += row["count()"]
        coverage["counts_by_severity"] = dict(counts)
        patterns = number_patterns(
            list(rows.values()), detail["data"] if detail else []
        )
        partial = coverage["summary"] != "complete"
        outputs = {
            "patterns": {"data": patterns, "hasMore": partial},
            "summary": {
                "data": sorted(rows.values(), key=lambda row: -row["count()"]),
                "hasMore": partial,
            },
            "coverage": coverage,
        }
        if detail:
            outputs["detail"] = detail
        for name, output in outputs.items():
            (args.out / f"{name}.json").write_text(json.dumps(output, indent=2) + "\n")

    print(f"Aggregate coverage: {coverage['summary']} ({len(rows)} groups)")
    print(f"Detail coverage: {coverage['detail']} ({coverage['detail_rows']} entries)")
    if args.include_probes:
        print("Probe logs: included")
    elif coverage["probe_logs_left_out"] is None:
        print("Probe logs left out: unavailable")
    else:
        print(
            f"Probe logs left out: {coverage['probe_logs_left_out']} tagged diagnostic-run;"
            " pass --include-probes to fetch them"
        )
    print(f"Output: {args.out}")
    print_patterns(patterns, coverage)
    return 1 if "error" in coverage else 0


if __name__ == "__main__":
    sys.exit(main())
