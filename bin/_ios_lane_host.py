"""The second Mac's side of the lanes, which bin/check-ios and bin/test-ios send over SSH to /usr/bin/python3 -c.

It runs under the host's Python 3.9, so it uses nothing newer. APP is the adopter's testLane setting, which names its
folder on the host: one mirror, which those commands push each commit to, and a checkout for each lane its checks have
used there, so its checks in different lanes run at once. A run of bin/test-ios is a check here too.

probe APP prints, as one JSON line, who holds the host's desktop, whether FileVault is on, whether the desktop session
takes commands, whether the host has home-infra's lane lock helper, the host's Xcode and macOS, the app's folder, and
the disk's free space, with the build output its lanes hold when that decides, so the command can refuse the host. It
also creates the mirror.

receive APP PATH takes a push to the mirror, as git receive-pack does for the PATH that git push adds.

run APP REVISION XCODE COMMAND [ARGUMENTS...] runs once that helper holds a lane on the host, whose number and Simulator
limit it gives in LANE_NUMBER and SIMULATOR_LIMIT, and the host's scheduled-jobs lock, shared. It refuses an Xcode other
than XCODE and a disk too full for that lane, checks out REVISION in the lane's checkout with only that commit's files
besides the build output in .build/, and runs that checkout's COMMAND, bin/check-ios or bin/test-ios, with --here and
ARGUMENTS in the desktop session under nice. It prefixes each line of the check's output with 1 or 2 for the stream it
came from, each of its own messages with h, and the one that says the check starts with s, and writes them to stderr,
then writes the check's evidence folder, which the check names in a line that EVIDENCE_LINE matches, to stdout as a tar
archive. The command on the primary Mac writes a line to stdin every few seconds; when stdin ends or goes quiet for
HEARTBEAT_TIMEOUT_SECONDS, the connection is gone, so it stops the check, and the helper then frees the lane.

fetch FOLDER writes the evidence folder of a check that ended by itself, which its lane keeps as the primary Mac does,
to stdout the same way, for a connection that failed before run could, and exits as that check did.
"""

import contextlib
import fcntl
import json
import os
import pwd
import re
import shutil
import subprocess
import sys
import tarfile
import threading
import time
from pathlib import Path

# Relative to the host's home folder: home-infra's helper, which its bin/deploy-mac-mini installs, holds a lane and the
# scheduled-jobs lock that the host's own jobs take, so none starts under a check.
LANE_LOCK = "Library/Application Support/home-infra/mac-mini/mac_mini_lane_lock.py"
LANES = "Library/Caches/ios-app-lanes"
# Where the helper gives a check its lane's number, from 1, and the most Simulators it may run at once.
LANE_NUMBER = "MAC_MINI_LANE"
SIMULATOR_LIMIT = "MAC_MINI_LANE_SIMULATORS"
# Each check pushes its commit to a ref of its own, named for the time it began, in seconds since the epoch, and its
# process ID. The mirror keeps a check's ref this long, far past the check's own end, so later pushes stay small.
REFS = "refs/check-ios/"
REF_NAME = re.compile(re.escape(REFS) + r"(\d+)-\d+")
REF_DAYS = 7
# The check's build output, which every checkout keeps between runs, so the lane's next run builds on it.
BUILD_OUTPUT = "/.build/"
# The folders there that a check builds in, besides the evidence of past runs.
BUILDS = (".build/xcode/DerivedData", ".build/xcode/packages")
# What a check may add to them from scratch, up to 19 GB for the largest app on 2026-12-28, and what it leaves free for a
# check in the other lane and the host's own services. home-infra's monitor alerts below their sum.
GB = 1000 ** 3
BUILD_BYTES = 20 * GB
RESERVE_BYTES = 20 * GB
EVIDENCE_LINE = re.compile(rb"^(?:Check|Test) evidence: (.+)$")
HEARTBEAT_TIMEOUT_SECONDS = 120
# How long a stopped check gets before SIGKILL, since it first stops its step, then deletes its Simulators, and how long
# anything else that is ending gets.
CHECK_STOP_SECONDS = 5 * 60
STOP_GRACE_SECONDS = 20
HOMEBREW = ("/opt/homebrew/bin", "/usr/local/bin")
# Its owner is the user at the desktop.
CONSOLE = "/dev/console"
# Exit statuses besides the command's 0 and 1; the helper adds 75 when it has no lane for the check, and ssh 255 for
# a failed connection.
LANE_FAILED = 3
STOPPED = 4
UNFINISHED = 5
WRITE = threading.Lock()


