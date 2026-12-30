#!/usr/bin/env python3
"""Hold one of the Mac's build slots for a whole command, such as bin/check-ios, where wrappers limit heavy Xcode and
Swift jobs.

On such a Mac, xcodebuild and swift on PATH link to a script named build-slots. A call that builds or tests takes a
build slot, a file lock, and becomes the next xcodebuild or swift on PATH, which inherits the lock's descriptor, named
in BUILD_SLOT_FD, and a call that inherits one so runs at once. When every slot is taken, a call may first wait for
hours, saying so, or give up with an error status. part() asks build-slots what this run does for a ship-issues run,
which the queue for validation slots goes by too.

held() runs the wrapper as xcodebuild with this file next on PATH under that name, by the link in LINKED. The wrapper
takes a slot as for any such call and becomes this file, which hands the descriptor to the check over the socket CHANNEL
names and stays, as the process the slot's record names, until the check lets go, or for a script that becomes its
command, as by os.execvp, until that command ends. Meanwhile, a check that has to wait lends its validation slot to a
run that can use it (_ios_slots.py), and leaves the line when it can run elsewhere, as on a second Mac.
"""

from contextlib import contextmanager, ExitStack, suppress
import math
import os
import select
import shutil
import socket
import subprocess
import sys
import time

sys.dont_write_bytecode = True
import _ios_step as steps  # noqa: E402

WRAPPER = "build-slots"
TOOL = "xcodebuild"
DESCRIPTOR = "BUILD_SLOT_FD"
# The home repository's ~/bin/build-slots, in jubishop/zshrc, reads this name too, and takes the process at the socket's
# other end for the script that keeps the slot to its end. That script's later calls must never give the slot up, since
# one that then waited in line with the My Mac test lock held could stop every build. No test fails when the two
# disagree, so change this name, or which process opens the socket, only along with HANDOVER_VARIABLE there.
CHANNEL = "IOS_APP_BUILD_SLOT_CHANNEL"
# Names the process that calls held(), which the call that took the slot never outlasts.
HOLDER = "IOS_APP_BUILD_SLOT_HOLDER"
# The folder, in this file's checkout, whose TOOL is a link to this file. Every run shares it, so one that is killed
# leaves nothing that only it used.
LINKED = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), ".build/xcode/build-slot")
# A check lends its validation slot once it has waited this long. The wrapper gives a slot at once to a call it doesn't
# limit, such as an interactive one, which only its validation slot holds back, so that check must keep it however
# slowly a loaded Mac starts the wrapper. Tests shorten this.
LEND_SECONDS = float(os.environ.get("IOS_APP_CHECK_LEND_SECONDS", 30))
POLL_SECONDS = 1
# Only catches a hang: the answer takes well under a second, or longer on a loaded Mac.
PART_SECONDS = 30


class NoBuildSlot(Exception):
    pass


def find_wrapper(environment):
    """Return the path of the TOOL first on PATH when that is the wrapper, or else None."""
    path = shutil.which(TOOL, path=environment.get("PATH"))
    return path if path and os.path.basename(os.path.realpath(path)) == WRAPPER else None


def part(environment):
    """Return what the wrapper prints for `build-slots part`: what this run does for a ship-issues run, as lines of a
    field and its value, `ship-issues-run` with that run's state file and, for a worker's run, `worker` with the worker.
    It is empty for any other run, and where no wrapper limits builds, or one that can't tell."""
    wrapper = find_wrapper(environment)
    if not wrapper:
        return ""
    try:
        result = subprocess.run([os.path.realpath(wrapper), "part"], env=environment, stdin=subprocess.DEVNULL,
                                stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, errors="replace",
                                timeout=PART_SECONDS)
    except (OSError, subprocess.SubprocessError):
        return ""
    return "" if result.returncode else result.stdout


def inherited(environment):
    """Return the descriptor that DESCRIPTOR names in a tuple, empty unless this process has it open. The wrapper judges
    whether it is a slot's."""
    try:
        descriptor = int(environment[DESCRIPTOR])
        os.fstat(descriptor)
    except (KeyError, ValueError, OSError):
        return ()
    return (descriptor,)


def linked_folder():
    """Return LINKED, first making it and its link when missing. The link is relative, so it stays right when the checkout
    moves, and no run ever replaces it, so it's there for the runs that use it meanwhile."""
    os.makedirs(LINKED, exist_ok=True)
    with suppress(FileExistsError):
        os.symlink(os.path.relpath(os.path.realpath(__file__), os.path.realpath(LINKED)), os.path.join(LINKED, TOOL))
    return LINKED


