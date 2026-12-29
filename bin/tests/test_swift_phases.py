"""Run PodHaven's own Swift phases through bin/check-application in a disposable repository with fake Apple tools."""

import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import time
import unittest

import fake_build_slots
import fake_caffeinate
import hang_guard
import service_guard
from test_check_application import SCRIPTS

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bin"))
import _swift_phases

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
# Stands in for each Apple tool, bin/check-ios, a Sentry smoke, and ssh to a second Mac with a home folder of its own,
# recording each call.
FAKE = r'''
import fcntl, json, os, pathlib, shutil, signal, subprocess, sys, tempfile, time, uuid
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


def leave(entry, home=home):
    (home / "Library/Containers/test-host/Data" / entry).mkdir(parents=True)


def stop_check():
    """Stop the check that started this, whose step's supervisor then ends this process."""
    check = os.getppid()
    while "bin/check-application" not in (process := subprocess.check_output(
            ["ps", "-o", "ppid=", "-o", "command=", "-p", str(check)], text=True)):
        check = int(process.split()[0])
    os.kill(check, signal.SIGTERM)
    signal.pause()


# Hangs as Xcode's does in a hung test: only a SIGINT has it write its bundle, and it then ends its log with backtraces.
# macOS's bash can drop a SIGINT that comes just as a foreground command ends, and one that comes just before a wait
# begins runs its trap only once that wait ends, so this waits in a loop for short background commands.
INTERRUPTED = """
finish() {
    mkdir "$1"
    echo "IDEResultKit: Warning: While writing a result bundle to $1, the test run was interrupted"
    for frame in {1..60}; do echo "backtrace frame $frame"; done
    exit 75
}
trap 'finish "$1"' INT
echo "Test hangs() started"
while :; do sleep 0.1 & wait; done
"""


def coverage_directory():
    return f"{str(uuid.uuid4()).upper()}-{os.getpid()}-{time.monotonic_ns():016X}"


if name == "sw_vers":
    print("27.0")
elif name == "xcodebuild" and args == ["-version"]:
    print("Xcode 27.0\nBuild version 27A1")
elif name == "xcodebuild":
    bundle = pathlib.Path(args[args.index("-resultBundlePath") + 1])
    print("Command line invocation:", flush=True)
    if os.environ.get("SDKROOT"):
        sys.exit("Xcode must choose the SDK for its destination")
    if fault == "leak:" + bundle.stem:
        leave("tmp/Left by " + bundle.stem)
    leave("tmp/TemporaryItems") if not (home / "Library/Containers/test-host/Data/tmp/TemporaryItems").exists() else 0
    leave(coverage_directory())
    if fault == "warning:" + bundle.stem:
        print("PodHavenTests/ProbeTests.swift:2:7: warning: variable 'value' was never mutated")
    builds = pathlib.Path(args[args.index("-derivedDataPath") + 1])
    builds.mkdir(parents=True, exist_ok=True)
    with (builds / "phases").open("a") as stream:
        stream.write(bundle.stem + "\n")
    if fault.startswith("link-warning") and not (builds / "linked").exists():
        # A later build that keeps this one's output doesn't link again.
        print("ld: warning: search path not found", flush=True)
        (builds / "linked").touch()
        if fault.endswith("then-stop"):
            stop_check()
    if fault == "stops:" + bundle.stem:
        # SIGTERM ends Xcode's before it writes a bundle.
        stop_check()
    if fault == "hangs:" + bundle.stem:
        # The step's supervisor finds an xcodebuild by the name of the file it runs. macOS kills a copy of its own bash
        # unless it is signed again.
        shell = base / "shell/xcodebuild"
        shell.parent.mkdir()
        shutil.copy("/bin/bash", shell)
        subprocess.run(["codesign", "--force", "--sign", "-", shell], stderr=subprocess.DEVNULL, check=True)
        os.execv(shell, ["xcodebuild", "-c", INTERRUPTED, "xcodebuild", str(bundle)])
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
    sys.path.insert(0, "bin")
    import _ios_app as app
    found = app.settings(*app.CHECKS)
    key, tools = app.working_key(found), app.toolchain(found)
    if "--reuse" in args and (earlier := app.passed(key, tools)):
        print(f"bin/check-ios already passed for these covered files; evidence: {earlier['evidence']}.")
        sys.exit()
    if (base / "edited-rules").exists():
        # An edit while this runs.
        (base / "edited-rules").replace("bin/_test_host_files.py")
    runs = pathlib.Path.cwd() / ".build/xcode/check"
    runs.mkdir(parents=True, exist_ok=True)
    evidence = pathlib.Path(tempfile.mkdtemp(dir=runs))
    if fault in ("signing", "remote") and "--here" not in args:
        reason = "error: No profiles for 'PodHaven' were found" if fault == "signing" else "error: a test failed"
        (evidence / "tests-My-Mac.log").write_text(reason + "\n")
        sys.exit("The tests failed\nbin/check-ios failed on the second Mac, test-mac: Tests on My Mac failed; its "
                 f"evidence is in {evidence}")
    if fault == "check-ios":
        sys.exit("Swift format check failed")
    if fault.startswith("stop:"):
        def clean_up(number, frame):
            # Later stops, such as the SIGTERM that bin/check sends after a closed terminal's SIGHUP.
            for later in (signal.SIGINT, signal.SIGHUP, signal.SIGTERM):
                os.kill(os.getppid(), later)
            # Longer than the quarter of a second that Popen waits after Ctrl-C.
            time.sleep(1)
            (base / "cleaned-up").touch()
            sys.exit(128 + number)

        signal.signal(signal.SIGTERM, clean_up)
        os.kill(os.getppid(), signal.Signals[fault.removeprefix("stop:")])
        while True:
            signal.pause()
    host = "test-mac" if ("second-mac" in fault or fault == "unreachable") and "--here" not in args else None
    print(f"Check evidence: {evidence}")
    if not host:
        app.prepare_builds(app.XCODE_OUTPUT / "DerivedData", found)
    leak = "leak:second-mac" if host else "leak:check-ios"
    # Each run of the tests, by the fault that has it leave a file.
    leaks = {"Tests": leak, "Rerun": leak + "-rerun"} if fault.endswith("rerun") else {"Tests": leak}
    tester = base / host if host else home
    for run, leak in leaks.items():
        started, ended = evidence / f"{run}-My-Mac.log", evidence / f"{run}-ended"
        started.write_text("Testing\n")
        if host:
            leave(coverage_directory(), tester)
        if fault == leak:
            leave("tmp/Left by " + fault.removeprefix("leak:"), tester)
        if run == "Tests" and "Rerun" in leaks:
            # A test host that something killed never removes the file of a download it was running.
            leave(f"tmp/CFNetworkDownload_{uuid.uuid4().hex[:6]}.tmp", tester)
        ended.touch()
        (evidence / f"{run}-My-Mac.validation").mkdir()
        (evidence / f"{run}-My-Mac.validation/summary.json").write_text(json.dumps(
            {"startTime": started.stat().st_birthtime, "finishTime": ended.stat().st_birthtime}))
    reran = (", after a rerun of what failed only from outside the tests: PodHavenTests/OtherTests/opens(url:)"
             if "Rerun" in leaks else "")
    print(f"iOS checks passed with no warnings{reran}. Evidence: {evidence}")
    if host:
        # The lines above stream back from the second Mac's own bin/check-ios.
        print(f"iOS checks passed on the second Mac, {host}, with no warnings{reran}. Evidence: {evidence}")
    if key:
        app.record(key, tools, evidence, host)
elif name == "ssh":
    if fault == "unreachable":
        sys.exit("ssh: connect to host test-mac port 22: Operation timed out")
    if (meanwhile := base / "checked-meanwhile").exists():
        # During this search, another worktree tests the same files, then finds one that its tests left.
        other = meanwhile.read_text()
        meanwhile.unlink()
        for command in ("bin/check-ios", "bin/check-application"):
            subprocess.run([sys.executable, command], cwd=other, env={**os.environ, "PHASES_FAULT": "leak:check-ios"},
                           stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    os.environ["HOME"] = str(base / args[-2])
    os.execv("/bin/sh", ["sh", "-c", args[-1]])
else:
    sys.exit(f"Unexpected command: {name} {args}")
'''
# Counts a step's time limit from the hang, so a loaded Mac can't reach it while the step's commands start.
LIMIT_FROM_HANG = '''

def wait_from_hang(process, log):
    while "hangs() started" not in log.read_text():
        try:
            return process.wait(timeout=0.1)
        except subprocess.TimeoutExpired:
            pass
    return process.wait(timeout=STEP_MINUTES * 60)
'''


