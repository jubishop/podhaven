#!/usr/bin/env python3

"""Unit tests for metrickit_entries.py, which run it with the bundle's real summarizer."""

from __future__ import annotations

import json
import os
import re
import shlex
import shutil
import sys
import tempfile
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.append(str(SCRIPT_DIR.parents[3] / "bin/tests"))

import hang_guard  # noqa: E402
import service_guard  # noqa: E402,F401

APP_UUID = "ABCDEF12-3456-7890-ABCD-EF1234567890"
KERNEL_UUID = "11111111-2222-3333-4444-555555555555"
NOON = 1798056000000  # 2026-12-23 12:00:00 PST.
MINUTE = 60_000
CRASH = {"appBuildVersion": "597", "signal": 9, "terminationReason": "Namespace FRONTBOARD,\nCode 0x8badf00d"}
SKIP = {"level": 1, "levelName": "debug", "timestamp": NOON, "subsystem": "App", "category": "MetricKit",
        "message": "Skipped a MetricKit payload from a time when problem reports were off", "metadata": None}


def diagnostic(metadata: dict, *root_to_leaf: tuple[str, str, int]) -> dict:
    """Build one diagnostic's jsonRepresentation(), whose only call stack nests each frame in the one before it."""
    node = None
    for name, binary_uuid, offset in reversed(root_to_leaf):
        node = {"binaryName": name, "binaryUUID": binary_uuid, "offsetIntoBinaryTextSegment": offset,
                "sampleCount": 1, "subFrames": [node] if node else []}
    stack = {"threadAttributed": True, "callStackRootFrames": [node]}
    return {"version": "1.0.0", "diagnosticMetaData": metadata,
            "callStackTree": {"callStackPerThread": True, "callStacks": [stack]}}


def crash(offset: int = 0x300, metadata: dict = CRASH) -> dict:
    """Build a crash, which MetricKit roots at the running frame, with its callers nested below it."""
    return diagnostic(metadata, ("libsystem_kernel.dylib", KERNEL_UUID, 0x10), ("PodHaven", APP_UUID, offset),
                      ("PodHaven", APP_UUID, 0x200), ("dyld", KERNEL_UUID, 0x20))


def hang() -> dict:
    """Build a hang, which MetricKit roots at the outermost caller."""
    return diagnostic({"appBuildVersion": "598", "hangDuration": "3 sec"}, ("dyld", KERNEL_UUID, 0x20),
                      ("PodHaven", APP_UUID, 0x400))


def report(category: str, details: dict, *root_to_leaf: tuple[str, str, int]) -> dict:
    """Build a DiagnosticReport, which names its frames' binaries in one list, holding one diagnostic."""
    node = None
    for _, binary_uuid, offset in reversed(root_to_leaf):
        node = {"binaryUUID": binary_uuid, "offsetIntoBinaryTextSegment": offset, "sampleCount": 1,
                "subFrames": [node] if node else []}
    names = {binary_uuid: name for name, binary_uuid, _ in root_to_leaf}
    tree = {"callStackPerThread": True, "callStackThreads": [{"threadAttributed": True, "rootFrames": [node]}],
            "binaryInfo": [{"uuid": binary_uuid, "name": name} for binary_uuid, name in names.items()]}
    return {"version": "2.0.0", "timeRange": {"begin": NOON / 1000 - 978_307_200, "end": NOON / 1000 - 978_307_140},
            "environment": {"applicationBuildVersion": "640", "pid": 4242},
            f"{category}Diagnostic": {**details, "callStackTree": tree}}


def entry(category: str, timestamp_ms: int, payload: dict | str | None) -> dict:
    """Build a log entry holding a diagnostic or, without one, the stand-in a recent-log file keeps for it."""
    raw = payload if isinstance(payload, str) else json.dumps(payload)
    metadata = {"metricKitDiagnostic": raw} if payload else {"fileLog.originalRecordBytes": "300000"}
    return {"level": 3, "levelName": "notice", "timestamp": timestamp_ms, "subsystem": "App", "category": "MetricKit",
            "message": f"MetricKit {category} diagnostic received", "metadata": metadata}


