#!/usr/bin/env python3

"""Unit tests for log_summary.py."""

from __future__ import annotations

import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path
from typing import Any
from unittest.mock import patch

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))
sys.path.append(str(SCRIPT_DIR.parents[3] / "bin/tests"))

import log_summary as ls  # noqa: E402
import service_guard  # noqa: E402,F401

LAUNCH = {"subsystem": "PodHaven", "category": "AppLauncher", "message": "launching"}
SESSION_A = "AAAAAAAA-1111-1111-1111-111111111111"
SESSION_B = "BBBBBBBB-2222-2222-2222-222222222222"


def entry(timestamp: int, session: str | None = None, commit: str = "aaaa111", **fields: Any) -> dict[str, Any]:
    record: dict[str, Any] = {
        "level": 1,
        "levelName": "debug",
        "timestamp": timestamp,
        "subsystem": "Feed",
        "category": "refresh",
        "message": "tick",
        "metadata": None,
        "source": "PodHaven",
        "file": "Feed.swift",
        "function": "refresh()",
        "line": 10,
    }
    if session is not None:
        record |= {"sessionID": session, "version": "2.1.1", "buildNumber": "500", "gitCommitHash": commit}
    return record | fields


class CLITestCase(unittest.TestCase):
    def write_log(self, *entries: dict[str, Any]) -> Path:
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        path = Path(directory.name) / "log.ndjson"
        path.write_text("".join(json.dumps(record) + "\n" for record in entries), encoding="utf-8")
        return path

    def run_cli(self, path: Path, *args: str) -> str:
        stdout = io.StringIO()
        with patch.object(sys, "argv", ["log_summary.py", str(path), *args]), contextlib.redirect_stdout(stdout):
            self.assertEqual(ls.main(), 0)
        return stdout.getvalue()

    def sessions(self, path: Path) -> list[dict[str, Any]]:
        return json.loads(self.run_cli(path, "--sessions", "--json"))["sessions"]


class TestSessions(CLITestCase):
    def test_each_session_id_is_its_own_session_with_its_build(self) -> None:
        path = self.write_log(
            entry(1_000, SESSION_A, **LAUNCH),
            entry(1_500, SESSION_A),
            entry(2_000, SESSION_B, commit="bbbb222", **LAUNCH),
            entry(2_500, SESSION_B, commit="bbbb222"),
        )

        sessions = self.sessions(path)

        self.assertEqual(
            [(s["session_id"], s["version"], s["build_number"], s["git_commit_hash"], s["entry_count"])
             for s in sessions],
            [(SESSION_A, "2.1.1", "500", "aaaa111", 2), (SESSION_B, "2.1.1", "500", "bbbb222", 2)],
        )
        listing = self.run_cli(path, "--sessions")
        self.assertIn(SESSION_B, listing)
        self.assertIn("2.1.1 (500) bbbb222", listing)

    def test_widget_sessions_without_launch_messages_scope_with_session(self) -> None:
        widget = {"source": "PodHavenWidget", "subsystem": "Widget"}
        path = self.write_log(
            entry(1_000, SESSION_A, **widget),
            entry(1_100, SESSION_A, **widget),
            entry(1_200, SESSION_A, **widget),
            entry(90_000, SESSION_B, **widget),
            entry(90_100, SESSION_B, **widget),
        )

        self.assertEqual([s["entry_count"] for s in self.sessions(path)], [3, 2])
        scoped = json.loads(self.run_cli(path, "--session", "2", "--json"))["primary"]
        self.assertEqual(scoped["active_entries"], 2)

    def test_session_takes_a_session_id(self) -> None:
        path = self.write_log(
            entry(1_000, SESSION_A),
            entry(2_000, SESSION_B),
            entry(2_500, SESSION_B),
        )

        scoped = json.loads(self.run_cli(path, "--session", SESSION_B.lower(), "--json"))["primary"]
        self.assertEqual(scoped["active_range"]["start_ms"], 2_000)
        self.assertEqual(scoped["active_entries"], 2)

        for missing in ("33333333-3333-3333-3333-333333333333", "3", "0"):
            stderr = io.StringIO()
            with self.subTest(missing=missing), contextlib.redirect_stderr(stderr), self.assertRaises(SystemExit):
                self.run_cli(path, "--session", missing)
            self.assertIn(f"session {missing} not found (2 sessions detected", stderr.getvalue())

    def test_entries_without_session_id_use_launch_messages(self) -> None:
        path = self.write_log(
            entry(1_000, **LAUNCH),
            entry(1_500),
            entry(60_000, **LAUNCH),
            entry(60_500),
            entry(120_000, SESSION_A),
            entry(120_500, SESSION_A),
        )

        self.assertEqual(
            [(s["session_id"], s["entry_count"]) for s in self.sessions(path)],
            [(None, 2), (None, 2), (SESSION_A, 2)],
        )

    def test_compare_other_scopes_to_the_primary_sessions_time_range(self) -> None:
        widget = {"source": "PodHavenWidget", "subsystem": "Widget"}
        app_log = self.write_log(
            entry(1_000, SESSION_A, **LAUNCH),
            entry(2_000, SESSION_A),
            entry(100_000, SESSION_B, **LAUNCH),
            entry(101_000, SESSION_B),
        )
        widget_log = self.write_log(
            entry(500, "widget-1", **widget),
            entry(1_500, "widget-2", **widget),
            entry(50_000, "widget-3", **widget),
            entry(100_500, "widget-4", **widget),
        )

        report = json.loads(self.run_cli(app_log, "--session", "2", "--compare-other", str(widget_log), "--json"))

        secondary = report["comparison"]["secondary"]
        self.assertEqual(secondary["active_entries"], 1)
        self.assertEqual(secondary["active_range"]["start_ms"], 100_500)


