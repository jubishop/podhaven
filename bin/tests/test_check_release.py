"""Run bin/check-release with stand-ins for the checks it calls."""

import json
import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

import hang_guard
import service_guard

ROOT = Path(__file__).resolve().parents[2]
# Adds its command line to the calls, and fails when it is the one to.
FAKE = """import json, os, pathlib, sys
name = pathlib.Path(sys.argv[0]).name
with open("calls", "a") as calls:
    calls.write(json.dumps([name, *sys.argv[1:]]) + "\\n")
sys.exit(3 if os.environ["FAULT"] == name else 0)
"""


class CheckReleaseTests(unittest.TestCase):
    def setUp(self):
        self.repo = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="podhaven check-release "))).resolve()
        (self.repo / "bin").mkdir()
        for name in ("check-release", "_checks.py", "_knowledge.py"):
            shutil.copy2(ROOT / "bin" / name, self.repo / "bin" / name)
        for name in ("check-ios", "check"):
            path = self.repo / "bin" / name
            path.write_text(f"#!{sys.executable}\n{hang_guard.limited(FAKE)}")
            path.chmod(0o755)

    def check(self, fault=""):
        calls = self.repo / "calls"
        calls.write_text("")
        result = hang_guard.run([str(self.repo / "bin/check-release")], text=True, capture_output=True,
                                env={**os.environ, "FAULT": fault, "PYTHONDONTWRITEBYTECODE": "1"})
        return result, [json.loads(line) for line in calls.read_text().splitlines()]

    def test_every_ui_test_runs_before_the_landing_check_that_would_leave_some_out(self):
        result, calls = self.check()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(calls, [["check-ios", "--reuse"], ["check", "--full"]])

    def test_a_failed_check_fails_the_release(self):
        for fault, ran in (("check-ios", 1), ("check", 2)):
            with self.subTest(fault):
                result, calls = self.check(fault)
                self.assertEqual(result.returncode, 1, result.stderr)
                self.assertIn("failed with status 3", result.stderr)
                self.assertEqual(len(calls), ran)


if __name__ == "__main__":
    unittest.main()
