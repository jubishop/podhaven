"""Run bin/simulator-check in a disposable checkout with fake xcodebuild and simctl."""

import contextlib
import fcntl
import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import unittest

import fake_build_slots
import hang_guard
import service_guard

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bin"))
from _worktrees import xcode_hash, xcode_project

STALE = "1" * 32
LIVE = "2" * 32
IOS = "com.apple.CoreSimulator.SimRuntime.iOS-27-0"
RUNTIMES = [
    {"identifier": "com.apple.CoreSimulator.SimRuntime.watchOS-12-0", "platform": "watchOS", "version": "12.0",
     "isAvailable": True, "supportedDeviceTypes": []},
    {"identifier": "com.apple.CoreSimulator.SimRuntime.iOS-28-0", "platform": "iOS", "version": "28.0",
     "isAvailable": False, "supportedDeviceTypes": []},
    {"identifier": "com.apple.CoreSimulator.SimRuntime.iOS-9-3", "platform": "iOS", "version": "9.3",
     "isAvailable": True, "supportedDeviceTypes": [
         {"name": "iPhone 6s", "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-6s",
          "productFamily": "iPhone"}]},
    {"identifier": IOS, "platform": "iOS", "version": "27.0", "isAvailable": True, "supportedDeviceTypes": [
        {"name": "iPad Pro 13-inch (M5)", "identifier": "com.apple.CoreSimulator.SimDeviceType.iPad-Pro-13-inch-M5",
         "productFamily": "iPad"},
        {"name": "iPhone 18 Pro", "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro",
         "productFamily": "iPhone"},
        {"name": "iPhone 17", "identifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-17",
         "productFamily": "iPhone"}]},
]
FAKE = r'''
import fcntl, json, os, pathlib, plistlib, signal, sys, uuid
name = pathlib.Path(sys.argv[0]).name
args = sys.argv[1:]
base = pathlib.Path(os.environ["SIMULATOR_CHECK_FIXTURE"])


def build_slot():
    try:
        return os.fstat(int(os.environ["BUILD_SLOT_FD"])).st_ino
    except (KeyError, OSError):
        return None


def inherits_validation_slot():
    """Report whether this call has its run's validation slot open, still locked."""
    path = os.environ.get("IOS_APP_VALIDATION_SLOT", "").partition(":")[2]
    if not path:
        return False
    with open(path) as probe:
        try:
            fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
            return False
        except BlockingIOError:
            pass
    for descriptor in range(3, 256):
        try:
            if os.path.samestat(os.fstat(descriptor), os.stat(path)):
                return True
        except OSError:
            pass
    return False


if name == "xcrun" and args[:2] == ["simctl", "spawn"] and args[3:5] == ["log", "stream"]:
    # It runs beside the run's steps, so it stays out of the events, whose order the tests check.
    lock = open(base / "app-log-lock", "w")
    fcntl.flock(lock, fcntl.LOCK_EX)
    print(f"PodHaven launched in {args[2]}", flush=True)
    if "TEST_APP_LOG" in os.environ:
        open(base / "app-log", "w").close()
    signal.pause()

with (base / "events").open("a") as stream:
    stream.write(json.dumps([name, args, {"SDKROOT": os.environ.get("SDKROOT"),
                                          "slot": os.environ.get("IOS_APP_VALIDATION_SLOT"),
                                          "buildSlot": build_slot(),
                                          "inheritsValidationSlot": inherits_validation_slot(),
                                          "recording": (base / "recording").exists()}]) + "\n")
registry = base / "devices.json"
devices = json.loads(registry.read_text())
outcome = os.environ.get("TEST_OUTCOME", "passed")


def device(udid):
    return next(entry for entry in devices if entry["udid"] == udid)


def save():
    registry.write_text(json.dumps(devices))


if name == "xcrun" and args[:3] == ["simctl", "list", "runtimes"]:
    print(json.dumps({"runtimes": json.loads((base / "runtimes.json").read_text())}))
elif name == "xcrun" and args[:3] == ["simctl", "list", "devices"]:
    grouped = {}
    for entry in devices:
        grouped.setdefault(entry["runtime"], []).append({key: entry[key] for key in ("name", "udid", "state")})
    print(json.dumps({"devices": grouped}))
elif name == "new-simulator":
    # As the bundle's command, which makes a muted Simulator on the newest iOS runtime.
    if os.environ.get("TEST_FAIL") == "simulator":
        sys.exit("bin/new-simulator: no such template")
    if outcome == "hang-simulator":
        signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGTERM})
        with open(base / "started", "w") as started:
            started.write("started")
        signal.sigwait({signal.SIGTERM})
        (base / "simulator-stopped").touch()
        sys.exit(130)
    udid = str(uuid.uuid4()).upper()
    devices.append({"name": args[0], "udid": udid, "type": args[2], "state": "Shutdown", "apps": [],
                    "runtime": "com.apple.CoreSimulator.SimRuntime.iOS-27-0"})
    save()
    print(udid)
elif name == "xcrun" and args[:2] == ["simctl", "boot"]:
    device(args[2])["state"] = "Booted"
    save()
elif name == "xcrun" and args[:2] == ["simctl", "bootstatus"]:
    assert device(args[2])["state"] == "Booted"
elif name == "xcrun" and args[:2] == ["simctl", "spawn"]:
    assert device(args[2])["state"] == "Booted"
elif name == "xcrun" and args[:2] == ["simctl", "ui"]:
    assert device(args[2])["state"] == "Booted"
elif name == "xcrun" and args[:2] == ["simctl", "io"] and args[3] == "recordVideo":
    udid = args[2]
    assert device(udid)["state"] == "Booted"
    if os.environ.get("TEST_RECORDING") == "fail":
        sys.exit("Error: no display")
    signal.pthread_sigmask(signal.SIG_BLOCK, {signal.SIGINT})
    (base / "recording").write_text(udid)
    print("Recording started", file=sys.stderr, flush=True)
    signal.sigwait({signal.SIGINT})
    # The run stops the recording while its Simulator still runs.
    assert next(entry for entry in json.loads(registry.read_text()) if entry["udid"] == udid)["state"] == "Booted"
    pathlib.Path(args[-1]).write_bytes(b"video of " + udid.encode())
    (base / "recording").unlink()
elif name == "xcrun" and args[:2] == ["simctl", "install"]:
    assert pathlib.Path(args[3]).is_dir(), args[3]
    device(args[2])["apps"].append(pathlib.Path(args[3]).name)
    save()
elif name == "xcrun" and args[:2] == ["simctl", "shutdown"]:
    if device(args[2])["state"] != "Booted":
        sys.exit("Unable to shutdown device in current state: Shutdown")
    device(args[2])["state"] = "Shutdown"
    save()
elif name == "xcrun" and args[:2] == ["simctl", "delete"]:
    # The run stops the stream of the app's log before it deletes the Simulator.
    with open(base / "app-log-lock", "a") as probe:
        fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
    devices.remove(device(args[2]))
    save()
elif name == "xcodebuild":
    print("Command line invocation:")
    action = args[0]
    derived = pathlib.Path(args[args.index("-derivedDataPath") + 1])
    udid = args[args.index("-destination") + 1].removeprefix("id=")
    if action == "build-for-testing":
        project = pathlib.Path(args[args.index("-project") + 1])
        objects = plistlib.loads((project / "project.pbxproj").read_bytes())["objects"]
        (base / "driver-project.json").write_text(json.dumps({
            "sources": sorted(path.name for path in (project.parent / "SimulatorCheck").iterdir()),
            "productTypes": [entry["productType"] for entry in objects.values() if "productType" in entry],
            "deploymentTargets": [entry["buildSettings"]["IPHONEOS_DEPLOYMENT_TARGET"] for entry in objects.values()
                                  if "IPHONEOS_DEPLOYMENT_TARGET" in entry.get("buildSettings", {})]}))
        if os.environ.get("TEST_FAIL") == "driver":
            print("HubCheck.swift:3:5: error: cannot find 'app' in scope")
            sys.exit(65)
        (derived / "Build/Products/Debug-iphonesimulator/SimulatorCheck-Runner.app").mkdir(parents=True)
    elif action == "build":
        if os.environ.get("TEST_FAIL") == "app":
            print("PodHaven/App.swift:1:1: error: no such module 'GRDB'")
            sys.exit(65)
        (derived / "Build/Products/Development-iphonesimulator/PodHaven.app").mkdir(parents=True)
    elif action == "test-without-building":
        assert device(udid)["state"] == "Booted" and "PodHaven.app" in device(udid)["apps"]
        if "TEST_APP_LOG" in os.environ:
            # The open waits for the stream of the app's log to write its line.
            signal.alarm(60)
            open(base / "app-log").close()
        if outcome == "hang":
            with open(base / "started", "w") as started:
                started.write("started")
            signal.pause()
        if outcome == "no-bundle":
            print("Testing failed: Early unexpected exit, operation never finished bootstrapping")
            print("xcodebuild: error: The test runner exited before it could start.")
            sys.exit(65)
        bundle = pathlib.Path(args[args.index("-resultBundlePath") + 1])
        bundle.mkdir()
        shots = [("01-hub", False), ("01-hub", False)]
        summary = {"result": "Passed", "totalTestCount": 1, "passedTests": 1, "failedTests": 0, "testFailures": []}
        if outcome == "failed":
            shots = [("01-hub", False), ("Screenshot at failure", True)]
            summary.update(result="Failed", passedTests=0, failedTests=1, testFailures=[
                {"testName": "testHub()", "targetName": "SimulatorCheck", "failureText": "XCTAssertTrue failed"}])
        elif outcome == "empty":
            shots = []
            summary.update(totalTestCount=0, passedTests=0)
        (bundle / "summary.json").write_text(json.dumps(summary))
        (bundle / "shots.json").write_text(json.dumps(shots))
        sys.exit(65 if outcome == "failed" else 0)
elif name == "xcrun" and args[:4] == ["xcresulttool", "get", "test-results", "summary"]:
    print((pathlib.Path(args[args.index("--path") + 1]) / "summary.json").read_text())
elif name == "xcrun" and args[:2] == ["xcresulttool", "export"]:
    bundle = pathlib.Path(args[args.index("--path") + 1])
    output = pathlib.Path(args[args.index("--output-path") + 1])
    attachments = []
    for index, (shot, failure) in enumerate(json.loads((bundle / "shots.json").read_text())):
        exported = str(uuid.uuid4()).upper() + ".png"
        (output / exported).write_bytes(b"png " + shot.encode())
        attachments.append({"exportedFileName": exported, "isAssociatedWithFailure": failure, "timestamp": index,
                            "suggestedHumanReadableName": f"{shot}_0_{str(uuid.uuid4()).upper()}.png"})
    (output / "manifest.json").write_text(json.dumps(
        [{"testIdentifier": "SimulatorCheck/testHub()", "attachments": attachments}] if attachments else []))
else:
    sys.exit(f"unexpected {name} {args}")
'''


class SimulatorCheckTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="podhaven simulator check ")
        self.addCleanup(temporary.cleanup)
        self.base = Path(temporary.name).resolve()
        self.repo = self.base / "checkout"
        self.home = self.base / "home"
        self.home.mkdir()
        (self.repo / "bin").mkdir(parents=True)
        for name in ("simulator-check", "_ios_build_slot.py", "_ios_lane_host.py", "_ios_slots.py", "_ios_step.py",
                     "_worktrees.py", "_knowledge.py"):
            shutil.copy2(ROOT / "bin" / name, self.repo / "bin" / name)
        scripts = ".agents/skills/analyze-logs/scripts"
        shutil.copytree(ROOT / scripts, self.repo / scripts, ignore=shutil.ignore_patterns("__pycache__", "test_*"))
        (self.repo / ".gitignore").write_text(".cache/\n")
        commands = self.base / "commands"
        commands.mkdir()
        for name in ("xcodebuild", "xcrun"):
            (commands / name).write_text(f"#!{sys.executable}\n{hang_guard.limited(FAKE)}")
            (commands / name).chmod(0o755)
        shutil.copy2(commands / "xcrun", self.repo / "bin/new-simulator")
        (self.base / "runtimes.json").write_text(json.dumps(RUNTIMES))
        self.mine = {"name": "iPhone 17 (mine)", "udid": "MINE", "runtime": IOS, "state": "Booted", "apps": []}
        self.write_devices([self.mine])
        self.driver = self.base / "driver/HubCheck.swift"
        self.driver.parent.mkdir()
        self.driver.write_text("import XCTest\n")
        self.env = {key: value for key, value in os.environ.items()
                    if not key.startswith(("GIT_", "IOS_APP_", "TEST_", "BUILD_SLOT"))}
        self.env.update(PATH=str(commands) + os.pathsep + os.environ["PATH"], HOME=str(self.home),
                        SIMULATOR_CHECK_FIXTURE=str(self.base), SDKROOT="iphoneos", GIT_CONFIG_NOSYSTEM="1",
                        GIT_CONFIG_GLOBAL=os.devnull, PYTHONDONTWRITEBYTECODE="1")
        self.git("init", "--quiet", "--initial-branch=main")
        self.commit()

    def git(self, *args):
        return subprocess.run(["git", *args], cwd=self.repo, env=self.env, check=True, capture_output=True,
                              text=True).stdout.strip()

    def commit(self):
        self.git("add", ".")
        self.git("-c", "user.name=Test", "-c", "user.email=test@example.invalid", "-c", "commit.gpgsign=false",
                 "commit", "--quiet", "-m", "fixture")

    def write_devices(self, devices):
        (self.base / "devices.json").write_text(json.dumps(devices))

    def devices(self):
        return json.loads((self.base / "devices.json").read_text())

    def events(self):
        path = self.base / "events"
        return [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []

    def command(self, *args):
        return [sys.executable, str(self.repo / "bin/simulator-check"), *map(str, args)]

    def check(self, *args, **env):
        return hang_guard.run(self.command(*(args or (self.driver,))), cwd=self.base, env={**self.env, **env},
                              capture_output=True, text=True)

    def work_root(self):
        return self.home / ".cache/podhaven/simulator-check"

    def assert_left_nothing_behind(self):
        self.assertEqual(self.devices(), [self.mine])
        self.assertEqual([path.name for path in self.work_root().iterdir()], [".sweep.lock"])

    def steps(self):
        return [" ".join(args[:2]) if name == "xcrun" else name if name == "new-simulator" else args[0]
                for name, args, _ in self.events()]

    def test_passing_driver_prints_its_result_and_screenshots_and_leaves_nothing_behind(self):
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.steps(), [
            "simctl list", "simctl list", "new-simulator", "build-for-testing", "build", "simctl boot",
            "simctl bootstatus", "simctl install", "test-without-building", "xcresulttool get",
            "xcresulttool export", "simctl shutdown", "simctl delete"])
        events = {args[0]: (args, environment) for name, args, environment in self.events() if name == "xcodebuild"}
        udid = next(args[2] for name, args, _ in self.events() if args[:2] == ["simctl", "delete"])
        packages = (self.home / "Library/Developer/Xcode/DerivedData"
                    / ("PodHaven-" + xcode_hash(xcode_project(self.repo))) / "SourcePackages")
        app, environment = events["build"]
        self.assertEqual(app[app.index("-project") + 1], str(self.repo / "PodHaven.xcodeproj"))
        self.assertEqual(app[app.index("-configuration") + 1], "Development")
        self.assertEqual(app[app.index("-clonedSourcePackagesDirPath") + 1], str(packages))
        self.assertNotIn("CODE_SIGNING_ALLOWED=NO", app)
        for args, environment in events.values():
            self.assertIn("-hideShellScriptEnvironment", args)
            self.assertEqual(args[args.index("-destination") + 1], "id=" + udid)
            self.assertTrue(args[args.index("-derivedDataPath") + 1].startswith(str(self.work_root()) + "/"))
            self.assertIsNone(environment["SDKROOT"])
            self.assertTrue(environment["slot"].endswith("/.cache/ios-app/validation-slot-1.lock"))
        test = events["test-without-building"][0]
        self.assertEqual(test[test.index("-parallel-testing-enabled") + 1], "NO")
        created = next(args for name, args, _ in self.events() if name == "new-simulator")
        self.assertEqual(created[1:], ["--device-type", "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"])
        self.assertEqual(json.loads((self.base / "driver-project.json").read_text()), {
            "sources": ["HubCheck.swift"], "productTypes": ["com.apple.product-type.bundle.ui-testing"],
            "deploymentTargets": ["27.0"]})
        self.assert_left_nothing_behind()
        evidence = Path(test[test.index("-resultBundlePath") + 1]).parent
        self.assertEqual(evidence.parent, self.repo / ".cache/simulator-check")
        shots = [evidence / "attachments/01-hub.png", evidence / "attachments/01-hub-2.png"]
        self.assertEqual(set((evidence / "attachments").iterdir()), set(shots))
        self.assertEqual(result.stdout.splitlines()[-7:], [
            "Simulator check passed: 1 of 1 tests passed.", "Attachments:", *(f"  {shot}" for shot in shots),
            f"App log: {evidence / 'app.log'}", f"Log: {evidence / 'test.log'}", f"Result: {evidence / 'result.json'}"])
        report = json.loads((evidence / "result.json").read_text())
        self.assertEqual({key: report[key] for key in ("result", "device", "runtime", "revision", "cleanCheckout",
                                                       "reduceMotion", "contentSize")},
                         {"result": "passed", "device": "iPhone 18 Pro", "runtime": "27.0",
                          "revision": self.git("rev-parse", "HEAD"), "cleanCheckout": True, "reduceMotion": False,
                          "contentSize": None})
        self.assertEqual([attachment["path"] for attachment in report["attachments"]], [str(shot) for shot in shots])

    def limit_builds(self):
        """Limit builds as this Mac's own wrapper does, and return the path of the one build slot."""
        limits, slot = self.base / "limits", self.base / "slot-1.lock"
        fake_build_slots.install(limits, slot)
        self.env.update(PATH=str(limits) + os.pathsep + self.env["PATH"], IOS_APP_CHECK_LEND_SECONDS="0")
        return slot

    def assert_every_heavy_call_holds(self, slot):
        calls = {name if name == "new-simulator" else args[0]: (environment["buildSlot"],
                                                                 environment["inheritsValidationSlot"])
                 for name, args, environment in self.events() if name != "xcrun"}
        self.assertEqual(calls, dict.fromkeys(("new-simulator", "build-for-testing", "build", "test-without-building"),
                                              (slot.stat().st_ino, True)))

    def test_a_wait_for_a_build_slot_lends_the_validation_slot_and_every_xcodebuild_call_holds_both(self):
        slot = self.limit_builds()
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertTrue(result.stdout.startswith("Gave back validation slot 1 while waiting for a build slot\n"
                                                 "Took validation slot 1\nCreated the Simulator "), result.stdout)
        self.assert_every_heavy_call_holds(slot)
        self.assert_left_nothing_behind()

    def test_a_checkout_that_changes_during_the_wait_is_recorded_as_built(self):
        with self.limit_builds().open("w") as slot:
            fcntl.flock(slot, fcntl.LOCK_EX)
            process = hang_guard.start(self.command(self.driver), cwd=self.base, env=self.env, stdout=subprocess.PIPE,
                                       stderr=subprocess.PIPE, text=True)
            self.addCleanup(hang_guard.stop, process)
            self.assertIn("while waiting for a build slot", process.stdout.readline())
            (self.repo / "Committed.swift").write_text("")
            self.commit()
            (self.repo / "Uncommitted.swift").write_text("")
        stdout, stderr = hang_guard.finish(process)
        self.assertEqual(process.returncode, 0, stdout + stderr)
        evidence = next((self.repo / ".cache/simulator-check").iterdir())
        report = json.loads((evidence / "result.json").read_text())
        self.assertEqual((report["revision"], report["cleanCheckout"]), (self.git("rev-parse", "HEAD"), False))

    def test_every_xcodebuild_call_inherits_a_build_slot_its_caller_holds(self):
        with self.limit_builds().open("w") as slot:
            # A run that asked for a slot of its own would wait for this one.
            fcntl.flock(slot, fcntl.LOCK_EX)
            descriptor = slot.fileno()
            result = hang_guard.run(self.command(self.driver), cwd=self.base, pass_fds=(descriptor,),
                                    env={**self.env, "BUILD_SLOT_FD": str(descriptor)}, capture_output=True, text=True)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assert_every_heavy_call_holds(Path(slot.name))

    def test_a_wait_for_a_build_slot_that_gives_up_stops_before_creating_a_simulator(self):
        self.limit_builds()
        result = self.check(FAKE_NO_SLOT="1")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("got no build slot", result.stderr)
        self.assertNotIn("Traceback", result.stderr)
        self.assertEqual(self.steps(), ["simctl list"])
        self.assertFalse(self.work_root().exists())

    def test_a_simulator_that_cannot_be_made_stops_the_run_with_the_reason(self):
        result = self.check(TEST_FAIL="simulator")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("bin/new-simulator: no such template\nsimulator-check: bin/new-simulator failed with status 1\n",
                      result.stderr)
        self.assertEqual(self.steps(), ["simctl list", "simctl list", "new-simulator"])
        self.assert_left_nothing_behind()

    def test_failing_driver_prints_its_failures_and_still_exports_screenshots(self):
        result = self.check(TEST_OUTCOME="failed")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("Simulator check failed: 0 of 1 tests passed.\n  testHub(): XCTAssertTrue failed\n",
                      result.stdout)
        evidence = next((self.repo / ".cache/simulator-check").iterdir())
        failure = evidence / "attachments/Screenshot at failure.png"
        self.assertIn(f"  {failure}\n", result.stdout)
        report = json.loads((evidence / "result.json").read_text())
        self.assertEqual([attachment["failure"] for attachment in report["attachments"]], [False, True])
        self.assert_left_nothing_behind()

    def test_saves_the_apps_unified_log_whether_or_not_the_driver_passes(self):
        os.mkfifo(self.base / "app-log")
        for outcome in ("passed", "failed", "no-bundle"):
            with self.subTest(outcome):
                (self.base / "events").unlink(missing_ok=True)
                result = self.check(TEST_OUTCOME=outcome, TEST_APP_LOG="1")
                udid = next(args[2] for name, args, _ in self.events() if args[:2] == ["simctl", "delete"])
                log = Path(next(line for line in result.stdout.splitlines()
                                if line.startswith("App log: ")).removeprefix("App log: "))
                self.assertIn(f"PodHaven launched in {udid}\n", log.read_text())
                self.assertEqual(json.loads((log.parent / "result.json").read_text())["appLog"], str(log))
                self.assert_left_nothing_behind()

    def test_driver_that_runs_no_tests_fails(self):
        result = self.check(TEST_OUTCOME="empty")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("Simulator check failed: 0 of 0 tests passed.", result.stdout)
        self.assert_left_nothing_behind()

    def test_driver_that_never_starts_reports_the_test_log_errors(self):
        result = self.check(TEST_OUTCOME="no-bundle")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("Simulator check failed: the driver did not run.\n"
                      "  xcodebuild: error: The test runner exited before it could start.\n", result.stdout)
        self.assert_left_nothing_behind()

    def test_build_failure_stops_before_booting_and_cleans_up(self):
        for failure, message, steps in (
                ("driver", "  HubCheck.swift:3:5: error: cannot find 'app' in scope", ["build-for-testing"]),
                ("app", "  PodHaven/App.swift:1:1: error: no such module 'GRDB'", ["build-for-testing", "build"])):
            with self.subTest(failure):
                (self.base / "events").unlink(missing_ok=True)
                result = self.check(TEST_FAIL=failure)
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                self.assertIn(f"Simulator check failed: the {failure} build failed.\n{message}\n", result.stdout)
                self.assertEqual(self.steps(), ["simctl list", "simctl list", "new-simulator", *steps,
                                                "simctl shutdown", "simctl delete"])
                self.assert_left_nothing_behind()

    def test_chooses_the_requested_iphone_on_the_newest_available_ios_runtime(self):
        result = self.check(self.driver, "--device-type", "iPhone 17")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        created = next(args for name, args, _ in self.events() if name == "new-simulator")
        self.assertEqual(created[1:], ["--device-type", "com.apple.CoreSimulator.SimDeviceType.iPhone-17"])
        udid = next(args[2] for name, args, _ in self.events() if args[:2] == ["simctl", "delete"])
        self.assertIn(f"Created the Simulator {udid}: iPhone 17, iOS 27.0\n", result.stdout)

    def test_applies_requested_settings_after_booting_and_before_running_the_driver(self):
        size = "accessibility-extra-extra-extra-large"
        result = self.check(self.driver, "--reduce-motion", "--content-size", size)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.steps(), [
            "simctl list", "simctl list", "new-simulator", "build-for-testing", "build", "simctl boot",
            "simctl bootstatus", "simctl spawn", "simctl spawn", "simctl ui", "simctl install",
            "test-without-building", "xcresulttool get", "xcresulttool export", "simctl shutdown", "simctl delete"])
        udid = next(args[2] for name, args, _ in self.events() if args[:2] == ["simctl", "delete"])
        self.assertEqual([args for name, args, _ in self.events() if args[1] in ("spawn", "ui")], [
            ["simctl", "spawn", udid, "defaults", "write", "com.apple.Accessibility", key, "-bool", "true"]
            for key in ("AXSDidResetD22Preferences", "ReduceMotionEnabled")] + [
            ["simctl", "ui", udid, "content_size", size]])
        evidence = next((self.repo / ".cache/simulator-check").iterdir())
        report = json.loads((evidence / "result.json").read_text())
        self.assertEqual({key: report[key] for key in ("reduceMotion", "contentSize")},
                         {"reduceMotion": True, "contentSize": size})
        self.assert_left_nothing_behind()

    def test_records_the_driver_run_and_keeps_the_video_with_its_evidence(self):
        result = self.check(self.driver, "--record-video")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.steps(), [
            "simctl list", "simctl list", "new-simulator", "build-for-testing", "build", "simctl boot",
            "simctl bootstatus", "simctl install", "simctl io", "test-without-building", "xcresulttool get",
            "xcresulttool export", "simctl shutdown", "simctl delete"])
        self.assertTrue(next(state["recording"] for name, args, state in self.events()
                             if args[0] == "test-without-building"))
        evidence = next((self.repo / ".cache/simulator-check").iterdir())
        video = evidence / "video.mov"
        udid = next(args[2] for name, args, _ in self.events() if args[:2] == ["simctl", "delete"])
        self.assertEqual(next(args for name, args, _ in self.events() if args[:2] == ["simctl", "io"]),
                         ["simctl", "io", udid, "recordVideo", str(video)])
        self.assertEqual(video.read_bytes(), b"video of " + udid.encode())
        self.assertFalse((self.base / "recording").exists())
        self.assertEqual(result.stdout.splitlines()[-8:], [
            "Simulator check passed: 1 of 1 tests passed.", "Attachments:",
            f"  {evidence / 'attachments/01-hub.png'}", f"  {evidence / 'attachments/01-hub-2.png'}", f"  {video}",
            f"App log: {evidence / 'app.log'}", f"Log: {evidence / 'test.log'}", f"Result: {evidence / 'result.json'}"])
        report = json.loads((evidence / "result.json").read_text())
        self.assertEqual(report["attachments"][-1], {"path": str(video), "test": None, "failure": False})
        self.assert_left_nothing_behind()

    def test_recording_that_fails_to_start_stops_the_run_before_the_driver(self):
        result = self.check(self.driver, "--record-video", TEST_RECORDING="fail")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("simulator-check: The video recording failed: Error: no display", result.stderr)
        self.assertNotIn("test-without-building", self.steps())
        self.assert_left_nothing_behind()

    def test_rejects_an_unknown_device_type_content_size_or_driver_before_creating_a_simulator(self):
        result = self.check(self.driver, "--device-type", "iPhone 6s")
        self.assertEqual(result.returncode, 1)
        self.assertIn("iOS 27.0 has no iPhone Simulator named 'iPhone 6s'; choose one of: iPhone 18 Pro, iPhone 17",
                      result.stderr)
        result = self.check(self.driver, "--content-size", "huge")
        self.assertEqual(result.returncode, 2)
        self.assertIn("invalid choice: 'huge'", result.stderr)
        self.driver.with_suffix(".txt").write_text("")
        for driver in (self.driver.with_suffix(".txt"), self.base / "missing.swift"):
            with self.subTest(driver=driver.name):
                result = self.check(driver)
                self.assertEqual(result.returncode, 2)
                self.assertIn("is not a Swift file", result.stderr)
        self.assertEqual(self.steps(), ["simctl list"])
        self.assertEqual(self.devices(), [self.mine])

    def test_removes_what_interrupted_runs_left_and_keeps_live_runs(self):
        root = self.work_root()
        for run in (STALE, LIVE):
            (root / run / "DerivedData").mkdir(parents=True)
            (root / f"{run}.lock").write_text("")
        live = (root / f"{LIVE}.lock").open("a")
        self.addCleanup(live.close)
        fcntl.flock(live, fcntl.LOCK_EX)
        orphan = "3" * 32
        stale = [{"name": f"PodHaven simulator-check {run}", "udid": run.upper(), "runtime": IOS, "state": state,
                  "apps": []} for run, state in ((STALE, "Booted"), (orphan, "Shutdown"))]
        kept = {"name": f"PodHaven simulator-check {LIVE}", "udid": "LIVE", "runtime": IOS, "state": "Booted",
                "apps": []}
        self.write_devices([self.mine, *stale, kept])
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.devices(), [self.mine, kept])
        self.assertEqual(sorted(path.name for path in root.iterdir()), [".sweep.lock", LIVE, f"{LIVE}.lock"])

    def interrupt(self, outcome, *options):
        """Stop a run with SIGTERM once the fake command that this outcome hangs has started."""
        # That command opens this pipe once it runs, and the open waits for this test to read it.
        os.mkfifo(self.base / "started")
        process = hang_guard.start(self.command(self.driver, *options), cwd=self.base,
                                   env={**self.env, "TEST_OUTCOME": outcome}, stdout=subprocess.PIPE,
                                   stderr=subprocess.PIPE, text=True)
        self.addCleanup(hang_guard.stop, process)

        def release():
            # A run that exits before that command starts never opens the pipe, so open it to end this test's wait.
            process.wait()
            with contextlib.suppress(OSError):
                os.close(os.open(self.base / "started", os.O_WRONLY | os.O_NONBLOCK))

        threading.Thread(target=release, daemon=True).start()
        with open(self.base / "started") as started:
            self.assertEqual(started.read(), "started", "the run exited before the command that hangs started")
        process.send_signal(signal.SIGTERM)
        stdout, stderr = hang_guard.finish(process)
        self.assertEqual(process.returncode, 128 + signal.SIGTERM, stdout + stderr)

    def test_run_interrupted_while_its_simulator_is_made_stops_the_command_making_it(self):
        self.interrupt("hang-simulator")
        self.assertTrue((self.base / "simulator-stopped").exists())
        self.assertEqual(self.steps(), ["simctl list", "simctl list", "new-simulator"])
        self.assert_left_nothing_behind()

    def test_interrupted_run_stops_its_recording_and_deletes_its_simulator_and_build_output(self):
        self.interrupt("hang", "--record-video")
        self.assertEqual(self.steps()[-2:], ["simctl shutdown", "simctl delete"])
        self.assertFalse((self.base / "recording").exists())
        self.assertTrue((next((self.repo / ".cache/simulator-check").iterdir()) / "video.mov").is_file())
        self.assert_left_nothing_behind()

    def test_keeps_only_the_newest_runs_evidence(self):
        output = self.repo / ".cache/simulator-check"
        earlier = [f"{index:032x}" for index in range(6)]
        for index, name in enumerate(earlier):
            (output / name).mkdir(parents=True)
            os.utime(output / name, ns=((index + 1) * 10**9,) * 2)
        (output / "notes.txt").write_text("keep")
        result = self.check()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        runs = {path.name for path in output.iterdir()} - {"notes.txt", *earlier}
        self.assertEqual(len(runs), 1)
        self.assertEqual({path.name for path in output.iterdir()}, {"notes.txt", *earlier[-4:], *runs})


if __name__ == "__main__":
    unittest.main()
