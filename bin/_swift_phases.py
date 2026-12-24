"""PodHaven's own Swift checks, which bin/check-application runs on a Mac with Xcode, after its tooling checks.

check() first requires the macro package's pins to match the app's, then runs the ios-app bundle's bin/check-ios
--reuse, which checks the formatting, tests the macro package, builds the Release variant, and runs the PodHaven test
plan. When the second Mac can't sign its build, check() asks that Mac to renew its signing and checks here instead.
Then it fails when that plan's tests left files in the test host's temporary directory, on whichever Mac ran them, and
records whether they did, for later runs that reuse the pass.

It then runs what only PodHaven checks, on this Mac: each Sentry smoke's probe build, and on My Mac, the database suites
on the file-backed DatabasePool that production opens, the priority suites with every argument they must cover, and each
timing suite alone in its own test host, so no other test's work counts against its budget. PodHavenTiming.xctestplan
holds the timing suites, which PodHaven.xctestplan skips. Last, it fails when these tests left files there.

A pass of these phases is recorded with bin/check-ios's, for the same covered files, toolchain, and 7 days, and for the
content of the files PHASE_FILES names, so a later run in any worktree skips them. Their logs and result bundles are in
.build/xcode/podhaven/, which keeps the newest RETAINED_RUNS runs."""

from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import tempfile
import time

from _build_warnings import start_over_after_a_warning
import _ios_app as app
import _ios_build_slot as build_slot
import _ios_slots as slots
import _ios_step as steps
import _test_host_files as test_host_files

ROOT = app.ROOT
RUNS = app.XCODE_OUTPUT / "podhaven"
RUN_NAME = re.compile(r"\d{8}-\d{6}-\w+")
RETAINED_RUNS = 3
# bin/check-ios's own folder, so these phases' builds compile only what its builds didn't.
DERIVED_DATA = app.XCODE_OUTPUT / "DerivedData"
DESTINATION = "platform=macOS,name=My Mac"
STEP_MINUTES = 60
# The files besides the app's that decide whether these phases pass.
PHASE_FILES = ("bin/_swift_phases.py", "bin/_build_warnings.py", "bin/_test_host_files.py", "bin/_sentry_smoke.py",
               "bin/sentry-*-smoke", "bin/integration/sentry-*/**/*")
# Xcode builds the macros from the app's pins; swift test uses the macro package's own.
APP_PINS = ROOT / "PodHaven.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
MACRO_PINS = ROOT / "PodHavenMacros/Package.resolved"

# Each timing suite's log, and the suite.
TIMING_SUITES = (("siri-performance", "SiriLargeCatalogTests"), ("opml-performance", "OPMLLargeImportTests"))
# The other app tests open in-memory DatabaseQueues, so the suites in these files, which use the database types
# directly, also run on a DatabasePool.
DATABASE_POOL_SUITES = ("PodHavenTests/**/*RepoTests.swift", "PodHavenTests/TagsTests.swift",
                        "PodHavenTests/DatabaseTests/RepoFreshnessCadenceTests.swift", "PodHavenTests/QueueTests.swift",
                        "PodHavenTests/ObservatoryTests/*.swift")
SUITE_ATTRIBUTE = re.compile(r"^@Suite\b", re.M)
SUITE = re.compile(r"^@Suite\b.*\n(?:@\w+ |final )*(?:actor|class|enum|struct) (\w+)", re.M)
# The arguments each parameterized priority test must pass with, so a removed one can't go unnoticed.
ARGUMENTS = {
    "WorkerTaskPriorityTests/backgroundExecution(process:)": {
        ".silenceAnalysis", ".transcription", ".embeddingComputation", ".publisherTranscripts", ".cachePurge",
        ".feedRefresh"},
    "BackgroundTaskSchedulerTests/executionPriority(priority:override:)": {
        f"TaskPriority.{priority}, .{override}"
        for priority in ("background", "low") for override in ("unchanged", "high", "inherit")},
    "SilenceSchedulerTests/foregroundTaskPriority(priority:)": {"TaskPriority.background", "TaskPriority.high"},
}

