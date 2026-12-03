"""Stand in for caffeinate, so tests that take the My Mac test lock never wake or hold the real display.

Like caffeinate -w, the stand-in holds until the process it waits on exits or it is terminated, and it creates
no assertion. Like caffeinate, it never execs again once started, so from then until it ends, the process table shows
it with the arguments it was given. Installed with a log, it records there when it starts and why it ends, so a test
that finds no stand-in can say what became of it."""

import ctypes
import os
from pathlib import Path
import subprocess

SCRIPT = r'''
import os, select, signal, sys, time
args = sys.argv[1:]
watched = int(args[args.index('-w') + 1])


def record(event):
    if LOG:
        with open(LOG, 'a') as stream:
            stream.write(f'{time.time():.3f} stand-in {os.getpid()} for {watched}: {event}\n')


def end(number, frame):
    record(f'ended by signal {number}')
    sys.exit(1)


record('started')
for number in (signal.SIGHUP, signal.SIGTERM):
    signal.signal(number, end)
queue = select.kqueue()
try:
    events = queue.control([select.kevent(watched, select.KQ_FILTER_PROC, select.KQ_EV_ADD, select.KQ_NOTE_EXIT)], 1)
    record(f'ended after {events}')
except ProcessLookupError:
    record('ended: no such process')
'''


def interpreter():
    """Return the binary this Python runs as. A framework build's sys.executable is a launcher that execs this binary,
    and while a process execs, ps can't read its arguments, so for that moment ps would list a stand-in started through
    it without them."""
    executable = ctypes.CDLL(None)._NSGetExecutablePath
    size = ctypes.c_uint32(0)
    executable(None, ctypes.byref(size))
    path = ctypes.create_string_buffer(size.value)
    if executable(path, ctypes.byref(size)) != 0:
        raise OSError(f"_NSGetExecutablePath needs {size.value} bytes")
    return os.fsdecode(path.value)


def install(directory, log=None):
    """Put the stand-in in directory, which a test puts ahead of the service guard on PATH, logging to log if given."""
    path = Path(directory) / "caffeinate"
    path.write_text(f"#!{interpreter()}\nLOG = {str(log) if log else None!r}\n{SCRIPT}")
    path.chmod(0o755)


def holders(pid):
    """Return the process IDs of stand-ins that keep the display awake until pid exits."""
    table = subprocess.check_output(["ps", "-A", "-ww", "-o", "pid=,command="], text=True)
    return [int(line.split(None, 1)[0]) for line in table.splitlines()
            if line.endswith(f"/caffeinate -d -u -w {pid}")]
