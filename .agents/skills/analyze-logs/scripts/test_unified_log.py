#!/usr/bin/env python3

"""Unit tests for unified_log.py."""

from __future__ import annotations

import contextlib
import io
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))
sys.path.append(str(SCRIPT_DIR.parents[3] / "bin/tests"))

import locate_logs  # noqa: E402
import service_guard  # noqa: E402,F401
import unified_log  # noqa: E402
from test_locate_logs import PAD, PHONE, FakeSimctl  # noqa: E402

ALL_PROCESSES = (
    '(process == "PodHaven" OR process == "PodHavenWidget" OR process == "PodHavenShare" '
    'OR process == "PodHavenIntents")'
)


class CLITestCase(unittest.TestCase):
    def run_cli(self, *args: str) -> tuple[list[str], str]:
        stderr = io.StringIO()
        with (
            patch.object(sys, "argv", ["unified_log.py", *args]),
            patch.object(unified_log.os, "execvp") as execvp,
            contextlib.redirect_stderr(stderr),
        ):
            unified_log.main()
        execvp.assert_called_once()
        file, argv = execvp.call_args.args
        self.assertEqual(file, argv[0])
        return argv, stderr.getvalue()

    def option(self, argv: list[str], name: str) -> str:
        return argv[argv.index(name) + 1]

    def test_show_around_a_printed_entry_time_reads_this_macs_log(self) -> None:
        argv, stderr = self.run_cli("show", "--around", "2026-12-03 09:15:05.250 PST")

        self.assertEqual(argv[:4], ["/usr/bin/log", "show", "--info", "--debug"])
        self.assertEqual(self.option(argv, "--style"), "compact")
        self.assertEqual(self.option(argv, "--start"), "2026-12-03 09:14:35-0800")
        self.assertEqual(self.option(argv, "--end"), "2026-12-03 09:15:36-0800")
        self.assertEqual(
            self.option(argv, "--predicate"),
            f'{ALL_PROCESSES} AND eventType == "logEvent" AND NOT subsystem BEGINSWITH "com.apple"',
        )
        self.assertIn("--predicate", stderr)

    def test_show_converts_a_sentry_utc_timestamp_to_pacific(self) -> None:
        argv, _ = self.run_cli(
            "show", "--around", "2026-07-04T17:00:00.000Z", "--window-ms", "120000"
        )

        self.assertEqual(self.option(argv, "--start"), "2026-07-04 09:58:00-0700")
        self.assertEqual(self.option(argv, "--end"), "2026-07-04 10:02:00-0700")

    def test_show_after_without_before_leaves_the_end_open(self) -> None:
        argv, _ = self.run_cli("show", "--after", "2026-12-03 09:00")

        self.assertEqual(self.option(argv, "--start"), "2026-12-03 09:00:00-0800")
        self.assertNotIn("--end", argv)

    def test_stream_on_a_named_simulator_applies_filters(self) -> None:
        argv, _ = self.run_cli(
            "stream",
            "--simulator",
            PHONE[1],
            "--process",
            "PodHavenWidget",
            "--system",
            "--min-level",
            "notice",
            "--where",
            'category == "AppLauncher"',
            "--style",
            "ndjson",
        )

        self.assertEqual(
            argv[:8],
            ["xcrun", "simctl", "spawn", PHONE[1], "log", "stream", "--info", "--debug"],
        )
        self.assertEqual(self.option(argv, "--style"), "ndjson")
        self.assertEqual(
            self.option(argv, "--predicate"),
            'process == "PodHavenWidget" AND eventType == "logEvent" '
            'AND (messageType == default OR messageType == error OR messageType == fault) '
            'AND (category == "AppLauncher")',
        )
        self.assertNotIn("--start", argv)

    def test_simulator_without_a_udid_reads_the_only_booted_one(self) -> None:
        for simulator in (["--simulator"], ["--simulator", "booted"]):
            with (
                self.subTest(simulator=simulator),
                patch.object(locate_logs.subprocess, "run", FakeSimctl(booted=[PHONE], shut_down=[PAD])),
            ):
                argv, _ = self.run_cli("show", *simulator, "--after", "2026-12-03 09:00")
                self.assertEqual(argv[:6], ["xcrun", "simctl", "spawn", PHONE[1], "log", "show"])

    def test_simulator_without_a_udid_fails_unless_one_is_booted(self) -> None:
        several = "\n".join(f"  {name} ({udid})" for name, udid in (PHONE, PAD))
        cases = (
            (FakeSimctl(shut_down=[PHONE]), "No Simulator is booted."),
            (
                FakeSimctl(booted=[PHONE, PAD]),
                f"Several Simulators are booted. Name one with --simulator UDID:\n{several}",
            ),
            (
                FakeSimctl(list_error="Connection interrupted"),
                "simctl couldn't list the Simulators: Connection interrupted",
            ),
        )
        for simctl, message in cases:
            with (
                self.subTest(message=message),
                patch.object(locate_logs.subprocess, "run", simctl),
                patch.object(sys, "argv", ["unified_log.py", "stream", "--simulator"]),
                patch.object(unified_log.os, "execvp") as execvp,
                contextlib.redirect_stderr(io.StringIO()),
            ):
                with self.assertRaises(SystemExit) as raised:
                    unified_log.main()
                self.assertEqual(raised.exception.code, message)
                execvp.assert_not_called()

    def test_show_requires_a_start(self) -> None:
        with (
            patch.object(sys, "argv", ["unified_log.py", "show"]),
            patch.object(unified_log.os, "execvp") as execvp,
            contextlib.redirect_stderr(io.StringIO()),
            self.assertRaises(SystemExit) as raised,
        ):
            unified_log.main()

        self.assertEqual(raised.exception.code, 2)
        execvp.assert_not_called()

    def test_show_rejects_around_with_after(self) -> None:
        with (
            patch.object(
                sys,
                "argv",
                ["unified_log.py", "show", "--around", "2026-12-03 09:00", "--after", "2026-12-03 08:00"],
            ),
            patch.object(unified_log.os, "execvp") as execvp,
            contextlib.redirect_stderr(io.StringIO()),
            self.assertRaises(SystemExit) as raised,
        ):
            unified_log.main()

        self.assertEqual(raised.exception.code, 2)
        execvp.assert_not_called()


if __name__ == "__main__":
    unittest.main()
