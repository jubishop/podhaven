"""Exercise the helpers the bin/sentry-*-smoke commands share: Sentry API responses, run evidence, and probe builds."""

from contextlib import chdir, redirect_stdout
from datetime import datetime, timedelta, timezone
import io
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from unittest.mock import patch
from urllib.parse import parse_qs, urlsplit

import hang_guard
import service_guard

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bin"))
import _ios_app
import _ios_step
import _sentry_smoke

PINS = "PodHaven.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
SMOKES = sorted((ROOT / "bin").glob("sentry-*-smoke"))
# The tests fake subprocess.run, which subprocess.check_output calls.
RUN = subprocess.run
ERROR = "/checkout/bin/integration/sentry-siri-publication/PublicationProbe.swift:34:14: error: " \
        "type 'Schema' has no member 'migrate'"
# What dsymutil says of a module that kept output names once the compilation cache has dropped it.
DROPPED_OBJECT = ("warning: failed to load CAS object: unknown object 'llvmcas://07db1ee1'",
                  "warning: llvmcas://07db1ee1: No such file or directory",
                  "warning: /checkout/HangProbe.xcodeproj/llvmcas://07db1ee1: No such file or directory")
# Succeeds only when the build slot that BUILD_SLOT_FD names, the file in its argument, reached it open.
HOLDS_SLOT = """
import os, sys
held, slot = os.fstat(int(os.environ["BUILD_SLOT_FD"])), os.stat(sys.argv[1])
sys.exit((held.st_dev, held.st_ino) != (slot.st_dev, slot.st_ino))
"""
# Stands in for xcodebuild: it prints a warning when it links, and if PRINTED names a pipe's descriptor, it then reports
# that there and builds until it is stopped.
LINKS = r'''
import os, pathlib, signal, sys
args = sys.argv[1:]
builds = pathlib.Path(args[args.index("-derivedDataPath") + 1])
pathlib.Path(args[args.index("-resultBundlePath") + 1]).mkdir()
print("Command line invocation:", flush=True)
if not (builds / "linked").exists():
    # A later build that keeps this one's output doesn't link again.
    print("ld: warning: search path not found", flush=True)
    builds.mkdir(parents=True, exist_ok=True)
    (builds / "linked").touch()
    if "PRINTED" in os.environ:
        os.write(int(os.environ["PRINTED"]), b"printed")
        signal.pause()
'''


class SentrySmokeTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="podhaven sentry smoke ")
        self.addCleanup(temporary.cleanup)
        self.base = Path(temporary.name)
        self.root = self.base / "checkout"
        for name in ("PodHaven.xcodeproj/project.pbxproj", PINS, "bin/check-swift-results", "bin/_checks.py",
                     "bin/_ios_app.py", "bin/_knowledge.py"):
            (self.root / name).parent.mkdir(parents=True, exist_ok=True)
            shutil.copy2(ROOT / name, self.root / name)
        # bin/check-swift-results reads each build's result bundle through xcresulttool.
        self.tools = self.base / "tools"
        self.tools.mkdir()
        (self.tools / "xcrun").write_text(
            '#!/bin/sh\necho \'{"errorCount": 0, "warningCount": 0, "analyzerWarningCount": 0}\'\n')
        (self.tools / "xcrun").chmod(0o755)
        self.derived = self.base / "DerivedData/PodHaven-checkout"
        self.calls = []
        self.build_log = ["SwiftCompile normal arm64 Compiling Probe.swift"]
        self.build_status = 0
        self.link_warning = self.slot = None
        self.kept_warnings = ()
        self.scanned = "full"
        self.rejected = None

    def command(self, *args, **kwargs):
        self.calls.append(args)
        if args[0] == "plutil":
            return RUN(args, cwd=self.root, check=True, capture_output=True, text=True).stdout.strip()
        if args == ("git", "rev-parse", "--short", "HEAD"):
            return "abc1234"
        raise AssertionError(f"Unexpected command: {args}")

    def run_command(self, args, **kwargs):
        self.calls.append(tuple(args))
        if args[0] == str(self.root / "bin/check-swift-results"):
            path = str(self.tools) + os.pathsep + os.environ["PATH"]
            return RUN(args, **{**kwargs, "env": {**os.environ, "PATH": path, "PYTHONDONTWRITEBYTECODE": "1"}})
        if args[0] != "xcodebuild":
            raise AssertionError(f"Unexpected command: {args}")
        Path(args[args.index("-resultBundlePath") + 1]).mkdir()
        if self.slot:
            held = RUN([sys.executable, "-c", HOLDS_SLOT, str(self.slot)], **{**kwargs, "stdout": subprocess.PIPE})
            self.assertEqual(held.returncode, 0, held.stdout)
        derived = Path(args[args.index("-derivedDataPath") + 1])
        lines, linked = [*self.build_log, *(self.kept_warnings if derived.exists() else ())], derived / "linked"
        derived.mkdir(parents=True, exist_ok=True)
        if self.link_warning and not linked.exists():
            # A later build that keeps this one's output doesn't link again.
            linked.touch()
            lines = [*lines, self.link_warning]
        kwargs["stdout"].write("\n".join(lines) + "\n")
        return subprocess.CompletedProcess(args, self.build_status)

    def build_only(self, smoke, *arguments):
        module = _sentry_smoke.load(smoke.name.replace("-", "_"), smoke)
        with patch.object(_sentry_smoke, "ROOT", self.root), \
                patch.object(_sentry_smoke, "command", self.command), \
                patch.object(_sentry_smoke, "derived_data", return_value=self.derived), \
                patch.object(_sentry_smoke, "package_folder", return_value=self.derived / "SourcePackages"), \
                patch.object(_sentry_smoke.subprocess, "run", self.run_command), \
                patch("sys.argv", [smoke.name, "--build-only", *arguments]), \
                redirect_stdout(io.StringIO()) as output:
            module.main()
        self.output = output.getvalue()
        return module

    @staticmethod
    def answer(response, **kwargs):
        """Answer as the CLI does, which prints the response to a failed request too, then exits 60."""
        result = subprocess.CompletedProcess("sentry", 0 if response["status"] == 200 else 60, json.dumps(response), "")
        if kwargs.get("check"):
            result.check_returncode()
        return result

    def test_smokes_unwrap_the_clis_response_and_say_why_sentry_refused_a_request(self):
        smoke = _sentry_smoke.load("sentry_siri_smoke", ROOT / "bin/sentry-siri-smoke")
        response = {"status": 200, "statusText": "OK", "body": {"entries": []}}
        with patch.object(subprocess, "run", lambda args, **kwargs: self.answer(response, **kwargs)):
            self.assertEqual(smoke.api("test/"), {"entries": []})
            response = {"status": 403, "statusText": "Forbidden", "body": {"detail": "denied"}}
            with self.assertRaisesRegex(ValueError, "HTTP 403: denied"):
                smoke.api("test/")

    def sentry_logs(self, args, **kwargs):
        """Answer a log query as Sentry can: from a sample that lacks the probe's log, unless asked for every log, and
        as the CLI can: from its cache, unless told not to."""
        self.assertEqual(args[0], "sentry")
        if args[1] == "explore":
            return subprocess.CompletedProcess(args, 0, json.dumps({"data": []}), "")
        query = parse_qs(urlsplit(args[2]).query)
        self.assertEqual(query["dataset"], ["logs"])
        start, end = (datetime.fromisoformat(query[bound][0]) for bound in ("start", "end"))
        self.assertLessEqual(start, datetime.now(timezone.utc) - timedelta(minutes=59))
        self.assertLessEqual(end, datetime.now(timezone.utc))
        accurate = query.get("sampling") == ["HIGHEST_ACCURACY"]
        fresh = (kwargs.get("env") or {}).get("SENTRY_NO_CACHE") == "1"
        rows = [{field: query["query"][0] for field in query["field"]}] if accurate and fresh else []
        response = {"status": 200, "body": {
            "data": rows, "meta": {"dataScanned": self.scanned if accurate else "partial"}}}
        if self.rejected:
            response = {"status": 400, "body": {"detail": self.rejected}}
        return self.answer(response, **kwargs)

    def read_logs(self):
        """Return, for each smoke that reads its probe's log, that read with the query and fields it must ask for."""
        hang, publication, request = (
            _sentry_smoke.load(name.replace("-", "_"), ROOT / "bin" / name)
            for name in ("sentry-hang-smoke", "sentry-siri-publication-smoke", "sentry-siri-request-smoke"))
        return [(lambda: hang.logged_loops("SESSION", timeout=-1),
                 f'logSessionID:SESSION message:"{hang.LOOP_DETECTED}"', [*hang.LOOP_FIELDS, "observed_timestamp"]),
                (lambda: publication.fetch_logs("RUN"), "diagnostic-run:RUN", publication.FIELDS),
                (lambda: request.fetch_logs("RUN"), "diagnostic-run:RUN", request.FIELDS)]

    def test_smokes_read_their_probes_log_from_every_log_rather_than_a_sample(self):
        for read, query, fields in self.read_logs():
            with self.subTest(query=query), patch.object(subprocess, "run", self.sentry_logs):
                self.assertEqual(read(), [{field: query for field in fields}])

    def test_smokes_fail_a_log_read_that_sentry_still_samples(self):
        for read, query, _ in self.read_logs():
            for scanned in ("partial", None):
                self.scanned = scanned
                with self.subTest(query=query, scanned=scanned), \
                        patch.object(subprocess, "run", self.sentry_logs), \
                        self.assertRaisesRegex(ValueError, "sample"):
                    read()

    def test_smokes_say_why_sentry_rejected_a_log_read(self):
        self.rejected = "Parse error at '((('"
        for read, query, _ in self.read_logs():
            with self.subTest(query=query), patch.object(subprocess, "run", self.sentry_logs), \
                    self.assertRaisesRegex(ValueError, re.escape(f"HTTP 400: {self.rejected}")):
                read()

    def test_new_runs_prune_older_evidence_and_keep_other_entries(self):
        output = self.base / ".cache/sentry-hang-smoke"
        other = ["build", "HangProbe.xcodeproj"]
        seeded = [f"{index:032x}" for index in range(5)]
        for index, name in enumerate([*other, *seeded]):
            (output / name).mkdir(parents=True)
            os.utime(output / name, ns=((index + 1) * 10**9,) * 2)
        (output / "notes.txt").write_text("keep")
        other.append("notes.txt")
        run, evidence = _sentry_smoke.start_run(output)
        self.assertEqual(evidence, output / run)
        self.assertTrue(evidence.is_dir())
        self.assertEqual({path.name for path in output.iterdir()}, {*other, *seeded[-2:], run})
        later, _ = _sentry_smoke.start_run(output)
        self.assertEqual({path.name for path in output.iterdir()}, {*other, seeded[-1], run, later})

    def test_build_only_builds_each_probe_for_any_simulator_and_nothing_else(self):
        for smoke in SMOKES:
            with self.subTest(smoke=smoke.name):
                self.calls.clear()
                module = self.build_only(smoke)
                output = self.root / ".cache" / smoke.name
                builds = [call for call in self.calls if call[0] == "xcodebuild"]
                self.assertEqual(len(builds), 1)
                build = builds[0]
                self.assertEqual(build[build.index("-configuration") + 1], "Development")
                self.assertEqual(build[build.index("-destination") + 1], "generic/platform=iOS Simulator")
                self.assertIn("ARCHS=arm64", build)
                self.assertIn(f"COMPILATION_CACHE_CAS_PATH={self.derived.parent / 'CompilationCache.noindex'}", build)
                self.assertEqual(Path(build[build.index("-project") + 1]), output / "HangProbe.xcodeproj")
                self.assertEqual(Path(build[build.index("-derivedDataPath") + 1]),
                                 self.derived / "SentryProbes" / module.INTEGRATION)
                self.assertEqual(Path(build[build.index("-resultBundlePath") + 1]), output / "build/build.xcresult")
                # The MetricKit smoke's probe builds with settings of its own, in both modes.
                settings = getattr(module, "SETTINGS", ())
                self.assertIn("GIT_COMMIT_HASH=abc1234", build)
                self.assertEqual(build[len(build) - len(settings):], settings)
                project = (output / "HangProbe.xcodeproj/project.pbxproj").read_text()
                self.assertIn(str(self.root / "bin/integration" / module.INTEGRATION), project)
                self.assertIn(module.BUNDLE, project)
                objects = plistlib.loads(project.encode())["objects"]
                phases = [objects[key].get("shellScript", "") for value in objects.values()
                          if value["isa"] == "PBXNativeTarget" and value["name"] == "PodHaven"
                          for key in value["buildPhases"]]
                # The app needs its model to build, but a formatter change must not affect a probe.
                self.assertTrue(any("bin/fetch-embedding-model" in script for script in phases))
                self.assertFalse(any("bin/format-swift" in script for script in phases))
                self.assertEqual({Path(call[0]).name for call in self.calls},
                                 {"plutil", "git", "check-swift-results", "xcodebuild"})
                self.assertEqual((output / "build/build.log").read_text(), self.build_log[0] + "\n")
                self.assertEqual(self.output,
                                 f"Built the {module.INTEGRATION} probe; log: {output / 'build/build.log'}\n")

    def test_a_probes_build_inherits_the_build_slot_its_check_holds(self):
        self.slot = self.base / "slot-1.lock"
        with self.slot.open("w") as slot:
            os.set_inheritable(slot.fileno(), True)
            with patch.dict(os.environ, BUILD_SLOT_FD=str(slot.fileno())):
                for smoke in SMOKES:
                    with self.subTest(smoke=smoke.name):
                        self.build_only(smoke)

    def test_build_only_runs_never_prune_a_smoke_runs_evidence(self):
        smoke = ROOT / "bin/sentry-siri-publication-smoke"
        run, evidence = _sentry_smoke.start_run(self.root / ".cache" / smoke.name)
        for _ in range(_sentry_smoke.RETAINED_RUNS + 1):
            self.build_only(smoke)
        self.assertEqual({path.name for path in evidence.parent.iterdir()}, {run, "build", "HangProbe.xcodeproj"})

    def test_build_only_puts_a_builds_evidence_in_the_new_folder_its_caller_names(self):
        for smoke in SMOKES:
            with self.subTest(smoke=smoke.name):
                self.build_only(smoke)
                earlier = self.root / ".cache" / smoke.name / "build/build.log"
                earlier.write_text("An earlier run's")
                evidence = self.base / "run" / smoke.name
                with chdir(self.base):
                    self.build_only(smoke, "--evidence", str(evidence.relative_to(self.base)))
                self.assertLessEqual({"build.log", "build.xcresult"}, {path.name for path in evidence.iterdir()})
                self.assertEqual(earlier.read_text(), "An earlier run's")
                with self.assertRaises(FileExistsError):
                    self.build_only(smoke, "--evidence", str(evidence))
                self.assertTrue((evidence / "build.log").exists())

    def test_a_probe_that_no_longer_builds_fails_with_its_errors(self):
        self.build_log = [ERROR, "** BUILD FAILED **", "The following build commands failed:", ERROR]
        self.build_status = 65
        smoke = ROOT / "bin/sentry-siri-publication-smoke"
        with self.assertRaises(RuntimeError) as raised:
            self.build_only(smoke)
        log = self.root / ".cache" / smoke.name / "build/build.log"
        self.assertEqual(str(raised.exception),
                         f"The sentry-siri-publication probe failed to build; see {log}\n{ERROR}")
        self.assertFalse(any(call[0].endswith("check-swift-results") for call in self.calls))

    def test_a_build_warning_fails(self):
        self.build_log = ["/checkout/bin/integration/sentry-hang/HangProbe.swift:3:7: warning: variable 'value' "
                          "was never mutated"]
        with self.assertRaisesRegex(RuntimeError, "was never mutated"):
            self.build_only(ROOT / "bin/sentry-hang-smoke")

    def test_a_warning_that_only_a_new_build_prints_fails_every_build_until_it_is_fixed(self):
        self.link_warning = "ld: warning: search path not found"
        for status in (0, 65, 0):
            self.build_status = status
            with self.assertRaises(RuntimeError) as raised:
                self.build_only(ROOT / "bin/sentry-hang-smoke")
            if not status:
                self.assertIn(self.link_warning, str(raised.exception))
        self.link_warning = None
        self.build_only(ROOT / "bin/sentry-hang-smoke")
        self.assertFalse((self.derived / "SentryProbes/sentry-hang/linked").exists())

    def xcodebuilds(self, smoke):
        """Build a probe, returning how often xcodebuild ran and why the build failed, if it did."""
        self.calls.clear()
        failure = None
        try:
            self.build_only(smoke)
        except RuntimeError as error:
            failure = str(error)
        return sum(call[0] == "xcodebuild" for call in self.calls), failure

    def test_a_probe_whose_kept_output_names_dropped_objects_builds_once_more_from_scratch(self):
        for smoke in SMOKES:
            with self.subTest(smoke=smoke.name):
                self.kept_warnings = DROPPED_OBJECT
                self.assertEqual(self.xcodebuilds(smoke), (1, None))
                self.assertEqual(self.xcodebuilds(smoke), (2, None))
                self.assertIn("building it again from scratch", self.output)
                log = self.root / ".cache" / smoke.name / "build/build.log"
                self.assertEqual(log.read_text(), self.build_log[0] + "\n")
                # The new output is kept in turn.
                self.kept_warnings = ()
                self.assertEqual(self.xcodebuilds(smoke), (1, None))

    def test_any_other_warning_and_a_dropped_object_from_scratch_still_fail_a_probe(self):
        smoke, clean = ROOT / "bin/sentry-hang-smoke", self.build_log
        self.build_log = [*clean, *DROPPED_OBJECT]
        builds, failure = self.xcodebuilds(smoke)
        self.assertEqual(builds, 1)
        self.assertIn(DROPPED_OBJECT[0], failure)
        self.build_log = clean
        self.assertEqual(self.xcodebuilds(smoke), (1, None))
        other = "ld: warning: search path not found"
        for warnings in ([other], [*DROPPED_OBJECT, other]):
            self.kept_warnings = warnings
            builds, failure = self.xcodebuilds(smoke)
            self.assertEqual(builds, 1)
            self.assertIn(other, failure)
            # The failed build's output isn't kept.
            self.assertEqual(self.xcodebuilds(smoke), (1, None))
        # Only the second of two builds counts, and here only that one links.
        (self.derived / "SentryProbes/sentry-hang/linked").touch()
        self.kept_warnings, self.link_warning = DROPPED_OBJECT, "ld: warning: library not found"
        builds, failure = self.xcodebuilds(smoke)
        self.assertEqual(builds, 2)
        self.assertIn(self.link_warning, failure)
        self.assertNotIn(DROPPED_OBJECT[0], failure)

    def test_a_warning_printed_before_a_stop_fails_the_next_build(self):
        for name in ("_build_warnings.py", "_ios_stops.py", "_sentry_api.py", "_sentry_smoke.py", "_worktrees.py",
                     *(smoke.name for smoke in SMOKES)):
            shutil.copy2(ROOT / "bin" / name, self.root / "bin" / name)
        (self.tools / "xcodebuild").write_text(f"#!{sys.executable}\n{hang_guard.limited(LINKS)}")
        (self.tools / "xcodebuild").chmod(0o755)
        env = {key: value for key, value in os.environ.items() if not key.startswith(("GIT_", "BUILD_SLOT"))}
        env.update(HOME=str(self.base / "home"), PATH=str(self.tools) + os.pathsep + os.environ["PATH"],
                   PYTHONDONTWRITEBYTECODE="1", GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                   GIT_AUTHOR_NAME="Test", GIT_AUTHOR_EMAIL="test@example.com", GIT_COMMITTER_NAME="Test",
                   GIT_COMMITTER_EMAIL="test@example.com")
        for command in (("init", "--quiet"), ("add", "--all"), ("commit", "--quiet", "--message", "Add the app")):
            subprocess.run(["git", *command], cwd=self.root, env=env, check=True)
        for smoke in SMOKES:
            with self.subTest(smoke=smoke.name):
                command = [str(self.root / "bin" / smoke.name), "--build-only"]
                reading, printed = os.pipe()
                with open(reading, "rb") as reports, tempfile.TemporaryFile("w+") as log:
                    step = _ios_step.Step(command, passed=(printed,), cwd=self.root,
                                          env={**env, "PRINTED": str(printed)}, stdin=subprocess.DEVNULL, stdout=log,
                                          stderr=subprocess.STDOUT)
                    os.close(printed)
                    try:
                        # Ends without a report if the smoke fails before its build prints the warning.
                        report = reports.read(len(b"printed"))
                        step.stop()
                    finally:
                        step.close()
                    log.seek(0)
                    self.assertEqual(report, b"printed", log.read())
                result = hang_guard.run(command, cwd=self.root, env=env, text=True, capture_output=True)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn("ld: warning: search path not found", result.stderr)

    def test_a_build_stopped_while_its_warnings_are_read_starts_over(self):
        smoke = ROOT / "bin/sentry-hang-smoke"
        output = self.derived / "SentryProbes/sentry-hang/Build"
        output.mkdir(parents=True)
        with patch.object(_ios_app, "warning_lines", side_effect=KeyboardInterrupt), \
                self.assertRaises(KeyboardInterrupt):
            self.build_only(smoke)
        self.build_only(smoke)
        self.assertFalse(output.exists())

    def test_a_probe_keeps_its_output_across_a_package_update(self):
        smoke = ROOT / "bin/sentry-hang-smoke"
        self.build_only(smoke)
        output = self.derived / "SentryProbes/sentry-hang/Build"
        output.mkdir(parents=True)
        pins = (self.root / PINS).read_text()
        (self.root / PINS).write_text(pins.replace('"version" : "', '"version" : "99'))
        self.assertNotEqual((self.root / PINS).read_text(), pins)
        self.build_only(smoke)
        self.assertTrue(output.is_dir())

    def test_every_sentry_probe_marks_its_events_and_logs_with_its_diagnostic_run(self):
        probes = {path: path.read_text() for path in sorted((ROOT / "bin/integration").glob("*/*.swift"))
                  if "Telemetry.start" in path.read_text()}
        logging = [path for path, source in probes.items()
                   if "SentryLogHandler" in source or "SentrySDK.logger" in source]
        self.assertTrue(probes)
        self.assertTrue(logging)
        for probe, source in probes.items():
            with self.subTest(probe=probe.relative_to(ROOT)):
                self.assertIn('scope.setTag(value: run, key: "diagnostic-run")', source,
                              "Sentry intake skips probe events only by their diagnostic-run tag")
                if probe in logging:
                    self.assertIn('scope.setAttribute(value: run, key: "diagnostic-run")', source,
                                  "Sentry log triage leaves probe logs out only by their diagnostic-run attribute")


if __name__ == "__main__":
    unittest.main()