def mirror(app):
    return LANES + "/" + app + "/mirror.git"


def checkout(app, number):
    return LANES + "/" + app + "/lane-" + number


@contextlib.contextmanager
def mirror_lock(app, operation):
    """Hold the lock on the app's mirror, yielding whether it was free, which LOCK_NB asks instead of waiting.

    Checks share the mirror, so each push and checkout holds this shared, and making the mirror or deleting from it
    holds it alone. Otherwise git gc could delete the old objects that a push under way builds on."""
    with open(str(Path.home() / LANES / app / "mirror.lock"), "a") as lock:
        try:
            fcntl.flock(lock, operation)
        except BlockingIOError:
            yield None
        else:
            yield lock


def say(message, tag=b"h "):
    write_line(tag, message.encode() + b"\n")


def write_line(tag, line):
    # Once the connection is gone, output has nowhere to go, but the check still has to be stopped.
    with WRITE:
        try:
            sys.stderr.buffer.write(tag + line)
            sys.stderr.buffer.flush()
        except OSError:
            pass


def git(*args, cwd=None):
    result = subprocess.run(["git", *args], cwd=cwd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            universal_newlines=True)
    if result.returncode:
        raise RuntimeError("git " + " ".join(args) + " failed: " + (result.stderr or result.stdout).strip())
    return result.stdout.strip()


def desktop(user, command):
    """command in the desktop session, where the Simulator and the tests run, under nice.

    Root can join that session; launchctl asuser alone can't. sudo -u resets the environment, so this passes PATH,
    with Homebrew's Python ahead of the system's when PATH lacks it, LANG, and what the helper set."""
    path = os.environ.get("PATH", os.defpath).split(os.pathsep)
    path = [entry for entry in HOMEBREW if entry not in path] + path
    return ["sudo", "-n", "launchctl", "asuser", str(user.pw_uid), "sudo", "-n", "-H", "-u", user.pw_name,
            "env", "PATH=" + os.pathsep.join(path), "LANG=en_US.UTF-8",
            *(name + "=" + os.environ[name] for name in (LANE_NUMBER, SIMULATOR_LIMIT) if name in os.environ),
            "nice", "-n", "10"] + list(command)


def output_of(command):
    try:
        result = subprocess.run(command, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, universal_newlines=True)
    except OSError as error:
        return 127, str(error)
    return result.returncode, result.stdout.strip()


def xcode():
    """The selected Xcode, in the words bin/check-ios records it with."""
    status, text = output_of(["xcodebuild", "-version"])
    return " ".join(text.split()) if status == 0 else None


def built(folder):
    """The bytes of build output that a lane's checkout holds."""
    paths = [str(folder / name) for name in BUILDS if (folder / name).is_dir()]
    # du fails when a check there deletes a file meanwhile, but still counts the rest.
    sizes = subprocess.run(["du", "-sk", *paths], stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                           universal_newlines=True).stdout if paths else ""
    return sum(int(line.split()[0]) * 1024 for line in sizes.splitlines())


