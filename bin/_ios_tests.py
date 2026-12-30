"""Run steps and test plans for bin/check-ios and bin/test-ios, by the same rules.

run() runs a step under its supervisor and limits, with its output in a log. test_destination() runs a test plan, or a
part of it, on one destination, has bin/check-swift-results read its result bundle, and runs what failed only from
outside the tests again, as bin/check-ios's docstring says. A command that uses these starts through command(). Its run
leaves its logs, result bundles, and run.json report in a folder of its own, of which prune_runs() keeps the newest
RETAINED_RUNS, and any whose run still goes on, since runs of bin/test-ios in one checkout can overlap.
"""

from contextlib import ExitStack, contextmanager, suppress
from datetime import datetime, timezone
import functools
import json
import os
from pathlib import Path
import re
import resource
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from typing import NamedTuple

import _ios_app as app
import _ios_build_slot as build_slot
import _ios_simulators as simulators
import _ios_slots as slots
import _ios_step as steps
import _ios_stops as stops

ROOT = app.ROOT
DERIVED_DATA = app.XCODE_OUTPUT / "DerivedData"
# Xcode turns off a remote package's warnings with SWIFT_SUPPRESS_WARNINGS, which the Swift driver refuses to combine
# with warnings as errors, so each target gets the opposite of its own value.
WARNINGS_AS_ERRORS = ("SWIFT_TREAT_WARNINGS_AS_ERRORS=$(IOS_APP_ERRORS_WHEN_SILENCED_"
                      "$(SWIFT_SUPPRESS_WARNINGS:default=NO))",
                      "IOS_APP_ERRORS_WHEN_SILENCED_NO=YES", "IOS_APP_ERRORS_WHEN_SILENCED_YES=NO")
# A run's folder, named for when its command made it and that command's process ID, which earlier versions left out.
RUN_NAME = re.compile(r"\d{8}-\d{6}-(?:p(?P<pid>\d+)-)?\w+")
RETAINED_RUNS = 3
# A step that outlasts its limit, or prints nothing for QUIET_MINUTES, is stuck. Tests shorten these times.
BUILD_MINUTES = float(os.environ.get("IOS_APP_CHECK_BUILD_MINUTES", 60))
TEST_MINUTES = 120
QUIET_MINUTES = float(os.environ.get("IOS_APP_CHECK_QUIET_MINUTES", 15))
MY_MAC_DESTINATION = "platform=macOS,name=My Mac"
# xcodebuild's exit status once its build or tests failed. One that is interrupted ends with another, such as 73, and
# its result bundle says nothing of the tests that never ran.
FAILED = 65
# Each step's soft limit on open files. macOS starts a process with 256, as over SSH on the second Mac, which package
# tests that all run at once, each with its databases, run out of. This is what a terminal or an agent may set. macOS
# accepts it, but stops a process at its own kern.maxfilesperproc, which can be lower.
OPEN_FILES = 1_048_576
# Runs the tests on the check's own Simulator, those of targets that the test plan runs in parallel too.
ONE_AT_A_TIME = ("-parallel-testing-enabled", "NO")
# A build's or test's error in a log, as xcodebuild and XCTest or Swift Testing print it, and how many findings quote.
ERROR_LINE = re.compile(r"error:|\*\* .+ FAILED \*\*|\brecorded an issue\b")
ERROR_LINES = 20
# The end of a test, as XCTest and Swift Testing print it, and as xcodebuild does for one that a test plan runs in
# parallel, with its name and whether it ran on My Mac.
TEST_ENDED = re.compile(r"\bTest (?:Case '.+' (?:passed|failed|skipped) |"
                        r"(?!run with |case passing ).+ (?:passed|failed) after )")
PARALLEL_TEST_ENDED = re.compile(r"\bTest case '([^']+)' (?:passed|failed|skipped) on '(My Mac)?")
# Descriptors of the slots and lock the check holds, which each step inherits so they stay held until it ends.
held_descriptors = []


class CheckFailure(Exception):
    """A failed check. findings is what its report keeps of the message, for a GitHub issue that may be public, and
    tests names each test that failed by itself, with its failure text and its destination or package."""

    def __init__(self, message, findings=None):
        super().__init__(message)
        self.findings = findings or message
        self.tests = []


