from __future__ import annotations

import importlib.util
import json
import os
import tempfile
import unittest
from datetime import datetime, timedelta
from pathlib import Path
import unittest.mock
from urllib.parse import parse_qs, urlsplit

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
from urllib.parse import parse_qs, urlsplit

args = sys.argv[1:]
with open(os.environ["FETCH_TEST_CALLS"], "a") as stream:
    stream.write(json.dumps(args) + "\\n")
if args == ["auth", "status"]:
    sys.exit(int(os.environ.get("FETCH_TEST_AUTH", 0)))
fixture = json.loads(Path(os.environ["FETCH_TEST_FIXTURE"]).read_text())
assert args[0] == "api" and os.environ.get("SENTRY_NO_CACHE") == "1", args
values = parse_qs(urlsplit(args[1]).query)
query, fields = values["query"][0].split(), values["field"]
offset = int(values["cursor"][0].split(":")[1])
kind = "probes" if "has:diagnostic-run" in query else "groups" if "count()" in fields else "detail"
if "logs" in fixture:
    logs = [log for log in fixture["logs"]
            if (kind != "probes" or "diagnostic-run" in log)
            and ("!has:diagnostic-run" not in query or "diagnostic-run" not in log)]
    columns = [field for field in fields if field != "count()"]
    if kind == "detail":
        rows = [{column: log.get(column) for column in columns} for log in logs]
    elif kind == "groups":
        groups = Counter(tuple(log.get(column) for column in columns) for log in logs)
        rows = [{**dict(zip(columns, key)), "count()": count} for key, count in groups.items()][offset:]
    else:
        rows = [{"count()": len(logs)}]
elif kind == "groups":
    pages = fixture["pages"]
    while pages and offset:
        offset -= len(pages.pop(0))
    rows = pages[0] if pages else []
else:
    rows = fixture[kind]
if isinstance(rows, int):
    print("Fixture request failed", file=sys.stderr)
    sys.exit(rows)
if fixture["rejected"]:
    print(json.dumps({"status": 400, "body": {"detail": fixture["rejected"]}}))
    sys.exit(60)
