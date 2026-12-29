"""Check the Siri request smoke verifier against controlled log rows."""

from pathlib import Path
import sys
import unittest

import service_guard

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bin"))
from _sentry_smoke import load

smoke = load("siri_request_smoke", ROOT / "bin/sentry-siri-request-smoke")

SOURCE = {"gitCommitHash": "abc1234"}
RUN = "0123456789abcdef"
PLAYED = {
    "sentry.item_id": "f" * 32,
    "message": "siriRequest route=appIntents outcome=played matches=1 queue=now launchedApp=false "
               "launchToPlayMs=unknown durationMs=812 appState=active protectedData=true carPlay=false "
               "otherRoute=none deferred=false build=600 startedAt=2026-12-28T15:04:05.678Z",
    "severity": "info",
    "category": "SiriRequests",
    "subsystem": "Siri",
    "version": "1.8",
    "buildNumber": "600",
    "gitCommitHash": "abc1234",
    "logSessionID": "E90F8D1A-9523-4F6D-95F5-FB62E9001F6C",
    "sentry.environment": "diagnostics-issue-1348",
    "diagnostic-run": RUN,
}


def changed(row, before, after):
    assert before in row["message"]
    return dict(row, message=row["message"].replace(before, after))


MISSED = changed(PLAYED, "outcome=played matches=1", "outcome=noMatch matches=0")


class SiriRequestSmokeTests(unittest.TestCase):
    def verify(self, rows):
        return smoke.verify(rows, SOURCE, RUN)

    def test_accepts_one_record_of_each_request(self):
        result = self.verify([MISSED, PLAYED, dict(PLAYED, message="controlled session ready", severity="debug")])
        self.assertEqual(result["requests"]["played"]["durationMs"], "812")
        self.assertEqual(result["sessionID"], PLAYED["logSessionID"])

    def test_rejects_private_metadata_in_any_run_log(self):
        leaked = dict(PLAYED, message="Private Sentinel Episode")
        with self.assertRaisesRegex(AssertionError, "private media metadata"):
            self.verify([PLAYED, MISSED, leaked])

    def test_rejects_missing_duplicate_or_mismatched_records(self):
        cases = [
            [],
            [PLAYED],
            [PLAYED, PLAYED],
            [PLAYED, MISSED, MISSED],
            [PLAYED, dict(MISSED, gitCommitHash="other")],
            [PLAYED, dict(MISSED, severity="warn")],
            [PLAYED, dict(MISSED, buildNumber="601")],
            [PLAYED, changed(MISSED, "matches=0", "matches=2")],
            [PLAYED, changed(MISSED, "route=appIntents", "route=sirikitApp")],
            [PLAYED, changed(MISSED, "carPlay=false ", "")],
            [PLAYED, changed(MISSED, "deferred=false", "title=Show deferred=false")],
        ]
        for rows in cases:
            with self.subTest(rows=rows), self.assertRaises(AssertionError):
                self.verify(rows)


if __name__ == "__main__":
    unittest.main()
