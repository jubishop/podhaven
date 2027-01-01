"""The lanes on the second Mac that the Git config key in the testHostConfig setting names, for bin/check-ios and
bin/test-ios.

The value is an SSH destination, set outside the repository, which may be public. The command probes the host, pushes
the exact commit to the adopter's mirror there, and runs _ios_lane_host.py there under home-infra's lane lock helper.
That holds one of the host's lanes, which every app shares, and the host's scheduled-jobs lock, shared, both without
waiting, so checks in every lane, or a host job holding or waiting for that lock, mean a busy host. The helper knows the
adopter by its testLane setting, and lets it hold several lanes, since each has a folder of its own. The check's output
streams back as it happens, and its evidence comes back as a tar archive once it ends. While the check lasts, a
heartbeat on the SSH session's input tells the host the connection is alive. When the connection fails, another can
fetch the evidence of a check that had ended, since its lane keeps that.

LaneRun is a command's run there, in the first lane that frees while the command waits for what it needs here. The lanes
have no line, so whichever run tries first gets one, but while a run that the user put first waits for one, the others
on this Mac don't try (_ios_slots.py).
"""

import contextlib
import json
import math
import os
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
import threading
import time
from pathlib import Path

import _ios_lane_host as host_side
import _ios_slots as slots
import _ios_stops as stops
import _ios_tests as tests

# ServerAlive ends the client when the host stops answering, and the host ends the check when the heartbeat stops.
SSH_OPTIONS = ("-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
               "-o", "ServerAliveCountMax=4")
PROBE_TIMEOUT_SECONDS = 120
PUSH_TIMEOUT_SECONDS = 900
# git push's exit status when it reached the mirror, which refused the commit, and how often to send it, this far apart.
PUSH_REFUSED = 1
PUSH_TRIES = 3
PUSH_RETRY_SECONDS = 1
HEARTBEAT_SECONDS = 15
# How long ssh gets to exit after SIGTERM when this check stops.
STOP_SECONDS = 5
# Tells the helper that each lane has a folder of its own, so it lets the adopter's checks run at once.
FOLDER_PER_LANE = "--folder-per-lane"
# The helper's exit status, after a "busy: " line naming the holders, when no lane is free, and ssh's for a failed
# connection.
BUSY = 75
UNREACHABLE = 255
# The helper's exit status for arguments it doesn't take, as one from before FOLDER_PER_LANE.
USAGE = 64
# The statuses of a run there that ended with its connection, before its check did.
LOST = (host_side.UNFINISHED, host_side.STOPPED)
# Each try for a lane opens SSH connections, so a waiting command tries less often than it looks for a slot here.
REMOTE_POLL_SECONDS = float(os.environ.get("IOS_APP_CHECK_REMOTE_POLL_SECONDS", 30))
# How often the run put first that is next for a lane tries, since a free one stands idle until it does.
FIRST_POLL_SECONDS = REMOTE_POLL_SECONDS / 6
LANE_POLL_SECONDS = 1
# How often, REMOTE_POLL_SECONDS apart, a command asks the second Mac for its result after the connection failed.
FETCH_TRIES = 10
# The host's run tags each line it writes to stderr: 1 and 2 for the check's stdout and stderr, h for its own, and s for
# its own that says the check starts.
TAGS = {"1 ": sys.stdout, "2 ": sys.stderr, "h ": sys.stderr, "s ": sys.stderr}


def configured_host(root, environment, key):
    try:
        result = subprocess.run(["git", "config", "--get", key], cwd=root, env=environment, capture_output=True,
                                text=True)
    except OSError:
        return None
    return result.stdout.strip() or None


def last_line(text):
    lines = text.strip().splitlines()
    return lines[-1] if lines else "no output"


def extract(stream, evidence):
    """Extract the tar archive in the stream into the folder evidence, and read the stream to its end."""
    try:
        with tarfile.open(fileobj=stream, mode="r|") as archive:
            archive.extractall(evidence, filter="data")
    except Exception:
        # A run that made no evidence sends none; a damaged archive leaves what it held. A stop isn't an Exception, so
        # it doesn't wait for the rest.
        pass
    stream.read()


def end(process):
    process.terminate()
    try:
        process.wait(STOP_SECONDS)
    except subprocess.TimeoutExpired:
        process.kill()


