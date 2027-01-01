"""PodHaven's own Swift checks, which bin/check-application runs on a Mac with Xcode, after its tooling checks.

check() first requires the local packages' pins to match the app's, then runs the ios-app bundle's bin/check-ios
--landing --reuse, which checks the formatting, tests the local packages, builds the Release variant, and runs each test
plan on an iPhone Simulator, here or on the second Mac, but for the UI tests that the change since the default branch
can't affect. bin/check-release runs those too.

It then runs, on this Mac, the checks that no test plan can hold: each Sentry smoke's probe build, and
bin/check-embedding-model, since the bundled model needs Core AI, which the Simulator lacks.

A pass of these phases is recorded with bin/check-ios's, for the same covered files, toolchain, and 7 days, and for the
content of the files PHASE_FILES names and this Mac's macOS, whose Core AI runs the model, so a later run in any
worktree skips them. No phase here checks the format, so the pass leaves out .swift-format and bin/format-swift, and a
change to only those keeps it. No pass is recorded for covered files that differ from HEAD. A run fails, saying to run
it again, when the covered files' content, the toolchain, or the check scripts change before it ends, such as while it
waits for another run in its checkout, since its checks may then have judged different ones. The phases' logs and result
bundles are in .build/xcode/podhaven/, which keeps as many runs as .build/xcode/check/ does."""

import hashlib
import json
import subprocess

import _ios_app as app
import _ios_build_slot as build_slot
import _ios_slots as slots
import _ios_step as steps
import _ios_tests as tests

ROOT = app.ROOT
# Beside where bin/check-ios's runs really are: in a release's temporary worktree, that folder is a link to the one in
# the checkout the release started from, so these outlast the worktree too.
RUNS = (app.XCODE_OUTPUT / "check").resolve().parent / "podhaven"
STEP_MINUTES = 60
# The files besides the app's that decide whether these phases pass.
PHASE_FILES = ("bin/_swift_phases.py", "bin/_build_warnings.py", "bin/_sentry_smoke.py", "bin/sentry-*-smoke",
               "bin/check-embedding-model", "bin/integration/**/*")
# Xcode builds the local packages from the app's pins; swift test uses each package's own.
APP_PINS = ROOT / "PodHaven.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved"
PACKAGES = ("PodHavenKit", "PodHavenMacros")


class CheckFailure(Exception):
    pass


def package_pins(path):
    try:
        return {pin["identity"]: pin["state"] for pin in json.loads(path.read_text())["pins"]}
    except (OSError, ValueError, KeyError, TypeError) as error:
        raise CheckFailure(f"Could not read package pins from {path.relative_to(ROOT)}: {error!r}") from error


def check_package_pins():
    def label(state):
        if state is None:
            return "none"
        return " ".join(filter(None, (state.get("version") or state.get("branch"), state.get("revision", "")[:12])))

    pins = package_pins(APP_PINS)
    for package in PACKAGES:
        path = ROOT / package / "Package.resolved"
        mismatches = [f"{identity} ({package} {label(state)}, app {label(pins.get(identity))})"
                      for identity, state in sorted(package_pins(path).items()) if pins.get(identity) != state]
        if mismatches:
            raise CheckFailure(f"{path.relative_to(ROOT)} must pin what the app's Package.resolved pins, since Xcode "
                               f"builds {package} from the app's pins: {', '.join(mismatches)}")


def sentry_smokes():
    """Return the bin/sentry-*-smoke commands. Their probes compile app sources into apps of their own, which no other
    phase builds, so an app change can break one unseen until its smoke runs."""
    smokes = sorted((ROOT / "bin").glob("sentry-*-smoke"))
    if not smokes:
        raise CheckFailure("No bin/sentry-*-smoke command found; update sentry_smokes in bin/_swift_phases.py")
    return smokes


def content_digest(paths):
    """Identify the files among these paths by their names and content."""
    digest = hashlib.sha256()
    for path in sorted({path for path in paths if path.is_file()}):
        digest.update(f"{path.relative_to(ROOT)}\0{hashlib.sha256(path.read_bytes()).hexdigest()}\n".encode())
    return digest.hexdigest()[:12]


def scripts_digest():
    """Identify the content, in this checkout, of PHASE_FILES and of the bundle's check scripts but its formatter."""
    patterns = {*PHASE_FILES, *app.CHECK_SCRIPTS} - {app.FORMATTER}
    return content_digest(path for pattern in patterns for path in ROOT.glob(pattern))


