"""Run PodHaven's own Swift phases through bin/check-application in a disposable repository with fake Apple tools."""

import fcntl
import json
import os
from pathlib import Path
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest

import fake_build_slots
import hang_guard
import service_guard
from test_check_application import SCRIPTS

ROOT = Path(__file__).resolve().parents[2]
# The commands of PodHaven's own phases, in the order they run.
PHASES = ["sentry-probe-smoke", "check-embedding-model"]
APP_PINS = "PodHaven.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
# What a real probe build loads besides SCRIPTS, and what a release's worktree does.
PROBE_FILES = ("bin/sentry-hang-smoke", "bin/_sentry_smoke.py", "bin/_build_warnings.py", "bin/_sentry_api.py",
               "bin/_worktrees.py", "PodHaven.xcodeproj/project.pbxproj")
RELEASE_FILES = ("bin/_ios_release_worktree.py", "bin/_ios_release.py", "bin/_app_store_connect.py", "bin/_sentry.py")
# How many runs the phases' folder keeps.
RETAINED_RUNS = 3
PINS = {"pins": [{"identity": "swift-syntax", "state": {"branch": "main", "revision": "a" * 40}}]}
# Stands in for each Apple tool, bin/check-ios, a Sentry smoke, and bin/check-embedding-model, recording each call.
FAKE = r'''
import fcntl, json, os, pathlib, shutil, signal, subprocess, sys, tempfile, time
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


call = {"name": name, "args": args, "slot": held("validation-slot-1.lock")}
with (base / "calls").open("a") as stream:
    stream.write(json.dumps(call) + "\n")
if fault.endswith(f" changes during {name}"):
    pathlib.Path(fault.split()[0]).write_text("struct Changed {}\n")
if fault == f"commit during {name}":
    subprocess.run(["git", "commit", "--quiet", "--all", "--message", "Commit"], check=True)


def stop_check():
    """Stop the check that started this, whose step's supervisor then ends this process."""
    check = os.getppid()
    while "bin/check-application" not in (process := subprocess.check_output(
            ["ps", "-o", "ppid=", "-o", "command=", "-p", str(check)], text=True)):
        check = int(process.split()[0])
    os.kill(check, signal.SIGTERM)
    signal.pause()


# Hangs as Xcode's can: only a SIGINT has it write its bundle, and it then ends its log with backtraces.
# macOS's bash can drop a SIGINT that comes just as a foreground command ends, and one that comes just before a wait
# begins runs its trap only once that wait ends, so this waits in a loop for short background commands.
INTERRUPTED = """
finish() {
    mkdir "$1"
    for frame in {1..60}; do echo "backtrace frame $frame"; done
    exit 75
}
trap 'finish "$1"' INT
echo "Build started"
while :; do sleep 0.1 & wait; done
"""


if name == "sw_vers":
    print(os.environ["PHASES_MACOS"])
elif name == "xcodebuild" and args == ["-version"]:
    print("Xcode 27.0\nBuild version 27A1")
elif name == "xcodebuild":
    bundle = pathlib.Path(args[args.index("-resultBundlePath") + 1])
    print("Command line invocation:", flush=True)
    if fault == "xcodebuild stops":
        # SIGTERM ends Xcode's before it writes a bundle.
        stop_check()
    bundle.mkdir()
    sys.exit(65)
elif name == "sentry-probe-smoke":
    if fault == "probe":
        sys.exit("Probe.swift:34:14: error: type 'Schema' has no member 'migrate'")
    if fault == "probe hangs":
        evidence = pathlib.Path(args[args.index("--evidence") + 1])
        evidence.mkdir()
        # The step's supervisor finds an xcodebuild by the name of the file it runs. macOS kills a copy of its own bash
        # unless it is signed again.
        shell = base / "shell/xcodebuild"
        shell.parent.mkdir()
        shutil.copy("/bin/bash", shell)
        subprocess.run(["codesign", "--force", "--sign", "-", shell], stderr=subprocess.DEVNULL, check=True)
        os.execv(shell, ["xcodebuild", "-c", INTERRUPTED, "xcodebuild", str(evidence / "build.xcresult")])
elif name == "check-embedding-model":
    if fault == "model":
        sys.exit("error: The vector has 383 values")
elif name == "check-ios":
    sys.path.insert(0, "bin")
    import _ios_app as app
    found = app.settings(*app.CHECKS)
    key, tools = app.working_key(found), app.toolchain()
    if "--reuse" in args and (earlier := app.passed(key, tools)):
        print(f"bin/check-ios already passed for these covered files; evidence: {earlier['evidence']}.")
        sys.exit()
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
    runs = pathlib.Path.cwd() / ".build/xcode/check"
    runs.mkdir(parents=True, exist_ok=True)
    evidence = pathlib.Path(tempfile.mkdtemp(dir=runs))
    print(f"iOS checks passed with no warnings. Evidence: {evidence}")
    if key:
        app.record(key, tools, evidence)
else:
    sys.exit(f"Unexpected command: {name} {args}")
'''
# Runs the application checks as a release of this checkout does, in its temporary worktree at the path given.
RELEASE = '''
import pathlib, subprocess, sys
sys.path.insert(0, "bin")
import _ios_release_worktree as release
worktree = pathlib.Path(sys.argv[1])
with release.worktree_of("HEAD", worktree):
    status = subprocess.run([sys.executable, "bin/check-application"], cwd=worktree).returncode
sys.exit(status)
'''
# Counts a step's time limit from the hang, so a loaded Mac can't reach it while the step's commands start.
LIMIT_FROM_HANG = '''

def wait_from_hang(process, log):
    while "Build started" not in log.read_text():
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
        self.repo, commands = self.base / "checkout", self.base / "commands"
        for folder in (self.repo / "bin/tests", self.repo / "PodHavenTests", commands):
            folder.mkdir(parents=True)
        for name in SCRIPTS:
            shutil.copy2(ROOT / "bin" / name, self.repo / "bin" / name)
        for path in (*(commands / name for name in ("xcodebuild", "sw_vers")),
                     *(self.repo / "bin" / name for name in ("check-ios", *PHASES))):
            path.write_text(f"#!{sys.executable}\n{hang_guard.limited(FAKE)}")
            path.chmod(0o755)
        shutil.copy2(ROOT / ".project-starter.json", self.repo)
        for name, text in {
            APP_PINS: json.dumps(PINS), "PodHavenKit/Package.resolved": json.dumps(PINS),
            "PodHavenMacros/Package.resolved": json.dumps(PINS), ".gitignore": ".build/\n",
            "PodHavenTests/OtherTests.swift": "struct OtherTests {}\n",
            "bin/integration/sentry-probe/Probe.swift": "struct Probe {}\n",
            "bin/tests/test_probe.py": "import unittest\n\n\nclass ProbeTests(unittest.TestCase):\n"
                                       "    def test_runs(self):\n        pass\n",
        }.items():
            (self.repo / name).parent.mkdir(parents=True, exist_ok=True)
            (self.repo / name).write_text(text)
        self.env = {key: value for key, value in os.environ.items()
                    if not key.startswith(("GIT_", "IOS_APP_", "BUILD_SLOT"))}
        self.env.update(HOME=str(self.base / "home"), PATH=str(commands) + os.pathsep + os.environ["PATH"],
                        PHASES_FIXTURE=str(self.base), PHASES_MACOS="27.0", PYTHONDONTWRITEBYTECODE="1",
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

    def use_a_real_probe_build(self):
        (self.repo / "bin/sentry-probe-smoke").unlink()
        for name in PROBE_FILES:
            shutil.copy2(ROOT / name, self.repo / name)

    def check(self, fault="", repo=None, command=("bin/check-application",)):
        """Run the application checks, or the Python command given, and return their result and the calls they made."""
        (self.base / "calls").write_text("")
        result = hang_guard.run([sys.executable, *command], cwd=repo or self.repo,
                                env={**self.env, "PHASES_FAULT": fault}, text=True, capture_output=True)
        return result, self.calls()

    def calls(self):
        return [json.loads(line) for line in (self.base / "calls").read_text().splitlines()]

    def assert_passed(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def assert_failed(self, result, message):
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn(message, result.stderr)
        self.assertTrue(result.stderr.endswith("Application checks failed: Swift checks\n"), result.stderr)

    @staticmethod
    def phases_run(calls):
        return [call["name"] for call in calls if call["name"] in PHASES]

    def test_every_phase_runs_after_check_ios_and_a_later_run_in_any_worktree_reuses_the_pass(self):
        result, calls = self.check()
        self.assert_passed(result)
        calls = [call for call in calls if call["name"] in ("check-ios", *PHASES)]
        run, = (self.repo / ".build/xcode/podhaven").iterdir()
        self.assertEqual(calls, [
            # It may run in the second Mac's lane, so it takes a validation slot here only when it runs here.
            {"name": "check-ios", "args": ["--landing", "--reuse"], "slot": False},
            {"name": "sentry-probe-smoke", "args": ["--build-only", "--evidence", str(run / "sentry-probe-smoke")],
             "slot": True},
            {"name": "check-embedding-model", "args": [], "slot": True}])
        other = self.base / "worktree"
        self.git("worktree", "add", "--quiet", "--detach", str(other))
        for repo in (self.repo, other):
            result, calls = self.check(repo=repo)
            self.assert_passed(result)
            self.assertIn("PodHaven's own Swift phases already passed for these files", result.stdout)
            self.assertEqual(self.phases_run(calls), [])

    def test_a_wait_for_a_build_slot_lends_the_validation_slot_and_the_phases_hold_one_again(self):
        limits = self.base / "limits"
        fake_build_slots.install(limits, self.base / "slot-1.lock")
        self.env.update(PATH=str(limits) + os.pathsep + self.env["PATH"], IOS_APP_CHECK_LEND_SECONDS="0")
        result, calls = self.check()
        self.assert_passed(result)
        self.assertEqual([call["slot"] for call in calls if call["name"] in PHASES], [True, True])

    def test_a_changed_macos_probe_or_app_file_runs_the_phases_again(self):
        self.assert_passed(self.check()[0])
        # The embedding model runs on this Mac's Core AI.
        self.env["PHASES_MACOS"] = "27.1"
        self.assertEqual(self.phases_run(self.check()[1]), PHASES)
        self.assertEqual(self.phases_run(self.check()[1]), [])
        (self.repo / "bin/integration/sentry-probe/Probe.swift").write_text("struct Changed {}\n")
        self.assertEqual(self.phases_run(self.check()[1]), PHASES)
        self.assertEqual(self.phases_run(self.check()[1]), [])
        # A pass covers only committed app files.
        (self.repo / "PodHavenTests/OtherTests.swift").write_text("struct Changed {}\n")
        for _ in range(2):
            result, calls = self.check()
            self.assert_passed(result)
            self.assertEqual(self.phases_run(calls), PHASES)

    def test_a_committed_formatter_change_keeps_the_pass_and_another_check_scripts_does_not(self):
        self.assert_passed(self.check()[0])
        for name, phases in (("bin/format-swift", []), (".swift-format", []), ("bin/check-swift-results", PHASES)):
            with self.subTest(changed=name):
                (self.repo / name).write_text("{}\n")
                self.commit(f"Change {name}")
                result, calls = self.check()
                self.assert_passed(result)
                self.assertEqual(self.phases_run(calls), phases)

    def test_a_run_that_waited_reuses_the_others_pass_unless_what_that_covers_changed(self):
        # Each change follows the one before it, so no pass covers what the run that waits starts with.
        for number, (name, message) in enumerate((
                ("bin/check-swift-results", "check scripts changed during this run"),
                ("bin/integration/sentry-probe/Probe.swift", "check scripts changed during this run"),
                ("PodHavenTests/OtherTests.swift", "covered files or the toolchain changed during this run"),
                (None, None))):
            with self.subTest(changed=name):
                other = self.base / f"worktree-{number}"
                self.git("worktree", "add", "--quiet", "--detach", str(other))
                with (self.repo / ".git/ios-app-check.lock").open("w") as lock:
                    fcntl.flock(lock, fcntl.LOCK_EX)
                    waits = hang_guard.start([sys.executable, "bin/check-application"], cwd=self.repo, env=self.env,
                                             text=True, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                    self.addCleanup(hang_guard.stop, waits)
                    while not (line := waits.stdout.readline()).startswith("Waiting for the other run"):
                        self.assertTrue(line, "The run ended without waiting")
                    # Stands in for the pass that the run it waits for records.
                    self.assert_passed(self.check(repo=other)[0])
                    (self.base / "calls").write_text("")
                    if name:
                        (self.repo / name).write_text("struct Changed {}\n")
                        self.commit(f"Change {name}")
                output = hang_guard.finish(waits)
                result = subprocess.CompletedProcess(waits.args, waits.returncode, *output)
                if name:
                    self.assert_failed(result, message)
                else:
                    self.assert_passed(result)
                self.assertEqual(self.phases_run(self.calls()), [])

    def test_a_change_during_a_run_fails_it_and_leaves_no_pass_for_either_version(self):
        # Only bin/check-ios, which checks the format, judges by .swift-format.
        for name, during, phases in (("bin/check-swift-results", "check-ios", []),
                                     (".swift-format", "check-ios", []),
                                     ("PodHavenTests/OtherTests.swift", PHASES[-1], PHASES)):
            with self.subTest(changed=name, during=during):
                result, calls = self.check(f"{name} changes during {during}")
                self.assert_failed(result, "changed during this run")
                self.assertEqual(self.phases_run(calls), phases)
                # A failed phase records no pass of its own.
                self.assertEqual(self.phases_run(self.check("probe")[1]), PHASES[:1])
                self.git("add", "--all")
                self.git("reset", "--quiet", "--hard")
                self.assertEqual(self.phases_run(self.check("probe")[1]), PHASES[:1])

    def test_a_run_of_uncommitted_files_fails_when_they_change_but_not_when_they_are_committed(self):
        name = "PodHavenTests/OtherTests.swift"
        (self.repo / name).write_text("struct Uncommitted {}\n")
        result, calls = self.check(f"{name} changes during check-ios")
        self.assert_failed(result, "covered files or the toolchain changed during this run")
        self.assertEqual(self.phases_run(calls), [])
        result, calls = self.check("commit during check-ios")
        self.assert_passed(result)
        self.assertEqual(self.phases_run(calls), PHASES)
        self.assertEqual(self.git("status", "--porcelain"), "")

    def test_a_stop_waits_for_check_ios_to_clean_up_whatever_follows_it(self):
        # A command that a shell runs in the background ignores SIGINT, one under nohup SIGHUP, and so does what each
        # starts.
        for number in (signal.SIGINT, signal.SIGHUP):
            self.addCleanup(signal.signal, number, signal.signal(number, signal.default_int_handler))
        for name in ("SIGINT", "SIGTERM", "SIGHUP"):
            with self.subTest(signal=name):
                result, calls = self.check("stop:" + name)
                self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
                self.assertEqual([call["name"] for call in calls if call["name"] in ("check-ios", *PHASES)],
                                 ["check-ios"])
                self.assertTrue((self.base / "cleaned-up").exists(), result.stdout + result.stderr)
                (self.base / "cleaned-up").unlink()

    def test_a_failed_phase_stops_the_rest_and_records_no_pass(self):
        cases = {"check-ios": ("bin/check-ios failed with status 1", []),
                 "probe": ("type 'Schema' has no member 'migrate'", PHASES[:1]),
                 "model": ("The vector has 383 values", PHASES)}
        for fault, (message, phases) in cases.items():
            with self.subTest(fault=fault):
                result, calls = self.check(fault)
                self.assert_failed(result, message)
                self.assertEqual(self.phases_run(calls), phases)
        self.assertEqual(self.phases_run(self.check()[1]), PHASES)

    def test_a_probe_build_that_fails_or_is_stopped_leaves_what_it_wrote_in_the_run(self):
        # The push gate keeps only the run's folder.
        self.use_a_real_probe_build()
        earlier = set()
        for fault, status, left in (("xcodebuild fails", 1, {"build.log", "build.xcresult"}),
                                    ("xcodebuild stops", 128 + signal.SIGTERM, {"build.log"})):
            with self.subTest(fault=fault):
                result, calls = self.check(fault)
                self.assertEqual(result.returncode, status, result.stdout + result.stderr)
                self.assertNotIn("check-embedding-model", self.phases_run(calls))
                run, = set((self.repo / ".build/xcode/podhaven").iterdir()) - earlier
                earlier.add(run)
                self.assertEqual({path.name for path in run.rglob("build.*")}, left)
                log, = run.rglob("build.log")
                self.assertIn("Command line invocation:", log.read_text())

    def test_a_release_keeps_its_failed_phases_runs_in_the_checkout_it_started_from(self):
        self.use_a_real_probe_build()
        for name in RELEASE_FILES:
            shutil.copy2(ROOT / name, self.repo / name)
        self.commit("Add the release commands")
        runs, worktree = self.repo / ".build/xcode/podhaven", self.base / "release/app-checkout"
        ended = [runs / f"20260102-00000{number}-ended" for number in range(RETAINED_RUNS)]
        # The starting checkout can run its own checks during a release, and neither may delete the other's live run.
        going_on = runs / f"20260101-000000-p{os.getpid()}-going_on"
        for folder in (*ended, going_on):
            folder.mkdir(parents=True)
        result, _ = self.check("xcodebuild fails", command=("-c", RELEASE, str(worktree)))
        self.assertFalse(worktree.exists())
        log = Path(re.search("sentry-hang-smoke probe build failed with status 1; see (.+)", result.stderr)[1])
        self.assertTrue(log.is_file(), log)
        self.assertEqual({path.name for path in log.parent.rglob("build.*")}, {"build.log", "build.xcresult"})
        self.assertEqual(set(runs.iterdir()), {log.parent, *ended[1:], going_on})
        # Any other worktree, such as the push gate's, which moves a failed check's runs out itself, keeps its own.
        self.git("worktree", "add", "--quiet", "--detach", str(worktree))
        self.assert_failed(self.check("xcodebuild fails", worktree)[0], str(worktree / ".build/xcode/podhaven"))

    def test_a_phase_stopped_at_its_time_limit_leaves_its_result_bundle(self):
        phases = self.repo / "bin/_swift_phases.py"
        limited = phases.read_text()
        for old, new in (("\nSTEP_MINUTES = 60\n", "\nSTEP_MINUTES = 0.01\n"),
                         ("step.process.wait(timeout=STEP_MINUTES * 60)", "wait_from_hang(step.process, log)")):
            self.assertEqual(limited.count(old), 1, old)
            limited = limited.replace(old, new)
        phases.write_text(limited + LIMIT_FROM_HANG)
        # A loaded Mac can take long to write the bundle, but the stop must end before the check's own limit.
        self.env["IOS_APP_CHECK_BUNDLE_SECONDS"] = str(hang_guard.HANG_LIMIT / 2)
        result, calls = self.check("probe hangs")
        self.assert_failed(result, "Build started\nsentry-probe-smoke probe build: stopped after 0.01 minutes")
        self.assertEqual(self.phases_run(calls), PHASES[:1])
        self.assertNotIn("backtrace frame", result.stderr)
        run, = (self.repo / ".build/xcode/podhaven").iterdir()
        self.assertTrue((run / "sentry-probe-smoke/build.xcresult").is_dir())
        self.assertIn("backtrace frame 60", (run / "sentry-probe-smoke-build.log").read_text())

    def test_package_pins_that_differ_from_the_apps_stop_before_check_ios(self):
        for package in ("PodHavenKit", "PodHavenMacros"):
            with self.subTest(package):
                path = self.repo / package / "Package.resolved"
                path.write_text(json.dumps({"pins": [{"identity": "swift-syntax", "state": {"version": "604.0.0"}}]}))
                result, calls = self.check()
                self.assert_failed(result, f"swift-syntax ({package} 604.0.0, app main aaaaaaaaaaaa)")
                path.write_text("{")
                self.assert_failed(self.check()[0], f"Could not read package pins from {package}/Package.resolved")
                self.assertNotIn("check-ios", [call["name"] for call in calls])
                path.write_text(json.dumps(PINS))


if __name__ == "__main__":
    unittest.main()
