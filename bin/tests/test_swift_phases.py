"""Run PodHaven's own Swift phases through bin/check-application in a disposable repository with fake Apple tools."""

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

import fake_caffeinate
import hang_guard
import service_guard

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bin"))
import _swift_phases

SCRIPTS = ("check-application", "check-swift-results", "_checks.py", "_ios_app.py", "_ios_build_slot.py",
           "_ios_lane_host.py", "_ios_slots.py", "_ios_step.py", "_knowledge.py", "_swift_phases.py")
PHASES = ("database-pool", "priority-arguments", "siri-performance", "opml-performance")
APP_PINS = "PodHaven.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
PINS = {"pins": [{"identity": "swift-syntax", "state": {"branch": "main", "revision": "a" * 40}}]}
TEST_HOST = "com.artisanalsoftware.PodHaven.debug"
# Test files whose suites the database-pool phase runs, with one that no pattern matches.
SUITE_FILES = {
    "PodHavenTests/SmartListRepoTests.swift":
        '@Suite("of SmartListRepo tests", .container)\nclass SmartListRepoTests {}\n',
    "PodHavenTests/RecommendationTests/EmbeddingRepoTests.swift":
        '@Suite("Embedding repo tests", .container)\nfinal class EmbeddingRepoTests {\n'
        '  @Suite("nested") struct Nested {}\n}\n',
    "PodHavenTests/TagsTests.swift": '@Suite("of Tag tests", .container)\nclass TagsTests {}\n',
    "PodHavenTests/DatabaseTests/RepoFreshnessCadenceTests.swift":
        '@Suite("of Repo freshness cadence tests", .container)\nclass RepoFreshnessCadenceTests {}\n',
    "PodHavenTests/QueueTests.swift": '@Suite("of Queue repo tests", .container)\nclass QueueTests {}\n',
    "PodHavenTests/ObservatoryTests/ObservatoryQueueTests.swift":
        '@Suite("of Observatory queue tests", .container)\n@MainActor actor ObservatoryQueueTests {}\n\n'
        '@Suite("of Observatory metadata tests", .container)\nstruct MetadataTests {}\n',
    "PodHavenTests/ObservatoryTests/ObservatoryFixtures.swift": "enum ObservatoryFixtures {}\n",
    "PodHavenTests/OtherTests.swift": '@Suite("of other tests", .container)\nstruct OtherTests {}\n',
}
POOL_SUITES = ["EmbeddingRepoTests", "MetadataTests", "ObservatoryQueueTests", "QueueTests",
               "RepoFreshnessCadenceTests", "SmartListRepoTests", "TagsTests"]
