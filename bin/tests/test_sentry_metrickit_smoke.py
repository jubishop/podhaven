"""Check the MetricKit crash smoke fixture and its Sentry readback verification, including the killed launch's timeline
and the background task it held."""

import functools
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch

import hang_guard
import service_guard

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bin"))
from _sentry_smoke import load

smoke = load("metrickit_smoke", ROOT / "bin/sentry-metrickit-smoke")

BINARY_UUID = "791C1373-79E0-375C-BAD7-80FB93301058"
OFFSETS = [0xC66508, 0xC82C58, 0xC75238]
RUN = "controlled-run"
UPLOADER = "com.artisanalsoftware.PodHaven.metrickitsmoke@1.4.1+1"
NAMES = [name for name, _ in smoke.FUNCTIONS]
END = 1_790_000_000
KILLED = {"pid": 4711, "sessionID": "8E5D0C7A-3B2F-4C1E-9A6D-1F2E3D4C5B6A", "build": "1"}


def launch_timeline():
    milestones = {name: 250 + index for index, name in enumerate(smoke.LAUNCH_MILESTONES)}
    return {"type": "default", "attribution": "pid_match", "pid": KILLED["pid"], "prewarmed": False,
            "sessionID": KILLED["sessionID"],
            "appVersion": "1.4.1", "appBuild": KILLED["build"], "gitCommitHash": "0123abcd",
            "origin": "processStart", "originTimestamp": "2026-10-30T17:59:59.750Z", "retainedLaunches": 1,
            "unreadableLaunches": 0, "lastMilestone": smoke.LAUNCH_MILESTONES[-1], "millisecondsAfterOrigin": milestones}


def exit_event():
    execution = {"name": smoke.HELD_TASK, "kind": "uiApplication", "heldAtExit": 1, "expirations": 0,
                 "lastBegan": "2026-10-30T18:00:00.500Z"}
    launch = {"sessionID": KILLED["sessionID"], "appBuild": KILLED["build"], "gitCommitHash": "0123abcd",
              "processStart": "2026-10-30T17:59:59.750Z", "lastActivity": "2026-10-30T18:00:00.500Z",
              "executions": [execution]}
    context = {"type": "default", "coverage": "partial", "retainedLaunches": 1, "unreadableLaunches": 0,
               "oldestRetainedLaunch": "2026-10-30T17:59:59.750Z", "launchesInPeriod": 1,
               "launchesWithExecutions": 1, "launches": [launch]}
    tags = {"diagnostic-run": RUN, "metrickit-exit": "background"}
    return {"tags": [{"key": key, "value": value} for key, value in tags.items()],
            "contexts": {"metrickit_exit": {"backgroundTaskAssertionTimeout": "1"},
                         "background_executions": context}}


@functools.cache
def bundle_summary():
    """Return the bundle's own summary of the fixture's diagnostic, with Sentry's debug file and atos faked."""
    record = {"id": "1", "objectName": "PodHaven", "data": {"type": "dbg", "features": ["debug"]}}
    listing = json.dumps({"status": 200, "body": [record]})
    placed = "\n".join(f"{offset:#x}) echo '{name}() (in PodHaven) (PodHaven.swift:1)';;"
                       for offset, name in zip(OFFSETS, NAMES))
    fakes = {"sentry": f"case $2 in *debug_id=*) echo '{listing}';; *) printf '\\317\\372\\355\\376';; esac",
             "atos": f"while read -r offset; do case $offset in {placed} esac; done"}
    with tempfile.TemporaryDirectory() as folder:
        base = Path(folder)
        for name, script in fakes.items():
            (base / name).write_text(f"#!/bin/sh\n{script}\n")
            (base / name).chmod(0o755)
        attachment = base / smoke.ATTACHMENT
        attachment.write_text(json.dumps(smoke.diagnostic(BINARY_UUID, OFFSETS, KILLED["pid"], END)))
        return hang_guard.run(
            [sys.executable, str(ROOT / ".agents/scripts/sentry-cli/summarize_metrickit_diagnostic.py"), str(attachment)],
            capture_output=True, text=True, check=True,
            env={**os.environ, "SENTRY_BIN": str(base / "sentry"), "PATH": folder + os.pathsep + os.environ["PATH"]},
        ).stdout