class TestMatch(CLITestCase):
    def test_match_finds_session_id_and_commit(self) -> None:
        path = self.write_log(
            entry(1_000, SESSION_A),
            entry(2_000, SESSION_B, commit="bbbb222"),
            entry(3_000, SESSION_B, commit="bbbb222"),
        )

        def match_count(needle: str) -> int:
            return json.loads(self.run_cli(path, "--match", needle, "--json"))["primary"]["selection"]["entry_count"]

        self.assertEqual(match_count(SESSION_A), 1)
        self.assertEqual(match_count("bbbb222"), 2)


class TestOneline(CLITestCase):
    def tick(self, timestamp: int, position: str, line: int = 107) -> dict[str, Any]:
        return entry(timestamp, file="PodHaven/NowPlayingInfo.swift", line=line, function="setCurrentTime(_:)",
                     message=f"setCurrentTime: {position}")

    def rows(self, path: Path, *args: str) -> list[str]:
        """Return the timeline's rows, without the clock time each starts with."""
        listing = self.run_cli(path, "--session", "1", "--oneline", *args).split("Entries (", 1)[1]
        return [row.split(" ", 3)[3] for row in listing.splitlines()[1:]]

    def test_origin_drops_what_the_line_already_says(self) -> None:
        write = {"file": "PodHaven/AppDB.swift", "line": 264, "function": "write(level:label:_:)"}
        path = self.write_log(
            entry(1_000, SESSION_A, **write, message="db write requested"),
            entry(5_000, SESSION_A, **write, message="write: done"),
            entry(9_000, SESSION_A, **write, message="writes are off"),
        )

        self.assertEqual(self.rows(path), [
            "D AppDB.swift:264 write  db write requested",
            "D AppDB.swift:264  write: done",
            "D AppDB.swift:264 write  writes are off",
        ])

    def test_a_row_flattens_its_message(self) -> None:
        path = self.write_log(
            entry(1_000, SESSION_A, message="handleQueueChange:\n  onDeck: nil\n  queued: 4"),
            entry(5_000, SESSION_A, message="x" * 111),
            entry(9_000, SESSION_A, level=5, levelName="error", message=f"submit failed\n{'x' * 150}\n[Denied: 1]"),
        )

        self.assertEqual(self.rows(path), [
            "D Feed.swift:10 refresh  handleQueueChange: onDeck: nil queued: 4",
            f"D Feed.swift:10 refresh  {'x' * 109}…",
            f"E Feed.swift:10 refresh  submit failed {'x' * 150} [Denied: 1]",
        ])

    def operation(self, timestamp: int, name: str, state: str, elapsed_ms: float) -> dict[str, Any]:
        metadata = {"operationID": f"id-{name}", "operationKind": name, "operationState": state,
                    "elapsedMs": str(elapsed_ms)}
        return entry(timestamp, SESSION_A, message=f"Operation {state}", metadata=metadata)

    def test_an_operation_folds_its_consecutive_steps(self) -> None:
        path = self.write_log(
            self.operation(1_000, "startup", "started", 8.3e-05),
            self.operation(2_000, "store", "started", 4.1e-05),
            self.operation(2_000, "store", "encoded", 0.07),
            self.operation(9_500, "store", "completed", 7_500.04),
            self.operation(9_600, "startup", "completed", 8_600),
        )

        self.assertEqual(self.rows(path), [
            "D Feed.swift:10 refresh  Operation started: startup",
            "D Feed.swift:10 refresh  Operation completed: store after 7500.0 ms (3 steps to 16:00:09.500)",
            "D Feed.swift:10 refresh  Operation completed: startup after 8600.0 ms",
        ])
        self.assertEqual(len(self.rows(path, "--coalesce-window-ms", "0")), 5)

    def test_a_database_write_folds_its_consecutive_steps(self) -> None:
        def write(timestamp: int, step: str, detail: str = "", label: str = "Repo.swift:save(_:to:)") -> dict[str, Any]:
            return entry(timestamp, SESSION_A, message=f"db write {step}: PodHaven/{label}{detail}")

        path = self.write_log(
            write(1_000, "requested"),
            write(1_000, "acquired", " after 0.0002 seconds"),
            write(1_000, "completed", " total=0.001 seconds wait=0.0002 seconds"),
            write(2_000, "requested"),
            write(2_000, "failed", " after 0.001 seconds"),
            write(3_000, "requested"),
            write(3_000, "acquired", " after 0.0002 seconds", label="Queue.swift:clear()"),
            write(4_000, "requested"),
            write(4_100, "requested"),
            write(4_200, "acquired", " after 0.2 seconds"),
        )

        self.assertEqual([row.split("  ", 1)[1] for row in self.rows(path)], [
            "db write completed: Repo.swift:save total=0.001 seconds wait=0.0002 seconds (3 steps)",
            "db write failed: Repo.swift:save after 0.001 seconds (2 steps)",
            "db write requested: Repo.swift:save",
            "db write acquired: Queue.swift:clear after 0.0002 seconds",
            "db write requested: Repo.swift:save (2x burst)",
            "db write acquired: Repo.swift:save after 0.2 seconds",
        ])

    def test_concurrent_writes_from_one_caller_keep_their_own_steps(self) -> None:
        def write(timestamp: int, step: str, detail: str = "") -> dict[str, Any]:
            return entry(timestamp, SESSION_A, message=f"db write {step}: PodHaven/Repo.swift:save(_:){detail}")

        path = self.write_log(
            write(1_000, "requested"),
            write(3_000, "requested"),
            write(3_100, "acquired", " after 2.1 seconds"),
            write(3_150, "requested"),
            write(3_200, "completed", " total=2.2 seconds wait=2.1 seconds"),
            write(3_200, "acquired", " after 0.2 seconds"),
            write(3_300, "completed", " total=0.3 seconds wait=0.2 seconds"),
            write(3_300, "acquired", " after 0.15 seconds"),
            write(3_301, "failed", " after 0.151 seconds"),
            # Two writes requested together, so only their waits differ.
            write(5_000, "requested"),
            write(5_000, "requested"),
            write(5_000, "acquired", " after 0.0001 seconds"),
            write(5_100, "acquired", " after 0.1 seconds"),
            write(5_100, "completed", " total=0.1 seconds wait=0.0001 seconds"),
            write(5_200, "completed", " total=0.2 seconds wait=0.1 seconds"),
        )

        self.assertEqual([row.split("db write ", 1)[1] for row in self.rows(path)], [
            "requested: Repo.swift:save",
            "requested: Repo.swift:save",
            "acquired: Repo.swift:save after 2.1 seconds",
            "requested: Repo.swift:save",
            "completed: Repo.swift:save total=2.2 seconds wait=2.1 seconds",
            "completed: Repo.swift:save total=0.3 seconds wait=0.2 seconds (2 steps to 16:00:03.300)",
            "failed: Repo.swift:save after 0.151 seconds (2 steps to 16:00:03.301)",
            "requested: Repo.swift:save (2x burst)",
            "acquired: Repo.swift:save after 0.0001 seconds",
            "acquired: Repo.swift:save after 0.1 seconds",
            "completed: Repo.swift:save total=0.1 seconds wait=0.0001 seconds",
            "completed: Repo.swift:save total=0.2 seconds wait=0.1 seconds",
        ])

    def test_steady_playback_ticks_fold_around_an_event(self) -> None:
        path = self.write_log(*(record | {"sessionID": SESSION_A} for record in (
            self.tick(0, "59:55"),
            self.tick(1_000, "59:56", line=976),
            self.tick(3_000, "59:58"),
            entry(4_000, message="Audio route changed"),
            self.tick(6_250, "1:00:01"),
            self.tick(9_250, "1:00:04"),
            self.tick(11_000, "1:00:06", line=976),
        )))

        self.assertEqual(self.rows(path), [
            "D NowPlayingInfo.swift:107  setCurrentTime: 59:55 … 1:00:04 at 16:00:09.250 (4 steady ticks)",
            "D NowPlayingInfo.swift:976  setCurrentTime: 59:56 … 1:00:06 at 16:00:11.000 (2 steady ticks)",
            "D Feed.swift:10 refresh  Audio route changed",
        ])
        self.assertIn("(showing 3 of 3, with 4 playback ticks and steps folded in; --coalesce-window-ms 0 shows each)",
                      self.run_cli(path, "--oneline", "--session", "1"))
        self.assertEqual(len(self.rows(path, "--coalesce-window-ms", "0")), 7)

    def test_a_tick_far_below_its_row_starts_a_new_one(self) -> None:
        path = self.write_log(
            self.tick(0, "10:00") | {"sessionID": SESSION_A},
            *(entry(1_000 + n, SESSION_A, message=f"event {n}") for n in range(ls.TICK_REACH_ROWS)),
            self.tick(3_000, "10:03") | {"sessionID": SESSION_A},
        )

        self.assertEqual(self.rows(path)[-1], "D NowPlayingInfo.swift:107  setCurrentTime: 10:03")

    def test_limit_counts_rows_after_folding(self) -> None:
        path = self.write_log(
            *(self.tick(n * 3_000, f"0:{n * 3:02}") | {"sessionID": SESSION_A} for n in range(10)),
            entry(30_000, SESSION_A, message="paused"),
            entry(40_000, SESSION_A, message="resumed"),
        )

        self.assertEqual(len(self.rows(path, "--limit", "2")), 2)
        self.assertIn("paused", self.rows(path, "--limit", "2")[1])
        self.assertIn("(showing 2 of 3, ", self.run_cli(path, "--session", "1", "--oneline", "--limit", "2"))

    def test_ticks_fold_at_every_playback_rate(self) -> None:
        steps = {"0.8x": (3_750, "10:03"), "2x": (1_500, "10:03"), "2x, skipping a silence": (1_500, "10:05")}
        for name, (elapsed, position) in steps.items():
            with self.subTest(name):
                path = self.write_log(
                    self.tick(0, "10:00") | {"sessionID": SESSION_A},
                    self.tick(elapsed, position) | {"sessionID": SESSION_A},
                )
                self.assertEqual(len(self.rows(path)), 1)

    def test_a_break_in_playback_starts_a_new_row(self) -> None:
        breaks = {
            "stall": (60_000, "10:01"),
            "short stall": (8_000, "10:03"),
            "pause": (60_000, "10:00"),
            "seek back": (3_000, "5:00"),
            "seek ahead": (3_000, "20:00"),
            "30-second skip between 10-second ticks": (10_000, "10:40"),
        }
        for name, (elapsed, position) in breaks.items():
            with self.subTest(name):
                path = self.write_log(
                    self.tick(0, "10:00") | {"sessionID": SESSION_A},
                    self.tick(elapsed, position) | {"sessionID": SESSION_A},
                )
                self.assertEqual(self.rows(path), [
                    "D NowPlayingInfo.swift:107  setCurrentTime: 10:00",
                    f"D NowPlayingInfo.swift:107  setCurrentTime: {position}",
                ])

    def test_a_tick_never_folds_past_a_jump_into_an_older_row(self) -> None:
        jumps = {
            "a skip and its undo": ((1_000, "10:31"), (2_500, "10:02")),
            "a 30-second skip after a stall": ((60_000, "10:20"), (61_000, "10:51")),
        }
        for name, later in jumps.items():
            with self.subTest(name):
                ticks = ((0, "10:00"), *later)
                path = self.write_log(*(self.tick(*tick) | {"sessionID": SESSION_A} for tick in ticks))
                self.assertEqual(self.rows(path), [
                    f"D NowPlayingInfo.swift:107  setCurrentTime: {position}" for _, position in ticks
                ])


