"""The Mac-wide validation slots and My Mac test lock, and the per-checkout lock, that bin/check-ios takes.

Validation slots limit how many heavy iOS checks do their work at once across every ios-app adopter, checkout, and
session on this Mac, since they share its cores. Each slot is an advisory file lock, so the system frees a slot when
its holder exits or is killed. Waiting runs take free slots in the order they began waiting: each holds the lock on a
numbered ticket in the queue the same way, so a waiter that exits or is killed leaves the queue at once. A run inside
a slot's live holder, as one command another starts, reuses its slot, and one in a lane of a second Mac takes none.
The slots also tell a check whether another shares the Mac, which decides how many Simulators it may run at once.

A run that waits for a build slot, through _ios_build_slot.held() with its Place, gives its slot back meanwhile, since
it does no work. Once it has the build slot, it takes a validation slot again without waiting, adding one when it finds
none to take: other runs may hold theirs while they wait for the build slot it has, so waiting could deadlock.

The My Mac test lock serializes tests on My Mac, with the display kept awake: a second xcodebuild test that installs
a test host kills the host of a run already in progress, and UIKit on the Mac sends every scene to the background
while the displays sleep, which fails hosted tests. Take a validation slot, and the build slot for whatever the run
builds or tests, before the lock, never while holding it, so runs that need them can't deadlock.

The checkout lock keeps two checks in one checkout from sharing its derived data. It lives in the checkout's own Git
directory, so checks in other worktrees don't wait for it.
"""

from contextlib import contextmanager
from datetime import datetime
import fcntl
import itertools
import os
from pathlib import Path
import re
import subprocess
import time

from _ios_lane_host import LANE_NUMBER, SIMULATOR_LIMIT

COUNT_VARIABLE = "IOS_APP_VALIDATION_SLOTS"
DEFAULT_COUNT = 2
# The most Simulators a check runs at once on this Mac, xcodebuild's clones included: while no other check holds a
# validation slot, and while one does. See Simulator limit in Project Starter's bundles/ios-app/README.md for the
# measurements before raising either.
ALONE_VARIABLE = "IOS_APP_SIMULATORS_ALONE"
DEFAULT_ALONE = 3
BESIDE_VARIABLE = "IOS_APP_SIMULATORS_BESIDE_ANOTHER"
DEFAULT_BESIDE = 2
# Names the held slot's file and holder process, so a nested run reuses the slot even when it was started without
# the holder's descriptors.
HOLDER_VARIABLE = "IOS_APP_VALIDATION_SLOT"
MY_MAC_VARIABLE = "IOS_APP_MY_MAC_LOCK_FD"
POLL_SECONDS = 1
QUEUE_NAME = "validation-queue"
SLOT_NAME = re.compile(r"validation-slot-[1-9]\d*\.lock")
TICKET_NAME = re.compile(r"([1-9]\d*)\.lock")
CHECKOUT_LOCK = "ios-app-check.lock"


def directory():
    return Path.home() / ".cache/ios-app"


def setting(variable, default):
    value = os.environ.get(variable, str(default))
    if not re.fullmatch(r"[1-9]\d*", value):
        raise ValueError(f"{variable} must be a positive integer, not {value!r}")
    return int(value)


def slot_path(number):
    return directory() / f"validation-slot-{number}.lock"


def locked(path):
    """Report whether any open file, including another one in this process, holds the lock at path."""
    try:
        with path.open("r") as probe:
            fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return True
    except OSError:
        return False
    return False


def record(holder):
    return f"pid {os.getpid()} since {datetime.now().astimezone():%Y-%m-%d %H:%M:%S %Z}: {holder}\n"


def holder_of(path):
    """Return the record of a lock's holder, "" for a holder yet to record itself, or None while it is free."""
    if not locked(path):
        return None
    try:
        return path.read_text().strip()
    except OSError:
        return ""


def held_by(holder):
    """Describe a holder as holder_of returns it."""
    return "free" if holder is None else holder or "another run"


def queue_report(ahead):
    if not ahead:
        return "Next in line for a validation slot"
    return f"Queued behind {ahead} earlier waiting run{'s' if ahead > 1 else ''}"


def inherited_slot():
    """Report whether this process runs under the live holder of the slot that HOLDER_VARIABLE names."""
    pid, _, name = os.environ.get(HOLDER_VARIABLE, "").partition(":")
    path = Path(name)
    if not pid.isdigit() or path.parent != directory() or not SLOT_NAME.fullmatch(path.name):
        return False
    try:
        text = path.read_text()
    except OSError:
        return False
    return text.startswith(f"pid {pid} since ") and locked(path)


