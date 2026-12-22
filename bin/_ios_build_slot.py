#!/usr/bin/env python3
"""Hold one of the Mac's build slots for a whole bin/check-ios run, where wrappers limit heavy Xcode and Swift jobs.

On such a Mac, xcodebuild and swift on PATH link to a script named build-slots. A call that builds or tests takes a
build slot, a file lock, and becomes the next xcodebuild or swift on PATH, which inherits the lock's descriptor, named
in BUILD_SLOT_FD, and a call that inherits one so runs at once. When every slot is taken, a call may first wait for
hours, saying so, or give up with an error status.

held() runs the wrapper as xcodebuild with this file next on PATH under that name. The wrapper takes a slot as for any
such call and becomes this file, which hands the descriptor to the check over the socket CHANNEL names and stays, as
the process the slot's record names, until the check lets go.
"""

from contextlib import contextmanager
import os
import shutil
import socket
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
import _ios_step as steps  # noqa: E402

WRAPPER = "build-slots"
TOOL = "xcodebuild"
DESCRIPTOR = "BUILD_SLOT_FD"
CHANNEL = "IOS_APP_BUILD_SLOT_CHANNEL"


class NoBuildSlot(Exception):
    pass


@contextmanager
def held(environment, root):
    """Hold a build slot, waiting for one as long as the wrapper does, and yield its descriptor, or None where no
    wrapper limits builds, or where one said it couldn't take a slot and ran without. Raise NoBuildSlot when the wrapper
    gives up.

    Exports DESCRIPTOR, so the wrappers run each step that inherits the slot at once."""
    wrapper = shutil.which(TOOL, path=environment.get("PATH"))
    if not wrapper or os.path.basename(os.path.realpath(wrapper)) != WRAPPER:
        yield None
        return
    channel, theirs = socket.socketpair()
    with channel:
        with tempfile.TemporaryDirectory(prefix="ios-app-build-slot-") as folder:
            os.symlink(os.path.abspath(__file__), os.path.join(folder, TOOL))
            # Without any descriptor named by the check's caller, which the wrapper doesn't inherit.
            environment = {key: value for key, value in environment.items() if key != DESCRIPTOR}
            environment.update({"PATH": folder + os.pathsep + environment["PATH"], CHANNEL: str(theirs.fileno())})
            # The slot's record shows this command. The wrapper reports its wait on the check's standard error.
            with theirs:
                step = steps.Step([wrapper, "bin/check-ios"], passed=(theirs.fileno(),), cwd=root, env=environment,
                                  stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
            descriptors = []
            try:
                message, descriptors, _, _ = socket.recv_fds(channel, 1, 1)
            finally:
                if not descriptors:
                    # No slot to hold: the wrapper gave up or took none, or the check stopped waiting.
                    step.stop()
                    step.close()
        if not message:
            raise NoBuildSlot(f"bin/check-ios got no build slot: {wrapper} exited with status "
                              f"{step.process.returncode}")
        if not descriptors:
            yield None
            return
        os.environ[DESCRIPTOR] = str(descriptors[0])
        try:
            yield descriptors[0]
        finally:
            os.environ.pop(DESCRIPTOR, None)
            os.close(descriptors[0])
            step.stop()
            step.close()


def hand_over():
    """As the tool the wrapper became, send the check the slot's descriptor and stay until the check closes the
    channel."""
    with socket.socket(fileno=int(os.environ[CHANNEL])) as channel:
        try:
            slot = int(os.environ[DESCRIPTOR])
            os.fstat(slot)
        except (KeyError, ValueError, OSError):
            channel.send(b"-")
            return
        socket.send_fds(channel, [b"+"], [slot])
        channel.recv(1)


if __name__ == "__main__":
    hand_over()