class TestCallSites(CLITestCase):
    def drop_summary(self, timestamp: int, dropped: int) -> dict[str, Any]:
        message = f"FileLogHandler admission limit — dropped {dropped} entries from this log site"
        return entry(timestamp, level=2, levelName="info", message=message)

    def call_sites(self, path: Path, *args: str) -> list[dict[str, Any]]:
        report = json.loads(self.run_cli(path, "--call-sites", "--json", *args))
        return report["primary"]["selection"]["call_sites"]

    def test_call_sites_count_the_entries_the_file_log_dropped(self) -> None:
        warning = {"level": 4, "levelName": "warning"}
        other_site = {"file": "Play.swift", "line": 20, "function": "play()", **warning}
        path = self.write_log(
            entry(1_000, **warning),
            entry(1_100, **warning),
            *(entry(1_200 + n, **other_site) for n in range(5)),
            self.drop_summary(3_000, 40),
            entry(3_000, **warning),
        )

        expected = [
            {"file": "Feed.swift", "line": 10, "function": "refresh()", "count": 43, "dropped": 40},
            {"file": "Play.swift", "line": 20, "function": "play()", "count": 5, "dropped": 0},
        ]
        self.assertEqual(self.call_sites(path), expected)
        self.assertEqual(self.call_sites(path, "--min-level", "warning"), expected)
        self.assertIn("43  Feed.swift:10  refresh()  (40 dropped)", self.run_cli(path, "--call-sites"))


