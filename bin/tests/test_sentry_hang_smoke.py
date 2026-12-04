"""Validate the recovered-hang smoke's check of the layout-loop log's delivery."""

from pathlib import Path
import sys
import unittest

import service_guard

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bin"))
from _sentry_smoke import load

smoke = load("hang_smoke", ROOT / "bin/sentry-hang-smoke")


class HangSmokeTests(unittest.TestCase):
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