def queued_tickets(queue):
    """Return the numbers of the tickets that live waiting runs hold, deleting the files of the others."""
    numbers = []
    for path in queue.iterdir():
        match = TICKET_NAME.fullmatch(path.name)
        if not match:
            continue
        if locked(path):
            numbers.append(int(match[1]))
        else:
            path.unlink(missing_ok=True)
    return numbers


def free_slot(numbers):
    """Return the number and open file of the first of these slots this process could lock, or None while each is
    held."""
    for number in numbers:
        lock = slot_path(number).open("a+")
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            lock.close()
            continue
        return number, lock
    return None


class Place:
    """A run's place among the runs waiting for a validation slot, which it takes the first time it has to wait.

    A run inside the live holder of a slot reuses that slot, and one in a second Mac's lane needs none, so either
    takes no place."""

    def __init__(self, holder):
        self.count = setting(COUNT_VARIABLE, DEFAULT_COUNT)
        # Read before any step runs, so a wrong value fails the check at once.
        self.alone, self.beside = setting(ALONE_VARIABLE, DEFAULT_ALONE), setting(BESIDE_VARIABLE, DEFAULT_BESIDE)
        self.holder = holder
        self.queue = directory() / QUEUE_NAME
        # The lanes already limit the checks on that Mac, however many it has.
        self.reused = LANE_NUMBER in os.environ or inherited_slot()
        self.ticket = self.number = self.slot = self.lent = None
        self.holders, self.ahead = (), 0

    def poll(self):
        """Return whether the run holds its slot, in self.slot, or needs none, taking a free one unless a live run that
        began waiting earlier still waits. Otherwise hold a place in the queue, and record each slot's holder in
        self.holders and the number of runs waiting ahead in self.ahead."""
        if self.reused or self.slot:
            return True
        self.queue.mkdir(parents=True, exist_ok=True)
        with (directory() / f"{QUEUE_NAME}.lock").open("a") as gate:
            fcntl.flock(gate, fcntl.LOCK_EX)
            tickets = queued_tickets(self.queue)
            self.ahead = sum(self.number is None or number < self.number for number in tickets)
            self.slot = None if self.ahead else free_slot(range(1, self.count + 1))
            if self.slot:
                self.leave()
                return True
            self.holders = tuple(holder_of(slot_path(number)) for number in range(1, self.count + 1))
            if not self.ticket:
                self.number = 1 + max(tickets, default=0)
                self.ticket = (self.queue / f"{self.number}.lock").open("w")
                fcntl.flock(self.ticket, fcntl.LOCK_EX)
                self.ticket.write(record(self.holder))
                self.ticket.flush()
        return False

    def simulator_limit(self):
        """Return the most Simulators the run may use at once: its lane's limit on a second Mac, or else this Mac's,
        which depends on whether a run besides this one, or the holder whose slot it reuses, holds a slot now."""
        if SIMULATOR_LIMIT in os.environ:
            return int(os.environ[SIMULATOR_LIMIT])
        return self.beside if sum(map(locked, directory().glob("validation-slot-*.lock"))) > 1 else self.alone

    def hold(self):
        """Record this run as its slot's holder, for waiting runs and for nested ones, which reuse the slot."""
        number, lock = self.slot
        lock.truncate(0)
        lock.write(record(self.holder))
        lock.flush()
        os.environ[HOLDER_VARIABLE] = f"{os.getpid()}:{slot_path(number)}"

    def release(self):
        """Clear the record that hold() made, if the run still has its slot."""
        if self.slot:
            self.slot[1].truncate(0)
            os.environ.pop(HOLDER_VARIABLE, None)

    def lend(self):
        """Give the slot back, if the run took one, until retake()."""
        if self.slot:
            self.release()
            (number, self.lent), self.slot = self.slot, None
            fcntl.flock(self.lent, fcntl.LOCK_UN)
            print(f"Gave back validation slot {number} while waiting for a build slot", flush=True)

    def retake(self):
        """Take a slot again after lend(), without waiting: the first free one, or one more than the count when none is
        free or another run waits for one."""
        if not self.lent:
            return
        with (directory() / f"{QUEUE_NAME}.lock").open("a") as gate:
            fcntl.flock(gate, fcntl.LOCK_EX)
            number, lock = free_slot(itertools.count(self.count + 1 if queued_tickets(self.queue) else 1))
        # The run's steps inherit the slot by its descriptor, so the new slot takes over the old one's.
        os.dup2(lock.fileno(), self.lent.fileno(), inheritable=False)
        lock.close()
        self.slot, self.lent = (number, self.lent), None
        self.hold()
        print(f"Took validation slot {number}", flush=True)

    def leave(self):
        if not self.ticket:
            return
        # Unlink before unlocking: once unlocked, the name can pass to a later waiter's ticket, which this would delete.
        (self.queue / f"{self.number}.lock").unlink(missing_ok=True)
        self.ticket.close()
        self.ticket = self.number = None