class Plan(NamedTuple):
    """A test plan to run, for up to this many minutes on each destination. A plan that runs alone has one test run at a
    time, on the check's own Simulator once that has settled, so that no other test, or Simulator still setting itself
    up, takes time from it. further marks one of the moreTestPlans setting's, whose steps name it."""

    name: str
    minutes: float
    alone: bool = False
    further: bool = False

    @property
    def of(self):
        """What its steps' names add."""
        return f" of {self.name}" if self.further else ""

    def entry(self, destination):
        """Return how the report names a test run of this plan."""
        return {"destination": destination, **({"plan": self.name} if self.further else {})}


def further_plans(found, minutes):
    """Return the moreTestPlans setting's plans, each limited to these minutes unless it says otherwise."""
    return [Plan(plan["name"], plan.get("minutes", minutes), plan.get("alone", False), True)
            for plan in found["moreTestPlans"]]


def run(label, command, log, minutes, environment=None, builds=None):
    """Run a step with its output in log, failing when it outlasts minutes or prints nothing for QUIET_MINUTES, and
    return its exit status. A warning marks builds, the folder the step builds in, for app.prepare_builds(). The failure
    names the log and any result bundle the stopped step finished, and shows the log as it was before the stop, since an
    interrupted xcodebuild ends its own with long backtraces. While the log grows, print the step's progress every
    PROGRESS_MINUTES."""
    print(f"==> {label}; log: {log}", flush=True)
    expired, silent, stopping, stop_lock = threading.Event(), threading.Event(), threading.Event(), threading.Lock()
    started = last_line = reported = time.monotonic()
    shown = ""
    with log.open("w", buffering=1) as stream:
        step = steps.Step(command, passed=tuple(held_descriptors), cwd=ROOT,
                          env={**app.environment(), **(environment or {})}, text=True, errors="replace",
                          stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
        process, timers = step.process, []

        def stop_step(reason):
            # For one limit only, and only while the step runs.
            nonlocal shown
            with stop_lock:
                if stopping.is_set() or process.poll() is not None:
                    return
                stopping.set()
                reason.set()
                # The step must stop even when its log is gone, as once something deleted the run's folder.
                with suppress(OSError):
                    shown = tail(log)
                if command[0] == "xcodebuild":
                    simulators.note(f"Stopping {label}. xcodebuild can take over half a minute to finish its result "
                                    "bundle.", sys.stdout)
                step.stop(keep_bundle=True)

        def watch(seconds, check):
            timer = threading.Timer(seconds, check)
            timer.daemon = True
            timers.append(timer)
            stops.start(timer)

        def listen():
            quiet = time.monotonic() - last_line
            if quiet >= QUIET_MINUTES * 60:
                stop_step(silent)
            elif not stopping.is_set() and process.poll() is None:
                watch(QUIET_MINUTES * 60 - quiet, listen)

        def progress():
            nonlocal reported
            # The end of the step waits for the lock, so this prints before the next step does.
            with stop_lock:
                if stopping.is_set() or process.poll() is not None:
                    return
                if last_line > reported:
                    reported, finished = last_line, 0
                    # As in stop_step, the log may be gone.
                    with suppress(OSError):
                        finished = finished_tests(log)
                    simulators.note(f"{label}: still running after {(time.monotonic() - started) / 60:.0f} minutes"
                                    + (f"; tests finished: {finished}" if finished else ""), sys.stdout)
                watch(simulators.PROGRESS_MINUTES * 60, progress)

        watch(minutes * 60, lambda: stop_step(expired))
        watch(QUIET_MINUTES * 60, listen)
        watch(simulators.PROGRESS_MINUTES * 60, progress)
        try:
            for line in process.stdout:
                last_line = time.monotonic()
                if builds and app.build_warning_lines(line):
                    app.warned(builds).touch()
                stream.write(line)
            status = process.wait()
        except BaseException:
            # Without the lock, which a limit's stop holds while it waits for the result bundle: this ends that wait.
            stopping.set()
            step.stop()
            raise
        finally:
            for timer in timers:
                timer.cancel()
            # Wait for a timer that is stopping the step, so none writes to the step's closed control pipe, or that is
            # printing its progress.
            with stop_lock:
                pass
            step.close()
    if expired.is_set() or silent.is_set():
        reason = f"{minutes:g} minutes without finishing" if expired.is_set() else \
            f"{QUIET_MINUTES:g} minutes without output"
        bundles = [value for option, value in zip(command, command[1:])
                   if option == "-resultBundlePath" and Path(value, "Info.plist").is_file()]
        problem = f"{label}: stopped after {reason}; see {' and '.join([str(log), *bundles])}"
        raise CheckFailure(f"{shown}\n{problem}", problem)
    return status


def finished_tests(log):
    """Count the tests that a step's log shows finished, or nearly, since processes can write over each other's lines.

    xcodebuild names a test that ran in parallel once for each of its arguments. On My Mac, the log also holds what that
    test itself printed as it ended."""
    text = log.read_text(errors="replace")
    parallel = dict(PARALLEL_TEST_ENDED.findall(text))
    return len(parallel) + (0 if "My Mac" in parallel.values() else len(TEST_ENDED.findall(text)))


def tail(log, lines=40, quotes=True):
    """Return a log's last lines, or, when quotes is false, the last that don't quote an app's own log."""
    kept = [line for line in log.read_text(errors="replace").splitlines()
            if quotes or not line.startswith(app.LOG_QUOTE)]
    return "\n".join(kept[-lines:])


def failed_step(log, problem):
    """Return the failure of a step, which shows its log's end, while the findings quote only the log's errors."""
    lines = app.TERMINAL_ESCAPE.sub("", log.read_text(errors="replace")).splitlines()
    errors = [line for line in lines if ERROR_LINE.search(line)][-ERROR_LINES:]
    return CheckFailure(f"{tail(log)}\n{problem}", "\n".join([*errors, problem]))


def checked(label, command, log, minutes, builds=None, failed_tests=None):
    """Run a step, failing on an error status, with the tests that failed_tests finds in its log, or a warning line."""
    status = run(label, command, log, minutes, builds=builds)
    if status:
        failure = failed_step(log, f"{label} failed with status {status}; see {log}")
        failure.tests = failed_tests(log) if failed_tests else []
        raise failure
    warnings = app.warning_lines(log.read_text(errors="replace"))
    if warnings:
        raise CheckFailure("\n".join([*warnings, f"{label} reported {len(warnings)} warning(s); see {log}"]))


@contextmanager
def phase(report, name):
    """Record a phase's result and duration in the run's report."""
    entry = report.setdefault("phases", {})[name] = {"result": "failed"}
    started = time.monotonic()
    try:
        yield
        entry["result"] = "passed"
    finally:
        entry["seconds"] = round(time.monotonic() - started, 1)


def slug(text):
    return re.sub(r"[^A-Za-z0-9]+", "-", text).strip("-")


def xcodebuild(found, *arguments):
    return ["xcodebuild", "-hideShellScriptEnvironment", "-project", found["project"], "-scheme", found["scheme"],
            "-derivedDataPath", str(DERIVED_DATA), "-skipMacroValidation", *WARNINGS_AS_ERRORS, *arguments]


def check_results(label, bundle, log, *options):
    """Fail unless bin/check-swift-results, given these options, finds the result bundle clean, or with --outside, only
    failures from outside the tests, and return whether it found those. It keeps its report beside the logs."""
    report = log.with_name(log.stem + "-results.log")
    status = run(f"{label} results", [str(ROOT / "bin/check-swift-results"), str(bundle), "--build-log", str(log),
                                      *options], report, BUILD_MINUTES)
    if status == app.OUTSIDE:
        return True
    if status:
        problem = f"{label} failed; see {log} and {report}"
        raise CheckFailure(f"{tail(report)}\n{problem}", f"{tail(report, quotes=False)}\n{problem}")
    return False


def failed_outside(failures):
    """Name each test and bundle that failed from outside the tests, with how its failure text begins."""
    return {**{name: texts[0].partition(" (")[0] for name, texts in failures["bundles"].items()}, **failures["tests"]}


def rerun(plan, name, failures, report, run_tests, workers, start_simulator, settle, only):
    """Run what failed from outside the tests once more, and a bundle whose runner failed to launch again a last time,
    failing the check on any other failure.

    run_tests runs these tests with these options and returns their failures from outside, if any. A last run, and a
    run of tests without a bundle, go one at a time on the check's own Simulator, once start_simulator has booted it and
    settle has waited until it set itself up. On My Mac, which has none, each runs as before, with no last time. only
    names the part of the test plan that this command runs, so a bundle runs again without its other tests."""
    names = [test for bundle in failures["bundles"]
             for test in [test for test in only if test.partition("/")[0] == bundle] or [bundle]]
    names += failures["tests"]
    for kind in ("Rerun", "Last rerun"):
        failed = failed_outside(failures)
        report.setdefault("reruns", []).append({**plan.entry(name), "run": kind, "failures": failed})
        print(f"The tests{plan.of} on {name} failed only from outside them, so these run again:\n"
              + "\n".join(f"  {test}: {text}" for test, text in failed.items()), flush=True)
        options = workers
        if start_simulator and (kind == "Last rerun" or not failures["bundles"]):
            start_simulator(f"{name} Simulator boot before the {kind.lower()}{plan.of}")
            settle()
            options = ONE_AT_A_TIME
        failures = run_tests(kind, options, names)
        if not failures:
            return
        if failures["tests"] or not start_simulator:
            break
        names = [test for test in names if test.partition("/")[0] in failures["bundles"]]
    raise CheckFailure(f"{kind}{plan.of} on {name} failed from outside the tests too: " + "; ".join(
        f"{test}: {text}" for test, text in failed_outside(failures).items()))


def test_destination(found, plan, name, output, report, limit, only=(), options=()):
    """Run the test plan, or only these of its targets, test classes, and tests, on one destination, on at most this
    many Simulators and with these options of xcodebuild's, and check its result bundle, running what failed only from
    outside the tests again."""
    with stops.held(), ExitStack() as held, stops.released(), phase(report, f"tests{plan.of} on {name}"):
        named = slug(f"{plan.name} {name}" if plan.further else name)
        if name == app.MY_MAC:
            descriptor = held.enter_context(slots.my_mac_lock(f"{command_name()} in {ROOT}"))
            held_descriptors.append(descriptor)
            held.callback(held_descriptors.remove, descriptor)
            destination, workers, start_simulator, settle = MY_MAC_DESTINATION, [], None, None
            environment = {slots.MY_MAC_VARIABLE: str(descriptor)}
        else:
            def boot(label, udid):
                checked(label, ["xcrun", "simctl", "bootstatus", udid, "-b"], output / f"{slug(label)}.log",
                        simulators.BOOT_MINUTES)

            udid = simulators.create(name, held, boot)
            start_simulator, settle = functools.partial(boot, udid=udid), functools.partial(simulators.settle, udid)
            destination, environment = f"platform=iOS Simulator,id={udid}", None
            workers = ["-parallel-testing-worker-count", str(limit)]
            if plan.alone or simulators.needs_boot(found, plan.name, limit):
                # Its boot could outlast a UI test's launch timeout. xcodebuild would shut down one it only clones.
                start_simulator(f"{name} Simulator boot{plan.of}")
            if plan.alone:
                settle()
        if plan.alone:
            workers = ONE_AT_A_TIME

        def run_tests(kind, how, names=()):
            """Run the test plan, or its part that this command runs, or of the last build, only these tests and
            bundles. Each test, class, and bundle named must then have a test that passed or failed as expected. Return
            the failures from outside the tests when it has no others, or None for a clean run."""
            label, stem = f"{kind}{plan.of} on {name}", slug(kind)
            bundle, chosen = output / f"{stem}-{named}.xcresult", names or only
            log = output / f"{stem.lower()}-{named}.log"
            outside = log.with_name(log.stem + "-outside.json")
            # Collecting diagnostics after a failed UI test can take many minutes or never finish.
            status = run(label, xcodebuild(found, "-testPlan", plan.name, "-destination", destination, *how, *options,
                                           "-collect-test-diagnostics", "never", "-resultBundlePath", str(bundle),
                                           *(f"-only-testing:{test}" for test in chosen),
                                           "test-without-building" if names else "test"),
                         log, plan.minutes, environment, DERIVED_DATA)
            if not bundle.is_dir():
                raise failed_step(log, f"{label} made no result bundle (status {status}); see {log}")
            try:
                found_outside = check_results(label, bundle, log, "--outside", str(outside),
                                              *(option for test in chosen for option in ("--ran", test)))
            except CheckFailure as failure:
                failed = bundle.with_suffix(".validation") / "failed-tests.json"
                # Whatever interrupted xcodebuild may have failed the tests too.
                if status == FAILED and failed.is_file():
                    failure.tests = [{"test": test, **plan.entry(name), "text": text}
                                     for test, text in json.loads(failed.read_text()).items()]
                raise
            if found_outside and status == FAILED:
                return json.loads(outside.read_text())
            if found_outside or status:
                raise failed_step(log, f"{label} failed with status {status}; see {log}")
            return None

        app.prepare_builds(DERIVED_DATA, found)
        failures = run_tests("Tests", workers)
        if failures:
            rerun(plan, name, failures, report, run_tests, workers, start_simulator, settle, only)


def reran(reruns):
    """Say what a pass ran again, or nothing."""
    names = list(dict.fromkeys(name for entry in reruns or [] for name in entry["failures"]))
    return f", after a rerun of what failed only from outside the tests: {', '.join(names)}" if names else ""


def new_run(runs):
    """Make the folder of a new run beside earlier ones in the folder runs."""
    runs.mkdir(parents=True, exist_ok=True)
    return Path(tempfile.mkdtemp(prefix=f"{datetime.now():%Y%m%d-%H%M%S}-p{os.getpid()}-", dir=runs))


def prune_runs(current):
    """Keep the newest RETAINED_RUNS of the run folders beside current, counting it, and those of runs that go on."""
    earlier = sorted((path for path in current.parent.iterdir() if path != current and RUN_NAME.fullmatch(path.name)
                      and path.is_dir() and not path.is_symlink()), key=lambda path: path.name, reverse=True)
    for path in earlier[RETAINED_RUNS - 1:]:
        pid = RUN_NAME.fullmatch(path.name)["pid"]
        if not pid or simulators.ended(int(pid)):
            shutil.rmtree(path, ignore_errors=True)


def new_report(**facts):
    """Return the report of a run that starts now, which failed until it passes."""
    return {"schema": 1, "result": "failed", "startedAt": datetime.now(timezone.utc).isoformat(timespec="seconds"),
            "revision": app.git("rev-parse", "HEAD").strip(), **facts}


@contextmanager
def reported(report, output, there=None):
    """Write the report of the run that the block does, as run.json in the folder output, unless there says that the run
    ended on the second Mac, which left its own."""
    try:
        yield
        report["result"] = "passed"
    except BaseException as error:
        report["error"] = str(error).strip().splitlines()[-1] if str(error).strip() else type(error).__name__
        # For the issue that bin/testflight files when this is its release gate.
        report["detail"] = str(getattr(error, "findings", error)).strip()
        report["failedTests"] = getattr(error, "tests", [])
        raise
    finally:
        if not (there and there.output):
            # A stopped run's failure says nothing of the app.
            report["stopped"] = stops.State.stopped
            report["finishedAt"] = datetime.now(timezone.utc).isoformat(timespec="seconds")
            (output / "run.json").write_text(json.dumps(report, indent=2) + "\n")


def command_name():
    return f"bin/{Path(sys.argv[0]).name}"


def require_first_launch():
    status = simulators.call(["xcodebuild", "-checkFirstLaunchStatus"]).returncode
    if status:
        raise CheckFailure(f"Xcode's first-launch install is pending (xcodebuild -checkFirstLaunchStatus exited with "
                           f"status {status}), and Simulator tools would wait for an administrator's password to "
                           "run it. Run: sudo xcodebuild -runFirstLaunch")


def command(main):
    """Run main as the whole command, exiting with 1 once it fails, with why, and with 130 once it is stopped."""
    # A terminated check, or one whose terminal closes, stops its running step and deletes its Simulator, as Control-C
    # does.
    stops.catch()
    try:
        # The same whatever this command started with, so tests that pass on one Mac don't run out on the other.
        hard = resource.getrlimit(resource.RLIMIT_NOFILE)[1]
        resource.setrlimit(resource.RLIMIT_NOFILE, (min(OPEN_FILES, hard), hard))
        main()
    except KeyboardInterrupt:
        print(f"{command_name()} stopped before it finished.", file=sys.stderr)
        sys.exit(130)
    except (CheckFailure, simulators.SimulatorFailure, build_slot.NoBuildSlot, OSError, ValueError, KeyError,
            subprocess.CalledProcessError) as error:
        detail = getattr(error, "stderr", None)
        print("\n".join(str(part).strip() for part in (error, detail) if part), file=sys.stderr)
        sys.exit(1)