def heaviest_paths(output: str) -> list[list[str]]:
    """Return each printed heaviest path's binaries and offsets, in the order printed."""
    paths = []
    for block in re.split("(?:Heaviest path|Call tree), outermost first", output)[1:]:
        frames = re.findall(r"^ +\d+  (\S+  0x[0-9a-f]+)  \d+$", block.split(" frames,")[0], re.MULTILINE)
        paths.append([re.sub(" +", " ", frame) for frame in frames])
    return paths


class MetricKitEntriesTests(unittest.TestCase):
    def setUp(self) -> None:
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.folder = Path(temp.name)
        self.log = self.folder / "log.ndjson"

    def run_cli(self, records: list, *args: str, status: int = 0, script: Path = SCRIPT_DIR / "metrickit_entries.py",
                **environment: str) -> str:
        lines = [record if isinstance(record, str) else json.dumps(record) for record in records]
        self.log.write_text("\n".join(lines) + "\n")
        result = hang_guard.run([sys.executable, "-B", str(script), str(self.log), *args], capture_output=True,
                                text=True, env={**os.environ, **environment})
        self.assertEqual(result.returncode, status, result.stdout + result.stderr)
        return result.stdout

    def test_a_crash_prints_outermost_first_with_the_metadata_the_summarizer_leaves_out(self) -> None:
        output = self.run_cli([{"level": 2, "timestamp": NOON, "message": "Launched", "metadata": None},
                               entry("crash", NOON, crash())], "--offline")
        self.assertEqual(heaviest_paths(output), [["dyld 0x20", "PodHaven 0x200", "PodHaven 0x300",
                                                   "libsystem_kernel.dylib 0x10"]])
        self.assertIn("Diagnostic 1, crash: 2026-12-23 12:00:00.000 PST, line 2\n", output)
        self.assertIn('  appBuildVersion: "597"\n', output)
        self.assertIn('  terminationReason: "Namespace FRONTBOARD,\\nCode 0x8badf00d"\n', output)

    def test_the_logged_kind_decides_the_order_when_the_metadata_names_none(self) -> None:
        output = self.run_cli([entry("crash", NOON, crash(metadata={"appBuildVersion": "597"}))], "--offline")
        self.assertEqual(heaviest_paths(output)[0][0], "dyld 0x20")

    def test_a_report_prints_as_a_lone_diagnostic_does_with_its_time_range(self) -> None:
        stack = (("libsystem_kernel.dylib", KERNEL_UUID, 0x10), ("PodHaven", APP_UUID, 0x300),
                 ("PodHaven", APP_UUID, 0x200))
        records = [entry("memoryException", NOON, report("memoryException", {}, *stack)),
                   entry("crash", NOON, report("crash", {"terminationCategory": "watchdog"}, *stack)),
                   entry("hang", NOON, report("hang", {}, *reversed(stack))), entry("crash", NOON, crash())]
        output = self.run_cli(records, "--offline")
        self.assertEqual(re.findall(r"^Diagnostic (\d), (\w+): .* line (\d)$", output, re.MULTILINE),
                         [("1", "crash", "2"), ("2", "crash", "4"), ("3", "hang", "3"), ("4", "memoryException", "1")])
        self.assertEqual(re.findall(r"^Diagnostic (\d) of 4, ([^:]+):", output, re.MULTILINE),
                         [("1", "crash"), ("2", "crash"), ("3", "hang"), ("4", "memory exception")])
        paths = heaviest_paths(output)
        self.assertEqual([paths[0], paths[2], paths[3]],
                         [["PodHaven 0x200", "PodHaven 0x300", "libsystem_kernel.dylib 0x10"]] * 3)
        self.assertIn('  applicationBuildVersion: "640"\n  pid: 4242\n  terminationCategory: "watchdog"\n'
                      '  timeRange: "2026-12-23 12:00:00.000 PST to 2026-12-23 12:01:00.000 PST"\n', output)

    def test_a_report_without_readable_details_still_prints_its_call_stacks(self) -> None:
        for change in ({"timeRange": None}, {"timeRange": {"begin": "now"}}, {"environment": []}):
            with self.subTest(change):
                logged = {**report("crash", {"signal": 9}, ("PodHaven", APP_UUID, 0x300)), **change}
                output = self.run_cli([entry("crash", NOON, logged)], "--offline")
                self.assertEqual(heaviest_paths(output), [["PodHaven 0x300"]])
                self.assertIn("  signal: 9\n", output)

    def test_entries_are_numbered_as_the_summarizer_numbers_their_stacks(self) -> None:
        output = self.run_cli([entry("appLaunch", NOON, hang()), entry("hang", NOON + 1, hang()),
                               entry("crash", NOON + 2, crash(0x310)), entry("diskWriteException", NOON + 3, hang()),
                               entry("cpuException", NOON + 4, hang()), entry("crash", NOON + 5, crash(0x320))],
                              "--offline")
        self.assertEqual(re.findall(r"^Diagnostic (\d), (\w+): .* line (\d)$", output, re.MULTILINE),
                         [("1", "crash", "3"), ("2", "crash", "6"), ("3", "hang", "2"), ("4", "cpuException", "5"),
                          ("5", "diskWriteException", "4"), ("6", "appLaunch", "1")])
        self.assertEqual(re.findall(r"^Diagnostic (\d) of 6, ([^:]+):", output, re.MULTILINE),
                         [("1", "crash"), ("2", "crash"), ("3", "hang"), ("4", "CPU exception"),
                          ("5", "disk write exception"), ("6", "app launch")])
        paths = heaviest_paths(output)
        self.assertIn("PodHaven 0x310", paths[0])
        self.assertIn("PodHaven 0x320", paths[1])

    def test_time_and_category_select_entries(self) -> None:
        records = [entry("crash", NOON - 10 * MINUTE, crash(0x310)), entry("hang", NOON, hang()),
                   entry("crash", NOON + MINUTE, crash(0x320))]
        around = ("--around", "2026-12-23 12:00")
        for args, lines in ((around, ["3", "2"]), (("--category", "crash"), ["1", "3"]),
                            ((*around, "--category", "crash"), ["3"]), ((*around, "--window-ms", "1000"), ["2"])):
            with self.subTest(args):
                output = self.run_cli(records, "--offline", *args)
                self.assertEqual(re.findall(r"^Diagnostic \d, .* line (\d)$", output, re.MULTILINE), lines)

    def test_no_match_lists_the_diagnostics_the_log_holds(self) -> None:
        output = self.run_cli([entry("crash", NOON, crash()), entry("hang", NOON + MINUTE, hang())],
                              "--around", "2026-12-22")
        self.assertEqual(output.splitlines()[1:], ["  crash: 2026-12-23 12:00:00.000 PST, line 1",
                                                   "  hang: 2026-12-23 12:01:00.000 PST, line 2"])
        self.assertIn("none match", output)

    def test_diagnostics_the_log_lost_are_named_by_line(self) -> None:
        cut = json.dumps(entry("crash", NOON, crash()))[:-40]
        output = self.run_cli([entry("crash", NOON, None), cut, entry("hang", NOON, "{not JSON"),
                               entry("hang", NOON, hang())], "--offline")
        self.assertIn("Skipped entries without a readable diagnostic: line 1, line 2, line 3\n", output)
        self.assertEqual(len(heaviest_paths(output)), 1)
        record = entry("crash", NOON, crash())
        cut_before_message = json.dumps({"metadata": record.pop("metadata"), **record})[:400]
        for lost in (entry("crash", NOON, None), cut_before_message):
            with self.subTest(lost):
                self.assertEqual(self.run_cli([lost]).splitlines()[0],
                                 "Skipped entries without a readable diagnostic: line 1")

    def test_payloads_the_app_skipped_are_counted_whatever_else_the_log_holds(self) -> None:
        skipped = ("The app skipped {}, whose diagnostics or exit counts this log lacks, because problem reports were "
                   "off at some point after the reporting period began: {}")
        self.assertEqual(self.run_cli([SKIP]).splitlines(), [skipped.format("1 MetricKit payload", "line 1"),
                                                             f"{self.log} holds no MetricKit diagnostic"])
        records = [SKIP, entry("crash", NOON, crash()), SKIP]
        for args in (("--offline",), ("--around", "2026-12-22")):
            with self.subTest(args):
                self.assertEqual(self.run_cli(records, *args).splitlines()[0],
                                 skipped.format("2 MetricKit payloads", "line 1, line 3"))
        self.assertNotIn("The app skipped", self.run_cli([entry("crash", NOON, crash())], "--offline"))

    def test_the_skip_message_is_the_one_the_app_logs(self) -> None:
        monitor = SCRIPT_DIR.parents[3] / "PodHavenKit/Sources/PodHavenData/Logging/MetricKitMonitor.swift"
        self.assertIn(f'"{SKIP["message"]}"', monitor.read_text(encoding="utf-8"))

    def test_a_diagnostic_without_readable_call_stacks_leaves_the_others_summarized(self) -> None:
        for change in ({"callStackTree": None}, {"callStackTree": {"callStackPerThread": True}}, {"callStackTree": []}):
            with self.subTest(change):
                bare = entry("crash", NOON, {**crash(metadata={"appBuildVersion": "596"}), **change})
                output = self.run_cli([bare, entry("crash", NOON, crash()), entry("hang", NOON, hang())], "--offline")
                self.assertIn("Diagnostic without readable call stacks, crash: 2026-12-23 12:00:00.000 PST, line 1\n"
                              '  appBuildVersion: "596"\n', output)
                self.assertEqual(re.findall(r"^Diagnostic (\d), (\w+): .* line (\d)$", output, re.MULTILINE),
                                 [("1", "crash", "2"), ("2", "hang", "3")])
                self.assertEqual(re.findall(r"^Diagnostic (\d) of 2, (\w+):", output, re.MULTILINE),
                                 [("1", "crash"), ("2", "hang")])
                self.assertEqual(len(heaviest_paths(output)), 2)
                self.assertIn('  appBuildVersion: "596"\n', self.run_cli([bare], "--offline"))

    def test_one_lookup_serves_every_entry_of_a_build(self) -> None:
        calls = self.folder / "calls"
        sentry = self.folder / "sentry"
        response = json.dumps({"status": 200, "body": []})
        sentry.write_text(f"#!/bin/sh\necho \"$*\" >> {shlex.quote(str(calls))}\necho {shlex.quote(response)}\n")
        atos = self.folder / "atos"
        atos.write_text("#!/bin/sh\nexit 1\n")
        for command in (sentry, atos):
            command.chmod(0o755)
        output = self.run_cli([entry("crash", NOON, crash()), entry("hang", NOON, hang())], SENTRY_BIN=str(sentry),
                              PATH=str(self.folder) + os.pathsep + os.environ["PATH"])
        self.assertIn("Sentry holds no debug file for it", output)
        self.assertEqual(len(calls.read_text().splitlines()), 1)

    def test_a_summarizer_failure_fails_the_command(self) -> None:
        agents = self.folder / ".agents"
        scripts = agents / "skills/analyze-logs/scripts"
        summarizer = agents / "scripts/sentry-cli/summarize_metrickit_diagnostic.py"
        for folder in (scripts, summarizer.parent):
            folder.mkdir(parents=True)
        for name in ("metrickit_entries.py", "log_summary.py"):
            shutil.copy(SCRIPT_DIR / name, scripts)
        summarizer.write_text("raise SystemExit(3)\n")
        self.run_cli([entry("crash", NOON, crash())], status=3, script=scripts / "metrickit_entries.py")


if __name__ == "__main__":
    unittest.main()