class TestMetadata(CLITestCase):
    def test_a_raw_metrickit_diagnostic_gives_way_to_its_length(self) -> None:
        raw = json.dumps({"callStackTree": {"callStacks": [{"offsetIntoBinaryTextSegment": 165304}] * 3}})
        path = self.write_log(
            entry(1_000, category="MetricKit", metadata={ls.METRICKIT_DIAGNOSTIC_KEY: raw}),
            entry(2_000, category="MetricKit", metadata={"appWatchdog": "1", "normalAppExit": "4"}),
        )

        output = self.run_cli(path, "--category", "MetricKit")

        self.assertNotIn("offsetIntoBinaryTextSegment", output)
        self.assertIn(f"{len(raw):,} characters", output)
        self.assertIn("metrickit_entries.py", output)
        self.assertIn("metadata: appWatchdog=1, normalAppExit=4", output)
        self.assertIn(json.dumps(raw), self.run_cli(path, "--category", "MetricKit", "--json"))


class TestMissingPath(unittest.TestCase):
    def test_missing_path_points_to_locate_logs(self) -> None:
        stderr = io.StringIO()
        with patch.object(sys, "argv", ["log_summary.py"]), contextlib.redirect_stderr(stderr):
            self.assertEqual(ls.main(), 1)
        self.assertIn("scripts/locate_logs.py", stderr.getvalue())


