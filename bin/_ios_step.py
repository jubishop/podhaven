#!/usr/bin/env python3
"""Run a bin/check-ios step under a supervisor that stops it however the check ends.

bin/check-ios starts each step, such as a build or a test run, as a Step. This file then runs as the step's
supervisor, in a session of its own, and starts the step in another. The supervisor stops the step's processes when
the check asks, as on a time limit or an interrupt, and once the check is gone, however it ended, even by SIGKILL,
which stopping from within the check can't handle.

The check holds the only write end of a pipe whose read end the supervisor holds. A byte on it asks for a stop: NOW, or
KEEP_BUNDLE, which first lets the step's xcodebuild finish its result bundle. The pipe's end, once the check exits, asks
for a stop now, too, and either request for one now ends a wait for the bundle. The supervisor passes the step the
descriptors the check names, such as a held lock's, and closes its own copies. It exits once the step's own process
ends, with the step's exit status, or 128 plus the signal that ended it, but after a stop, only once every process the
step started has ended.
"""

from contextlib import contextmanager, suppress
import os
import select
import shlex
import shutil
import signal
import subprocess
import sys
import threading
import time

# What the check writes to its supervisor to ask for a stop.
NOW, KEEP_BUNDLE = b"n", b"b"
# How long a stopped step's processes get to exit before SIGKILL.
STOP_GRACE_SECONDS = 5
# How long a stop that keeps the result bundle first gives xcodebuild to finish it. Once interrupted during a test,
# xcodebuild waits 30 seconds for the test to end, then writes the bundle: Xcode 27.3 took 35 in all. Tests change this.
BUNDLE_SECONDS = float(os.environ.get("IOS_APP_CHECK_BUNDLE_SECONDS", 60))
# How long ps gets to list running processes when stopping a step. A heavily loaded Mac's kernel can keep it waiting for
# longer, so a stop must also work without the list.
PS_TIMEOUT_SECONDS = 30
# How long a stop may keep a step's processes paused to find what they started, even on a heavily loaded Mac.
PAUSE_SECONDS = 15
# Reads process IDs until its standard input ends, then resumes them. A SIGTERM meant for its supervisor can't end it.
RESUME = 'trap "" HUP INT TERM; while read -r pid; do set -- "$@" "$pid"; done; kill -CONT "$@"'


def process_table():
    """Return (pid, ppid, pgid, state, command) for every process, or None when ps cannot be read."""
    ps = shutil.which("ps", path=os.environ.get("PATH", "")) or shutil.which("ps", path=os.defpath)
    if not ps:
        return None
    try:
        # Any process on the Mac can have a name that isn't UTF-8, and failing to read it would leave the step running.
        result = subprocess.run([ps, "-A", "-o", "pid=,ppid=,pgid=,stat=,comm="], stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, errors="replace", timeout=PS_TIMEOUT_SECONDS)
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode:
        return None
    rows = []
    for line in result.stdout.splitlines():
        parts = line.split(None, 4)
        if len(parts) == 5:
            try:
                rows.append((int(parts[0]), int(parts[1]), int(parts[2]), parts[3], parts[4]))
            except ValueError:
                pass
    return rows


def collect_processes(pids, groups):
    """Return these processes and groups with every descendant of the processes, every member of the groups, and
    each group a descendant leads; the processes in order, each before those it started; those that ps listed as
    neither paused nor ended; and those running xcodebuild. The last three are None when ps cannot be read.

    A group a descendant leads holds what a tool such as SwiftPM starts in a group of its own.
    """
    own_pid, own_pgid = os.getpid(), os.getpgrp()
    found_pids = {pid for pid in pids if pid > 1 and pid != own_pid}
    found_groups = {pgid for pgid in groups if pgid > 1 and pgid != own_pgid}
    rows = process_table()
    if rows is None:
        return found_pids, found_groups, None, None, None
    pgid_of = {}
    parent_of = {}
    children = {}
    members = {}
    running = set()
    builds = set()
    for pid, ppid, pgid, state, command in rows:
        if pid <= 1 or pid == own_pid:
            continue
        pgid_of[pid] = pgid
        parent_of[pid] = ppid
        if state[0] not in "TtZX":
            running.add(pid)
        if state[0] not in "ZX" and os.path.basename(command) == "xcodebuild":
            builds.add(pid)
        children.setdefault(ppid, []).append(pid)
        members.setdefault(pgid, []).append(pid)
    pending_pids = list(found_pids)
    pending_groups = list(found_groups)
    while pending_pids or pending_groups:
        while pending_groups:
            for pid in members.get(pending_groups.pop(), ()):
                if pid not in found_pids:
                    found_pids.add(pid)
                    pending_pids.append(pid)
        while pending_pids:
            pid = pending_pids.pop()
            for child in children.get(pid, ()):
                if child not in found_pids:
                    found_pids.add(child)
                    pending_pids.append(child)
            pgid = pgid_of.get(pid)
            if pgid == pid and pgid > 1 and pgid != own_pgid and pgid not in found_groups:
                found_groups.add(pgid)
                pending_groups.append(pgid)
    # The step's own tree comes first, then those of processes whose parent has ended.
    order = []
    pending_pids = sorted((pid for pid in found_pids if parent_of.get(pid) not in found_pids),
                          key=lambda pid: parent_of.get(pid) == own_pid)
    while pending_pids:
        order.append(pending_pids.pop())
        pending_pids += children.get(order[-1], ())
    return found_pids, found_groups, order, running & found_pids, builds & found_pids