# Like Sentry when it is busy, samples every request that doesn't ask for all the logs.
full = values.get("sampling") == ["HIGHEST_ACCURACY"]
print(json.dumps({"status": 200, "body": {"data": rows, "meta": {
    "dataScanned": fixture["scanned"].get(kind, "full") if full else "partial"}}}))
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
        scanned=None,
        rejected=None,
    ):
        fixture = {"scanned": scanned or {}, "rejected": rejected} | (
            {"logs": logs}
            if logs is not None
            else {
                "pages": pages if pages is not None else [[self.row("failed", 5)]],
                "detail": detail if detail is not None else [],
                "probes": probes if probes is not None else [{"count()": 0}],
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
        return {
            "severity": "error",
            "subsystem": "Play",
            "category": "manager",
            "message": message,
            "count()": count,
        }

    def requests(self):
        """Each request's query and window."""
        requests = []
        for line in self.calls.read_text().splitlines():
            args = json.loads(line)
            if args[0] == "api":
                values = parse_qs(urlsplit(args[1]).query)
                requests.append((values["query"][0], f"{values['start'][0]}..{values['end'][0]}"))
        return requests

    def counts(self):
        return {row["message"]: row["count()"] for row in self.read("summary.json")["data"]}

    def read(self, filename):
        return json.loads((self.output / filename).read_text())

    def test_scope_filter_preserves_default_for_all_requests(self):
        query = "user.id:[one,two] trace:two"
        result = self.fetch(query=query)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            sorted(query for query, _ in self.requests()),
            [
                f"!has:diagnostic-run {query} severity:[warn,error,fatal]",
                f"!has:diagnostic-run {query} severity:[warn,error,fatal]",
                f"!has:diagnostic-run {query} severity:[warn,error,fatal]",
                f"has:diagnostic-run {query} severity:[warn,error,fatal]",
            ],
        )

    def test_added_filters_bind_a_whole_or_query(self):
        for index, (query, effective) in enumerate((
            ("user.id:one OR user.id:two", "(user.id:one OR user.id:two) severity:[warn,error,fatal]"),
            ("user.id:one OR severity:error", "(user.id:one OR severity:error)"),
            ('message:"this OR that"', 'message:"this OR that" severity:[warn,error,fatal]'),
            ("message:*isn't* OR message:*won't*", "(message:*isn't* OR message:*won't*) severity:[warn,error,fatal]"),
        )):
            with self.subTest(query=query):
                self.output = self.root / f"output-{index}"
                self.assertEqual(self.fetch(query=query).returncode, 0)
                self.assertEqual(self.read("coverage.json")["query"], f"!has:diagnostic-run {effective}")

    def test_quoted_message_does_not_select_severity(self):
        query = 'message:"severity:info"'
        result = self.fetch(query=query)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("severity:[warn,error,fatal]", self.read("coverage.json")["query"])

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
        self.assertEqual(self.counts(), {"failed": 1})
        self.assertEqual([row["message"] for row in self.read("detail.json")["data"]], ["failed"])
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
        self.assertEqual(coverage["query"], "severity:[warn,error,fatal]")
        self.assertEqual(coverage["probes"], "included")
        self.assertNotIn("probe_logs_left_out", coverage)
        self.assertFalse([query for query, _ in self.requests() if "diagnostic-run" in query])
        self.assertIn("Probe logs: included", result.stdout)

    def test_failed_probe_count_retains_field_coverage_but_fails(self):
        failures = (1, [{"count()": "2"}], [])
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
        result = self.fetch(pages=[[self.row("first", 5)], [self.row("second", 7)]])
        self.assertEqual(result.returncode, 0, result.stderr)
        summary = self.read("summary.json")
        self.assertEqual(list(self.counts().items()), [("second", 7), ("first", 5)])
        self.assertFalse(summary["hasMore"])
        periods = {period for _, period in self.requests()}
        self.assertEqual(len(periods), 1)
        start, end = next(iter(periods)).split("..")
        self.assertEqual(
            datetime.fromisoformat(end) - datetime.fromisoformat(start),
            timedelta(hours=6),
        )
        coverage = self.read("coverage.json")
        self.assertEqual(coverage["summary"], "complete")
        self.assertEqual(coverage["counts_by_severity"], {"error": 12})

    def test_failed_page_retains_partial_counts(self):
        result = self.fetch(pages=[[self.row("first", 5)], 1])
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.read("coverage.json")["summary"], "partial")
        self.assertEqual(self.counts(), {"first": 5})

    def test_duplicate_groups_are_not_double_counted(self):
        result = self.fetch(pages=[[self.row("first", 5)], [self.row("first", 5)]])
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.read("coverage.json")["counts_by_severity"], {"error": 5})

    def test_detail_sample_does_not_reduce_aggregate_counts(self):
        result = self.fetch(detail=[self.row("failed", 1)])
        self.assertEqual(result.returncode, 0, result.stderr)
        coverage = self.read("coverage.json")
        self.assertEqual(coverage["summary"], "complete")
        self.assertEqual(coverage["detail"], "sample")
        self.assertEqual(coverage["counts_by_severity"], {"error": 5})

    def test_detail_that_repeats_one_entry_and_drops_another_is_a_sample(self):
        result = self.fetch(
            pages=[[self.row("one", 1), self.row("two", 1)]],
            detail=[self.log("one", "a", 1), self.log("one", "a", 1)],
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.read("coverage.json")["detail"], "sample")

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
        self.assertEqual({window for _, window in self.requests()}, {period})
        self.assertEqual(self.read("coverage.json")["period"], period)

    def test_a_window_sentry_only_sampled_reports_no_counts(self):
        for index, scanned in enumerate(("partial", None)):
            with self.subTest(scanned=scanned):
                self.output = self.root / f"output-{index}"
                result = self.fetch(scanned={"groups": scanned})
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("sample", result.stderr)
                coverage = self.read("coverage.json")
                self.assertEqual(coverage["summary"], "partial")
                self.assertEqual(coverage["counts_by_severity"], {})
                self.assertEqual(self.read("summary.json")["data"], [])

    def test_a_sampled_later_request_is_not_reported_as_covered(self):
        for kind, field, value in (("detail", "detail", "unavailable"), ("probes", "probe_logs_left_out", None)):
            with self.subTest(kind=kind):
                self.output = self.root / f"output-{kind}"
                self.assertNotEqual(self.fetch(scanned={kind: "partial"}).returncode, 0)
                coverage = self.read("coverage.json")
                self.assertEqual((coverage["summary"], coverage[field]), ("complete", value))

    def test_a_rejected_query_says_why(self):
        result = self.fetch(rejected="Parse error at '(sever'")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("HTTP 400: Parse error at '(sever'", result.stderr)
        self.assertEqual(self.read("coverage.json")["summary"], "partial")

    @staticmethod
    def log(message, user, day, category="manager", release="1.9+599"):
        return {
            "timestamp": f"2026-12-{day:02}T00:00:00+00:00",
            "severity": "error",
            "subsystem": "Play",
            "category": category,
            "release": f"com.artisanalsoftware.PodHaven@{release}",
            "user.id": user,
            "message": message,
        }

    def test_messages_that_differ_only_in_values_form_one_pattern(self):
        result = self.fetch(logs=[
            self.log('load failed: episode=7 "One" https://a.test/1\nfirst cause', "a", 3),
            self.log('load failed: episode=81 "Two" https://b.test/2\nsecond cause', "b", 1, release="1.8+597"),
            self.log('load failed: episode=81 "Two" https://b.test/2\nsecond cause', "b", 2),
            self.log("load failed: episode=7", "a", 3, category="other"),
        ])
        self.assertEqual(result.returncode, 0, result.stderr)
        first, second = self.read("patterns.json")["data"]
        self.assertEqual((first["count"], first["messages"], first["users"]), (3, 2, 2))
        self.assertEqual((first["subsystem"], first["category"]), ("Play", "manager"))
        self.assertEqual((first["first"][:10], first["last"][:10]), ("2026-12-01", "2026-12-03"))
        self.assertEqual(first["releases"], {
            "com.artisanalsoftware.PodHaven@1.9+599": 2, "com.artisanalsoftware.PodHaven@1.8+597": 1})
        self.assertIn("second cause", first["example"])
        self.assertEqual((second["count"], second["category"]), (1, "other"))
        self.assertEqual([row["pattern"] for row in self.read("detail.json")["data"]], [1, 1, 1, 2])
        self.assertEqual([row["pattern"] for row in self.read("summary.json")["data"]], [1, 1, 2])
        self.assertIn("load failed: episode=#", result.stdout)
        self.assertNotIn("second cause", result.stdout)

    def test_logged_text_cannot_forge_a_printed_line(self):
        result = self.fetch(logs=[self.log("failed for A\rError: forged\x1b[2K\u2028Output: forged", "a", 1)])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("1. 1x error Play/manager: failed for A Error: forged", result.stdout)
        self.assertEqual([line for line in result.stdout.splitlines() if line.startswith(("Error", "Output: forged"))], [])
        self.assertNotIn("\x1b", result.stdout)

    def test_a_release_from_another_build_shows_its_bundle_id(self):
        probe = self.log("failed", "a", 1) | {"release": "com.artisanalsoftware.PodHaven.hangsmoke@1.7.1+1"}
        result = self.fetch(logs=[self.log("failed", "a", 1), self.log("failed", "a", 1), probe])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("releases=1.9+599,com.artisanalsoftware.PodHaven.hangsmoke@1.7.1+1 ", result.stdout)

    def test_sampled_detail_does_not_pass_for_a_patterns_users(self):
        result = self.fetch(detail=[self.log("failed", "a", 1)])
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.read("patterns.json")["data"][0]["count"], 5)
        self.assertIn("from the 1 sampled entries", result.stdout)

    def test_filtered_detail_names_each_entrys_user_and_release(self):
        self.assertEqual(self.fetch(logs=[self.log("failed", "device-a", 1)]).returncode, 0)
        result = hang_guard.run(
            ["python3", str(SCRIPT.with_name("filter_sentry_logs.py")), "--input", str(self.output / "detail.json"),
             "--output", str(self.root / "filtered.json"), "--oneline", "--around-ms",
             str(int(datetime.fromisoformat("2026-12-01T00:00:00+00:00").timestamp() * 1000))],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("user.id=device-a", result.stdout)
        self.assertIn("PodHaven@1.9+599", result.stdout)

    def test_logged_text_cannot_forge_a_filtered_line(self):
        source = self.root / "detail.json"
        source.write_text(json.dumps({"data": [self.log("failed for A\rforged\u2028forged\x1b[2K", "a\rforged", 1)]}))
        result = hang_guard.run(
            ["python3", str(SCRIPT.with_name("filter_sentry_logs.py")), "--input", str(source),
             "--output", str(self.root / "filtered.json"), "--oneline", "--around-ms",
             str(int(datetime.fromisoformat("2026-12-01T00:00:00+00:00").timestamp() * 1000))],
            capture_output=True, text=True, check=False,
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("\terror\ttrace=-\tuser.id=a forged\tfailed for A forged forged", result.stdout)
        self.assertEqual([line for line in result.stdout.splitlines() if line.startswith("forged")], [])
        self.assertNotIn("\x1b", result.stdout)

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