def fixture():
    sent = json.dumps(smoke.diagnostic(BINARY_UUID, OFFSETS, KILLED["pid"], END), separators=(",", ":")).encode()
    frames = [{"package": "PodHaven", "inApp": True, "symbolicatorStatus": "symbolicated", "function": name}
              for name in NAMES]
    frames.append({"package": "libsystem_kernel.dylib", "inApp": False, "symbolicatorStatus": "missing"})
    context = dict.fromkeys(smoke.CONTEXT_KEYS)
    context.update(type="default", attribution="diagnostic_metadata", termination="watchdog",
                   appVersion=smoke.VERSION, appBuild=smoke.BUILD, osVersion="iPhone OS 27.0 (24A430)",
                   terminationCategory="watchdog",
                   pid=KILLED["pid"], rawPayloadAttachment="included", rawPayloadBytes=len(sent))
    mechanism = {"type": "MXCrashDiagnostic", "handled": False, "synthetic": True,
                 "meta": {"signal": {"number": 9, "name": "SIGKILL"}}}
    tags = {"diagnostic-run": RUN, "metrickit-crash": "watchdog", "dist": smoke.BUILD,
            "release": f"{smoke.BUNDLE}@{smoke.VERSION}+{smoke.BUILD}"}
    event = {
        "entries": [{"type": "exception", "data": {"values": [
            {"mechanism": mechanism, "stacktrace": {"frames": frames}}]}}],
        "tags": [{"key": key, "value": value} for key, value in tags.items()],
        "contexts": {"metrickit_crash": context, "launch_timeline": launch_timeline()},
        "user": {"id": "sdk-installation", "geo": {"city": "Seattle"}},
        "title": NAMES[-1],
    }
    return event, sent, bundle_summary()


