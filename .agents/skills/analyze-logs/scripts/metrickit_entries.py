#!/usr/bin/env python3

"""Print the MetricKit diagnostics in a PodHaven NDJSON log, with their call stacks symbolicated.

For each diagnostic entry selected, it prints the time and line of the entry, then the diagnostic's metadata, such as
the build it happened in and its termination reason. The Sentry helper summarize_metrickit_diagnostic.py then prints
their call stacks: its "Diagnostic 1 of 2" is the entry printed here as "Diagnostic 1", and its --help explains the
rest. An entry's time is when the app received the diagnostic, usually in a later launch than the incident's. It names
by line each entry whose diagnostic the log lost, and prints one without readable call stacks unnumbered.

It also counts the payloads that the app skipped, and so never logged, because problem reports were off at some point
after their reporting period began. When no diagnostic matches, it lists the time and category of each one the log
holds.
"""

from __future__ import annotations

import argparse
import json
import re
import subprocess
import sys
import tempfile
import textwrap
from dataclasses import dataclass
from pathlib import Path
from typing import Any

from log_summary import METRICKIT_DIAGNOSTIC_KEY, TIME_FORMATS_HELP, format_timestamp, parse_time_arg

SUMMARIZER = Path(__file__).resolve().parents[3] / "scripts/sentry-cli/summarize_metrickit_diagnostic.py"
MESSAGE = re.compile(r"MetricKit (\w+) diagnostic received")
SKIP_MESSAGE = "Skipped a MetricKit payload from a time when problem reports were off"
# Each category the app logs, and the list a whole MXDiagnosticPayload keeps it in, in the order the summarizer
# numbers them. Without its final s, a list's name is a DiagnosticReport's key for one such diagnostic.
PAYLOAD_LISTS = {
    "crash": "crashDiagnostics",
    "hang": "hangDiagnostics",
    "cpuException": "cpuExceptionDiagnostics",
    "diskWriteException": "diskWriteExceptionDiagnostics",
    "appLaunch": "appLaunchDiagnostics",
    "memoryException": "memoryExceptionDiagnostics",
}
# A DiagnosticReport's times count seconds from 2001-01-01 UTC.
REFERENCE_DATE = 978_307_200


@dataclass(frozen=True)
class Entry:
    line: int
    timestamp_ms: int
    category: str
    diagnostic: dict[str, Any]
    metadata: dict[str, Any]

    def has_call_stacks(self) -> bool:
        """Report whether the diagnostic has a call stack tree. The summarizer rejects a payload when one lacks it."""
        tree = self.diagnostic.get("callStackTree")
        return isinstance(tree, dict) and any(isinstance(tree.get(key), list) for key in ("callStackThreads", "callStacks"))

    def __str__(self) -> str:
        return f"{self.category}: {format_timestamp(self.timestamp_ms)}, line {self.line}"


def split_metadata(category: str, logged: dict[str, Any]) -> tuple[dict[str, Any], dict[str, Any]]:
    """Return the logged diagnostic and what describes it. The app logs a whole DiagnosticReport; before it read those,
    it logged one diagnostic's jsonRepresentation(), which holds its own metadata."""
    diagnostic = logged.get(PAYLOAD_LISTS[category].removesuffix("s"))
    if not isinstance(diagnostic, dict):
        metadata = logged.get("diagnosticMetaData")
        return logged, metadata if isinstance(metadata, dict) else {}
    environment = logged.get("environment")
    metadata = dict(environment) if isinstance(environment, dict) else {}
    metadata.update((key, value) for key, value in diagnostic.items() if key != "callStackTree")
    try:
        begin, end = (format_timestamp(round((logged["timeRange"][key] + REFERENCE_DATE) * 1000))
                      for key in ("begin", "end"))
        metadata["timeRange"] = f"{begin} to {end}"
    except (KeyError, OverflowError, TypeError, ValueError):
        pass
    return diagnostic, metadata