# Stands in for each Apple tool, ssh, bin/check-ios, and a Sentry smoke, recording each call.
FAKE = r'''
import fcntl, json, os, pathlib, subprocess, sys, time, uuid
name, args = pathlib.Path(sys.argv[0]).name, sys.argv[1:]
base = pathlib.Path(os.environ["PHASES_FIXTURE"])
home = pathlib.Path.home()
fault = os.environ.get("PHASES_FAULT", "")


def held(path):
    try:
        with (home / ".cache/ios-app" / path).open("r") as probe:
            fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    except OSError:
        return False
    return False


call = {"name": name, "args": args, "slot": held("validation-slot-1.lock"), "lock": held("my-mac-tests.lock"),
        "database": os.environ.get("TEST_RUNNER_PODHAVEN_TEST_DATABASE")}
with (base / "calls").open("a") as stream:
    stream.write(json.dumps(call) + "\n")


def leave(entry):
    (home / "Library/Containers/test-host/Data" / entry).mkdir(parents=True)


if name == "sw_vers":
    print("27.0")
elif name == "xcodebuild" and args == ["-version"]:
    print("Xcode 27.0\nBuild version 27A1")
elif name == "xcodebuild":
    bundle = pathlib.Path(args[args.index("-resultBundlePath") + 1])
    print("Command line invocation:")
    if os.environ.get("SDKROOT"):
        sys.exit("Xcode must choose the SDK for its destination")
    if fault == "leak:" + bundle.stem:
        leave("tmp/Left by " + bundle.stem)
    leave("tmp/TemporaryItems") if not (home / "Library/Containers/test-host/Data/tmp/TemporaryItems").exists() else 0
    leave(f"{str(uuid.uuid4()).upper()}-{os.getpid()}-{time.monotonic_ns():016X}")
    if fault == "warning:" + bundle.stem:
        print("PodHavenTests/ProbeTests.swift:2:7: warning: variable 'value' was never mutated")
    if fault != "no-bundle:" + bundle.stem:
        bundle.mkdir()
    if fault == "fails:" + bundle.stem:
        sys.exit(65)
elif name == "xcrun" and args[:2] == ["xcresulttool", "export"]:
    output = pathlib.Path(args[args.index("--output-path") + 1])
    output.mkdir(parents=True)
    (output / "StandardOutputAndStandardError.txt").write_text("Tests completed")
elif name == "xcrun" and "build-results" in args:
    print(json.dumps({"errorCount": 0, "warningCount": 0, "analyzerWarningCount": 0}))
elif name == "xcrun" and "summary" in args:
    print(json.dumps({"result": "Passed", "passedTests": 20, "failedTests": 0, "skippedTests": 0}))
elif name == "xcrun" and "tests" in args:
    tests = json.loads((base / "arguments.json").read_text())
    if fault == "argument":
        tests["WorkerTaskPriorityTests/backgroundExecution(process:)"].remove(".cachePurge")
    print(json.dumps({"testNodes": [{"nodeType": "Test Case", "nodeIdentifier": test, "children": [
        {"nodeType": "Arguments", "name": argument, "result": "Passed"} for argument in arguments]}
        for test, arguments in tests.items()]}))
elif name == "sentry-probe-smoke":
    if fault == "probe":
        sys.exit("Probe.swift:34:14: error: type 'Schema' has no member 'migrate'")
elif name == "check-ios":
    evidence = pathlib.Path.cwd() / ".build/xcode/check/run"
    if fault in ("signing", "remote") and "--here" not in args:
        evidence.mkdir(parents=True)
        reason = "error: No profiles for 'PodHaven' were found" if fault == "signing" else "error: a test failed"
        (evidence / "tests-My-Mac.log").write_text(reason + "\n")
        sys.exit("The tests failed\nbin/check-ios failed on the second Mac, test-mac: Tests on My Mac failed; its "
                 f"evidence is in {evidence}")
    if fault == "check-ios":
        sys.exit("Swift format check failed")
    if fault == "leak:check-ios":
        evidence.mkdir(parents=True)
        print(f"Check evidence: {evidence}")
        with (evidence / "tests-My-Mac.log").open("w") as log:
            log.write("Testing\n")
            leave("tmp/Left by check-ios")
            log.write("Tested\n")
    print("iOS checks passed")
elif name != "ssh":
    sys.exit(f"Unexpected command: {name} {args}")
'''


