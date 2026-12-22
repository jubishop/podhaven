from __future__ import annotations

import importlib.util
import json
import os
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
import unittest.mock

import hang_guard
import service_guard

SCRIPT = (
    Path(__file__).resolve().parents[2]
    / ".agents/scripts/sentry-cli/fetch_sentry_logs.sh"
)


class SentryLogFetchTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.root = Path(self.temporary.name)
        self.output = self.root / "output"
        self.calls = self.root / "calls.jsonl"
        self.fixture = self.root / "fixture.json"
        self.fake = self.root / "sentry"
        self.fake.write_text("""#!/usr/bin/env python3
import json
import os
import sys
from collections import Counter
from pathlib import Path

args = sys.argv[1:]
with open(os.environ["FETCH_TEST_CALLS"], "a") as stream:
    stream.write(json.dumps(args) + "\\n")
if args == ["auth", "status"]:
    sys.exit(int(os.environ.get("FETCH_TEST_AUTH", 0)))
fixture = json.loads(Path(os.environ["FETCH_TEST_FIXTURE"]).read_text())
assert args[0] == "explore" or args[:2] == ["log", "list"], args
query = args[args.index("--query") + 1].split()
if "logs" in fixture:
    logs = [log for log in fixture["logs"]
            if ("has:diagnostic-run" not in query or "diagnostic-run" in log)
            and ("!has:diagnostic-run" not in query or "diagnostic-run" not in log)]
    columns = [args[index + 1] for index, arg in enumerate(args)
               if arg == "--field" and args[index + 1] != "count()"]
    if args[0] == "log":
        rows = logs
    elif columns:
        groups = Counter(tuple(log[column] for column in columns) for log in logs)
        rows = [{**dict(zip(columns, key)), "count()": count} for key, count in groups.items()]
    else:
        rows = [{"count()": len(logs)}]
    payload = {"data": rows, "hasMore": False}
elif "has:diagnostic-run" in query:
    payload = fixture["probes"]
elif args[0] == "explore":
    cursor = args[args.index("--cursor") + 1] if "--cursor" in args else "first"
    payload = fixture["pages"][cursor]
else:
    payload = fixture["detail"]
if isinstance(payload, int):
    print("Fixture request failed", file=sys.stderr)
    sys.exit(payload)
print(json.dumps(payload))
""")
        self.fake.chmod(0o755)

    def fetch(
        self,
        query=None,
        pages=None,
        detail=None,
        period="6h",
        probes=None,
        logs=None,
        include_probes=False,
    ):
        fixture = (
            {"logs": logs}
            if logs is not None
            else {
                "pages": pages
                if pages is not None
                else {"first": {"data": [self.row("failed", 5)], "hasMore": False}},
                "detail": detail
                if detail is not None
                else {"data": [], "hasMore": False},
                "probes": probes
                if probes is not None
                else {"data": [{"count()": 0}], "hasMore": False},
            }
        )
        self.fixture.write_text(json.dumps(fixture))
        arguments = ["bash", str(SCRIPT), period, "--out", str(self.output)]
        if query is not None:
            arguments += ["--query", query]
        if include_probes:
            arguments.append("--include-probes")
        return hang_guard.run(
            arguments,
            capture_output=True,
            text=True,
            check=False,
            env={
                **os.environ,
                "SENTRY_BIN": str(self.fake),
                "FETCH_TEST_CALLS": str(self.calls),
                "FETCH_TEST_FIXTURE": str(self.fixture),
            },
        )

    @staticmethod
    def row(message, count):
        return {"severity": "error", "message": message, "count()": count}

    def requests(self):
        return [
            args
            for line in self.calls.read_text().splitlines()
            if (args := json.loads(line)) != ["auth", "status"]
        ]

    def read(self, filename):
        return json.loads((self.output / filename).read_text())

    def test_scope_filter_preserves_default_for_all_requests(self):
        query = "user.id:[one,two] trace:two"
        result = self.fetch(query=query)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            sorted(args[args.index("--query") + 1] for args in self.requests()),
            [
                f"!has:diagnostic-run {query} severity:[warn,error]",
                f"!has:diagnostic-run {query} severity:[warn,error]",
                f"has:diagnostic-run {query} severity:[warn,error]",
            ],
        )

    def test_quoted_message_does_not_select_severity(self):
        query = 'message:"severity:info"'
        result = self.fetch(query=query)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("severity:[warn,error]", self.read("coverage.json")["query"])

    def test_explicit_severity_is_preserved(self):
        query = "severity:[info,debug] user.id:one"
        result = self.fetch(query=query)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            self.read("coverage.json")["query"], f"!has:diagnostic-run {query}"
        )

    FIELD_LOG = {"severity": "error", "message": "failed"}
    PROBE_LOG = {"severity": "warn", "message": "controlled", "diagnostic-run": "run-1"}

    def test_probe_logs_are_left_out_and_counted(self):
        result = self.fetch(logs=[self.FIELD_LOG, self.PROBE_LOG, self.PROBE_LOG])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.read("summary.json")["data"], [self.row("failed", 1)])
        self.assertEqual(self.read("detail.json")["data"], [self.FIELD_LOG])
        coverage = self.read("coverage.json")
        self.assertEqual(coverage["counts_by_severity"], {"error": 1})
        self.assertEqual(coverage["detail"], "complete")
        self.assertEqual(coverage["probes"], "excluded")
        self.assertEqual(coverage["probe_logs_left_out"], 2)
        self.assertIn("Probe logs left out: 2", result.stdout)

    def test_probe_logs_are_fetched_on_request(self):
        result = self.fetch(
            logs=[self.FIELD_LOG, self.PROBE_LOG], include_probes=True
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.read("detail.json")["data"]), 2)
        coverage = self.read("coverage.json")
        self.assertEqual(coverage["counts_by_severity"], {"error": 1, "warn": 1})
        self.assertEqual(coverage["query"], "severity:[warn,error]")
        self.assertEqual(coverage["probes"], "included")
        self.assertNotIn("probe_logs_left_out", coverage)
        self.assertEqual(len(self.requests()), 2)
        self.assertIn("Probe logs: included", result.stdout)

    def test_failed_probe_count_retains_field_coverage_but_fails(self):
        failures = (1, {"data": [{"count()": "2"}], "hasMore": False}, {"data": []})
        for index, probes in enumerate(failures):
            with self.subTest(probes=probes):
                self.output = self.root / f"output-{index}"
                result = self.fetch(probes=probes)
                self.assertNotEqual(result.returncode, 0)
                coverage = self.read("coverage.json")
                self.assertEqual(coverage["summary"], "complete")
                self.assertEqual(coverage["counts_by_severity"], {"error": 5})
                self.assertIsNone(coverage["probe_logs_left_out"])
                self.assertIn("Probe logs left out: unavailable", result.stdout)

    def test_all_aggregate_pages_share_a_fixed_window_with_detail(self):
        result = self.fetch(
            pages={
                "first": {
                    "data": [self.row("first", 5)],
                    "hasMore": True,
                    "nextCursor": "0:100:0",
                },
                "0:100:0": {"data": [self.row("second", 7)], "hasMore": False},
            }
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        summary = self.read("summary.json")
        self.assertEqual(summary["data"], [self.row("second", 7), self.row("first", 5)])
        self.assertFalse(summary["hasMore"])
        periods = {args[args.index("--period") + 1] for args in self.requests()}
        self.assertEqual(len(periods), 1)
        start, end = next(iter(periods)).split("..")
        self.assertEqual(
            datetime.fromisoformat(end) - datetime.fromisoformat(start),
            timedelta(hours=6),
        )
        coverage = self.read("coverage.json")
        self.assertEqual(coverage["summary"], "complete")
        self.assertEqual(coverage["counts_by_severity"], {"error": 12})

    def test_missing_cursor_reports_partial_counts_and_fails(self):
        result = self.fetch(
            pages={
                "first": {"data": [self.row("first", 5)], "hasMore": True},
            }
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.read("coverage.json")["summary"], "partial")
        self.assertEqual(self.read("summary.json")["data"], [self.row("first", 5)])
        self.assertIn("cursor", result.stderr.lower())

    def test_repeated_cursor_cannot_loop_or_claim_completeness(self):
        result = self.fetch(
            pages={
                "first": {
                    "data": [self.row("first", 5)],
                    "hasMore": True,
                    "nextCursor": "repeat",
                },
                "repeat": {
                    "data": [self.row("second", 7)],
                    "hasMore": True,
                    "nextCursor": "repeat",
                },
            }
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.read("coverage.json")["summary"], "partial")
        self.assertIn("cursor", result.stderr.lower())

    def test_failed_page_retains_partial_counts(self):
        result = self.fetch(
            pages={
                "first": {
                    "data": [self.row("first", 5)],
                    "hasMore": True,
                    "nextCursor": "next-page",
                },
                "next-page": 1,
            }
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.read("coverage.json")["summary"], "partial")
        self.assertEqual(self.read("summary.json")["data"], [self.row("first", 5)])

    def test_missing_pagination_metadata_is_not_complete(self):
        result = self.fetch(pages={"first": {"data": [self.row("first", 5)]}})
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.read("coverage.json")["summary"], "partial")

    def test_duplicate_groups_are_not_double_counted(self):
        result = self.fetch(
            pages={
                "first": {
                    "data": [self.row("first", 5)],
                    "hasMore": True,
                    "nextCursor": "next-page",
                },
                "next-page": {"data": [self.row("first", 5)], "hasMore": False},
            }
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.read("coverage.json")["counts_by_severity"], {"error": 5})

    def test_detail_sample_does_not_reduce_aggregate_counts(self):
        result = self.fetch(detail={"data": [self.row("failed", 1)], "hasMore": True})
        self.assertEqual(result.returncode, 0, result.stderr)
        coverage = self.read("coverage.json")
        self.assertEqual(coverage["summary"], "complete")
        self.assertEqual(coverage["detail"], "sample")
        self.assertEqual(coverage["counts_by_severity"], {"error": 5})

    def test_help_prints_the_whole_header_without_code(self):
        result = hang_guard.run(
            ["bash", str(SCRIPT), "--help"], capture_output=True, text=True, check=False
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("START..END", result.stdout)
        self.assertIn("Requires:", result.stdout)
        self.assertNotIn("#!", result.stdout)
        self.assertNotIn("set -euo pipefail", result.stdout)

    def test_bounded_range_is_the_window_for_every_request(self):
        period = "2026-11-17T00:00:00-08:00..2026-11-18T00:00:00-08:00"
        result = self.fetch(period=period)
        self.assertEqual(result.returncode, 0, result.stderr)
        for args in self.requests():
            self.assertEqual(args[args.index("--period") + 1], period)
        self.assertEqual(self.read("coverage.json")["period"], period)

    def test_failed_detail_retains_complete_summary_but_fails(self):
        result = self.fetch(detail=1)
        self.assertNotEqual(result.returncode, 0)
        coverage = self.read("coverage.json")
        self.assertEqual(coverage["summary"], "complete")
        self.assertEqual(coverage["detail"], "unavailable")

    def test_missing_authentication_stops_before_any_request(self):
        with unittest.mock.patch.dict(os.environ, FETCH_TEST_AUTH="1"):
            result = self.fetch()
        self.assertEqual(result.returncode, 1)
        self.assertIn("auth required", result.stderr)
        self.assertEqual(self.requests(), [])
        self.assertFalse(self.output.exists())

    def test_missing_cli_stops_with_how_to_install_it(self):
        environment = {key: value for key, value in os.environ.items() if key != "SENTRY_BIN"}
        result = hang_guard.run(["bash", str(SCRIPT), "6h", "--out", str(self.output)], capture_output=True,
                                text=True, check=False, env={**environment, "PATH": "/usr/bin:/bin"})
        self.assertEqual(result.returncode, 127)
        self.assertIn("sentry CLI is required", result.stderr)

    def test_missing_output_folder_fails_before_any_request(self):
        result = hang_guard.run(["bash", str(SCRIPT), "6h"], capture_output=True, text=True, check=False)
        self.assertEqual(result.returncode, 1)
        self.assertIn("--out DIR", result.stderr)

    def test_a_filter_window_is_a_total_duration(self):
        spec = importlib.util.spec_from_file_location("filter_sentry_logs", SCRIPT.with_name("filter_sentry_logs.py"))
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        center = 1_000_000
        rows = [{"timestamp_precise": str((center + offset) * 1_000_000)} for offset in (-600_000, 600_000, 600_001)]
        self.assertEqual(module.filter_rows(rows, center, 1_200_000), rows[:2])


if __name__ == "__main__":
    unittest.main()