@contextmanager
def pausing():
    """Yield a function that pauses a process and returns whether it could, and resume each process it paused once the
    block ends.

    One left paused would hold the check's locks for good. So a helper learns of each before it is paused, and resumes
    them when this supervisor ends partway, however it ends, which closes the helper's standard input.
    """
    try:
        helper = subprocess.Popen(["/bin/sh", "-c", RESUME], stdin=subprocess.PIPE, stdout=subprocess.DEVNULL,
                                  stderr=subprocess.DEVNULL, bufsize=0, start_new_session=True)
    except OSError:
        yield lambda pid: False
        return
    paused = []

    def pause(pid):
        try:
            helper.stdin.write(b"%d\n" % pid)
            paused.append(pid)
            os.kill(pid, signal.SIGSTOP)
        except OSError:
            return False
        return True

    with helper:
        try:
            yield pause
        finally:
            for pid in paused:
                with suppress(OSError):
                    os.kill(pid, signal.SIGCONT)


def collect_paused(pids, groups, pause):
    """Pause these processes and every one they started, and return them, their groups, their order, and those running
    xcodebuild, as collect_processes does. The last two are empty when ps cannot be read at all.

    A running process can start another after ps listed it, and nothing ties that one to the step once its parent ends.
    A paused one starts nothing, and what it started still names it as its parent. So this lists and pauses until a
    listing made with everything found already paused adds nothing, leaving out a process that can't be paused. It
    pauses even one that something else paused, which pausing() then resumes too.
    """
    order, builds, seen, left = [], set(), set(), set()
    settled, deadline = False, time.monotonic() + PAUSE_SECONDS
    while True:
        pids, groups, listed, running, building = collect_processes(pids, groups)
        order, builds = listed or order, building or builds
        if running is None or time.monotonic() > deadline:
            return pids, groups, order, builds
        found = [pid for pid in order if (pid in running or pid not in seen) and pid not in left]
        if settled and not found:
            return pids, groups, order, builds
        settled = running <= left
        seen.update(found)
        left.update(pid for pid in found if not pause(pid))


def signal_processes(pids, groups, order, builds, stop_signal):
    """Send SIGINT to each of builds; SIGTERM to each process in order, or to each group when ps listed none; or SIGKILL
    to each group, and to each process, in case one left its group after ps listed it.

    One that ends while a group it started is still paused has the kernel send that group a SIGHUP, which would end it
    before it cleans up. On macOS, SIGINT and SIGTERM end even a paused process at once unless it handles them. So
    each gets its signal, if any, and goes on only after every process it started has.
    """
    if stop_signal == signal.SIGKILL or not order:
        for pgid in groups:
            with suppress(OSError):
                os.killpg(pgid, stop_signal)
    for pid in pids if stop_signal == signal.SIGKILL else reversed(order):
        with suppress(OSError):
            if stop_signal != signal.SIGINT or pid in builds:
                os.kill(pid, stop_signal)
            os.kill(pid, signal.SIGCONT)


def prune_alive(process, pids, groups):
    """Reap process if it exited, drop any pid or group that is gone, and report whether anything remains."""
    process.poll()
    for pgid in list(groups):
        try:
            os.killpg(pgid, 0)
        except (ProcessLookupError, PermissionError):
            groups.discard(pgid)
    for pid in list(pids):
        try:
            os.kill(pid, 0)
        except (ProcessLookupError, PermissionError):
            pids.discard(pid)
    return bool(pids or groups)