class TestParseTimeArg(unittest.TestCase):
    def test_iso_with_utc_suffix(self) -> None:
        self.assertEqual(ls.parse_time_arg("2026-06-12T16:26:55Z"), 1781281615000)

    def test_iso_with_utc_offset(self) -> None:
        self.assertEqual(ls.parse_time_arg("2026-06-12T16:26:55+02:00"), 1781274415000)

    def test_naive_iso_is_pacific(self) -> None:
        # June dates fall in PDT (UTC-7), seven hours behind the Z-suffix case.
        self.assertEqual(ls.parse_time_arg("2026-06-12T16:26:55"), 1781306815000)

    def test_epoch_ms_passes_through(self) -> None:
        self.assertEqual(ls.parse_time_arg("1768679500000"), 1768679500000)

    def test_legacy_datetime_string_is_pacific(self) -> None:
        self.assertEqual(ls.parse_time_arg("2026-06-12 16:26"), 1781306760000)

    def test_printed_entry_time_parses_back(self) -> None:
        self.assertEqual(ls.parse_time_arg("2026-06-12 16:26:55.123 PDT"), 1781306815123)
        self.assertEqual(ls.parse_time_arg("2026-12-02 21:41:58 PST"), 1796276518000)

    def test_printed_zone_picks_the_repeated_fall_back_hour(self) -> None:
        self.assertEqual(ls.parse_time_arg("2026-11-01 01:30:00.000 PDT"), 1793521800000)
        self.assertEqual(ls.parse_time_arg("2026-11-01 01:30:00.000 PST"), 1793525400000)
        self.assertEqual(ls.format_timestamp(1793525400000), "2026-11-01 01:30:00.000 PST")

    def test_unparseable_time_exits(self) -> None:
        import contextlib
        import io

        stderr = io.StringIO()
        with contextlib.redirect_stderr(stderr):
            with self.assertRaises(SystemExit):
                ls.parse_time_arg("not a time")
        self.assertIn("cannot parse time", stderr.getvalue())


if __name__ == "__main__":
    unittest.main()
