"""Verify App Store metadata and submission behavior with fake Apple resources."""

import json
import os
from pathlib import Path
import tempfile
import unittest

import hang_guard
import service_guard


ROOT = Path(__file__).resolve().parents[2]


class AppStoreReleaseTests(unittest.TestCase):
    def run_release(self, scenario="new", **env):
        environment = {**os.environ, "APPSTORE_SCENARIO": scenario, "PODHAVEN_APPSTORE_NOTES": "Fixed playback",
                       "ASC_KEY_PATH": "/private/key.p8", "ASC_KEY_ID": "test-key", "ASC_ISSUER_ID": "test-issuer",
                       **env}
        for name in ("APPSTORE_BUILD", "PODHAVEN_TESTFLIGHT_TIMEOUT_SECONDS"):
            if name not in env:
                environment.pop(name, None)
        result = hang_guard.run(["ruby", str(ROOT / "bin/tests/appstore_fakes.rb"),
                                 str(ROOT / "fastlane/appstore.rb")], env=environment,
                                text=True, capture_output=True)
        return result, json.loads(result.stdout)

    def writes(self, events):
        return [event for event in events if event[0].startswith("write_")]

    def test_status_is_read_only(self):
        result, events = self.run_release("status", APPSTORE_MODE="status")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.writes(events))
        self.assertTrue(any("Live App Store version: 1.0" in str(event) for event in events))
        self.assertTrue(any("570: PROCESSING" in str(event) for event in events))

    def test_status_reports_what_testflight_testers_in_everyone_have(self):
        expected = {
            "pending": ["Testers in Everyone have build 598.",
                        "Build 599 (1.1) has not reached Everyone: WAITING_FOR_BETA_REVIEW, "
                        "submitted for review 2026-12-12 21:15 PST."],
            "current": ["Testers in Everyone have build 598.", "No newer build is waiting to reach Everyone."],
            "unsubmitted": ["No iOS build is in testing for Everyone.",
                            "Build 599 (1.1) has not reached Everyone: READY_FOR_BETA_SUBMISSION."],
            "none": ["No iOS build is in testing for Everyone."],
        }
        for builds, lines in expected.items():
            with self.subTest(builds=builds):
                result, events = self.run_release("status", APPSTORE_MODE="status", APPSTORE_TESTFLIGHT=builds,
                                                  TZ="America/Los_Angeles")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertFalse(self.writes(events))
                messages = [event[1] for event in events if event[0] == "message"]
                self.assertEqual(messages[-len(lines):], lines)
                self.assertIn(["beta_groups", {"name": "Everyone", "isInternalGroup": "false"}], events)

    def test_base_reports_the_build_of_the_newest_live_version(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "base"
            result, events = self.run_release("base", APPSTORE_MODE="base", PODHAVEN_APPSTORE_NOTES="",
                                             PODHAVEN_APPSTORE_BASE_PATH=str(path))
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(path.read_text(), "581")
        self.assertIn(["versions", {"filter": {"platform": "IOS"}, "includes": "build"}], events)
        self.assertFalse(self.writes(events))
        self.assertFalse(any(event[0] in ("wait", "reviews", "builds") for event in events))

    def test_base_without_one_live_build_asks_for_notes(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "base"
            for scenario in ("base_none", "base_no_build"):
                with self.subTest(scenario=scenario):
                    result, events = self.run_release(scenario, APPSTORE_MODE="base",
                                                     PODHAVEN_APPSTORE_BASE_PATH=str(path))
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("--notes", result.stderr)
                    self.assertFalse(path.exists())
                    self.assertFalse(self.writes(events))

    def test_exact_build_creates_version_and_submits_automatically(self):
        result, events = self.run_release()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(["write_create_version", "app-id", {"versionString": "1.1", "platform": "IOS",
                                                         "releaseType": "AFTER_APPROVAL"}], events)
        self.assertIn(["write_build", "build-569"], events)
        self.assertEqual(sum(event[0] == "write_notes" for event in events), 2)
        self.assertEqual(sum(event[0] == "write_submit" for event in events), 1)
        self.assertIn("WAITING_FOR_REVIEW", events[-1][1])

    def test_explicit_build_and_existing_version_are_used(self):
        result, events = self.run_release("existing", APPSTORE_BUILD="568")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(["write_build", "build-568"], events)
        self.assertIn(["write_release_type", {"releaseType": "AFTER_APPROVAL"}], events)
        self.assertFalse(any(event[0] == "write_create_version" for event in events))

    def test_unusable_builds_and_conflicts_stop_before_writes(self):
        for scenario in ("no_build", "timeout", "expired", "internal_only", "compliance",
                         "wrong_version", "wrong_app", "wrong_build", "conflicting_version", "draft_other_items"):
            with self.subTest(scenario=scenario):
                result, events = self.run_release(scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.writes(events))

    def test_waits_for_exact_processing_build_instead_of_submitting_an_older_build(self):
        result, events = self.run_release(APPSTORE_BUILD="570")
        self.assertEqual(result.returncode, 0, result.stderr)
        wait = next(event[1] for event in events if event[0] == "wait")
        self.assertEqual(wait["app_version"], "1.1")
        self.assertEqual(wait["build_version"], "570")
        self.assertEqual(wait["poll_interval"], 30)
        self.assertEqual(wait["timeout_duration"], 7200)
        self.assertFalse(wait["select_latest"])
        self.assertIn(["write_build", "build-570"], events)
        self.assertNotIn(["write_build", "build-569"], events)

    def test_processing_wait_shares_the_testflight_timeout(self):
        result, events = self.run_release(APPSTORE_BUILD="570", PODHAVEN_TESTFLIGHT_TIMEOUT_SECONDS="14400")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(next(event[1] for event in events if event[0] == "wait")["timeout_duration"], 14400)
        result, events = self.run_release("timeout", PODHAVEN_TESTFLIGHT_TIMEOUT_SECONDS="600")
        self.assertNotEqual(result.returncode, 0)
        for text in ("1.1 (569)", "600 seconds", "upload is preserved; nothing was submitted", "rerun the same command",
                     "PODHAVEN_TESTFLIGHT_TIMEOUT_SECONDS"):
            self.assertIn(text, result.stderr)
        self.assertNotIn("BuildWatcher exceeded", result.stderr)
        self.assertFalse(self.writes(events))

    def test_an_invalid_timeout_fails_before_login(self):
        for mode in ("preflight", "submit"):
            for value in ("", "0", "1.5", "forever"):
                with self.subTest(mode=mode, value=value):
                    result, events = self.run_release(APPSTORE_MODE=mode, PODHAVEN_TESTFLIGHT_TIMEOUT_SECONDS=value)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("PODHAVEN_TESTFLIGHT_TIMEOUT_SECONDS", result.stderr)
                    self.assertEqual(events, [])

    def test_requests_use_the_api_key_only(self):
        result, events = self.run_release()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(events[0], ["token", {"key_id": "test-key", "issuer_id": "test-issuer",
                                               "filepath": "/private/key.p8"}])
        self.assertNotIn("username", next(event[1] for event in events if event[0] == "login"))
        for mode in ("status", "base", "preflight", "submit"):
            for name in ("ASC_KEY_PATH", "ASC_KEY_ID", "ASC_ISSUER_ID"):
                with self.subTest(mode=mode, missing=name):
                    result, events = self.run_release(APPSTORE_MODE=mode, PODHAVEN_APPSTORE_BASE_PATH="/dev/null",
                                                      **{name: ""})
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("need an API key", result.stderr)
                    self.assertEqual(events, [])

    def test_submission_requires_an_exact_build(self):
        result, events = self.run_release(APPSTORE_BUILD="")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.writes(events))

    def test_preflight_checks_apple_without_needing_an_uploaded_build(self):
        result, events = self.run_release("no_build", APPSTORE_MODE="preflight", APPSTORE_BUILD="")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.writes(events))
        self.assertFalse(any(event[0] in ("wait", "builds") for event in events))

    def test_preflight_rejects_pending_conflicts_and_already_released_versions(self):
        for scenario in ("conflicting_version", "draft_other_items", "already_submitted"):
            result, events = self.run_release(scenario, APPSTORE_MODE="preflight", APPSTORE_BUILD="")
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(self.writes(events))

    def test_apple_must_confirm_build_notes_and_automatic_release(self):
        for scenario in ("build_not_saved", "notes_not_saved", "release_not_saved"):
            with self.subTest(scenario=scenario):
                result, events = self.run_release(scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(any(event[0] == "write_submit" for event in events))

    def test_already_queued_submission_is_read_only(self):
        result, events = self.run_release("already_submitted")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.writes(events))
        self.assertIn("Already submitted", events[-1][1])

    def test_queued_submission_cannot_be_silently_replaced(self):
        for scenario in ("queued_different_build", "queued_different_notes"):
            result, events = self.run_release(scenario)
            self.assertNotEqual(result.returncode, 0)
            self.assertFalse(self.writes(events))

    def test_preflight_allows_replacing_one_older_version_without_writes(self):
        for scenario in ("replace_waiting", "replace_in_review", "replace_ready", "replace_draft",
                         "replace_cancelled", "replace_canceling"):
            with self.subTest(scenario=scenario):
                result, events = self.run_release(scenario, APPSTORE_MODE="preflight", APPSTORE_BUILD="")
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertFalse(self.writes(events))
                self.assertFalse(any(event[0] == "wait" for event in events))
                self.assertTrue(any("replace" in str(event).lower() for event in events))

    def test_status_does_not_replace_a_pending_version(self):
        result, events = self.run_release("replace_waiting", APPSTORE_MODE="status")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertFalse(self.writes(events))
        self.assertTrue(any("App Store 1.1" in str(event) for event in events))

    def test_replacement_cancels_and_reuses_the_older_version_after_build_validation(self):
        for scenario in ("replace_waiting", "replace_in_review", "replace_ready"):
            with self.subTest(scenario=scenario):
                result, events = self.run_release(scenario)
                self.assertEqual(result.returncode, 0, result.stderr)
                writes = self.writes(events)
                self.assertEqual(writes[:3], [["write_cancel", "old-review"], ["write_build", None],
                                             ["write_version", "old-id", "1.2"]])
                self.assertLess(next(i for i, event in enumerate(events) if event[0] == "audience"),
                                events.index(["write_cancel", "old-review"]))
                self.assertIn(["write_build", "build-569"], writes)
                self.assertIn(["write_review_item", "old-id"], writes)
                self.assertFalse(any(event[0] == "write_create_version" for event in writes))
                self.assertEqual(sum(event[0] == "write_submit" for event in writes), 1)

    def test_replacement_reuses_editable_drafts_and_waits_for_existing_cancellation(self):
        for scenario in ("replace_draft", "replace_cancelled", "replace_canceling"):
            with self.subTest(scenario=scenario):
                result, events = self.run_release(scenario)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertNotIn(["write_cancel", "old-review"], events)
                self.assertIn(["write_version", "old-id", "1.2"], events)
                self.assertIn(["write_submit"], events)

    def test_ambiguous_or_newer_pending_versions_stop_before_writes(self):
        for scenario in ("replace_newer", "replace_other_items", "replace_wrong_item", "replace_multiple_reviews",
                         "replace_multiple_versions", "replace_existing_target", "replace_missing_review"):
            for mode in ("preflight", "submit"):
                with self.subTest(scenario=scenario, mode=mode):
                    result, events = self.run_release(scenario, APPSTORE_MODE=mode)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertFalse(self.writes(events))

    def test_invalid_replacement_build_does_not_cancel_the_old_submission(self):
        result, events = self.run_release("replace_bad_build")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.writes(events))

    def test_replacement_stops_when_cancellation_is_failed_or_unconfirmed(self):
        for scenario in ("replace_cancel_failed", "replace_cancel_timeout"):
            with self.subTest(scenario=scenario):
                result, events = self.run_release(scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.writes(events), [["write_cancel", "old-review"]])

    def test_replacement_verifies_the_old_version_build_removal_and_rename(self):
        for scenario in ("replace_version_changed", "replace_detach_not_saved", "replace_rename_not_saved"):
            with self.subTest(scenario=scenario):
                result, events = self.run_release(scenario)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(["write_cancel", "old-review"], events)
                self.assertNotIn(["write_build", "build-569"], events)
                self.assertNotIn(["write_submit"], events)

    def test_replacement_retries_after_lost_cancel_detach_or_rename_responses(self):
        for phase in ("cancel", "detach", "rename"):
            with self.subTest(phase=phase):
                result, events = self.run_release("replace_" + phase + "_response_lost")
                self.assertEqual(result.returncode, 0, result.stderr)
                writes = self.writes(events)
                self.assertEqual(writes.count(["write_cancel", "old-review"]), 1)
                self.assertEqual(writes.count(["write_build", None]), 1)
                self.assertEqual(writes.count(["write_version", "old-id", "1.2"]), 1)
                self.assertEqual(writes.count(["write_submit"]), 1)

    def test_retry_reuses_existing_draft_item(self):
        result, events = self.run_release("draft_resume")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.writes(events), [["write_submit"]])

    def test_lost_response_does_not_create_duplicate_submission(self):
        result, events = self.run_release("response_lost")
        self.assertEqual(result.returncode, 0, result.stderr)
        for name in ("write_create_version", "write_create_review", "write_review_item", "write_submit"):
            self.assertEqual(sum(event[0] == name for event in events), 1)

    def test_unconfirmed_submission_times_out_with_a_failure(self):
        result, events = self.run_release("unconfirmed")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(sum(event[0] == "sleep" for event in events), 11)
        self.assertFalse(any(event[0] == "success" for event in events))


if __name__ == "__main__":
    unittest.main()