def shortage(free, held):
    """Why a disk with this many bytes free has too few for a check whose lane already holds build output of held bytes,
    or None when it has enough."""
    limit = RESERVE_BYTES + max(BUILD_BYTES - held, 0)
    if free >= limit:
        return None
    # The space is rounded down and the limit up, so they never read alike.
    return ("its disk has " + str(free * 10 // GB / 10) + " GB free, under the " + str(-(-limit * 10 // GB) / 10)
            + " GB a check there needs" + (" on top of its lane's build output" if held else ""))


def probe(app):
    user = pwd.getpwuid(os.getuid())
    home = Path.home()
    if not (home / mirror(app) / "HEAD").exists():
        (home / mirror(app)).mkdir(parents=True, exist_ok=True)
        with mirror_lock(app, fcntl.LOCK_EX):
            git("init", "--quiet", "--bare", str(home / mirror(app)))
    console = pwd.getpwuid(os.stat(CONSOLE).st_uid).pw_name
    report = {"user": user.pw_name, "console": console, "folder": str(home / LANES / app)}
    if console != user.pw_name:
        report["filevault"] = output_of(["fdesetup", "isactive"])[0] == 0
    else:
        status, text = output_of(desktop(user, ["true"]))
        report["desktop"] = "" if status == 0 else text or "exit status " + str(status)
    report["xcode"] = xcode()
    report["macos"] = output_of(["sw_vers", "-productVersion"])[1]
    report["lane_lock"] = (home / LANE_LOCK).is_file()
    report["free"] = shutil.disk_usage(str(home)).free
    if shortage(report["free"], 0):
        # Counting takes seconds. The run counts again for the lane it gets, which may hold less than the fullest one.
        report["built"] = max(map(built, (home / LANES / app).glob("lane-*")), default=0)
    print(json.dumps(report))
    return 0


def receive(app, path):
    """Become git receive-pack, which holds the mirror's lock, shared, until the push ends, and collects no garbage
    itself."""
    with mirror_lock(app, fcntl.LOCK_SH) as lock:
        os.set_inheritable(lock.fileno(), True)
        os.execvp("git", ["git", "-c", "receive.autogc=false", "receive-pack", path])


def prepare(app, number, revision):
    """Check out revision in the lane with only its files and the build output, keeping the lane's path."""
    home = Path.home()
    worktree = home / checkout(app, number)
    with mirror_lock(app, fcntl.LOCK_SH):
        try:
            git("checkout", "--quiet", "--detach", "--force", revision, cwd=worktree)
        except (OSError, RuntimeError):
            # A missing or broken worktree, such as one whose mirror was made again, is made again. The second --force
            # replaces one still locked by a run that was killed while it made it.
            shutil.rmtree(str(worktree), ignore_errors=True)
            git("worktree", "add", "--quiet", "--detach", "--force", "--force", str(worktree), revision,
                cwd=home / mirror(app))
    git("clean", "-ffdxq", "-e", BUILD_OUTPUT, cwd=worktree)
    if git("rev-parse", "HEAD", cwd=worktree) != revision or git("status", "--porcelain", cwd=worktree):
        raise RuntimeError("the lane's checkout " + str(worktree) + " does not hold exactly " + revision)
    return worktree


def tidy(app):
    """Delete the refs of checks that began over REF_DAYS ago, and those an earlier bundle named for their commits,
    and let git collect garbage, leaving it to a later check while another uses the mirror."""
    bare = Path.home() / mirror(app)
    with mirror_lock(app, fcntl.LOCK_EX | fcntl.LOCK_NB) as alone:
        if not alone:
            return
        oldest = time.time() - REF_DAYS * 24 * 60 * 60
        for ref in git("for-each-ref", "--format=%(refname)", REFS, cwd=bare).split():
            named = REF_NAME.fullmatch(ref)
            if not named or int(named.group(1)) < oldest:
                git("update-ref", "-d", ref, cwd=bare)
        # In the foreground, so it ends before the lock does.
        git("-c", "gc.autoDetach=false", "gc", "--auto", "--quiet", cwd=bare)


def relay(stream, tag, evidence):
    for line in iter(stream.readline, b""):
        found = EVIDENCE_LINE.match(line.rstrip(b"\n"))
        if found and tag == b"1 ":
            evidence.append(Path(os.fsdecode(found.group(1))))
        write_line(tag, line if line.endswith(b"\n") else line + b"\n")


def watch_heartbeat(beats):
    try:
        while os.read(0, 1024):
            beats["last"] = time.monotonic()
    except OSError:
        pass
    beats["ended"] = True


def stop(process):
    """Stop the check's process group, which sudo keeps and root's processes from sudo share, so root signals it."""
    for name, seconds in (("TERM", CHECK_STOP_SECONDS), ("KILL", STOP_GRACE_SECONDS)):
        subprocess.run(["sudo", "-n", "kill", "-" + name, "--", "-" + str(process.pid)], stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)
        try:
            process.wait(timeout=seconds)
            return
        except subprocess.TimeoutExpired:
            pass


def inside(member):
    """Leave a link that points out of the evidence out of the archive, which the client would refuse to extract."""
    if (member.issym() or member.islnk()) and (member.linkname.startswith("/") or ".." in member.linkname.split("/")):
        return None
    return member


def send_evidence(folder):
    """Write the check's evidence folder to stdout as a tar archive."""
    if not folder.is_dir():
        return
    with tarfile.open(fileobj=sys.stdout.buffer, mode="w|") as archive:
        for path in sorted(folder.iterdir()):
            archive.add(str(path), arcname=path.name, filter=inside)
    sys.stdout.buffer.flush()


def run(app, revision, expected_xcode, command, *arguments):
    user = pwd.getpwuid(os.getuid())
    # The host swaps Xcode only under the scheduled-jobs lock, so it can't change during the check.
    selected = xcode()
    if selected != expected_xcode:
        say("The second Mac's Xcode is now " + repr(selected) + ", not " + repr(expected_xcode))
        return LANE_FAILED
    number, simulators = os.environ[LANE_NUMBER], os.environ[SIMULATOR_LIMIT]
    # The check may have waited hours for the lane since the probe.
    free = shutil.disk_usage(str(Path.home())).free
    short = shortage(free, 0) and shortage(free, built(Path.home() / checkout(app, number)))
    if short:
        say("The second Mac can't run the check in lane " + number + ": " + short)
        return LANE_FAILED
    try:
        worktree = prepare(app, number, revision)
    except (OSError, RuntimeError) as error:
        say("Could not prepare the second Mac's lane: " + str(error))
        return LANE_FAILED
    try:
        tidy(app)
    except (OSError, RuntimeError) as error:
        # Old commits left in the mirror don't change the check.
        say("Could not delete old commits from the second Mac's mirror: " + str(error))
    say("Running on the second Mac, " + os.uname().nodename + ", at " + revision[:12] + ", in lane " + number
        + ", with at most " + simulators + " Simulators at once.", tag=b"s ")
    beats = {"last": time.monotonic(), "ended": False}
    threading.Thread(target=watch_heartbeat, args=(beats,), daemon=True).start()
    evidence = []
    process = subprocess.Popen(desktop(user, [str(worktree / command), "--here"] + list(arguments)),
                               cwd=str(worktree), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.PIPE, start_new_session=True)
    relays = [threading.Thread(target=relay, args=(stream, tag, evidence))
              for stream, tag in ((process.stdout, b"1 "), (process.stderr, b"2 "))]
    for thread in relays:
        thread.start()
    while process.poll() is None:
        quiet = time.monotonic() - beats["last"]
        if beats["ended"] or quiet > HEARTBEAT_TIMEOUT_SECONDS:
            say(command + "'s connection to the second Mac ended; stopping its run there" if beats["ended"] else
                command + " on the primary Mac went " + str(round(quiet)) + " seconds without a heartbeat; "
                "stopping its run there")
            stop(process)
            for thread in relays:
                thread.join(STOP_GRACE_SECONDS)
            return STOPPED
        time.sleep(1)
    for thread in relays:
        thread.join(STOP_GRACE_SECONDS)
    if process.returncode not in (0, 1):
        say(command + " ended on the second Mac with exit status " + str(process.returncode))
        return LANE_FAILED
    if evidence:
        send_evidence(evidence[-1])
    return process.returncode


def fetch(folder):
    """Send the evidence of a check that ended by itself, and return its exit status. Return UNFINISHED for a check that
    still runs or was stopped, or left nothing in the folder."""
    try:
        report = json.loads((Path(folder) / "run.json").read_text())
    except (OSError, ValueError):
        return UNFINISHED
    if report["stopped"]:
        return UNFINISHED
    send_evidence(Path(folder))
    return 0 if report["result"] == "passed" else 1


def main():
    mode, args = sys.argv[1], sys.argv[2:]
    if mode == "probe":
        return probe(*args)
    if mode == "receive":
        return receive(*args)
    if mode in ("run", "fetch"):
        try:
            return run(*args) if mode == "run" else fetch(*args)
        except Exception as error:
            # Only the check's own result may read as a pass or a failure; anything else sends the check back.
            say("The second Mac's lane failed: " + repr(error))
            return LANE_FAILED
    raise SystemExit("unknown mode " + repr(mode))


if __name__ == "__main__":
    sys.exit(main())