class MetricKitSmokeTests(unittest.TestCase):
    def test_fixture_roots_the_call_tree_at_the_crashing_frame(self):
        tree = smoke.diagnostic(BINARY_UUID, OFFSETS, KILLED["pid"], END)["crashDiagnostic"]["callStackTree"]
        names = {binary["uuid"]: binary["name"] for binary in tree["binaryInfo"]}
        frames = tree["callStackThreads"][0]["rootFrames"]
        chain = []
        while frames:
            node, = frames
            chain.append((names[node["binaryUUID"]], node["offsetIntoBinaryTextSegment"]))
            frames = node["subFrames"]
        self.assertEqual(chain, [("libsystem_kernel.dylib", 0x1234)] + [("PodHaven", offset) for offset in reversed(OFFSETS)])

    def test_verify_accepts_symbolicated_frames_with_diagnostic_attribution(self):
        event, sent, summary = fixture()
        result = smoke.verify(event, sent, len(sent), sent, summary, UPLOADER, RUN, KILLED)
        self.assertEqual(result["release"], f"{smoke.BUNDLE}@{smoke.VERSION}+{smoke.BUILD}")
        self.assertEqual(result["inAppFunctions"], NAMES)
        self.assertEqual(result["summarizedFunctions"], [f"{name}() (PodHaven.swift:1)" for name in NAMES])
        self.assertEqual(result["launchTimeline"]["millisecondsAfterOrigin"],
                         {name: 250 + index for index, name in enumerate(smoke.LAUNCH_MILESTONES)})

    def test_verify_accepts_unreadable_launches_left_by_earlier_runs(self):
        event, sent, summary = fixture()
        event["contexts"]["launch_timeline"].update(retainedLaunches=7, unreadableLaunches=6)
        result = smoke.verify(event, sent, len(sent), sent, summary, UPLOADER, RUN, KILLED)
        self.assertEqual(result["launchTimeline"]["retainedLaunches"], 7)

    def test_in_app_offsets_match_each_function_whatever_its_parameters(self):
        demangled = "\n".join([
            "0000000100c459cc T PodHaven.AppLauncher.bootstrap(didFinishLaunchingAt: Foundation.Date) -> ()",
            "0000000100c47968 t closure #1 () async -> () in "
            "PodHaven.AppLauncher.bootstrap(didFinishLaunchingAt: Foundation.Date) -> ()",
            "0000000100c64d3c T PodHavenData.MetricKitMonitor.receive(MetricKit.MetricReport) -> ()",
            "0000000100c6679c T PodHavenData.MetricKitMonitor.receive(MetricKit.DiagnosticReport) -> ()",
            "0000000100c57708 T PodHavenData.MetricKitCrashReport.init(_: MetricKit.DiagnosticReport, "
            "termination: PodHavenData.MetricKitCrashTermination) throws -> PodHavenData.MetricKitCrashReport",
        ]) + "\n"
        outputs = {"otool": "  segname __TEXT\n   vmaddr 0x0000000100000000\n", "nm": "symbols"}
        with patch.object(smoke, "command", side_effect=lambda tool, *_: outputs[tool]), \
                patch.object(smoke.subprocess, "run", return_value=subprocess.CompletedProcess([], 0, demangled)):
            offsets = smoke.in_app_offsets(Path("PodHaven"))
        self.assertEqual(offsets, [0xC459D4, 0xC667A4, 0xC57710])

    def test_diagnostic_names_the_killed_launch_and_ends_after_it(self):
        diagnostic = smoke.diagnostic(BINARY_UUID, OFFSETS, KILLED["pid"], END)
        self.assertEqual(diagnostic["environment"], dict(smoke.ENVIRONMENT, pid=KILLED["pid"]))
        self.assertEqual(diagnostic["timeRange"], {"begin": END - 60 - 978_307_200, "end": END - 978_307_200})

    def test_verify_accepts_binaries_listed_in_any_order(self):
        event, sent, summary = fixture()
        payload = json.loads(sent)
        payload["crashDiagnostic"]["callStackTree"]["binaryInfo"].reverse()
        data = json.dumps(payload, separators=(",", ":")).encode()
        self.assertNotEqual(data, sent)
        smoke.verify(event, data, len(data), sent, summary, UPLOADER, RUN, KILLED)

    def test_verify_rejects_a_timeline_that_is_not_the_killed_launch(self):
        def unmatched(timeline):
            timeline["attribution"] = "not_retained"

        def other_session(timeline):
            timeline["sessionID"] = "0F1E2D3C-4B5A-4978-8695-A4B3C2D1E0F9"

        def diagnostic_build(timeline):
            timeline["appBuild"] = smoke.BUILD

        def missing_milestone(timeline):
            timeline["millisecondsAfterOrigin"].pop(smoke.LAUNCH_MILESTONES[-1])

        def unordered(timeline):
            timeline["millisecondsAfterOrigin"][smoke.LAUNCH_MILESTONES[0]] = 9_000

        def stringified(timeline):
            timeline["millisecondsAfterOrigin"][smoke.LAUNCH_MILESTONES[0]] = "250"

        def fractional(timeline):
            timeline["millisecondsAfterOrigin"][smoke.LAUNCH_MILESTONES[0]] = 250.5

        def first_milestone_origin(timeline):
            timeline["origin"] = "firstMilestone"

        def prewarmed(timeline):
            timeline["prewarmed"] = True

        def extra_field(timeline):
            timeline["title"] = "episode title"

        for mutate in (unmatched, other_session, diagnostic_build, missing_milestone, unordered, stringified,
                       fractional, first_milestone_origin, prewarmed, extra_field):
            with self.subTest(mutate.__name__):
                event, sent, summary = fixture()
                mutate(event["contexts"]["launch_timeline"])
                with self.assertRaises(AssertionError):
                    smoke.verify(event, sent, len(sent), sent, summary, UPLOADER, RUN, KILLED)

    def test_verify_executions_accepts_the_killed_launch_holding_its_task(self):
        result = smoke.verify_executions(exit_event(), RUN, KILLED)
        self.assertEqual(result["heldExecution"]["name"], smoke.HELD_TASK)
        self.assertEqual(result["coverage"], "partial")

    def test_verify_executions_rejects_a_summary_that_does_not_name_the_held_task(self):
        def other_run(event):
            event["tags"][0]["value"] = "other-run"

        def no_timeout(event):
            event["contexts"]["metrickit_exit"]["backgroundTaskAssertionTimeout"] = "0"

        def unavailable(event):
            event["contexts"]["background_executions"]["coverage"] = "unavailable"

        def other_session(event):
            event["contexts"]["background_executions"]["launches"][0]["sessionID"] = "other"

        def ended(event):
            execution = event["contexts"]["background_executions"]["launches"][0]["executions"][0]
            execution.update(heldAtExit=0, lastEnded="2026-10-30T18:00:01.000Z")

        def other_kind(event):
            event["contexts"]["background_executions"]["launches"][0]["executions"][0]["kind"] = "bgTaskScheduler"

        def stringified(event):
            event["contexts"]["background_executions"]["launchesInPeriod"] = "1"

        def extra_field(event):
            event["contexts"]["background_executions"]["launches"][0]["title"] = "episode title"

        for mutate in (other_run, no_timeout, unavailable, other_session, ended, other_kind, stringified, extra_field):
            with self.subTest(mutate.__name__):
                event = exit_event()
                mutate(event)
                with self.assertRaises(AssertionError):
                    smoke.verify_executions(event, RUN, KILLED)

    def test_verify_rejects_misattribution_unsymbolicated_frames_and_private_data(self):
        def uploader_release(event, sent, summary):
            return event, sent, summary, f"{smoke.BUNDLE}@{smoke.VERSION}+{smoke.BUILD}"

        def unsymbolicated(event, sent, summary):
            event["entries"][0]["data"]["values"][0]["stacktrace"]["frames"][0]["symbolicatorStatus"] = "missing"
            return event, sent, summary, UPLOADER

        def outermost_title(event, sent, summary):
            event["title"] = NAMES[0]
            return event, sent, summary, UPLOADER

        def email(event, sent, summary):
            event["user"]["email"] = "listener@example.com"
            return event, sent, summary, UPLOADER

        def extra_context(event, sent, summary):
            event["contexts"]["metrickit_crash"]["composedMessage"] = "runtime value"
            return event, sent, summary, UPLOADER

        def altered_attachment(event, sent, summary):
            return event, sent.replace(b"0x8badf00d", b"0x0badf00d"), summary, UPLOADER

        for mutate in (uploader_release, unsymbolicated, outermost_title, email, extra_context, altered_attachment):
            with self.subTest(mutate.__name__):
                event, sent, summary, uploader = mutate(*fixture())
                with self.assertRaises(AssertionError):
                    smoke.verify(event, sent, len(sent), fixture()[1], summary, uploader, RUN, KILLED)

    def test_verify_rejects_a_summary_without_the_functions_outermost_first(self):
        def innermost_first(lines, path):
            lines[path] = reversed(lines[path])

        def offsets_only(lines, path):
            lines[path] = [line.partition("  " + name)[0] for line, name in zip(lines[path], [*NAMES, "none"])]

        def missing_frame(lines, path):
            del lines[path.start]

        def no_path(lines, path):
            del lines[path.start - 1:path.stop]

        def another_thread(lines, path):
            lines += lines[path.start - 1:path.stop]

        for mutate in (innermost_first, offsets_only, missing_frame, no_path, another_thread):
            with self.subTest(mutate.__name__):
                event, sent, summary = fixture()
                lines = summary.splitlines()
                start = next(index for index, line in enumerate(lines) if "Heaviest path" in line) + 1
                mutate(lines, slice(start, start + len(NAMES) + 1))
                with self.assertRaisesRegex(AssertionError, "[Ss]ummar"):
                    smoke.verify(event, sent, len(sent), sent, "\n".join(lines), UPLOADER, RUN, KILLED)


if __name__ == "__main__":
    unittest.main()
