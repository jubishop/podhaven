"""Exercise the stand-in for caffeinate that tests put on PATH."""

import os
from pathlib import Path
import subprocess
import tempfile
import time
import unittest

import fake_caffeinate
import hang_guard
import service_guard


def command(pid):
    return subprocess.check_output(["ps", "-ww", "-o", "command=", "-p", str(pid)], text=True).strip()


class FakeCaffeinateTests(unittest.TestCase):
    def test_the_stand_in_keeps_the_command_line_it_started_with(self):
        folder = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="podhaven fake caffeinate ")))
        log = folder / "log"
        fake_caffeinate.install(folder, log)
        # As bin/_my_mac_lock.py starts caffeinate: by name, waiting on its own process.
        stand_in = subprocess.Popen(["caffeinate", "-d", "-u", "-w", str(os.getpid())],
                                    env={**os.environ, "PATH": f"{folder}{os.pathsep}{os.environ['PATH']}"},
                                    stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL)
        self.addCleanup(stand_in.wait)
        self.addCleanup(stand_in.kill)
        started = command(stand_in.pid)
        deadline = time.monotonic() + hang_guard.HANG_LIMIT
        while not log.exists() or "started" not in log.read_text():
            self.assertIsNone(stand_in.poll(), "The stand-in ended before it started")
            self.assertLess(time.monotonic(), deadline, "The stand-in never recorded its start")
            time.sleep(0.01)
        self.assertEqual(command(stand_in.pid), started)
        self.assertEqual(fake_caffeinate.holders(os.getpid()), [stand_in.pid])


if __name__ == "__main__":
    unittest.main()