class SecondMac:
    def __init__(self, host, app, root, environment, command):
        self.host = host
        self.command = command
        self.app = app
        self.root = root
        self.environment = environment
        self.code = Path(host_side.__file__).read_text()
        self.ref = f"{host_side.REFS}{int(time.time())}-{os.getpid()}"
        self.holder = None
        # Matches a lane's checkout on the host, whose paths in the check's output become this checkout's.
        self.checkout = None
        # The folder there with the evidence of the last run, once its check has named it.
        self.remote = None

    def ssh(self, command):
        return ["ssh", *SSH_OPTIONS, self.host, command]

    def host_command(self, *args):
        return shlex.join(["/usr/bin/python3", "-c", self.code, *args])

    def refusal(self, xcode):
        """Return why this check can't use the host, or None when the host can run it with this Xcode."""
        try:
            result = subprocess.run(self.ssh(self.host_command("probe", self.app)), cwd=self.root,
                                    env=self.environment, stdin=subprocess.DEVNULL, capture_output=True, text=True,
                                    timeout=PROBE_TIMEOUT_SECONDS)
        except subprocess.TimeoutExpired:
            return f"it did not answer within {PROBE_TIMEOUT_SECONDS} seconds"
        if result.returncode == UNREACHABLE:
            return f"it is unreachable: {last_line(result.stderr)}"
        try:
            facts = json.loads(result.stdout.strip().splitlines()[-1])
        except (ValueError, IndexError):
            return f"its probe failed with exit status {result.returncode}: {last_line(result.stderr)}"
        if facts.get("console") != facts.get("user"):
            return ("no one is logged in at its desktop"
                    + (", and FileVault is on, so it may still be locked" if facts.get("filevault") else ""))
        if facts.get("desktop"):
            return f"its desktop session refused a command: {last_line(facts['desktop'])}"
        if not facts.get("lane_lock"):
            return "it lacks home-infra's lane lock helper, which home-infra's bin/deploy-mac-mini installs"
        if facts.get("xcode") != xcode:
            return f"its Xcode is {facts.get('xcode')!r}, not this Mac's {xcode!r}"
        if "free" in facts:
            short = host_side.shortage(facts["free"], facts.get("built", 0))
            if short:
                return short
        self.checkout = re.compile(re.escape(facts["folder"]) + r"/lane-\d+")
        return None

    def push(self, commit):
        """Send the commit to the adopter's mirror, returning why that failed, or None.

        While the mirror takes one push of a new commit, it refuses another of the same commit, since git stores both in
        files of the same names. The next try finds the commit there."""
        environment = {**self.environment, "GIT_SSH_COMMAND": shlex.join(["ssh", *SSH_OPTIONS])}
        for number in range(PUSH_TRIES):
            if number:
                time.sleep(PUSH_RETRY_SECONDS)
            try:
                result = subprocess.run(["git", "push", "--quiet", "--no-verify",
                                         "--receive-pack=" + self.host_command("receive", self.app),
                                         f"{self.host}:{host_side.mirror(self.app)}", f"+{commit}:{self.ref}"],
                                        cwd=self.root, env=environment, stdin=subprocess.DEVNULL, capture_output=True,
                                        text=True, timeout=PUSH_TIMEOUT_SECONDS)
            except subprocess.TimeoutExpired:
                return f"sending the commit to it took over {PUSH_TIMEOUT_SECONDS} seconds"
            if result.returncode != PUSH_REFUSED:
                break
        if not result.returncode:
            return None
        # git's first line names the cause, such as the connection's or the mirror's; its last is generic advice.
        lines = result.stderr.strip().splitlines()
        return f"sending the commit to it failed: {lines[0].strip() if lines else 'no output'}"

    def attempt(self, revision, xcode, holder, arguments, evidence, started=lambda: None):
        """Run the command in a lane on the host, unless none is free, which leaves self.holder naming who holds them.

        Call started once the check starts there, which a lane that can't run it never says, so the check then keeps its
        place in line here. Return None when it got no lane, else the SSH session's exit status, with the check's
        evidence, if it sent any, in the folder evidence, whose path replaces the host's in the check's output."""
        helper = '"$HOME"/' + shlex.quote(host_side.LANE_LOCK)
        command = (f"/usr/bin/python3 {helper} {FOLDER_PER_LANE} {shlex.quote(self.app)} {shlex.quote(holder)} "
                   f"{self.host_command('run', self.app, revision, xcode, self.command, *arguments)}")
        process = subprocess.Popen(self.ssh(command), cwd=self.root, env=self.environment, stdin=subprocess.PIPE,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        ended = threading.Event()

        def heartbeat():
            while True:
                try:
                    process.stdin.write(b"\n")
                    process.stdin.flush()
                except OSError:
                    return
                if ended.wait(HEARTBEAT_SECONDS):
                    return

        threads = [threading.Thread(target=heartbeat, daemon=True),
                   threading.Thread(target=extract, args=(process.stdout, evidence), daemon=True)]
        for thread in threads:
            stops.start(thread)
        self.remote = self.holder = None
        try:
            for raw in process.stderr:
                line = raw.decode(errors="replace").rstrip("\n")
                if line.startswith("busy: "):
                    self.holder = line.removeprefix("busy: ") or "another run"
                    continue
                tag, text = line[:2], line[2:]
                if tag not in TAGS:
                    tag, text = "2 ", line
                elif tag == "s ":
                    started()
                if tag == "1 " and (named := host_side.EVIDENCE_LINE.match(os.fsencode(text))):
                    self.remote = os.fsdecode(named[1])
                if self.remote:
                    text = text.replace(self.remote, str(evidence))
                if tag in ("1 ", "2 ") and self.checkout:
                    text = self.checkout.sub(lambda _: str(self.root), text)
                print(text, file=TAGS[tag], flush=True)
            status = process.wait()
        except BaseException:
            # Ending the session closes its input, which tells the host to stop the check; the helper then frees the
            # lane.
            end(process)
            raise
        finally:
            ended.set()
            for thread in threads:
                thread.join()
            with contextlib.suppress(OSError):
                process.stdin.close()
        return None if status == BUSY else status

    def fetch(self, evidence):
        """After the connection failed during the last run, whose check had named its evidence folder, fetch that into
        the empty folder evidence over a new one. Return the check's exit status, the host's UNFINISHED unless it ended
        by itself, or UNREACHABLE when this connection fails too."""
        process = subprocess.Popen(self.ssh(self.host_command("fetch", self.remote)), cwd=self.root,
                                   env=self.environment, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                   stderr=subprocess.DEVNULL)
        try:
            extract(process.stdout, evidence)
            return process.wait()
        except BaseException:
            end(process)
            raise
        finally:
            process.stdout.close()


def second_mac(host, app, root, environment, command, xcode):
    """Return the second Mac when it can run the command with this Xcode, or None, saying why it can't."""
    lane = SecondMac(host, app, root, environment, command)
    refusal = lane.refusal(xcode)
    if not refusal:
        return lane
    print(f"Running on this Mac: the second Mac, {host}, can't run it: {refusal}.", flush=True)
    return None


class LaneRun:
    """A command's run on the second Mac, in the first lane it finds free while the command waits for what it needs
    here.

    lane is None once the command can run only here. output is the folder with the evidence of a run there that ended
    with a result, passed or failed, by default a new one in runs. Given the run's report, its exit status, and that
    folder, judge raises the command's failure unless the run passed. kind is what the messages call the run. release
    gives back what the command holds here that a run there doesn't need, once one starts."""

    def __init__(self, lane, revision, xcode, holder, arguments, runs, judge, kind="check", release=lambda: None):
        self.lane, self.revision, self.xcode, self.holder, self.arguments = lane, revision, xcode, holder, arguments
        self.runs, self.judge, self.kind, self.release = runs, judge, kind, release
        self.tried = self.output = None
        # The command's place among the waiting runs, which wait_for_lane_or_slot() sets, and the record of the run put
        # first that lanes are kept for, while one is.
        self.place = self.ahead = None
        # Whether a run there was lost with its connection, so that the command started over.
        self.restarted = False

    def due(self):
        """Return whether to try for a lane now: not under REMOTE_POLL_SECONDS after the last try began, or
        FIRST_POLL_SECONDS for a run that the user put first, nor while lanes are kept for a run that goes first."""
        if self.tried is not None or self.ahead:
            self.place.ask()
        since = math.inf if self.tried is None else time.monotonic() - self.tried
        # One put first joins their queue at once, before its next try.
        if self.place.first is None and since < REMOTE_POLL_SECONDS:
            return False
        self.ahead = self.place.ahead_for_lane(self.lane.host)
        return not self.ahead and since >= FIRST_POLL_SECONDS

    def busy(self):
        """Say why the last look found no lane for the run."""
        return f"kept for {self.ahead}, which the user put first" if self.ahead else f"busy with {self.lane.holder}"

    def attempt(self, started, output=None):
        """Try for a lane, when one is due, and run in one it gets, calling started once it has it. Return whether the
        run there passed, and raise judge's failure when it failed.

        The evidence goes in the folder output, when given, or else in one of its own. When the connection is lost
        before the run there ends, try once more at once. When the second Mac can't take the run, or it ends there
        without a result, say so and leave it to this Mac."""
        if not self.lane or not self.due():
            return False
        self.tried = time.monotonic()
        failure = self.lane.push(self.revision)
        if failure:
            self.give_up(f"the second Mac, {self.lane.host}, can't run it: {failure}")
            return False
        evidence = output or tests.new_run(self.runs)

        def begin():
            started()
            self.place.leave_lanes()
            self.release()

        status = self.lane.attempt(self.revision, self.xcode, self.holder, self.arguments, evidence, begin)
        if status is None:
            if not output:
                evidence.rmdir()
            return False
        if status == UNREACHABLE:
            # A run that never named its evidence folder has no result there to wait for.
            status = self.fetch(evidence) if self.lane.remote else host_side.UNFINISHED
        try:
            report = json.loads((evidence / "run.json").read_text())
        except (OSError, ValueError):
            report = None
        if status not in (0, 1) or not isinstance(report, dict):
            shutil.rmtree(evidence, ignore_errors=True)
            if output:
                output.mkdir(exist_ok=True)
            if status in LOST and not self.restarted:
                print(f"The {self.kind} on the second Mac, {self.lane.host}, hadn't finished, so it starts over, there "
                      "or here.", flush=True)
                self.restarted, self.tried = True, None
                return self.attempt(started, output)
            self.give_up(self.no_result(status))
            return False
        self.output = evidence
        tests.prune_runs(evidence)
        self.judge(report, status, evidence)
        return True

    def elsewhere(self, output=None):
        """Return what a wait for a build slot here calls, as _ios_build_slot.held() says, to run in a lane instead."""
        shown = None

        def attempt(leave):
            nonlocal shown
            passed = self.attempt(leave, output)
            if not passed and self.lane and self.busy() != shown:
                shown = self.busy()
                print(f"Waiting for a build slot here or a lane on the second Mac, {shown}, whichever frees first.",
                      flush=True)
            return passed
        return attempt

    def fetch(self, evidence):
        """After the connection failed during the run there, ask for its result until the second Mac answers, and return
        the last answer, as the lane's fetch() does."""
        print(f"The connection to the second Mac, {self.lane.host}, failed during its run, so this Mac asks it for the "
              f"{self.kind}'s result.", flush=True)
        for number in range(FETCH_TRIES):
            if number:
                time.sleep(REMOTE_POLL_SECONDS)
            # Without what an earlier connection brought.
            shutil.rmtree(evidence, ignore_errors=True)
            evidence.mkdir(exist_ok=True)
            status = self.lane.fetch(evidence)
            if status != UNREACHABLE:
                break
        return status

    def no_result(self, status):
        host = self.lane.host
        if status == UNREACHABLE:
            return (f"the connection to the second Mac, {host}, failed during its run, and each try to fetch the "
                    f"{self.kind}'s result failed too")
        if status == host_side.UNFINISHED:
            return f"the connection to the second Mac, {host}, failed during its run again"
        if status == USAGE:
            return (f"home-infra's lane lock helper on the second Mac, {host}, doesn't take {FOLDER_PER_LANE}; "
                    "install the current one with home-infra's bin/deploy-mac-mini")
        if status == host_side.STOPPED:
            return f"the second Mac, {host}, stopped its {self.kind} when this Mac's heartbeat ended"
        return f"the second Mac, {host}, ended its run with exit status {status} and no result"

    def give_up(self, reason):
        print(f"Running on this Mac: {reason}.", flush=True)
        self.lane = None
        self.place.leave_lanes()


def wait_for_lane_or_slot(there, place, free=lambda: True):
    """Run in a lane on the second Mac, or have place take a validation slot here, whichever is free first. Return
    without either once the run can go only here. Look for a slot only while free says that this checkout is, too."""
    shown, there.place = None, place
    # A run there leaves the queue here once it holds a lane, so it holds up no run here.
    while not there.attempt(place.leave) and there.lane:
        busy = there.busy()
        if not free():
            if shown != busy:
                print(f"Waiting for a lane on the second Mac, {busy}, or for the other run in this checkout to finish.",
                      flush=True)
                shown = busy
        elif place.poll():
            print(f"Running on this Mac: the second Mac is {busy}, and a validation slot here is free.", flush=True)
            return
        elif (busy, *place.holders) != shown and "" not in place.holders:
            print(f"Waiting for a lane on the second Mac, {busy}, or a validation slot here, held by: "
                  + "; ".join(slots.held_by(held) for held in place.holders), flush=True)
            shown = (busy, *place.holders)
        time.sleep(LANE_POLL_SECONDS)
