"""Validate the recovered-hang smoke's Sentry API and evidence helpers."""

import json
import os
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

import service_guard

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bin"))
import _sentry_smoke

smoke = _sentry_smoke.load("hang_smoke", ROOT / "bin/sentry-hang-smoke")


class HangSmokeTests(unittest.TestCase):
    def test_api_unwraps_current_cli_response_and_rejects_failures(self):
        response = {"status": 200, "statusText": "OK", "body": {"entries": []}}
        with patch.object(_sentry_smoke, "command", return_value=json.dumps(response)):
            self.assertEqual(smoke.api("test/"), {"entries": []})
        response = {"status": 403, "statusText": "Forbidden", "body": {"detail": "denied"}}
        with patch.object(_sentry_smoke, "command", return_value=json.dumps(response)):
            with self.assertRaises(RuntimeError):
                smoke.api("test/")

    def test_new_runs_prune_older_evidence_and_keep_other_entries(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / ".cache/sentry-hang-smoke"
            other = ["DerivedData", "HangProbe.xcodeproj"]
            seeded = [f"{index:032x}" for index in range(5)]
            for index, name in enumerate([*other, *seeded]):
                (output / name).mkdir(parents=True)
                os.utime(output / name, ns=((index + 1) * 10**9,) * 2)
            (output / "notes.txt").write_text("keep")
            other.append("notes.txt")
            run, evidence = smoke.start_run(output)
            self.assertEqual(evidence, output / run)
            self.assertTrue(evidence.is_dir())
            self.assertEqual({path.name for path in output.iterdir()}, {*other, *seeded[-2:], run})
            later, _ = smoke.start_run(output)
            self.assertEqual({path.name for path in output.iterdir()}, {*other, seeded[-1], run, later})

    def test_loop_delivery_requires_the_fields_while_the_main_thread_stays_blocked(self):
        fields = {"layoutLoop.role": "root", "layoutLoop.tab": "settings", "layoutLoop.stackDepth": "0",
                  "layoutLoop.changes": "20", "layoutLoop.elapsedMs": "4",
                  "layoutLoop.geometries": "402x874 safe(62,0,34,0) | 402x874 safe(112,0,34,0)"}
        detection = {"timestamp": 1_000, "metadata": fields}
        hang = [{"timestamp": 1_010}, {"timestamp": 1_020}, {"timestamp": 21_020}]

        def logged(observed_ms, **changes):
            return [dict(fields, observed_timestamp=str(observed_ms * 1_000_000), **changes)]

        self.assertEqual(smoke.verify_loop_delivery(logged(7_000), detection, hang),
                         {"msAfterHangStart": 5_990, "msBeforeHangEnd": 14_020})
        for observed in (1_005, 21_020, 30_000):
            with self.assertRaisesRegex(AssertionError, "main thread stayed blocked"):
                smoke.verify_loop_delivery(logged(observed), detection, hang)
        with self.assertRaisesRegex(AssertionError, "lacks the detection's fields"):
            smoke.verify_loop_delivery(logged(7_000, **{"layoutLoop.geometries": None}), detection, hang)
        with self.assertRaisesRegex(AssertionError, "found 2"):
            smoke.verify_loop_delivery(logged(7_000) * 2, detection, hang)


if __name__ == "__main__":
    unittest.main()
