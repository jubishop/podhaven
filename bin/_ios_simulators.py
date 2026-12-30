"""The Simulators that bin/check-ios tests on: each check's own, a clone of a settled template, and xcodebuild's clones
of that one. bin/new-simulator clones the same templates for work outside a check.

A new Simulator spends minutes of CPU time setting itself up once it boots, and covers its keyboard once with an
introduction to sliding across the letters. So a check clones a template that booted once, was marked as having shown
that, settled for TEMPLATE_SETTLE_SECONDS, and was muted, since a Simulator plays its sound through the Mac. A
template's name gives its device type, runtime, Xcode, and TEMPLATE_VERSION. A command that finds none that fits makes
one, holding a Mac-wide lock, which each command that clones a template shares. It first deletes the templates of other
runtimes and Xcodes and of older versions, but keeps newer versions', so checkouts on either side of a new version don't
take turns making theirs. No test runs on a template. None is made again for its age, which renew_tasks() makes up for
in each clone.

Each check names its Simulator after its checkout and process ID, and a command names a template after its process ID
until it is made, so a later check can delete what one stopped with SIGKILL left. Any other stop deletes both. No
cleanup here matches a name that bin/new-simulator accepts, so its caller deletes the Simulator.
"""

from contextlib import ExitStack, contextmanager, nullcontext, suppress
from datetime import timedelta
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import shlex
import subprocess
import sys
import time
from xml.etree import ElementTree

import _ios_app as app
import _ios_slots as slots
import _ios_step as steps
import _ios_stops as stops

# Simulator tools can hang under heavy load, so each call gets this long.
TOOL_SECONDS = float(os.environ.get("IOS_APP_CHECK_TOOL_SECONDS", 300))
# A step that boots a Simulator is stuck past this.
BOOT_MINUTES = 10
# xcodebuild names its clones for parallel tests Clone <n> of <name>, in the testing device set.
SIMULATOR = re.compile(r"(?:Clone \d+ of )?ios-app-check-.+-(?P<pid>\d+)")
TESTING = ("--set", "testing")
# What simctl says for a device set whose folder doesn't exist, as the testing set's doesn't before any clone.
MISSING_SET = "Provided set path does not exist"
# Where a Simulator's data folder holds the file that sets its volume.
AUDIO_SETTINGS = Path("var/run/simulatoraudio/audiosettings.plist")
# Where it records when each background task last ran, by task, under the key TASK_DATES.
TASK_RECORD, TASK_DATES = Path("Library/Preferences/com.apple.xpc.activity2.plist"), "ActivityBaseDates"
# The Mac's own, since GNU's, which Homebrew can put first on PATH, sets no access rules. Tests on Linux name a fake.
CHMOD = os.environ.get("IOS_APP_CHECK_CHMOD", "/bin/chmod")
# Raise this when a template is made differently, so checks make theirs again.
TEMPLATE_VERSION = 3
TEMPLATE = re.compile(r"ios-app-template (?P<kind>.+), v(?P<version>\d+)")
# Twice the 45 seconds a new Simulator took to settle after its boot (jubishop/screenr#853). Tests shorten it.
TEMPLATE_SETTLE_SECONDS = float(os.environ.get("IOS_APP_CHECK_TEMPLATE_SETTLE_SECONDS", 90))
# macOS's background band, in which most of a Simulator's daemons run, and threads of others: macOS runs it far behind
# everything else, so on a busy Mac a boot can take them ten minutes (jubishop/project-starter#289).
BACKGROUND_PRIORITY = 4
# A Simulator has settled once this many looks in a row, this far apart, find at most this many such daemons waiting.
SETTLED_LOOKS, LOOK_SECONDS, SETTLED_DAEMONS = 3, float(os.environ.get("IOS_APP_CHECK_LOOK_SECONDS", 5)), 2
# Past this, what waits goes ahead, since a check holds a build slot meanwhile.
SETTLE_LIMIT_SECONDS = float(os.environ.get("IOS_APP_CHECK_SETTLE_LIMIT_SECONDS", 900))
# Well under the 30 minutes without output that an agent waiting on the check may take for a stall.
PROGRESS_MINUTES = float(os.environ.get("IOS_APP_CHECK_PROGRESS_MINUTES", 10))


