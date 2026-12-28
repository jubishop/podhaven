"""Limit builds as this Mac's own wrapper does, with one build slot that frees only once no run holds the validation
slot. So a run that keeps its validation slot while it waits gets no build slot, and the wait gives up."""

import sys

SCRIPT = r'''
import fcntl, os, pathlib, signal, sys
if "FAKE_NO_SLOT" in os.environ:
    sys.exit(75)
try:
    passed = os.path.samestat(os.fstat(int(os.environ["BUILD_SLOT_FD"])), os.stat(SLOT))
except (KeyError, OSError):
    passed = False
if not passed and sys.argv[1:] != ["-version"]:
    signal.signal(signal.SIGALRM, lambda number, frame: sys.exit(75))
    signal.alarm(60)
    with (pathlib.Path.home() / ".cache/ios-app/validation-slot-1.lock").open("a") as validation_slot:
        fcntl.flock(validation_slot, fcntl.LOCK_EX)
    lock = os.open(SLOT, os.O_RDWR | os.O_CREAT)
    fcntl.flock(lock, fcntl.LOCK_EX)
    signal.alarm(0)
    os.set_inheritable(lock, True)
    os.environ["BUILD_SLOT_FD"] = str(lock)
tool = next(path for folder in os.environ["PATH"].split(os.pathsep)
            if (path := os.path.join(folder, "xcodebuild")) and os.path.exists(path)
            and os.path.basename(os.path.realpath(path)) != "build-slots")
os.execv(tool, [tool, *sys.argv[1:]])
'''


def install(directory, slot):
    """Create directory, which a test puts ahead of its fake xcodebuild on PATH, with the wrapper in it as xcodebuild.
    The wrapper takes the build slot at the path slot. With FAKE_NO_SLOT set, it gives up at once."""
    directory.mkdir()
    wrapper = directory / "build-slots"
    wrapper.write_text(f"#!{sys.executable}\nSLOT = {str(slot)!r}\n{SCRIPT}")
    wrapper.chmod(0o755)
    (directory / "xcodebuild").symlink_to(wrapper.name)