@unittest.skipUnless(sys.platform == "darwin", "The Swift phases run only on a Mac")
class SwiftPhasesTests(unittest.TestCase):
    def setUp(self):
        self.base = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="podhaven swift phases "))).resolve()
        self.repo, self.home, commands = self.base / "checkout", self.base / "home", self.base / "commands"
        self.second_mac = self.base / "test-mac"
        self.data, self.second_data = (home / "Library/Containers/test-host/Data"
                                       for home in (self.home, self.second_mac))
        for folder in (self.repo / "bin/tests", self.data / "tmp", self.second_data / "tmp", commands):
            folder.mkdir(parents=True)
        for data in (self.data, self.second_data):
            (data.parent / ".com.apple.containermanagerd.metadata.plist").write_bytes(
                plistlib.dumps({"MCMMetadataIdentifier": TEST_HOST}))
        for name in ("check-swift-results", *SCRIPTS):
            shutil.copy2(ROOT / "bin" / name, self.repo / "bin" / name)
        for path in (*(commands / name for name in ("xcodebuild", "xcrun", "sw_vers", "ssh")),
                     self.repo / "bin/check-ios", self.repo / "bin/sentry-probe-smoke"):
            path.write_text(f"#!{sys.executable}\n{hang_guard.limited(FAKE)}")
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

    def record_check_ios_pass(self, fault=""):
        """Run bin/check-ios alone, whose pass no check has yet searched for files its tests left."""
        self.assert_passed(hang_guard.run([str(self.repo / "bin/check-ios")], cwd=self.repo,
                                          env={**self.env, "PHASES_FAULT": fault}, text=True, capture_output=True))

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

    @staticmethod
    def check_ios_runs(calls):
        return [call["args"] for call in calls if call["name"] == "check-ios"]

    def test_every_phase_runs_after_check_ios_and_a_later_run_in_any_worktree_reuses_the_pass(self):
        result, calls = self.check()
        self.assert_passed(result)
        names = [call["name"] for call in calls if call["name"] in ("check-ios", "sentry-probe-smoke")]
        self.assertEqual(names, ["check-ios", "sentry-probe-smoke"])
        check_ios = next(call for call in calls if call["name"] == "check-ios")
        # It may run in the second Mac's lane, so it takes a validation slot here only when it runs here.
        self.assertEqual((check_ios["args"], check_ios["slot"]), (["--reuse"], False))
        smoke = next(call for call in calls if call["name"] == "sentry-probe-smoke")
        run, = (self.repo / ".build/xcode/podhaven").iterdir()
        self.assertEqual((smoke["args"], smoke["slot"]),
                         (["--build-only", "--evidence", str(run / "sentry-probe-smoke")], True))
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

    def test_a_wait_for_a_build_slot_lends_the_validation_slot_and_the_phases_hold_one_again(self):
        limits = self.base / "limits"
        fake_build_slots.install(limits, self.base / "slot-1.lock")
        self.env.update(PATH=str(limits) + os.pathsep + self.env["PATH"], IOS_APP_CHECK_LEND_SECONDS="0")
        result, calls = self.check()
        self.assert_passed(result)
        self.assertEqual(tuple(self.phases_run(calls)), PHASES)
        for call in calls:
            if call["name"] == "sentry-probe-smoke" or call in self.phases_run(calls).values():
                self.assertTrue(call["slot"], call)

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

    def test_a_stop_waits_for_check_ios_to_clean_up_whatever_follows_it(self):
        # A command that a shell runs in the background ignores SIGINT, one under nohup SIGHUP, and so does what each
        # starts.
        for number in (signal.SIGINT, signal.SIGHUP):
            self.addCleanup(signal.signal, number, signal.signal(number, signal.default_int_handler))
        for name in ("SIGINT", "SIGTERM", "SIGHUP"):
            with self.subTest(signal=name):
                result, calls = self.check("stop:" + name)
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual((len(self.check_ios_runs(calls)), self.phases_run(calls)), (1, {}))
                self.assertTrue((self.base / "cleaned-up").exists(), result.stdout + result.stderr)
                (self.base / "cleaned-up").unlink()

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

    def test_a_probe_build_that_fails_or_is_stopped_leaves_what_it_wrote_in_the_run(self):
        # The push gate keeps only the run's folder.
        (self.repo / "bin/sentry-probe-smoke").unlink()
        for name in ("bin/sentry-hang-smoke", "bin/_sentry_smoke.py", "bin/_sentry_api.py", "bin/_ios_stops.py",
                     "bin/_worktrees.py", "PodHaven.xcodeproj/project.pbxproj"):
            shutil.copy2(ROOT / name, self.repo / name)
        earlier = set()
        for fault, status, left in (("fails:build", 1, {"build.log", "build.xcresult"}),
                                    ("stops:build", 128 + signal.SIGTERM, {"build.log"})):
            with self.subTest(fault=fault):
                result, calls = self.check(fault)
                self.assertEqual(result.returncode, status, result.stdout + result.stderr)
                self.assertEqual(self.phases_run(calls), {})
                run, = set((self.repo / ".build/xcode/podhaven").iterdir()) - earlier
                earlier.add(run)
                self.assertEqual({path.name for path in run.rglob("build.*")}, left)
                log, = run.rglob("build.log")
                self.assertIn("Command line invocation:", log.read_text())

    def test_a_warning_that_only_a_new_build_prints_fails_every_run_until_it_is_fixed(self):
        self.assertEqual(self.check("link-warning-then-stop")[0].returncode, 128 + signal.SIGTERM)
        for _ in range(2):
            result, calls = self.check("link-warning")
            self.assert_failed(result, "ld: warning: search path not found")
            self.assertEqual(tuple(self.phases_run(calls)), PHASES[:1])
        self.assert_passed(self.check()[0])
        self.assertFalse((self.repo / ".build/xcode/DerivedData/linked").exists())

    def test_a_phase_stopped_at_its_time_limit_leaves_its_result_bundle_and_its_build(self):
        phases = self.repo / "bin/_swift_phases.py"
        limited = phases.read_text()
        for old, new in (("\nSTEP_MINUTES = 60\n", "\nSTEP_MINUTES = 0.01\n"),
                         ("step.process.wait(timeout=STEP_MINUTES * 60)", "wait_from_hang(step.process, log)")):
            self.assertEqual(limited.count(old), 1, old)
            limited = limited.replace(old, new)
        phases.write_text(limited + LIMIT_FROM_HANG)
        # A loaded Mac can take long to write the bundle, but the stop must end before the check's own limit.
        self.env["IOS_APP_CHECK_BUNDLE_SECONDS"] = str(hang_guard.HANG_LIMIT / 2)
        result, calls = self.check("hangs:database-pool")
        self.assert_failed(result, "Test hangs() started\ndatabase-pool: stopped after 0.01 minutes")
        self.assertEqual(tuple(self.phases_run(calls)), PHASES[:1])
        self.assertNotIn("backtrace frame", result.stderr)
        log, = (self.repo / ".build/xcode/podhaven").glob("*/database-pool.log")
        bundle = log.with_suffix(".xcresult")
        # A stop that sent no SIGINT ends well before one whose SIGINT went unanswered for the seconds above.
        self.assertTrue(bundle.is_dir(), f"no result bundle {time.time() - log.stat().st_mtime:.0f} s after the end of "
                                         f"the log:\n{log.read_text()}")
        self.assertIn("backtrace frame 60", log.read_text())
        # The interrupted xcodebuild's warning about its bundle is no build warning, so the next build keeps its output.
        self.check("fails:database-pool")
        self.assertEqual((self.repo / ".build/xcode/DerivedData/phases").read_text().splitlines(),
                         ["database-pool"] * 2)

    def test_the_next_check_keeps_what_the_phases_built_until_a_package_version_changes(self):
        def built():
            return tuple((self.repo / ".build/xcode/DerivedData/phases").read_text().splitlines())

        # On the second Mac, bin/check-ios prepares no build here.
        self.assert_passed(self.check("second-mac")[0])
        self.assertEqual(built(), PHASES)
        (self.repo / "PodHavenTests/OtherTests.swift").write_text("struct Changed {}\n")
        self.commit("Change the app")
        self.assert_passed(self.check()[0])
        self.assertEqual(built(), PHASES * 2)
        for name in (APP_PINS, "PodHavenMacros/Package.resolved"):
            (self.repo / name).write_text(json.dumps(PINS).replace("a" * 40, "b" * 40))
        self.commit("Update a package")
        self.assert_passed(self.check("second-mac")[0])
        self.assertEqual(built(), PHASES)

    def test_macro_pins_that_differ_from_the_apps_stop_before_check_ios(self):
        path = self.repo / "PodHavenMacros/Package.resolved"
        path.write_text(json.dumps({"pins": [{"identity": "swift-syntax", "state": {"version": "604.0.0"}}]}))
        result, calls = self.check()
        self.assert_failed(result, "swift-syntax (macros 604.0.0, app main aaaaaaaaaaaa)")
        path.write_text("{")
        self.assert_failed(self.check()[0], "Could not read package pins from PodHavenMacros/Package.resolved")
        self.assertNotIn("check-ios", [call["name"] for call in calls])

    def test_only_a_build_the_second_mac_cannot_sign_renews_its_signing_and_checks_here(self):
        request = self.second_mac / "Library/Application Support/home-infra/mac-mini/signing-renewal-requested"
        request.parent.mkdir(parents=True)
        result, calls = self.check("signing")
        self.assert_passed(result)
        self.assertEqual(self.check_ios_runs(calls), [["--reuse"], ["--reuse", "--here"]])
        self.assertTrue(request.is_file())
        (self.repo / "PodHavenTests/OtherTests.swift").write_text("struct Changed {}\n")
        result, calls = self.check("remote")
        self.assert_failed(result, "bin/check-ios failed with status 1")
        self.assertEqual([call["name"] for call in calls if call["name"] in ("check-ios", "ssh")], ["check-ios"])

    def assert_left(self, result, name, data, where=""):
        self.assert_failed(result, f"Tests left 1 new entries in {data / 'tmp'}{where}: {name}; put test files under "
                                   "TestFiles.uniqueURL()")

    def test_files_a_phases_tests_leave_in_the_test_hosts_temporary_directory_fail_it(self):
        # Another run's tests left this one.
        (self.data / "tmp/Earlier").mkdir()
        self.assert_left(self.check("leak:siri-performance")[0], "Left by siri-performance", self.data)
        self.assert_passed(self.check()[0])

    def test_files_check_ios_tests_leave_fail_every_run_that_reuses_its_pass(self):
        second_mac = self.second_data, " on test-mac"
        for source, data, where in (("check-ios", self.data, ""), ("check-ios-rerun", self.data, ""),
                                    ("second-mac", *second_mac), ("second-mac-rerun", *second_mac)):
            with self.subTest(source=source):
                (data / "tmp/Earlier").mkdir(exist_ok=True)
                (self.repo / "PodHavenTests/OtherTests.swift").write_text(f"// {source}\n")
                self.commit("Change the app")
                for fault in ("leak:" + source, ""):
                    result, calls = self.check(fault)
                    self.assert_left(result, "Left by " + source, data, where)
                    self.assertEqual(self.phases_run(calls), {})
                self.assertIn("bin/check-ios already passed", result.stdout)

    def test_coverage_directories_of_ended_test_hosts_are_removed(self):
        with subprocess.Popen(["/bin/cat"], stdin=subprocess.PIPE) as running:
            kept = self.data / f"{'0' * 8}-0000-0000-0000-{'0' * 12}-{running.pid}-{'0' * 16}"
            kept.mkdir()
            self.assert_passed(self.check()[0])
            left = [path.name for path in self.data.iterdir()]
            self.assertCountEqual(left, ["tmp", kept.name])
            running.stdin.close()

    def test_coverage_directories_on_the_second_mac_are_removed(self):
        self.assert_passed(self.check("second-mac")[0])
        self.assertEqual([path.name for path in self.second_data.iterdir()], ["tmp"])

    def test_a_pass_after_a_rerun_of_uncommitted_files_names_its_evidence(self):
        for fault in ("rerun", "second-mac-rerun"):
            with self.subTest(fault=fault):
                (self.repo / "PodHavenTests/OtherTests.swift").write_text(f"// {fault}\n")
                result, calls = self.check(fault)
                self.assert_passed(result)
                self.assertEqual(self.check_ios_runs(calls), [["--reuse"]])

    def test_check_ios_runs_again_here_when_what_its_tests_left_cannot_be_read(self):
        result, calls = self.check("unreachable")
        self.assert_passed(result)
        self.assertEqual(self.check_ios_runs(calls), [["--reuse"], ["--here"]])
        self.assertIn("Operation timed out", result.stdout)

    def test_a_pass_whose_tests_left_nothing_needs_neither_its_worktree_nor_the_second_mac_again(self):
        other = self.base / "worktree"
        self.git("worktree", "add", "--quiet", "--detach", str(other))
        self.assert_passed(self.check("second-mac", other)[0])
        self.git("worktree", "remove", "--force", str(other))
        # Only the phases' pass covers this file, so bin/check-ios's still holds.
        (self.repo / "bin/integration/sentry-probe/Probe.swift").write_text("struct Changed {}\n")
        result, calls = self.check()
        self.assert_passed(result)
        self.assertEqual(self.check_ios_runs(calls), [["--reuse"]])
        self.assertNotIn("ssh", [call["name"] for call in calls])
        self.assertEqual(tuple(self.phases_run(calls)), PHASES)

    def test_check_ios_runs_again_here_for_a_pass_without_evidence_that_no_check_found_clean(self):
        def check_without_evidence(fault=""):
            shutil.rmtree(self.repo / ".build/xcode/check")
            result, calls = self.check(fault)
            self.assertEqual(self.check_ios_runs(calls), [["--reuse"], ["--here"]])
            return result

        self.record_check_ios_pass()
        self.assert_passed(check_without_evidence())
        # Other rules for what counts as left may find what these missed.
        with (self.repo / "bin/_test_host_files.py").open("a") as stream:
            stream.write("# Changed\n")
        self.assert_passed(check_without_evidence())
        (self.repo / "PodHavenTests/OtherTests.swift").write_text("struct Changed {}\n")
        self.commit("Change the app")
        self.assert_left(self.check("leak:check-ios")[0], "Left by check-ios", self.data)
        shutil.rmtree(self.data / "tmp/Left by check-ios")
        self.assert_left(check_without_evidence("leak:check-ios"), "Left by check-ios", self.data)

    def test_removing_the_files_check_ios_tests_left_does_not_make_its_pass_clean(self):
        self.assert_left(self.check("leak:check-ios")[0], "Left by check-ios", self.data)
        shutil.rmtree(self.data / "tmp/Left by check-ios")
        result, calls = self.check("leak:check-ios")
        self.assertEqual(self.check_ios_runs(calls), [["--reuse"], ["--here"]])
        self.assert_left(result, "Left by check-ios", self.data)

    def test_a_clean_pass_does_not_vouch_for_a_later_one_of_the_same_files(self):
        self.assert_passed(self.check()[0])
        self.record_check_ios_pass("leak:check-ios")
        self.assert_left(self.check()[0], "Left by check-ios", self.data)

    def test_a_pass_keeps_its_finding_when_a_search_of_another_of_the_same_files_ends_later(self):
        other = self.base / "worktree"
        self.git("worktree", "add", "--quiet", "--detach", str(other))
        (self.base / "checked-meanwhile").write_text(str(other))
        self.assert_left(self.check("leak:second-mac")[0], "Left by second-mac", self.second_data, " on test-mac")
        # The other worktree's pass is the later one, so the next check reuses it.
        shutil.rmtree(self.data / "tmp/Left by check-ios")
        result, calls = self.check()
        self.assert_passed(result)
        self.assertEqual(self.check_ios_runs(calls), [["--reuse"], ["--here"]])

    def test_a_check_vouches_only_for_the_rules_it_started_with(self):
        rules = self.repo / "bin/_test_host_files.py"
        edited = rules.read_text()
        (self.base / "edited-rules").write_text(edited)
        rules.write_text(edited.replace("SYSTEM_ENTRIES = {", 'SYSTEM_ENTRIES = {"Left by check-ios", '))
        self.assertNotEqual(rules.read_text(), edited)
        self.assert_passed(self.check("leak:check-ios")[0])
        self.assertEqual(rules.read_text(), edited)
        self.assert_left(self.check()[0], "Left by check-ios", self.data)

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