def read_entries(path: Path) -> tuple[list[Entry], list[int], list[int]]:
    """Return the log's MetricKit diagnostics, the lines of the entries for one that hold none that can be read, and
    the lines of the entries for a payload the app skipped."""
    entries, unreadable, skipped = [], [], []
    with path.open(encoding="utf-8", errors="replace") as log:
        for number, line in enumerate(log, start=1):
            if SKIP_MESSAGE in line:
                skipped.append(number)
                continue
            # A cut line can lack either one, since the app writes an entry's keys in no fixed order.
            if not MESSAGE.search(line) and METRICKIT_DIAGNOSTIC_KEY not in line:
                continue
            try:
                record = json.loads(line)
                match = MESSAGE.fullmatch(record["message"])
                if match is None:
                    continue
                diagnostic = json.loads(record["metadata"][METRICKIT_DIAGNOSTIC_KEY])
                timestamp = int(record["timestamp"])
            except (KeyError, TypeError, ValueError):
                unreadable.append(number)
                continue
            if match[1] in PAYLOAD_LISTS and isinstance(diagnostic, dict):
                entries.append(Entry(number, timestamp, match[1], *split_metadata(match[1], diagnostic)))
            else:
                unreadable.append(number)
    return entries, unreadable, skipped


def summarize(entries: list[Entry], offline: bool) -> int:
    """Print the entries' call stacks and return the summarizer's exit status. One run for all of them downloads each
    build's debug file once, and a payload's lists tell it each diagnostic's kind."""
    payload: dict[str, list[dict[str, Any]]] = {}
    for entry in entries:
        payload.setdefault(PAYLOAD_LISTS[entry.category], []).append(entry.diagnostic)
    with tempfile.TemporaryDirectory(prefix="metrickit-entries-") as scratch:
        path = Path(scratch) / "metrickit-diagnostics.json"
        path.write_text(json.dumps(payload), encoding="utf-8")
        return subprocess.run([sys.executable, str(SUMMARIZER), *(["--offline"] if offline else []), str(path)],
                              check=False).returncode


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__, epilog=textwrap.fill(TIME_FORMATS_HELP, 100),
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("path", type=Path, help="log.ndjson or widget-log.ndjson")
    parser.add_argument("--around", type=parse_time_arg, metavar="TIME",
                        help="select only entries within --window-ms of this time")
    parser.add_argument("--window-ms", type=int, default=300_000, help="default: %(default)s")
    parser.add_argument("--category", action="append", choices=list(PAYLOAD_LISTS),
                        help="select only this category; repeatable")
    parser.add_argument("--offline", action="store_true", help="show offsets without looking up the app's dSYM")
    args = parser.parse_args()
    if not args.path.is_file():
        parser.error(f"no such log: {args.path}")

    entries, unreadable, skipped = read_entries(args.path)
    if skipped:
        print(f"The app skipped {len(skipped)} MetricKit payload{'s' if len(skipped) > 1 else ''}, whose diagnostics "
              "or exit counts this log lacks, because problem reports were off at some point after the reporting "
              "period began: " + ", ".join(f"line {line}" for line in skipped))
    if unreadable:
        print("Skipped entries without a readable diagnostic: " + ", ".join(f"line {line}" for line in unreadable))
    if not entries:
        print(f"{args.path} holds no MetricKit diagnostic")
        return 0
    selected = [entry for category in PAYLOAD_LISTS for entry in entries
                if entry.category == category and category in (args.category or PAYLOAD_LISTS)
                and (args.around is None or abs(entry.timestamp_ms - args.around) <= args.window_ms)]
    if not selected:
        print(f"{args.path} holds these MetricKit diagnostics, of which none match:")
        for entry in entries:
            print(f"  {entry}")
        return 0
    stacked = [entry for entry in selected if entry.has_call_stacks()]
    titled = [("Diagnostic without readable call stacks", entry) for entry in selected if not entry.has_call_stacks()]
    titled += [(f"Diagnostic {number}", entry) for number, entry in enumerate(stacked, start=1)]
    for title, entry in titled:
        print(f"{title}, {entry}")
        for key, value in entry.metadata.items():
            print(f"  {key}: {json.dumps(value, ensure_ascii=False)}")
    sys.stdout.flush()
    return summarize(stacked, args.offline) if stacked else 0


if __name__ == "__main__":
    raise SystemExit(main())