def take(place):
    """Return the open file of the slot place takes, waiting without a time limit behind each earlier waiting run."""
    shown = None
    try:
        while not place.poll():
            holders, ahead = place.holders, place.ahead
            # Report only after releasing the queue lock, which a write to a full output pipe could otherwise hold.
            if not shown:
                lines = [f"Waiting for a validation slot ({COUNT_VARIABLE}={len(holders)}), held by:",
                         *(f"  slot {number}: {held_by(held)}" for number, held in enumerate(holders, 1))]
                lines += [queue_report(ahead)] if ahead else []
            elif all(holders) and (holders, ahead) != shown:
                # A slot that changes hands is reported once its new holder has recorded itself.
                lines = [f"Validation slot {number} is now held by {held}"
                         for number, (held, before) in enumerate(zip(holders, shown[0]), 1) if held != before]
                lines += [queue_report(ahead)] if ahead != shown[1] else []
            else:
                lines = []
            if lines:
                print(*lines, sep="\n", flush=True)
                shown = holders, ahead
            time.sleep(POLL_SECONDS)
    finally:
        place.leave()
    if shown:
        print(f"Took validation slot {place.slot[0]}", flush=True)
    return place.slot[1]


@contextmanager
def validation_slot(holder, place=None):
    """Hold a validation slot and yield its descriptor, or None for a run that needs none, as Place says.

    Takes the slot through place, when given, so a run that already waits keeps its place and a slot it took, and one
    that waits for a build slot can lend its own. Exports HOLDER_VARIABLE so that nested runs reuse the slot instead of
    waiting on it."""
    place = place or Place(holder)
    if place.reused:
        yield None
        return
    with take(place) as lock:
        place.hold()
        try:
            yield lock.fileno()
        finally:
            place.release()


def my_mac_path():
    return directory() / "my-mac-tests.lock"


def my_mac_inherited():
    try:
        held = os.fstat(int(os.environ[MY_MAC_VARIABLE]))
        lock = my_mac_path().stat()
    except (KeyError, ValueError, OSError):
        return False
    return (held.st_dev, held.st_ino) == (lock.st_dev, lock.st_ino)


def my_mac_holder():
    """Return the record of the My Mac test lock's holder, "" for one yet to record itself, or None while it's free."""
    return holder_of(my_mac_path())


@contextmanager
def my_mac_lock(holder):
    """Wait for and hold the My Mac test lock and a display-sleep assertion; yield the lock's descriptor."""
    path = my_mac_path()
    if my_mac_inherited():
        yield int(os.environ[MY_MAC_VARIABLE])
        return
    path.parent.mkdir(parents=True, exist_ok=True)
    with path.open("a+") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            lock.seek(0)
            print(f"Waiting for the My Mac test lock {path}, held by {lock.read().strip() or 'another run'}",
                  flush=True)
            fcntl.flock(lock, fcntl.LOCK_EX)
            print("Took the My Mac test lock", flush=True)
        lock.truncate(0)
        lock.write(record(holder))
        lock.flush()
        try:
            # -u wakes a display that is already off; -w keeps the assertion until this process exits.
            with subprocess.Popen(["caffeinate", "-d", "-u", "-w", str(os.getpid())],
                                  stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL) as display:
                try:
                    yield lock.fileno()
                finally:
                    display.terminate()
        finally:
            lock.truncate(0)


def try_lock(path):
    """Lock a file without waiting, returning its descriptor, which this process keeps until it exits, or None."""
    descriptor = os.open(path, os.O_RDWR | os.O_CREAT, 0o666)
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
        return descriptor
    except BlockingIOError:
        os.close(descriptor)
        return None


def hold_checkout(git_directory, what):
    """Wait while another check runs in this checkout, then hold it until this process exits; return whether it
    waited."""
    path = Path(git_directory) / CHECKOUT_LOCK
    if try_lock(path) is not None:
        return False
    started = time.monotonic()
    print(f"Waiting for the other bin/check-ios run in this checkout to finish, since both would use {what}.",
          flush=True)
    while try_lock(path) is None:
        time.sleep(POLL_SECONDS)
    print(f"The other bin/check-ios run in this checkout ended after a wait of "
          f"{(time.monotonic() - started) / 60:.1f} minutes.", flush=True)
    return True
