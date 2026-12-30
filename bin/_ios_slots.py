"""The Mac-wide validation slots and My Mac test lock, and the per-checkout lock, that bin/check-ios and bin/test-ios
take.

Validation slots limit how many heavy iOS checks do their work at once across every ios-app adopter, checkout, and
session on this Mac, since they share its cores. Each slot is an advisory file lock, so the system frees a slot when
its holder exits or is killed. Waiting runs take free slots in the order they began waiting, but for a ship-issues
run's, as Place.join says: each holds the lock on a numbered ticket in the queue the same way, so a waiter that exits or
is killed leaves the queue at once. A run inside a slot's live holder, as one command another starts, reuses its slot,
and one in a lane of a second Mac takes none. The slots also tell a check whether another shares the Mac, which decides
how many Simulators it may run at once.

A run that waits for a build slot, through _ios_build_slot.held() with its Place, gives its slot back meanwhile, since
it does no work. Once it has the build slot, it takes a validation slot again without waiting, adding one when it finds
none to take: other runs may hold theirs while they wait for the build slot it has, so waiting could deadlock.

The My Mac test lock serializes tests on My Mac, with the display kept awake: a second xcodebuild test that installs
a test host kills the host of a run already in progress, and UIKit on the Mac sends every scene to the background
while the displays sleep, which fails hosted tests. Take a validation slot, and the build slot for whatever the run
builds or tests, before the lock, never while holding it, so runs that need them can't deadlock.

The checkout lock keeps two runs of those commands in one checkout from sharing its derived data. It lives in the
checkout's own Git directory, so runs in other worktrees don't wait for it.
"""

from contextlib import contextmanager, suppress
from datetime import datetime
import fcntl
import itertools
import os
from pathlib import Path
import re
import subprocess
import time
from typing import NamedTuple

import _ios_build_slot as build_slot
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
# The lines that say what a run does for a ship-issues run, as the build wrapper prints them and a ticket records them.
SHIP_RUN_FIELD = "ship-issues-run"
WORKER_FIELD = "worker"
# The line of a ticket that says when its run joined the queue, in seconds since the epoch.
JOINED_FIELD = "joined"
# How long a ship-issues run's landings may go ahead of a worker's run. Without a limit, a ship-issues run with steady
# landings could hold a worker back for hours, as one did in the build wrapper's line, for which jubishop/zshrc#1190
# sets the same limit.
PASSED_SECONDS = 60 * 60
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


class Part(NamedTuple):
    """What a run does for a ship-issues run."""

    ship_run: str  # that run's state file
    worker: str | None  # the worker whose run it is, or None for a landing's


class Ticket(NamedTuple):
    """A live waiting run's ticket."""

    number: int
    inode: int
    part: Part | None
    joined: float  # when the run joined the queue, or 0 if a ticket from an older copy of this file doesn't say


def fields_in(text):
    """Return the lines of a ticket, or of what the build wrapper printed, as each one's first word and the rest."""
    return dict(line.split(" ", 1) for line in text.splitlines() if " " in line)


def part_in(fields):
    """Return the Part that these fields give, or None."""
    return Part(fields[SHIP_RUN_FIELD], fields.get(WORKER_FIELD)) if SHIP_RUN_FIELD in fields else None


@contextmanager
def queue_lock():
    """Hold the lock that each look at the queue, and each change to it, takes, first making the queue when missing."""
    (directory() / QUEUE_NAME).mkdir(parents=True, exist_ok=True)
    with (directory() / f"{QUEUE_NAME}.lock").open("a") as gate:
        fcntl.flock(gate, fcntl.LOCK_EX)
        yield