def stop(process, control=None):
    """End a process's group and every process it started: SIGTERM, then SIGKILL for whatever is left after the
    grace period.

    Given control, the pipe from the check, keep the result bundle: xcodebuild writes it when a SIGINT ends it, but not
    at SIGTERM. So any the step runs get a SIGINT first, and the SIGTERM waits until they have ended, for BUNDLE_SECONDS
    at most, or until the check asks for a stop now or is gone. Nothing else gets the SIGINT, since a program that runs
    xcodebuild may kill it soon after its own, as subprocess.run does. When ps can't list the processes, only the step's
    own can get it, if its command is xcodebuild.

    Before each signal, the processes are listed and paused, so none starts another that the signal misses. A tool can
    start a child in a group of its own, as SwiftPM does swiftpm-testing-helper, and once the child's parent ends,
    nothing ties it to the step: one that outlived its step kept the check's locks. A paused process that handles
    SIGTERM cleans up once it goes on. The list is read again as the processes end, for what a cleanup starts, which
    gets no SIGTERM. Only what one starts in a group of its own right before it ends can be missed.
    """
    pids, groups = {process.pid}, {process.pid}
    signals = [signal.SIGTERM, signal.SIGKILL] if control is None else [signal.SIGINT, signal.SIGTERM, signal.SIGKILL]
    while signals and (pids or groups):
        stop_signal = signals.pop(0)
        with pausing() as pause:
            pids, groups, order, builds = collect_paused(pids, groups, pause)
            if stop_signal == signal.SIGINT and not order and os.path.basename(process.args[0]) == "xcodebuild":
                order, builds = [process.pid], {process.pid}
            if stop_signal == signal.SIGINT and not builds:
                stop_signal = signals.pop(0)
            signal_processes(pids, groups, order, builds, stop_signal)
        interrupted = stop_signal == signal.SIGINT
        deadline = time.monotonic() + (BUNDLE_SECONDS if interrupted else STOP_GRACE_SECONDS)
        while prune_alive(process, pids, groups) and time.monotonic() < deadline and (builds or not interrupted):
            pids, groups, _, _, building = collect_processes(pids, groups)
            builds = (builds if building is None else building) & pids
            if not interrupted:
                time.sleep(0.1)
            elif select.select([control], [], [], 0.1)[0]:
                break


class Step:
    """A step's command, started under its supervisor, whose Popen is process, with these Popen options.

    The step inherits each descriptor in passed, such as the Mac build slot's, at its own number.
    """

    def __init__(self, command, passed=(), **options):
        control, self.control = os.pipe()
        try:
            self.process = subprocess.Popen(
                [sys.executable, "-I", os.path.abspath(__file__), str(control), ",".join(map(str, passed)),
                 *command],
                start_new_session=True, pass_fds=(control, *passed), **options)
        except BaseException:
            os.close(self.control)
            raise
        finally:
            os.close(control)

    def stop(self, keep_bundle=False):
        """Have the supervisor stop the step's processes, and wait until it has.

        With keep_bundle, its xcodebuild first gets up to BUNDLE_SECONDS to finish its result bundle, and must have its
        output read meanwhile, since it prints more than a pipe holds. Another thread's stop() cuts that short."""
        try:
            os.write(self.control, KEEP_BUNDLE if keep_bundle else NOW)
        except BrokenPipeError:
            # The supervisor has exited, since the step's process has ended.
            pass
        self.process.wait()

    def close(self):
        os.close(self.control)


def supervise(control, passed, command):
    """Run the step, stop it on a request on control or once control ends, and return its exit status."""
    # A shell starts a background job with SIGINT ignored, and the step would inherit that and miss its own SIGINT.
    signal.signal(signal.SIGINT, signal.default_int_handler)
    try:
        step = subprocess.Popen(command, start_new_session=True, pass_fds=passed)
    except OSError as error:
        # On standard error, where a tool call's failure looks for why; a step's log has both.
        print(f"{shlex.join(command)} could not start: {error}", file=sys.stderr, flush=True)
        return 127
    finally:
        for descriptor in passed:
            os.close(descriptor)
    # The check reads the step's output until every process holding it closes it, so the supervisor lets go of it.
    quiet = os.open(os.devnull, os.O_RDWR)
    for stream in (1, 2):
        os.dup2(quiet, stream)
    os.close(quiet)
    lock = threading.Lock()
    state = {"ended": False, "stopping": False}

    def watch():
        try:
            request = os.read(control, 1)
        except OSError:
            request = NOW
        with lock:
            if state["ended"]:
                return
            state["stopping"] = True
        stop(step, control if request == KEEP_BUNDLE else None)

    watcher = threading.Thread(target=watch, daemon=True)
    watcher.start()
    status = step.wait()
    with lock:
        state["ended"] = True
        stopping = state["stopping"]
    if stopping:
        watcher.join()
    return status if status >= 0 else 128 - status


if __name__ == "__main__":
    descriptors = sys.argv[2]
    sys.exit(supervise(int(sys.argv[1]), tuple(int(fd) for fd in descriptors.split(",") if fd), sys.argv[3:]))