# As this process loaded them, since a run lasts long enough for an edit to change the files meanwhile.
SCRIPTS_AT_START = scripts_digest()


def judged(found):
    """Identify what this run's checks judge, as it is now: the toolchain, the settings, and the covered files' content,
    committed or not. Fail if the check scripts are no longer those this process loaded."""
    if scripts_digest() != SCRIPTS_AT_START:
        raise CheckFailure("The check scripts changed during this run, so its checks may not all have used the same "
                           "ones; run it again.")
    names = app.git("ls-files", "-z", "--cached", "--others", "--exclude-standard", "--", *app.pathspecs(found))
    return app.toolchain(), app.checked_settings(), content_digest(ROOT / name for name in names.split("\0"))


def require_unchanged(found, before):
    """Fail unless this run's checks would still judge what judged() returned before."""
    if judged(found) != before:
        raise CheckFailure("The covered files or the toolchain changed during this run, so its checks may not all have "
                           "judged the same ones; run it again.")


def pass_check_ios():
    """Require a bin/check-ios pass, which may be a landing check's."""
    with subprocess.Popen([str(ROOT / "bin/check-ios"), "--landing", "--reuse"], cwd=ROOT,
                          env=app.environment()) as process:
        try:
            status = process.wait()
        except BaseException:
            # It stops its own running step and deletes its Simulators. After Ctrl-C, Popen waits only a moment for it.
            process.terminate()
            process.wait()
            raise
    if status:
        raise CheckFailure(f"bin/check-ios failed with status {status}")


def run(label, command, log, passed=()):
    """Run a step with its output in log, and return its exit status. The step ends when this process does."""
    print(f"==> {label}; log: {log}", flush=True)
    with log.open("w") as stream:
        step = steps.Step([str(part) for part in command], passed=passed, cwd=ROOT, env=app.environment(),
                          stdin=subprocess.DEVNULL, stdout=stream, stderr=subprocess.STDOUT)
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


def run_phases(output):
    """Run each of PodHaven's own phases, taking a validation slot, then a build slot, as bin/check-ios does, which also
    gives the validation slot back while it waits for the build slot."""
    phases = [(f"{smoke.name} probe build", [smoke, "--build-only", "--evidence", output / smoke.name],
               output / f"{smoke.name}-build.log") for smoke in sentry_smokes()]
    phases.append(("embedding model", [ROOT / "bin/check-embedding-model"], output / "embedding-model.log"))
    holder = f"bin/check-application in {ROOT}"
    place = slots.Place(holder)
    with slots.validation_slot(holder, place) as slot, build_slot.held(app.environment(), ROOT, place) as build:
        held = tuple(descriptor for descriptor in (slot, build) if descriptor is not None)
        for label, command, log in phases:
            status = run(label, command, log, held)
            if status:
                raise CheckFailure(f"{tail(log)}\n{label} failed with status {status}; see {log}")


def check():
    """Run every Swift check, or raise CheckFailure at the first that fails."""
    found = app.settings(*app.CHECKS)
    before = judged(found)
    # What a pass of these phases covers, each None when none can; read after judged(), which sees any later change.
    key = app.working_key(found, formatter=False)
    tools, macos = app.toolchain(formatter=False), app.run_text("sw_vers", "-productVersion")
    tools = tools and macos and f"{tools}; macOS {macos}; PodHaven phases {SCRIPTS_AT_START}"
    check_package_pins()
    pass_check_ios()
    recorded = app.passed(key, tools)
    # Two runs in one checkout would build in the same folders. One that this waited for may have recorded its pass.
    if not recorded and slots.hold_checkout(app.git("rev-parse", "--path-format=absolute", "--git-dir").strip(),
                                            str(app.XCODE_OUTPUT.relative_to(ROOT))):
        recorded = app.passed(key, tools)
    require_unchanged(found, before)
    if recorded:
        print(f"PodHaven's own Swift phases already passed for these files at {recorded['passedAt']}; evidence: "
              f"{recorded['evidence']}.", flush=True)
        return
    output = tests.new_run(RUNS)
    tests.prune_runs(output)
    run_phases(output)
    require_unchanged(found, before)
    print(f"PodHaven's own Swift phases passed. Evidence: {output}", flush=True)
    if key and tools:
        app.record(key, tools, output)