class SimulatorFailure(Exception):
    pass


def call(command, timeout=None):
    """Run a tool with its output captured, stopping it with every process it started past timeout or
    TOOL_SECONDS. That output may not be all UTF-8, as when ps lists any process on the Mac."""
    step = steps.Step(command, cwd=app.ROOT, env=app.environment(), text=True, errors="replace",
                      stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    with step.process as process:
        try:
            stdout, stderr = process.communicate(timeout=TOOL_SECONDS if timeout is None else timeout)
        except BaseException:
            step.stop()
            raise
        finally:
            step.close()
    return subprocess.CompletedProcess(command, process.returncode, stdout, stderr)


def capture(*command, timeout=TOOL_SECONDS):
    """Return a tool's output, raising SimulatorFailure when the tool fails or outlasts timeout."""
    try:
        result = call(command, timeout)
    except subprocess.TimeoutExpired:
        raise SimulatorFailure(f"{shlex.join(command)} did not finish within {timeout:g} seconds, so it was "
                               "stopped") from None
    if result.returncode:
        raise SimulatorFailure(f"{shlex.join(command)} failed with status {result.returncode}: "
                               f"{(result.stdout + result.stderr).strip()}")
    return result.stdout


def ended(pid):
    """Report whether no process has this ID; one another user's process holds doesn't count as ended."""
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return True
    except (PermissionError, OverflowError):
        pass
    return False


def named(pattern, device_set=()):
    """Return each Simulator whose whole name matches the pattern, in the default set or another, with its match."""
    try:
        listing = json.loads(capture("xcrun", "simctl", *device_set, "list", "--json", "devices"))
    except SimulatorFailure as error:
        if device_set and MISSING_SET in str(error):
            return []
        raise
    return [(match, device) for devices in listing.get("devices", {}).values() for device in devices
            if (match := pattern.fullmatch(device.get("name", "")))]


def note(text, stream):
    """Report on a cleanup, which goes on when the output has nowhere to go, as once a terminal has closed."""
    with suppress(OSError):
        print(text, file=stream, flush=True)


def delete(udid, device_set=(), data=None):
    """Shut down and delete a Simulator, saying what simctl couldn't do; never raise, since it runs after every
    test run, and return whether it is gone.

    simctl only starts to delete its data, which CoreSimulator gives up on, without a word, at the first folder whose
    files it can't delete. Version 2 of the template had one, so give the data folder of a Simulator that may be a
    clone of that."""
    if data:
        # One that was never muted may not have the folder.
        with suppress(SimulatorFailure, OSError):
            allow_deletion(Path(data))
    for action in ("shutdown", "delete"):
        command = ["xcrun", "simctl", *device_set, action, udid]
        try:
            result = call(command)
        except subprocess.TimeoutExpired:
            problem = f"{shlex.join(command)} did not finish within {TOOL_SECONDS:g} seconds"
        else:
            # Shutting down a Simulator that never booted fails, and the delete still works.
            if action == "shutdown" or result.returncode == 0:
                continue
            problem = f"{shlex.join(command)} failed with status {result.returncode}: " \
                      f"{(result.stdout + result.stderr).strip()}"
        note(f"{problem}\nSimulator {udid} was not deleted. Delete it with: "
             f"{shlex.join(['xcrun', 'simctl', *device_set, 'delete', udid])}", sys.stderr)
        return False
    return True


def delete_left_behind():
    """Delete the Simulators, and their clones, of earlier checks whose processes have ended.

    One whose process ID is in use may be another checkout's running check, so it stays; Simulators no check named are
    never touched."""
    for device_set in ((), TESTING):
        for match, device in named(SIMULATOR, device_set):
            if ended(int(match["pid"])) and delete(device["udid"], device_set, device.get("dataPath")):
                print(f"Deleted Simulator {match[0]} ({device['udid']}), which an earlier check left behind.",
                      flush=True)


def own_name():
    return f"ios-app-check-{app.ROOT.name}-{os.getpid()}"


def delete_clones():
    """Delete the clones of the check's Simulator that xcodebuild left, as when the check stopped its tests."""
    try:
        clones = named(re.compile(r"Clone \d+ of " + re.escape(own_name())), TESTING)
    except (SimulatorFailure, ValueError, KeyError) as error:
        note(f"The check's Simulator clones could not be listed: {error}", sys.stderr)
        return
    for match, device in clones:
        if delete(device["udid"], TESTING):
            note(f"Deleted {match[0]} ({device['udid']}), which xcodebuild left behind.", sys.stdout)


def delete_own(udid):
    """Delete the check's Simulator and its clones, even when the check is stopped meanwhile."""
    with stops.held():
        try:
            delete_clones()
        finally:
            delete(udid)


def delete_unfinished(udid):
    """Delete a Simulator that its maker couldn't finish, even when that is stopped meanwhile."""
    with stops.held():
        delete(udid)


@contextmanager
def template_lock(exclusive):
    """Hold the Mac's template lock until the block ends: exclusive to make or delete a template, else shared to clone
    one."""
    path, mode = slots.directory() / "simulator-template.lock", fcntl.LOCK_EX if exclusive else fcntl.LOCK_SH
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a") as lock:
        try:
            fcntl.flock(lock, mode | fcntl.LOCK_NB)
        except BlockingIOError:
            print("Waiting for another command to finish with the Simulator template, as while it makes one.",
                  flush=True)
            fcntl.flock(lock, mode)
        yield


def starved_daemons(udid):
    """Count a booted Simulator's daemons in the background band that could run but wait for a core. Raise
    SimulatorFailure when it no longer runs, as after Device Hub quits, since it would then seem to have settled."""
    # A process's arguments can hold a line separator, which leaves part of a row.
    rows = [row for line in capture("ps", "-Ao", "pid=,ppid=,pri=,state=,args=").splitlines()
            if len(row := line.split(None, 4)) == 5]
    launchd = {row[0] for row in rows if row[4].startswith("launchd_sim ") and f"/{udid}/" in row[4]}
    if not launchd:
        raise SimulatorFailure(f"Simulator {udid} shut down while it was setting itself up.")
    return sum(row[1] in launchd and int(row[2]) <= BACKGROUND_PRIORITY and row[3].startswith("R") for row in rows)


def settle(udid):
    """Wait until a booted Simulator's daemons have set it up, or for SETTLE_LIMIT_SECONDS. simctl calls it booted long
    before that, and nothing tells when a service such as VoiceOver's answers."""
    print("Waiting for the Simulator to finish setting itself up.", flush=True)
    started, settled, notes = time.monotonic(), 0, 1
    while (waited := time.monotonic() - started) < SETTLE_LIMIT_SECONDS:
        settled = settled + 1 if starved_daemons(udid) <= SETTLED_DAEMONS else 0
        if settled == SETTLED_LOOKS:
            return
        if waited >= notes * PROGRESS_MINUTES * 60:
            print(f"The Simulator is still setting itself up after {waited / 60:.0f} minutes.", flush=True)
            notes += 1
        time.sleep(LOOK_SECONDS)
    print(f"It hasn't finished within {SETTLE_LIMIT_SECONDS / 60:g} minutes, so this goes on.", flush=True)


def newest_runtime():
    """Return the newest available iOS runtime, whose supportedDeviceTypes simctl lists newest first."""
    listing = json.loads(capture("xcrun", "simctl", "list", "--json", "runtimes"))
    runtimes = [runtime for runtime in listing.get("runtimes", [])
                if runtime.get("platform") == "iOS" and runtime.get("isAvailable")]
    if not runtimes:
        raise SimulatorFailure("No iOS Simulator runtime is installed. Install one with: xcodebuild -downloadPlatform "
                               "iOS")
    return max(runtimes, key=lambda runtime: tuple(int(part) for part in runtime["version"].split(".")))


def newest_kind(family):
    """Return this product family's newest device type on the newest available iOS runtime, and that runtime."""
    runtime = newest_runtime()
    kinds = [kind for kind in runtime.get("supportedDeviceTypes", []) if kind.get("productFamily") == family]
    if not kinds:
        raise SimulatorFailure(f"{runtime['name']} supports no {family} Simulator.")
    return kinds[0], runtime


def named_kind(name):
    """Return the device type with this name or identifier on the newest available iOS runtime, and that runtime."""
    runtime = newest_runtime()
    kinds = runtime.get("supportedDeviceTypes", [])
    for kind in kinds:
        if name in (kind["name"], kind["identifier"]):
            return kind, runtime
    raise SimulatorFailure(f"{runtime['name']} has no Simulator of the type {name!r}. Choose one of: "
                           + ", ".join(kind["name"] for kind in kinds))


def allow_deletion(data):
    """Let the files in the folder that mute() makes read-only be deleted, which leaves the Simulator with this data
    folder muted, even if it can't be deleted then."""
    capture(CHMOD, "+a", "everyone allow delete_child", str((data / AUDIO_SETTINGS).parent))


def mute(data):
    """Have the shut-down Simulator with this data folder, and each clone of it, play nothing on the Mac but the audio of
    an app that hasn't activated its audio session, which takes no volume from the Simulator.

    Each boot, and each change of the Mac's audio devices, replaces the file that sets the Simulator's volume with a new
    one, so this makes that file's folder read-only, which refuses new files. An access rule still lets its files be
    deleted, or CoreSimulator would leave the data of each such Simulator on the Mac, whoever deletes it. System sounds,
    such as VoiceOver's clicks, play at any volume, so a launch daemon removes their server as the Simulator boots, and
    each then ends at once, unheard."""
    settings = data / AUDIO_SETTINGS
    settings.write_bytes(plistlib.dumps({**plistlib.loads(settings.read_bytes()), "sim_volume": 0}))
    allow_deletion(data)
    settings.parent.chmod(0o555)
    label = "ios-app-check.no-system-sounds"
    # On a busy Mac, launchd took 10 seconds to run it as anything but interactive.
    (data / "Library/LaunchDaemons" / f"{label}.plist").write_bytes(plistlib.dumps({
        "Label": label, "RunAtLoad": True, "ProcessType": "Interactive",
        "ProgramArguments": ["/bin/launchctl", "bootout", "user/foreground/com.apple.audio.systemsoundserver-simd"]}))


def renew_tasks(udid):
    """Have a shut-down clone count its background tasks from now, by moving their last runs forward by the template's
    age.

    Over half of those that repeat do so daily, so they are all due in a clone of a template over a day old. VoiceOver
    first moved about 20 seconds later in such clones on a busy Mac (jubishop/project-starter#296). Nothing else
    depends on this, so when an update has changed the record, say so and go on."""
    try:
        ((_, clone),) = [pair for pair in named(re.compile(".*")) if pair[1]["udid"] == udid]
        record = Path(clone["dataPath"]) / TASK_RECORD
        stored = plistlib.loads(record.read_bytes())
        # The template last wrote it as it was made, and a clone keeps that time.
        age = timedelta(seconds=time.time() - record.stat().st_mtime)
        stored[TASK_DATES] = {task: ran + age for task, ran in stored[TASK_DATES].items()}
        record.write_bytes(plistlib.dumps(stored, fmt=plistlib.FMT_BINARY))
    except Exception as error:
        # A damaged record can fail to parse in ways that plistlib doesn't document. A stop isn't an Exception.
        print("The Simulator may take longer to set itself up, since its background tasks could not be renewed: "
              f"{error!r}", flush=True)


def make_template(kind, runtime, tools, name, boot):
    """Make the template of this name, once those that no longer fit are gone, and return its UDID. The caller holds the
    template lock exclusively, having found no template of this name that can be cloned."""
    for match, device in named(TEMPLATE):
        if (match[0] == name or not match["kind"].endswith(tools) or int(match["version"]) < TEMPLATE_VERSION) \
                and delete(device["udid"], data=device.get("dataPath")):
            print(f"Deleted {match[0]} ({device['udid']}), which checks can no longer clone.", flush=True)
    print(f"Making {name}, to clone. It boots once and settles for {TEMPLATE_SETTLE_SECONDS:g} seconds.", flush=True)
    with stops.held(), ExitStack() as unfinished, stops.released():
        with stops.held():
            udid = capture("xcrun", "simctl", "create", f"ios-app-check-template-{os.getpid()}", kind["identifier"],
                           runtime["identifier"]).strip()
            unfinished.callback(delete_unfinished, udid)
        ((_, made),) = named(re.compile(rf"ios-app-check-template-{os.getpid()}"))
        boot(f"{kind['name']} template boot", udid)
        capture("xcrun", "simctl", "spawn", udid, "defaults", "write", "com.apple.keyboard.preferences",
                "DidShowContinuousPathIntroduction", "-bool", "true")
        time.sleep(TEMPLATE_SETTLE_SECONDS)
        with stops.held():
            capture("xcrun", "simctl", "shutdown", udid)
            mute(Path(made["dataPath"]))
            # Its name is what makes it a template, so it comes last.
            capture("xcrun", "simctl", "rename", udid, name)
            unfinished.pop_all()
    return udid


def clone_template(kind, runtime, name, held, delete_clone, boot, making=nullcontext()):
    """Clone the template of this device type and runtime under this name, have the stack held call delete_clone with
    the clone's UDID, and return that. boot boots a Simulator, given a label and its UDID.

    When no template can be cloned, make one inside the context making, which can wait for a build slot. That comes
    before the template lock, since a check waits for the lock with a build slot in hand."""
    tools = f", {runtime['name']} ({runtime['buildversion']}), " + " ".join(capture("xcodebuild", "-version").split())
    template, broken = f"ios-app-template {kind['name']}{tools}, v{TEMPLATE_VERSION}", None
    for exclusive in (False, True):
        with making if exclusive else nullcontext(), template_lock(exclusive):
            # simctl can't clone a booted Simulator, and one that someone booted may no longer be as it was made.
            source = next((device["udid"] for match, device in named(TEMPLATE)
                           if match[0] == template and device.get("state") == "Shutdown"), None)
            if exclusive and source in (None, broken):
                source = make_template(kind, runtime, tools, template, boot)
            if not source:
                continue
            try:
                with stops.held():
                    udid = capture("xcrun", "simctl", "clone", source, name).strip()
                    held.callback(delete_clone, udid)
            except SimulatorFailure as error:
                if exclusive:
                    raise
                # So that a damaged template can't fail every check.
                print(f"{error}\nMaking the template again, unless another command has.", flush=True)
                broken = source
                continue
        renew_tasks(udid)
        print(f"Cloned {kind['name']} Simulator {name} ({udid}) on {runtime['name']} from its template.", flush=True)
        return udid


def create(family, held, boot):
    """Clone the check's Simulator from the template of this product family's newest model on the newest available iOS
    runtime, have the stack held delete it, and return its UDID. boot boots a Simulator, given a label and its UDID."""
    delete_left_behind()
    kind, runtime = newest_kind(family)
    return clone_template(kind, runtime, own_name(), held, delete_own, boot)


def plan_targets(found, name=None):
    """Return the targets that the test plan with this name, or else the testPlan setting's, runs, each as the plan
    lists it, or None when the plan can't be read."""
    project = app.ROOT / found["project"]
    scheme = project / "xcshareddata/xcschemes" / f"{found['scheme']}.xcscheme"
    try:
        # A container: path starts at the folder that holds the project.
        plans = [project.parent / element.get("reference", "").removeprefix("container:")
                 for element in ElementTree.parse(scheme).iter("TestPlanReference")]
        (plan,) = [path for path in plans if path.name == f"{name or found['testPlan']}.xctestplan"]
        targets = [target for target in json.loads(plan.read_text())["testTargets"] if target.get("enabled", True)]
        return targets if all(isinstance(target["target"]["name"], str) for target in targets) else None
    except (OSError, ValueError, KeyError, TypeError, AttributeError, ElementTree.ParseError):
        return None


def needs_boot(found, name, limit):
    """Return whether xcodebuild, on at most this many Simulators, runs any test of the test plan with this name on the
    check's Simulator itself.

    It runs a target that the test plan runs in parallel on clones of that Simulator, which it makes while that is shut
    down, unless the limit is 1. It runs any other target on the Simulator itself, as every target of a plan that can't
    be read here may be."""
    targets = plan_targets(found, name)
    return limit < 2 or targets is None or not all(target.get("parallelizable") is True for target in targets)