# How bin/check-ios names the evidence of a run that passed, even after running tests again, and of one that failed on
# the second Mac.
NEW_PASS = re.compile(r"^iOS checks passed(?: on the second Mac, (\S+),)? with no warnings(?:, after a rerun of .+)?"
                      r"\. Evidence: (.+)$", re.M)
REMOTE_FAILURE = re.compile(r"^bin/check-ios failed on the second Mac, (\S+): .*; its evidence is in (.+)$", re.M)
# xcodebuild's signing errors that a renewal on the second Mac fixes, such as a profile a new extension needs.
SIGNING_FAILURE = re.compile(r"No profiles for|doesn't include signing certificate|requires a provisioning profile"
                             r"|No signing certificate")
# home-infra's signing job on the second Mac watches this file.
SIGNING_REQUEST = "Library/Application Support/home-infra/mac-mini/signing-renewal-requested"
SSH = ("ssh", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10")
SSH_SECONDS = 120
# As this process loaded them, since a run lasts long enough for an edit to change the file meanwhile.
LEFT_FILE_RULES = Path(test_host_files.__file__).read_text()


class CheckFailure(Exception):
    pass


def package_pins(path):
    try:
        return {pin["identity"]: pin["state"] for pin in json.loads(path.read_text())["pins"]}
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise CheckFailure(f"Could not read package pins from {path.relative_to(ROOT)}: {error!r}") from error


def check_macro_pins():
    def label(state):
        if state is None:
            return "none"
        return " ".join(filter(None, (state.get("version") or state.get("branch"), state.get("revision", "")[:12])))

    pins = package_pins(APP_PINS)
    mismatches = [f"{identity} (macros {label(state)}, app {label(pins.get(identity))})"
                  for identity, state in sorted(package_pins(MACRO_PINS).items()) if pins.get(identity) != state]
    if mismatches:
        raise CheckFailure(f"{MACRO_PINS.relative_to(ROOT)} must pin what the app's Package.resolved pins, "
                           f"since Xcode builds the macros from the app's pins: {', '.join(mismatches)}")


def database_pool_selection():
    """Return the -only-testing arguments for every top-level suite in the files DATABASE_POOL_SUITES matches."""
    suites = set()
    for pattern in DATABASE_POOL_SUITES:
        paths = sorted(ROOT.glob(pattern))
        if not paths:
            raise CheckFailure(f"No test file matches {pattern}; update DATABASE_POOL_SUITES in bin/_swift_phases.py")
        found = set()
        for path in paths:
            text = path.read_text()
            names = SUITE.findall(text)
            if len(names) != len(SUITE_ATTRIBUTE.findall(text)):
                raise CheckFailure(f"Could not read the name of each suite in {path.relative_to(ROOT)}; put each "
                                   "top-level @Suite attribute on one line, just above its type's declaration")
            found.update(names)
        if not found:
            raise CheckFailure(f"No suite found in the test files matching {pattern}; update DATABASE_POOL_SUITES in "
                               "bin/_swift_phases.py")
        suites |= found
    return only_testing(suites)


def only_testing(suites):
    return [f"-only-testing:PodHavenTests/{suite}" for suite in sorted(suites)]


def sentry_smokes():
    """Return the bin/sentry-*-smoke commands. Their probes compile app sources into apps of their own, which no other
    phase builds, so an app change can break one unseen until its smoke runs."""
    smokes = sorted((ROOT / "bin").glob("sentry-*-smoke"))
    if not smokes:
        raise CheckFailure("No bin/sentry-*-smoke command found; update sentry_smokes in bin/_swift_phases.py")
    return smokes


def phases_digest():
    """Identify the content of PHASE_FILES in this checkout."""
    digest = hashlib.sha256()
    for path in sorted({path for pattern in PHASE_FILES for path in ROOT.glob(pattern) if path.is_file()}):
        digest.update(f"{path.relative_to(ROOT)}\0{hashlib.sha256(path.read_bytes()).hexdigest()}\n".encode())
    return digest.hexdigest()[:12]


# Taken as this process starts, for the same reason as LEFT_FILE_RULES.
PHASES_AT_START = phases_digest()


def check_ios(*arguments):
    """Run bin/check-ios, passing its output on, and return its exit status and output."""
    with subprocess.Popen([str(ROOT / "bin/check-ios"), *arguments], cwd=ROOT, env=app.environment(), text=True,
                          errors="replace", stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as process:
        lines = []
        try:
            for line in process.stdout:
                print(line, end="", flush=True)
                lines.append(line)
        except BaseException:
            # It stops its own running step and deletes its Simulators. After Ctrl-C, Popen waits only a moment for it.
            process.terminate()
            process.wait()
            raise
    return process.returncode, "".join(lines)


def renew_signing(output):
    """Ask the second Mac to renew its signing when bin/check-ios failed there because its build couldn't sign, and
    return whether it did."""
    failure = REMOTE_FAILURE.search(output)
    if not failure:
        return False
    host, evidence = failure.groups()
    if not any(SIGNING_FAILURE.search(log.read_text(errors="replace")) for log in Path(evidence).glob("*.log")):
        return False
    try:
        status = subprocess.run([*SSH, host, 'touch "$HOME"/' + shlex.quote(SIGNING_REQUEST)], cwd=ROOT,
                                env=app.environment(), stdin=subprocess.DEVNULL, timeout=SSH_SECONDS).returncode
    except subprocess.TimeoutExpired:
        status = f"none within {SSH_SECONDS} seconds"
    asked = "asked it to renew its signing" if status == 0 else \
        f"could not ask it to renew its signing (ssh status {status})"
    print(f"The second Mac, {host}, couldn't sign its build, so bin/check-application {asked}, and checks here "
          "instead.", flush=True)
    return True


def pass_check_ios():
    """Require a bin/check-ios pass, and return the command's output."""
    status, output = check_ios("--reuse")
    if status and renew_signing(output):
        status, output = check_ios("--reuse", "--here")
    if status:
        raise CheckFailure(f"bin/check-ios failed with status {status}")
    return output


def named_pass(output, key, tools):
    """Return the second Mac's name, when the tests ran there, and the evidence folder of the bin/check-ios pass with
    this output."""
    if passes := NEW_PASS.findall(output):
        # A second Mac's own bin/check-ios, whose output comes first, also prints a pass, without its name.
        return passes[-1]
    reused = app.passed(key, tools)
    if not reused:
        raise ValueError("bin/check-ios named no evidence of its pass")
    return reused["host"], reused["evidence"]


def left_by_tests(host, evidence):
    """Return what _test_host_files.py finds that the My Mac tests of a bin/check-ios pass left."""
    window = test_host_files.tests_window(evidence)
    if not host:
        return test_host_files.left(*window)
    command = shlex.join(["/usr/bin/python3", "-c", LEFT_FILE_RULES, *map(str, window)])
    found = subprocess.run([*SSH, host, command], cwd=ROOT, env=app.environment(), stdin=subprocess.DEVNULL,
                           capture_output=True, text=True, timeout=SSH_SECONDS)
    if found.returncode:
        raise OSError(f"ssh to {host} failed with status {found.returncode}: {found.stderr.strip()}")
    return json.loads(found.stdout)


def check_files_check_ios_left(output, key, tools):
    """Fail on files that the tests of the bin/check-ios pass with this output left, running that check again here when
    its evidence is gone, the second Mac can't say, or files that an earlier check found are gone.

    Either finding is recorded for the pass that its evidence names alone, since another pass of the same files may
    differ. A later run that reuses a pass whose tests left none then needs neither its evidence nor the second Mac,
    even once the worktree that made it is removed, but only with the _test_host_files.py that found none. A pass whose
    tests left some never counts as clean, even once something removes them."""
    clean, unclean = f"no files by {hashlib.sha256(LEFT_FILE_RULES.encode()).hexdigest()[:12]}", "files"

    def finding(evidence, files):
        return tools and f"{tools}; tests of {evidence} left {files}"

    try:
        host, evidence = named_pass(output, key, tools)
        if app.passed(key, finding(evidence, clean)):
            return
        left = left_by_tests(host, evidence)
        if left and not left[1] and app.passed(key, finding(evidence, unclean)):
            raise ValueError("an earlier check found files that this one didn't")
    except (OSError, ValueError, KeyError, subprocess.TimeoutExpired) as error:
        print(f"Running bin/check-ios again here, since what its tests left can't be read: {error}", flush=True)
        status, output = check_ios("--here")
        if status:
            raise CheckFailure(f"bin/check-ios failed with status {status}") from None
        host, evidence = named_pass(output, key, tools)
        left = left_by_tests(host, evidence)
    if key and tools and left:
        app.record(key, finding(evidence, unclean if left[1] else clean), evidence, host)
    check_left_files(left, host)


def check_left_files(left, host=None):
    where = f" on {host}" if host else ""
    if left is None:
        raise CheckFailure(f"Could not find the {test_host_files.TEST_HOST} container that ran the tests{where}")
    folder, names = left
    if names:
        raise CheckFailure(f"Tests left {len(names)} new entries in {folder}{where}: {', '.join(names[:10])}; put "
                           "test files under TestFiles.uniqueURL()")


def run(label, command, log, passed=(), environment=None):
    """Run a step with its output in log, and return its exit status. The step ends when this process does."""
    print(f"==> {label}; log: {log}", flush=True)
    with log.open("w") as stream:
        step = steps.Step([str(part) for part in command], passed=passed, cwd=ROOT,
                          env={**app.environment(), **(environment or {})}, stdin=subprocess.DEVNULL, stdout=stream,
                          stderr=subprocess.STDOUT)
        try:
            return step.process.wait(timeout=STEP_MINUTES * 60)
        except subprocess.TimeoutExpired:
            # Read before the stop, since an xcodebuild that finishes its result bundle ends its log with backtraces.
            end = tail(log)
            step.stop(keep_bundle=True)
            raise CheckFailure(f"{end}\n{label}: stopped after {STEP_MINUTES} minutes; see {log}") from None
        except BaseException:
            step.stop()
            raise
        finally:
            step.close()


def tail(log):
    return "\n".join(log.read_text(errors="replace").splitlines()[-40:])


def test_phase(name, plan, selection, output, passed, environment):
    """Run the selected suites on My Mac, and return the result bundle once bin/check-swift-results finds it clean."""
    bundle, log, report = output / f"{name}.xcresult", output / f"{name}.log", output / f"{name}-results.log"
    # Also records which package versions this build uses, or the next bin/check-ios would delete it.
    app.prepare_builds(DERIVED_DATA, app.settings("project", "packageTests"))
    with start_over_after_a_warning(DERIVED_DATA, log):
        status = run(name, ["xcodebuild", "-hideShellScriptEnvironment", "-project", "PodHaven.xcodeproj", "-scheme",
                            "PodHaven", "-derivedDataPath", DERIVED_DATA, "-skipMacroValidation", "-testPlan", plan,
                            "-destination", DESTINATION, "-collect-test-diagnostics", "never", "-resultBundlePath",
                            bundle, *selection, "test"], log, passed, environment)
    if not bundle.is_dir():
        raise CheckFailure(f"{tail(log)}\n{name} made no result bundle (status {status}); see {log}")
    if run(f"{name} results", [ROOT / "bin/check-swift-results", bundle, "--build-log", log], report) or status:
        raise CheckFailure(f"{tail(report)}\n{name} failed (xcodebuild status {status}); see {log} and {report}")
    return bundle


def check_arguments(bundle):
    """Require each test ARGUMENTS names to have passed with every argument it lists."""
    passed = {}

    def visit(node):
        if isinstance(node, dict):
            if node.get("nodeIdentifier") in ARGUMENTS:
                passed[node["nodeIdentifier"]] = {
                    child.get("name") for child in node.get("children", [])
                    if child.get("nodeType") == "Arguments" and child.get("result") == "Passed"}
            for value in node.values():
                visit(value)
        elif isinstance(node, list):
            for value in node:
                visit(value)

    # bin/check-swift-results keeps the tests it read here.
    visit(json.loads((bundle.with_suffix(".validation") / "tests.json").read_text()))
    missing = [f"{test} is missing {', '.join(sorted(arguments - passed.get(test, set())))}"
               for test, arguments in ARGUMENTS.items() if not arguments <= passed.get(test, set())]
    if missing:
        raise CheckFailure("Tests didn't pass with every argument they must cover: " + "; ".join(missing))


def new_run():
    RUNS.mkdir(parents=True, exist_ok=True)
    output = Path(tempfile.mkdtemp(prefix=datetime.now().strftime("%Y%m%d-%H%M%S-"), dir=RUNS))
    earlier = sorted((path for path in RUNS.iterdir() if path != output and RUN_NAME.fullmatch(path.name)
                      and path.is_dir() and not path.is_symlink()), key=lambda path: path.name, reverse=True)
    for path in earlier[RETAINED_RUNS - 1:]:
        shutil.rmtree(path, ignore_errors=True)
    return output


def run_phases(output):
    """Run each of PodHaven's own phases, taking a validation slot, then a build slot, then the My Mac test lock, as
    bin/check-ios does, which also gives the validation slot back while it waits for the build slot."""
    pool = database_pool_selection()
    holder = f"bin/check-application in {ROOT}"
    place = slots.Place(holder)
    with slots.validation_slot(holder, place) as slot, build_slot.held(app.environment(), ROOT, place) as build:
        held = tuple(descriptor for descriptor in (slot, build) if descriptor is not None)
        for smoke in sentry_smokes():
            log = output / f"{smoke.name}-build.log"
            status = run(f"{smoke.name} probe build",
                         [smoke, "--build-only", "--evidence", output / smoke.name], log, held)
            if status:
                raise CheckFailure(f"{tail(log)}\n{smoke.name} --build-only failed with status {status}; see {log}")
        with slots.my_mac_lock(holder) as lock:
            started = time.time()
            environment = {slots.MY_MAC_VARIABLE: str(lock)}
            try:
                # xcodebuild passes each TEST_RUNNER_ variable to the test host without its prefix.
                test_phase("database-pool", "PodHaven", pool, output, (*held, lock),
                           {**environment, "TEST_RUNNER_PODHAVEN_TEST_DATABASE": "pool"})
                check_arguments(test_phase("priority-arguments", "PodHaven",
                                           only_testing({test.partition("/")[0] for test in ARGUMENTS}), output,
                                           (*held, lock), environment))
                for name, suite in TIMING_SUITES:
                    test_phase(name, "PodHavenTiming", only_testing([suite]), output, (*held, lock), environment)
            finally:
                test_host_files.remove_finished_coverage_directories()
            check_left_files(test_host_files.left(started, time.time()))


def check():
    """Run every Swift check, or raise CheckFailure at the first that fails."""
    check_macro_pins()
    output = pass_check_ios()
    found = app.settings(*app.CHECKS)
    check_ios_tools = app.toolchain(found)
    tools = check_ios_tools and f"{check_ios_tools}; PodHaven phases {PHASES_AT_START}"
    key = app.working_key(found)
    # Even once the phases passed, since bin/check-ios may have passed again since then.
    check_files_check_ios_left(output, key, check_ios_tools)
    recorded = app.passed(key, tools)
    # The phases share bin/check-ios's build folder. A check they waited for may have recorded their pass.
    if not recorded and slots.hold_checkout(app.git("rev-parse", "--path-format=absolute", "--git-dir").strip(),
                                            str(app.XCODE_OUTPUT.relative_to(ROOT))):
        recorded = app.passed(key, tools)
    if recorded:
        print(f"PodHaven's own Swift phases already passed for these files at {recorded['passedAt']}; evidence: "
              f"{recorded['evidence']}.", flush=True)
        return
    output = new_run()
    run_phases(output)
    print(f"PodHaven's own Swift phases passed. Evidence: {output}", flush=True)
    if key and tools and app.working_key(found) == key and phases_digest() == PHASES_AT_START:
        app.record(key, tools, output)
