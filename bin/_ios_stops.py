"""How bin/check-ios and the release commands stop: at the first SIGINT, SIGTERM, or SIGHUP, and never amid a cleanup.

One stop can send several signals. A closed terminal's SIGHUP reaches a release and the gate it runs, which the release
then sends a SIGTERM, and Ctrl-C can be pressed twice. A second KeyboardInterrupt would cut short the cleanup that the
first one began, such as deleting a Simulator.

Nor may a first stop come between the making of what needs a cleanup and the cleanup's end, except during the work. So
hold stops back for all of that, and release them for the work alone, since a cleanup that begins by holding them back
is skipped by one that comes just before:

    with stops.held():
        udid = make()
        try:
            with stops.released():
                work(udid)
        finally:
            delete(udid)

With an ExitStack, that is `with stops.held(), ExitStack() as cleanup, stops.released():`, where whatever makes a thing
and registers its cleanup holds stops back again meanwhile. A context manager that cleans up yields with stops held
back, and the block that uses it releases them: `with made(), stops.released():`.
"""

from contextlib import contextmanager
import signal

SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


class State:
    # Whether a stop has come, whether held() holds one back now, and whether one is waiting for that to end.
    stopped = holding = waiting = False


def stop(_number, _frame):
    if State.stopped:
        return
    State.stopped = True
    if State.holding:
        State.waiting = True
    else:
        raise KeyboardInterrupt


def catch():
    """Have the first stop raise KeyboardInterrupt, as Ctrl-C does, and ignore the rest. A signal that this process
    began with ignored, as nohup sets SIGHUP, stays ignored."""
    for number in SIGNALS:
        if signal.getsignal(number) != signal.SIG_IGN:
            signal.signal(number, stop)


def start(thread):
    """Start a thread that no stop reaches, as every thread of a command that calls catch() must be.

    Python runs a signal's handler on the main thread, but the kernel may give the signal to any thread that doesn't
    block it, as Linux can, and that doesn't wake a main thread that waits, such as for a step's output. A thread keeps
    the signals blocked as it starts, and so would a process it starts, so have it start none."""
    blocked = signal.pthread_sigmask(signal.SIG_BLOCK, SIGNALS)
    try:
        thread.start()
    finally:
        signal.pthread_sigmask(signal.SIG_SETMASK, blocked)


@contextmanager
def held():
    """Hold back a first stop until the block ends, so the block runs whole."""
    outer, State.holding = State.holding, True
    try:
        yield
    finally:
        State.holding = outer
        if State.waiting and not outer:
            State.waiting = False
            raise KeyboardInterrupt


@contextmanager
def released():
    """Within held(), let a first stop raise until the block ends, at once if one already waits. held() then holds stops
    back again."""
    outer, State.holding = State.holding, False
    try:
        if State.waiting:
            State.waiting = False
            raise KeyboardInterrupt
        yield
    finally:
        State.holding = outer