def join(line, wrapper, name, environment, root, passed):
    """Stand in the wrapper's line for a slot under this name until the stack line unwinds, which also gives back a slot
    it handed over. Return the step that waits, and the socket that gets the slot, or ends when the wrapper gives up."""
    channel, theirs = socket.socketpair()
    line.enter_context(channel)
    environment = {key: value for key, value in environment.items() if passed or key != DESCRIPTOR}
    environment.update({"PATH": linked_folder() + os.pathsep + environment["PATH"], CHANNEL: str(theirs.fileno()),
                        HOLDER: str(os.getpid())})
    # The slot's record shows this name, then the checkout. The wrapper reports its wait on the check's standard error.
    with theirs:
        step = steps.Step([wrapper, name], passed=(theirs.fileno(), *passed), cwd=root, env=environment,
                          stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
    line.callback(step.close)
    line.callback(step.stop)
    return step, channel


@contextmanager
def held(environment, root, place=None, elsewhere=None):
    """Hold a build slot, waiting for one as long as the wrapper does, and yield its descriptor, or None where no
    wrapper limits builds, or where one said it couldn't take a slot and ran without. Raise NoBuildSlot when the wrapper
    gives up. A run whose caller passed it a build slot reuses that one.

    With the run's place among the validation slots, a wait lends its validation slot. While it waits, it calls
    elsewhere, when given, about once a second. That may find the run another place to work, and then first calls its
    argument, which leaves the line, gives back a slot the wrapper handed over meanwhile, and lends the validation slot.
    When it returns true, the run is done, and held() yields None at once. Otherwise the run is back in line, at its end
    if it had left. Exports DESCRIPTOR, so the wrappers run each step that inherits the slot at once.

    The slot's record and NoBuildSlot name the run as its place's holder does, or without a place, by its program."""
    wrapper = find_wrapper(environment)
    if not wrapper:
        yield None
        return
    name = place.holder.removesuffix(f" in {root}") if place else os.path.relpath(sys.argv[0], root)
    # Read before anything opens here, which could take the number of a descriptor that was named but never passed.
    passed = inherited(environment)
    with ExitStack() as line:
        def leave():
            line.close()
            if place:
                place.lend()

        step, channel = join(line, wrapper, name, environment, root, passed)
        lend_at = time.monotonic() + LEND_SECONDS if place else math.inf
        while not select.select([channel], [], [], max(0, min(POLL_SECONDS, lend_at - time.monotonic())))[0]:
            if time.monotonic() >= lend_at:
                place.lend()
                lend_at = math.inf
            if elsewhere and elsewhere(leave):
                yield None
                return
            if channel.fileno() < 0:
                step, channel = join(line, wrapper, name, environment, root, passed)
        message, descriptors, _, _ = socket.recv_fds(channel, 1, 1)
        if not descriptors:
            # No slot to hold: the wrapper gave up or took none.
            line.close()
        if not message:
            raise NoBuildSlot(f"{name} got no build slot: {wrapper} exited with status {step.process.returncode}")
        if descriptors:
            line.callback(os.close, descriptors[0])
            # A script that becomes its command keeps these open, and so the call that took the slot, whose end the
            # wrapper records as the slot's.
            for descriptor in (channel.fileno(), step.control):
                os.set_inheritable(descriptor, True)
        if place:
            place.retake()
        if not descriptors:
            yield None
            return
        os.environ[DESCRIPTOR] = str(descriptors[0])
        try:
            yield descriptors[0]
        finally:
            os.environ.pop(DESCRIPTOR, None)


def hand_over():
    """As the tool the wrapper became, send the check the slot's descriptor and stay until the check closes the
    channel, or has ended, since what the command it became left running can keep the channel open."""
    with socket.socket(fileno=int(os.environ[CHANNEL])) as channel:
        try:
            slot = int(os.environ[DESCRIPTOR])
            os.fstat(slot)
        except (KeyError, ValueError, OSError):
            channel.send(b"-")
            return
        socket.send_fds(channel, [b"+"], [slot])
        with suppress(ProcessLookupError, PermissionError):
            while not select.select([channel], [], [], POLL_SECONDS)[0]:
                os.kill(int(os.environ[HOLDER]), 0)


if __name__ == "__main__":
    hand_over()