def queued_tickets(queue):
    """Return the tickets that live waiting runs hold, deleting the files of the others."""
    tickets = []
    for path in queue.iterdir():
        match = TICKET_NAME.fullmatch(path.name)
        if not match:
            continue
        if not locked(path):
            path.unlink(missing_ok=True)
            continue
        # A run that leaves without the queue's lock, as a load test does, can be gone by now.
        with suppress(FileNotFoundError):
            inode, fields = path.stat().st_ino, fields_in(path.read_text(errors="replace"))
            tickets.append(Ticket(int(match[1]), inode, part_in(fields), float(fields.get(JOINED_FIELD, 0))))
    return tickets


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
        # What the run does for a ship-issues run, once it has had to wait and asked.
        self.part, self.asked = None, False
        self.holders, self.ahead = (), 0

    def poll(self):
        """Return whether the run holds its slot, in self.slot, or needs none, taking a free one unless a live run waits
        ahead of it. Otherwise hold a place in the queue, as join() gives one, and record each slot's holder in
        self.holders and the number of runs waiting ahead in self.ahead."""
        if self.reused or self.slot:
            return True
        if self.look():
            return True
        if not self.asked:
            # Not under the queue's lock, which would hold every other run up meanwhile, so then look for a slot again.
            self.part, self.asked = part_in(fields_in(build_slot.part(os.environ))), True
            return self.look()
        return False

    def look(self):
        """Take a free slot, unless a live run waits ahead, and return whether the run did. Otherwise join the queue, once
        the run knows its part."""
        with queue_lock():
            tickets = queued_tickets(self.queue)
            self.find(tickets)
            self.slot = None if self.ahead else free_slot(range(1, self.count + 1))
            if self.slot:
                self.drop_ticket()
                return True
            self.holders = tuple(holder_of(slot_path(number)) for number in range(1, self.count + 1))
            if self.asked and not self.ticket:
                self.join(tickets)
                self.find(queued_tickets(self.queue))
        return False

    def find(self, tickets):
        """Find the run's number among these tickets by its own ticket's file, which a landing that joined may have
        renamed, and count the runs ahead: every other one while it has no ticket. Needs the queue's lock."""
        own = self.ticket and os.fstat(self.ticket.fileno()).st_ino
        self.number = next((ticket.number for ticket in tickets if ticket.inode == own), None)
        if self.ticket and not self.number:
            # Something deleted the file, as clearing the cache does. No other run sees a place without one, so this run
            # has none, and joins again.
            self.ticket.close()
            self.ticket = None
        self.ahead = sum(self.number is None or ticket.number < self.number for ticket in tickets)

    def ticket_path(self, number):
        return self.queue / f"{number}.lock"

    def join(self, tickets):
        """Take a place behind every run in the queue, whose tickets these are. A ship-issues run's landing takes the first
        place of its own workers that joined up to PASSED_SECONDS ago instead, and each of them the next one's, the last
        of them the one at the back. A worker's run takes none while another of that worker's has one. So a landing
        rarely stands behind its own run's work, its workers keep their order, each one's wait has an end however many
        landings join, and no other run waits longer. Needs the queue's lock."""
        number = 1 + max((ticket.number for ticket in tickets), default=0)
        now = time.time()
        text = f"{record(self.holder)}{JOINED_FIELD} {now:.3f}\n"
        if self.part:
            workers = [ticket for ticket in tickets
                       if ticket.part and ticket.part.ship_run == self.part.ship_run and ticket.part.worker]
            if self.part.worker in [ticket.part.worker for ticket in workers]:
                return
            if not self.part.worker:
                passed = [ticket.number for ticket in workers if now - ticket.joined <= PASSED_SECONDS]
                # From the back, so that none takes the name of another's ticket. Each run goes on holding its own
                # ticket's lock, and find() tells it where that is. A renamed ticket still says when its run joined.
                for place in sorted(passed, reverse=True):
                    self.ticket_path(place).rename(self.ticket_path(number))
                    number = place
            text += f"{SHIP_RUN_FIELD} {self.part.ship_run}\n"
            if self.part.worker:
                text += f"{WORKER_FIELD} {self.part.worker}\n"
        self.ticket = self.ticket_path(number).open("w")
        fcntl.flock(self.ticket, fcntl.LOCK_EX)
        self.ticket.write(text)
        self.ticket.flush()

    def queue_report(self):
        """Say where the last look found the run in the queue."""
        runs = f"{self.ahead} waiting run{'s' if self.ahead > 1 else ''}"
        if not self.ticket:
            return f"Behind {runs}, whose queue it joins once its worker's earlier run leaves it"
        return f"Queued behind {runs}" if self.ahead else "Next in line for a validation slot"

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
        with queue_lock():
            number, lock = free_slot(itertools.count(self.count + 1 if queued_tickets(self.queue) else 1))
        # The run's steps inherit the slot by its descriptor, so the new slot takes over the old one's.
        os.dup2(lock.fileno(), self.lent.fileno(), inheritable=False)
        lock.close()
        self.slot, self.lent = (number, self.lent), None
        self.hold()
        print(f"Took validation slot {number}", flush=True)

    def drop_ticket(self):
        """Leave the queue, if the run is in it. Needs the queue's lock, and the number that find() just found."""
        if self.ticket:
            self.ticket_path(self.number).unlink()
            self.ticket.close()
            self.ticket = self.number = None

    def leave(self):
        if self.ticket:
            with queue_lock():
                self.find(queued_tickets(self.queue))
                self.drop_ticket()


def take(place):
    """Return the open file of the slot place takes, waiting without a time limit behind each run ahead in the queue."""
    shown = None
    try:
        while not place.poll():
            holders, report = place.holders, place.queue_report()
            # Report only after releasing the queue lock, which a write to a full output pipe could otherwise hold.
            if not shown:
                lines = [f"Waiting for a validation slot ({COUNT_VARIABLE}={len(holders)}), held by:",
                         *(f"  slot {number}: {held_by(held)}" for number, held in enumerate(holders, 1))]
                lines += [report] if place.ahead else []
            elif all(holders) and (holders, report) != shown:
                # A slot that changes hands is reported once its new holder has recorded itself.
                lines = [f"Validation slot {number} is now held by {held}"
                         for number, (held, before) in enumerate(zip(holders, shown[0]), 1) if held != before]
                lines += [report] if report != shown[1] else []
            else:
                lines = []
            if lines:
                print(*lines, sep="\n", flush=True)
                shown = holders, report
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


def try_checkout(git_directory):
    """Hold this checkout until this process exits, unless another run does, and return the lock's descriptor or None."""
    return try_lock(Path(git_directory) / CHECKOUT_LOCK)


def wait_for_checkout(git_directory, what):
    """Hold this checkout as try_checkout() does, first waiting while another run does. Return the lock's descriptor and
    whether it waited."""
    descriptor = try_checkout(git_directory)
    if descriptor is not None:
        return descriptor, False
    started = time.monotonic()
    print(f"Waiting for the other run in this checkout to finish, since both would use {what}.", flush=True)
    while (descriptor := try_checkout(git_directory)) is None:
        time.sleep(POLL_SECONDS)
    print(f"The other run in this checkout ended after a wait of {(time.monotonic() - started) / 60:.1f} minutes.",
          flush=True)
    return descriptor, True


def hold_checkout(git_directory, what):
    """Hold this checkout as wait_for_checkout() does, and return whether it waited."""
    return wait_for_checkout(git_directory, what)[1]
