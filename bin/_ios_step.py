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
import ctypes
import os
import select
import shlex
import shutil
import signal
import subprocess
import sys
import threading
import time
from typing import NamedTuple

# What the check writes to its supervisor to ask for a stop.
NOW, KEEP_BUNDLE = b"n", b"b"
# How long a stopped step's processes get to exit before SIGKILL.
STOP_GRACE_SECONDS = 5
# How long a stop that keeps the result bundle first gives xcodebuild to finish it. Once interrupted during a test,
# xcodebuild waits 30 seconds for the test to end, then writes the bundle: Xcode 27.3 took 35 in all. Tests change this.
BUNDLE_SECONDS = float(os.environ.get("IOS_APP_CHECK_BUNDLE_SECONDS", 60))
# How long ps, which a Mac doesn't use, gets to list running processes when stopping a step.
PS_TIMEOUT_SECONDS = 30
# How long a stop may keep a step's processes paused to find what they started, even on a heavily loaded Mac.
PAUSE_SECONDS = 15
# Reads process IDs until its standard input ends, then resumes them. A SIGTERM meant for its supervisor can't end it.
RESUME = 'trap "" HUP INT TERM; while read -r pid; do set -- "$@" "$pid"; done; kill -CONT "$@"'


class Process(NamedTuple):
    parent: int
    group: int
    running: bool  # neither paused nor ended
    xcodebuild: bool  # runs xcodebuild, and hasn't ended


class MacProcesses:
    """A Mac's processes, asking the kernel about only those a stop is after.

    ps asks about every process, and the kernel can keep it waiting on one that is only just starting, whoever's it is:
    for a minute, on a Mac with a load average of 600."""

    # From <sys/proc_info.h> and <sys/proc.h>.
    GROUP, PARENT = 2, 6
    SHORT_INFO = 13
    PAUSED, ENDED = 4, 5

    class Info(ctypes.Structure):
        """struct proc_bsdshortinfo."""

        _fields_ = [("pid", ctypes.c_uint32), ("parent", ctypes.c_uint32), ("group", ctypes.c_uint32),
                    ("status", ctypes.c_uint32), ("name", ctypes.c_char * 16), ("others", ctypes.c_uint32 * 8)]

    def __init__(self):
        self.library = ctypes.CDLL("/usr/lib/libproc.dylib")
        self.library.proc_pidinfo.argtypes = (ctypes.c_int, ctypes.c_int, ctypes.c_uint64, ctypes.c_void_p,
                                              ctypes.c_int)

    def listed(self, kind, number):
        count = 1024
        while True:
            pids = (ctypes.c_int * count)()
            size = self.library.proc_listpids(kind, number, pids, ctypes.sizeof(pids))
            if size < ctypes.sizeof(pids):
                return pids[:max(size, 0) // ctypes.sizeof(ctypes.c_int)]
            count *= 2

    def members(self, pgid):
        return self.listed(self.GROUP, pgid)

    def children(self, pid):
        return self.listed(self.PARENT, pid)

    def process(self, pid):
        info = self.Info()
        # The 1 asks about one that has ended, too, until its parent reaps it.
        if self.library.proc_pidinfo(pid, self.SHORT_INFO, 1, ctypes.byref(info), ctypes.sizeof(info)) <= 0:
            return None
        ended = info.status == self.ENDED
        return Process(info.parent, info.group, not ended and info.status != self.PAUSED,
                       not ended and info.name == b"xcodebuild")


class PsProcesses:
    """The processes that ps lists, for a system other than a Mac."""

    def __init__(self, rows):
        self.found, self.by_parent, self.by_group = {}, {}, {}
        for pid, parent, group, state, command in rows:
            ended = state[0] in "ZX"
            self.found[pid] = Process(parent, group, not ended and state[0] not in "Tt",
                                      not ended and os.path.basename(command) == "xcodebuild")
            self.by_parent.setdefault(parent, []).append(pid)
            self.by_group.setdefault(group, []).append(pid)

    def members(self, pgid):
        return self.by_group.get(pgid, ())

    def children(self, pid):
        return self.by_parent.get(pid, ())

    def process(self, pid):
        return self.found.get(pid)


# Made now, so that a stop has only the kernel to wait for.
MAC = MacProcesses() if sys.platform == "darwin" else None


def list_processes():
    """Return the processes that run now, or None when ps cannot be read."""
    if MAC:
        return MAC
    ps = shutil.which("ps", path=os.environ.get("PATH", "")) or shutil.which("ps", path=os.defpath)
    if not ps:
        return None
    try:
        # Any process can have a name that isn't UTF-8, and failing to read it would leave the step running.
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
            with suppress(ValueError):
                rows.append((int(parts[0]), int(parts[1]), int(parts[2]), parts[3], parts[4]))
    return PsProcesses(rows)


def collect_processes(pids, groups):
    """Return these processes and groups with every descendant of the processes, every member of the groups, and
    each group a descendant leads; the processes in order, each before those it started; those neither paused nor
    ended; and those running xcodebuild. The last three are None when ps cannot be read.

    A group a descendant leads holds what a tool such as SwiftPM starts in a group of its own.
    """
    own_pid, own_pgid = os.getpid(), os.getpgrp()
    found_pids = {pid for pid in pids if pid > 1 and pid != own_pid}
    found_groups = {pgid for pgid in groups if pgid > 1 and pgid != own_pgid}
    processes = list_processes()
    if processes is None:
        return found_pids, found_groups, None, None, None
    pending_pids, pending_groups = list(found_pids), list(found_groups)
    seen = {}

    def find(more):
        for pid in more:
            if pid > 1 and pid != own_pid and pid not in found_pids:
                found_pids.add(pid)
                pending_pids.append(pid)

    while pending_pids or pending_groups:
        while pending_groups:
            find(processes.members(pending_groups.pop()))
        while pending_pids:
            pid = pending_pids.pop()
            find(processes.children(pid))
            process = processes.process(pid)
            if not process:
                continue
            seen[pid] = process
            if process.group == pid and pid != own_pgid and pid not in found_groups:
                found_groups.add(pid)
                pending_groups.append(pid)
    # The step's own tree comes first, then those of processes whose parent has ended.
    children, roots, order = {}, [], []
    for pid in found_pids:
        parent = seen[pid].parent if pid in seen else None
        (children.setdefault(parent, []) if parent in found_pids else roots).append(pid)
    pending_pids = sorted(roots, key=lambda pid: pid in seen and seen[pid].parent == own_pid)
    while pending_pids:
        order.append(pending_pids.pop())
        pending_pids += children.get(order[-1], ())
    return (found_pids, found_groups, order, {pid for pid in seen if seen[pid].running},
            {pid for pid in seen if seen[pid].xcodebuild})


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

    A running process can start another after this listed it, and nothing ties that one to the step once its parent ends.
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
    to each group, and to each process, in case one left its group since.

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
    xcodebuild may kill it soon after its own, as subprocess.run does.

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
