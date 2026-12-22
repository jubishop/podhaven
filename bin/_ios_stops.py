"""How bin/check-ios and the release commands stop: at the first SIGINT, SIGTERM, or SIGHUP, and never amid a cleanup.

One stop can send several signals. A closing terminal can send two at once, and Ctrl-C reaches a release and the gate
it runs, which the release then sends a SIGTERM. A second KeyboardInterrupt would cut short the cleanup that the first
one began, such as deleting a Simulator.
"""

from contextlib import contextmanager
import signal

SIGNALS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)


class State:
    # Whether a stop has come, whether held() holds one back, and whether one is waiting for that to end.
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
