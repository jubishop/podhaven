"""What PodHaven's My Mac tests leave in their test host's container.

bin/_swift_phases.py calls this on this Mac. When bin/check-ios ran its tests on the second Mac, it instead sends this
file over SSH to /usr/bin/python3 -c there with the arguments START END, so this runs under Python 3.9 and imports only
the standard library. Run that way, it removes the finished coverage directories, then prints left()'s result as JSON.

Keep every rule for which files count as left here, since a recorded finding of none holds only for this file's
content."""

import calendar
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import time

TEST_HOST = "com.artisanalsoftware.PodHaven.debug"
# The system, not the tests, keeps these in the test host's temporary directory.
SYSTEM_ENTRIES = {"TemporaryItems", f"{TEST_HOST}.savedState"}
# Xcode names the directory where each run's test host writes coverage profiles with
# ProcessInfo.globallyUniqueString, which holds the pid of the process that made it.
COVERAGE_DIRECTORY = re.compile(r"[0-9A-F]{8}(?:-[0-9A-F]{4}){3}-[0-9A-F]{12}-(\d+)-[0-9A-F]{16}")


def container():
    """Return the test host's data folder, or None."""
    for metadata in (Path.home() / "Library/Containers").glob("*/.com.apple.containermanagerd.metadata.plist"):
        try:
            with metadata.open("rb") as stream:
                identity = plistlib.load(stream)
        except (OSError, ValueError):
            continue
        if isinstance(identity, dict) and identity.get("MCMMetadataIdentifier") == TEST_HOST:
            return metadata.parent / "Data"
    return None


def remove_finished_coverage_directories():
    """Remove each coverage directory in the test host's container once the process that made it ends."""
    data = container()
    if data is None or not data.is_dir():
        return
    directories = [(entry, int(match[1])) for entry in os.scandir(data)
                   if (match := COVERAGE_DIRECTORY.fullmatch(entry.name)) and entry.is_dir(follow_symlinks=False)]
    if not directories:
        return
    # List processes after the directories, so every maker that is still alive appears.
    started = {}
    for line in subprocess.check_output(["ps", "-A", "-o", "pid=,lstart="], universal_newlines=True,
                                        env={**os.environ, "TZ": "UTC0", "LC_ALL": "C"}).splitlines():
        pid, start = line.split(None, 1)
        started[int(pid)] = calendar.timegm(time.strptime(" ".join(start.split()), "%a %b %d %H:%M:%S %Y"))
    for entry, pid in directories:
        # A process that started after the directory reuses the pid of the one that made it.
        if pid not in started or started[pid] > entry.stat(follow_symlinks=False).st_birthtime:
            shutil.rmtree(entry.path)


def tests_window(evidence):
    """Return the start and finish times, by the clock of the Mac that ran them, of the My Mac tests whose files count
    for the bin/check-ios pass with this evidence folder."""
    # bin/check-swift-results keeps the summary it read here. Before a rerun, something killed the first run's test
    # host, which then couldn't remove its files, such as a download's, so only what the rerun left counts.
    first, rerun = (Path(evidence) / f"{run}-My-Mac.validation/summary.json" for run in ("Tests", "Rerun"))
    summary = json.loads((rerun if rerun.exists() else first).read_text())
    return summary["startTime"], summary["finishTime"]


def left(start, end):
    """Return the test host's temporary directory and the names of the entries tests made there from start to end, in
    seconds since the epoch, or None without a container. The tests held the My Mac test lock from start to end, so no
    other checkout's tests made them."""
    data = container()
    if data is None:
        return None
    folder = data / "tmp"
    return [str(folder), sorted(entry.name for entry in (os.scandir(folder) if folder.is_dir() else ())
                                if entry.name not in SYSTEM_ENTRIES
                                and start <= entry.stat(follow_symlinks=False).st_birthtime <= end)]


if __name__ == "__main__":
    remove_finished_coverage_directories()
    print(json.dumps(left(*map(float, sys.argv[1:]))))
