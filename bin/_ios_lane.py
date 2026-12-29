"""bin/check-ios's lanes on the second Mac that the Git config key in the testHostConfig setting names.

The value is an SSH destination, set outside the repository, which may be public. bin/check-ios probes the host,
pushes the exact commit to the adopter's mirror there, and runs _ios_lane_host.py there under home-infra's lane lock
helper. That holds one of the host's lanes, which every app shares, and the host's scheduled-jobs lock, shared, both
without waiting, so checks in every lane, or a host job holding or waiting for that lock, mean a busy host. The helper
knows the adopter by its testLane setting, and lets it hold several lanes, since each has a folder of its own. The
check's output streams back as it happens, and its evidence comes back as a tar archive once it ends. While the check
lasts, a heartbeat on the SSH session's input tells the host the connection is alive. When the connection fails, another
can fetch the evidence of a check that had ended, since its lane keeps that.
"""

import contextlib
import json
import os
import re
import shlex
import subprocess
import sys
import tarfile
import threading
import time
from pathlib import Path

import _ios_lane_host as host_side
import _ios_stops as stops

# ServerAlive ends the client when the host stops answering, and the host ends the check when the heartbeat stops.
SSH_OPTIONS = ("-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=10", "-o", "ServerAliveInterval=15",
               "-o", "ServerAliveCountMax=4")
PROBE_TIMEOUT_SECONDS = 120
PUSH_TIMEOUT_SECONDS = 900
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
EVIDENCE_PREFIX = "Check evidence: "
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
    def __init__(self, host, app, root, environment):
        self.host = host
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

    def refusal(self, xcode, macos=None):
        """Return why this check can't use the host, or None when the host can run it with this Xcode, and this macOS
        when given."""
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
        if macos and facts.get("macos") != macos:
            return f"its macOS is {facts.get('macos')!r}, not this Mac's {macos!r}"
        if "free" in facts:
            short = host_side.shortage(facts["free"], facts.get("built", 0))
            if short:
                return short
        self.checkout = re.compile(re.escape(facts["folder"]) + r"/lane-\d+")
        return None

    def push(self, commit):
        """Send the commit to the adopter's mirror, returning why that failed, or None."""
        environment = {**self.environment, "GIT_SSH_COMMAND": shlex.join(["ssh", *SSH_OPTIONS])}
        try:
            result = subprocess.run(["git", "push", "--quiet", "--no-verify",
                                     "--receive-pack=" + self.host_command("receive", self.app),
                                     f"{self.host}:{host_side.mirror(self.app)}", f"+{commit}:{self.ref}"],
                                    cwd=self.root, env=environment, stdin=subprocess.DEVNULL, capture_output=True,
                                    text=True, timeout=PUSH_TIMEOUT_SECONDS)
        except subprocess.TimeoutExpired:
            return f"sending the commit to it took over {PUSH_TIMEOUT_SECONDS} seconds"
        if not result.returncode:
            return None
        # git's first line names the cause, such as the connection's or the mirror's; its last is generic advice.
        lines = result.stderr.strip().splitlines()
        return f"sending the commit to it failed: {lines[0].strip() if lines else 'no output'}"

    def attempt(self, revision, xcode, holder, arguments, evidence, started=lambda: None):
        """Run bin/check-ios in a lane on the host, unless none is free, which leaves self.holder naming who holds them.

        Call started once the check starts there, which a lane that can't run it never says, so the check then keeps its
        place in line here. Return None when it got no lane, else the SSH session's exit status, with the check's
        evidence, if it sent any, in the folder evidence, whose path replaces the host's in the check's output."""
        helper = '"$HOME"/' + shlex.quote(host_side.LANE_LOCK)
        command = (f"/usr/bin/python3 {helper} {FOLDER_PER_LANE} {shlex.quote(self.app)} {shlex.quote(holder)} "
                   f"{self.host_command('run', self.app, revision, xcode, *arguments)}")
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
                if tag == "1 " and text.startswith(EVIDENCE_PREFIX):
                    self.remote = text.removeprefix(EVIDENCE_PREFIX)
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