@unittest.skipUnless(sys.platform == "darwin", "The Swift phases run only on a Mac")
class SwiftPhasesTests(unittest.TestCase):
    def setUp(self):
        self.base = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="podhaven swift phases "))).resolve()
        self.repo, self.home, commands = self.base / "checkout", self.base / "home", self.base / "commands"
        self.data = self.home / "Library/Containers/test-host/Data"
        for folder in (self.repo / "bin/tests", self.data / "tmp", commands):
            folder.mkdir(parents=True)
        (self.data.parent / ".com.apple.containermanagerd.metadata.plist").write_bytes(
            plistlib.dumps({"MCMMetadataIdentifier": TEST_HOST}))
        for name in SCRIPTS:
            shutil.copy2(ROOT / "bin" / name, self.repo / "bin" / name)
        for path in (*(commands / name for name in ("xcodebuild", "xcrun", "sw_vers", "ssh")),
                     self.repo / "bin/check-ios", self.repo / "bin/sentry-probe-smoke"):
            path.write_text(f"#!{sys.executable}\n{FAKE}")
            path.chmod(0o755)
        fake_caffeinate.install(commands)
        shutil.copy2(ROOT / ".project-starter.json", self.repo)
        (self.base / "arguments.json").write_text(json.dumps(
            {test: sorted(arguments) for test, arguments in _swift_phases.ARGUMENTS.items()}))
        for name, text in {
            **SUITE_FILES, APP_PINS: json.dumps(PINS), "PodHavenMacros/Package.resolved": json.dumps(PINS),
            ".gitignore": ".build/\n", "bin/integration/sentry-probe/Probe.swift": "struct Probe {}\n",
            "bin/tests/test_probe.py": "import unittest\n\n\nclass ProbeTests(unittest.TestCase):\n"
                                       "    def test_runs(self):\n        pass\n",
        }.items():
            (self.repo / name).parent.mkdir(parents=True, exist_ok=True)
            (self.repo / name).write_text(text)
        self.env = {key: value for key, value in os.environ.items()
                    if not key.startswith(("GIT_", "IOS_APP_", "BUILD_SLOT"))}
        self.env.update(HOME=str(self.home), PATH=str(commands) + os.pathsep + os.environ["PATH"],
                        PHASES_FIXTURE=str(self.base), PYTHONDONTWRITEBYTECODE="1", SDKROOT="/mac.sdk",
                        GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull, GIT_AUTHOR_NAME="Test",
                        GIT_AUTHOR_EMAIL="test@example.com", GIT_COMMITTER_NAME="Test",
                        GIT_COMMITTER_EMAIL="test@example.com")
        self.git("init", "--quiet", "--initial-branch=main")
        self.commit("Add the app")

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.repo, env=self.env, check=True, capture_output=True,
                              text=True).stdout.strip()

    def commit(self, message):
        self.git("add", "--all")
        self.git("commit", "--quiet", "--message", message)

    def check(self, fault="", repo=None):
        """Run the application checks, and return their result and the calls they made."""
        (self.base / "calls").write_text("")
        repo = repo or self.repo
        result = hang_guard.run([sys.executable, str(repo / "bin/check-application")], cwd=repo,
                                env={**self.env, "PHASES_FAULT": fault}, text=True, capture_output=True)
        return result, [json.loads(line) for line in (self.base / "calls").read_text().splitlines()]

    def assert_passed(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def assert_failed(self, result, message):
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn(message, result.stderr)
        self.assertTrue(result.stderr.endswith("Application checks failed: Swift checks\n"), result.stderr)

    @staticmethod
    def phases_run(calls):
        """Return each xcodebuild test call by the name of its phase, in the order they ran."""
        return {Path(call["args"][call["args"].index("-resultBundlePath") + 1]).stem: call for call in calls
                if call["name"] == "xcodebuild" and "test" in call["args"]}

    def test_every_phase_runs_after_check_ios_and_a_later_run_in_any_worktree_reuses_the_pass(self):
        result, calls = self.check()
        self.assert_passed(result)
        names = [call["name"] for call in calls if call["name"] in ("check-ios", "sentry-probe-smoke")]
        self.assertEqual(names, ["check-ios", "sentry-probe-smoke"])
        check_ios = next(call for call in calls if call["name"] == "check-ios")
        # It may run in the second Mac's lane, so it takes a validation slot here only when it runs here.
        self.assertEqual((check_ios["args"], check_ios["slot"]), (["--reuse"], False))
        smoke = next(call for call in calls if call["name"] == "sentry-probe-smoke")
        self.assertEqual((smoke["args"], smoke["slot"]), (["--build-only"], True))
        tests = self.phases_run(calls)
        self.assertEqual(tuple(tests), PHASES)
        selections = {name: [arg.removeprefix("-only-testing:PodHavenTests/") for arg in call["args"]
                             if arg.startswith("-only-testing:")] for name, call in tests.items()}
        self.assertEqual(selections, {
            "database-pool": POOL_SUITES,
            "priority-arguments": ["BackgroundTaskSchedulerTests", "SilenceSchedulerTests",
                                   "WorkerTaskPriorityTests"],
            "siri-performance": ["SiriLargeCatalogTests"], "opml-performance": ["OPMLLargeImportTests"]})
        for name, call in tests.items():
            with self.subTest(phase=name):
                args = call["args"]
                self.assertTrue(call["slot"] and call["lock"], call)
                self.assertEqual(call["database"], "pool" if name == "database-pool" else None)
                self.assertEqual(args[args.index("-testPlan") + 1],
                                 "PodHavenTiming" if name.endswith("performance") else "PodHaven")
                self.assertEqual(args[args.index("-destination") + 1], "platform=macOS,name=My Mac")
                self.assertIn("-hideShellScriptEnvironment", args)
        other = self.base / "worktree"
        self.git("worktree", "add", "--quiet", "--detach", str(other))
        for repo in (self.repo, other):
            result, calls = self.check(repo=repo)
            self.assert_passed(result)
            self.assertIn("PodHaven's own Swift phases already passed for these files", result.stdout)
            self.assertEqual(self.phases_run(calls), {})

    def test_a_changed_probe_or_app_file_runs_the_phases_again(self):
        self.assert_passed(self.check()[0])
        (self.repo / "bin/integration/sentry-probe/Probe.swift").write_text("struct Changed {}\n")
        self.assertEqual(tuple(self.phases_run(self.check()[1])), PHASES)
        self.assertEqual(self.phases_run(self.check()[1]), {})
        # A pass covers only committed app files.
        (self.repo / "PodHavenTests/OtherTests.swift").write_text("struct Changed {}\n")
        for _ in range(2):
            result, calls = self.check()
            self.assert_passed(result)
            self.assertEqual(tuple(self.phases_run(calls)), PHASES)

    def test_a_failed_phase_stops_the_rest_and_records_no_pass(self):
        cases = {"check-ios": ("bin/check-ios failed with status 1", ()),
                 "probe": ("type 'Schema' has no member 'migrate'", ()),
                 "fails:database-pool": ("database-pool failed (xcodebuild status 65)", PHASES[:1]),
                 "warning:priority-arguments": ("variable 'value' was never mutated", PHASES[:2]),
                 "argument": ("WorkerTaskPriorityTests/backgroundExecution(process:) is missing .cachePurge",
                              PHASES[:2]),
                 "no-bundle:opml-performance": ("opml-performance made no result bundle", PHASES)}
        for fault, (message, phases) in cases.items():
            with self.subTest(fault=fault):
                result, calls = self.check(fault)
                self.assert_failed(result, message)
                self.assertEqual(tuple(self.phases_run(calls)), phases)
        self.assertEqual(tuple(self.phases_run(self.check()[1])), PHASES)

    def test_macro_pins_that_differ_from_the_apps_stop_before_check_ios(self):
        path = self.repo / "PodHavenMacros/Package.resolved"
        path.write_text(json.dumps({"pins": [{"identity": "swift-syntax", "state": {"version": "604.0.0"}}]}))
        result, calls = self.check()
        self.assert_failed(result, "swift-syntax (macros 604.0.0, app main aaaaaaaaaaaa)")
        path.write_text("{")
        self.assert_failed(self.check()[0], "Could not read package pins from PodHavenMacros/Package.resolved")
        self.assertNotIn("check-ios", [call["name"] for call in calls])

    def test_only_a_build_the_second_mac_cannot_sign_renews_its_signing_and_checks_here(self):
        result, calls = self.check("signing")
        self.assert_passed(result)
        self.assertEqual([call["args"] for call in calls if call["name"] == "check-ios"],
                         [["--reuse"], ["--reuse", "--here"]])
        request, = (call["args"] for call in calls if call["name"] == "ssh")
        self.assertEqual(request[-2:], ["test-mac", 'touch "$HOME"/' + "'Library/Application Support/home-infra/"
                                                    "mac-mini/signing-renewal-requested'"])
        shutil.rmtree(self.repo / ".build")
        result, calls = self.check("remote")
        self.assert_failed(result, "bin/check-ios failed with status 1")
        self.assertEqual([call["name"] for call in calls if call["name"] in ("check-ios", "ssh")], ["check-ios"])

    def test_files_this_checks_tests_leave_in_the_test_hosts_temporary_directory_fail_it(self):
        # Another run's tests left this one.
        (self.data / "tmp/Earlier").mkdir()
        for source in ("check-ios", "siri-performance"):
            with self.subTest(source=source):
                result, _ = self.check("leak:" + source)
                self.assert_failed(result, f"Tests left 1 new entries in {self.data / 'tmp'}: Left by {source}; "
                                           "put test files under TestFiles.uniqueURL()")
                (self.data / f"tmp/Left by {source}").rmdir()
        self.assert_passed(self.check()[0])

    def test_coverage_directories_of_ended_test_hosts_are_removed(self):
        with subprocess.Popen(["/bin/cat"], stdin=subprocess.PIPE) as running:
            kept = self.data / f"{'0' * 8}-0000-0000-0000-{'0' * 12}-{running.pid}-{'0' * 16}"
            kept.mkdir()
            self.assert_passed(self.check()[0])
            left = [path.name for path in self.data.iterdir()]
            self.assertCountEqual(left, ["tmp", kept.name])
            running.stdin.close()

    def test_a_missing_test_host_container_fails(self):
        shutil.rmtree(self.data.parent)
        (self.data / "tmp").mkdir(parents=True)
        self.assert_failed(self.check()[0], f"Could not find the {TEST_HOST} container")

    def test_unreadable_database_pool_suites_fail_before_any_phase(self):
        cases = {"TagsTests": ("struct TagsTests {}\n", "No suite found in the test files matching"),
                 "QueueTests": ('@Suite(\n  "of Queue repo tests"\n)\nclass QueueTests {}\n',
                                "Could not read the name of each suite in PodHavenTests/QueueTests.swift")}
        for name, (text, message) in cases.items():
            with self.subTest(suite=name):
                path = self.repo / f"PodHavenTests/{name}.swift"
                original = path.read_text()
                path.write_text(text)
                result, calls = self.check()
                self.assert_failed(result, message)
                self.assertNotIn("sentry-probe-smoke", [call["name"] for call in calls])
                path.write_text(original)
        (self.repo / "PodHavenTests/TagsTests.swift").unlink()
        self.assert_failed(self.check()[0], "No test file matches PodHavenTests/TagsTests.swift")


class TestPlanTests(unittest.TestCase):
    def test_the_timing_plan_holds_exactly_the_suites_the_main_plan_skips(self):
        # Xcode ignores a plain list of names here, as an older plan format has, without a word.
        timing = {"suites": [{"name": suite} for suite in sorted(suite for _, suite in _swift_phases.TIMING_SUITES)]}
        for plan, key in (("PodHaven.xctestplan", "skippedTests"), ("PodHavenTiming.xctestplan", "selectedTests")):
            target, = json.loads((ROOT / plan).read_text())["testTargets"]
            self.assertEqual(target[key], timing, plan)
        for _, suite in _swift_phases.TIMING_SUITES:
            declarations = [path for path in (ROOT / "PodHavenTests").rglob("*.swift")
                            if re.search(rf"\b(?:struct|class|actor|enum) {suite}\b", path.read_text())]
            self.assertEqual(len(declarations), 1, suite)

    def test_every_real_database_pool_pattern_names_suites(self):
        self.assertIn("-only-testing:PodHavenTests/QueueTests", _swift_phases.database_pool_selection())


if __name__ == "__main__":
    unittest.main()
