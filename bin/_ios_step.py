#!/usr/bin/env python3
"""Run a bin/check-ios step under a supervisor that stops it however the check ends.

bin/check-ios starts each step, such as a build or a test run, as a Step. This file then runs as the step's
supervisor, in a session of its own, and starts the step in another. The supervisor stops the step's processes when
the check asks, as on a time limit or an interrupt, and once the check is gone, however it ended, even by SIGKILL,
which stopping from within the check can't handle.

The check holds the only write end of a pipe whose read end the supervisor holds: a byte on it asks for a stop, and
its end, once the check exits, starts one too. The supervisor passes the step the descriptors the check names, such
as a held lock's, and closes its own copies. It exits once the step's own process ends, with the step's exit status,
or 128 plus the signal that ended it, but after a stop, only once every process the step started has ended.
"""

import os
import shlex
import shutil
import signal
import subprocess
import sys
import threading
import time

# How long a stopped step's processes get to exit before SIGKILL.
STOP_GRACE_SECONDS = 5
# How long ps gets to list running processes when stopping a step, even on a heavily loaded Mac.
PS_TIMEOUT_SECONDS = 30


def process_table():
    """Return (pid, ppid, pgid) for every running process, or None when ps cannot be read."""
    ps = shutil.which("ps", path=os.environ.get("PATH", "")) or shutil.which("ps", path=os.defpath)
    if not ps:
        return None
    try:
        result = subprocess.run([ps, "-A", "-o", "pid=,ppid=,pgid="], stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=PS_TIMEOUT_SECONDS)
    except (OSError, subprocess.SubprocessError):
        return None
    if result.returncode:
        return None
    rows = []
    for line in result.stdout.splitlines():
        parts = line.split()
        if len(parts) == 3:
            try:
                rows.append((int(parts[0]), int(parts[1]), int(parts[2])))
            except ValueError:
                pass
    return rows


def collect_processes(pids, groups):
    """Return these processes and groups with every descendant of the processes, every member of the groups, and
    each group a descendant leads, and each process's group as ps listed it.

    A group a descendant leads holds what a tool such as SwiftPM starts in a group of its own.
    """
    own_pid, own_pgid = os.getpid(), os.getpgrp()
    found_pids = {pid for pid in pids if pid > 1 and pid != own_pid}
    found_groups = {pgid for pgid in groups if pgid > 1 and pgid != own_pgid}
    pgid_of = {}
    rows = process_table()
    if rows is None:
        return found_pids, found_groups, pgid_of
    children = {}
    members = {}
    for pid, ppid, pgid in rows:
        if pid <= 1 or pid == own_pid:
            continue
        pgid_of[pid] = pgid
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
    return found_pids, found_groups, pgid_of


def signal_processes(pids, groups, pgid_of, stop_signal):
    """Send stop_signal to each group and to each process outside them, or with SIGKILL, to every process."""
    for pgid in groups:
        try:
            os.killpg(pgid, stop_signal)
        except (ProcessLookupError, PermissionError):
            pass
    for pid in pids:
        # A process its group's SIGTERM reached gets no second one. SIGKILL goes to each process as well, in case
        # one left its group after ps listed it. A process ps didn't list counts as leading its own group.
        if stop_signal == signal.SIGKILL or pgid_of.get(pid, pid) not in groups:
            try:
                os.kill(pid, stop_signal)
            except (ProcessLookupError, PermissionError):
                pass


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


def stop(process):
    """End a process's group and every process it started: SIGTERM, then SIGKILL for whatever is left after the
    grace period.

    The processes are listed before any is signaled. A tool can start a child in a group of its own, as SwiftPM
    does swiftpm-testing-helper, and once the child's parent ends, nothing ties it to the step: one that outlived
    its step kept the check's locks. The list is read again before SIGKILL, for any process started
    meanwhile.
    """
    pids, groups, pgid_of = collect_processes({process.pid}, {process.pid})
    for stop_signal in (signal.SIGTERM, signal.SIGKILL):
        if stop_signal == signal.SIGKILL:
            pids, groups, pgid_of = collect_processes(pids, groups)
        signal_processes(pids, groups, pgid_of, stop_signal)
        deadline = time.monotonic() + STOP_GRACE_SECONDS
        while prune_alive(process, pids, groups) and time.monotonic() < deadline:
            time.sleep(0.1)
        if not (pids or groups):
            return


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

    def stop(self):
        """Have the supervisor stop the step's processes, and wait until it has."""
        try:
            os.write(self.control, b"s")
        except BrokenPipeError:
            # The supervisor has exited, since the step's process has ended.
            pass
        self.process.wait()

    def close(self):
        os.close(self.control)


def supervise(control, passed, command):
    """Run the step, stop it on a request on control or once control ends, and return its exit status."""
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
            os.read(control, 1)
        except OSError:
            pass
        with lock:
            if state["ended"]:
                return
            state["stopping"] = True
        stop(step)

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
