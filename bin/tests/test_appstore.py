"""Exercise the release command with real Git and fake external services."""

import fcntl
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

import hang_guard
from local_validation_fixture import FAKE as GATE_FAKE, install_gate
import service_guard


ROOT = Path(__file__).resolve().parents[2]
DEBUG_IDS = {"PodHaven": "3C5915DE-7C22-3FE4-A33B-1713DAB1B100",
             "PodHavenWidget": "89ED1475-650C-372C-88DC-12E70E9D9360"}
FAKE = r'''
import json, os, pathlib, re, sys, tempfile
base = pathlib.Path(os.environ['APPSTORE_FIXTURE'])
name, args = pathlib.Path(sys.argv[0]).name, sys.argv[1:]
with (base / 'events').open('a') as stream:
    stream.write(json.dumps([name, args, os.environ.get('PODHAVEN_APPSTORE_NOTES'),
                             os.environ.get('ASC_KEY_PATH')]) + '\n')
if name == 'fastlane' and args[0] == 'distribute_testflight':
    if 'base:true' in args:
        pathlib.Path(os.environ['PODHAVEN_TESTFLIGHT_BASE_PATH']).write_text(os.environ.get('TESTED_BUILD', '569'))
        if os.environ.get('PODHAVEN_TESTFLIGHT_PENDING_PATH'):
            pathlib.Path(os.environ['PODHAVEN_TESTFLIGHT_PENDING_PATH']).write_text(os.environ.get('PENDING_BUILD', ''))
elif name == 'fastlane':
    mode = next(arg.split(':', 1)[1] for arg in args if arg.startswith('mode:'))
    if os.environ.get('APPSTORE_FAIL_PHASE') == mode:
        print('Apple failure during ' + mode, file=sys.stderr)
        sys.exit(23)
    if mode == 'base':
        pathlib.Path(os.environ['PODHAVEN_APPSTORE_BASE_PATH']).write_text(os.environ.get('LIVE_BUILD', '569'))
    print('Confirmed ' + mode)
elif name == 'xcodebuild':
    if '-showdestinations' in args:
        print('{ platform:iOS Simulator, OS:26.5, name:iPhone 17 }')
    elif '-showBuildSettings' in args:
        source = (base / 'repo/PodHaven.xcodeproj/project.pbxproj').read_text()
        print('    MARKETING_VERSION = ' + re.search(r'MARKETING_VERSION = ([^;]+);', source)[1])
    elif 'archive' in args:
        app = pathlib.Path(args[args.index('-archivePath') + 1]) / 'Products/Applications/PodHaven.app'
        for binary_name, debug_id in json.loads(os.environ['APPSTORE_DEBUG_IDS']).items():
            binary = (app / binary_name if binary_name == 'PodHaven'
                      else app / 'PlugIns' / (binary_name + '.appex') / binary_name)
            binary.parent.mkdir(parents=True, exist_ok=True)
            binary.write_text(debug_id)
        if os.environ.get('CHANGE_DURING_ARCHIVE'):
            (base / 'repo/PodHaven.xcodeproj/project.pbxproj').write_text('changed during archive')
    elif '-exportArchive' in args and os.environ.get('FAIL_UPLOAD'):
        sys.exit(42)
elif name == 'dwarfdump':
    for path in args[1:]:
        print('UUID: ' + pathlib.Path(path).read_text() + ' (arm64) ' + path)
elif name == 'sentry':
    if args[:1] == ['api']:
        debug_id = args[1].split('?query=')[1]
        print(json.dumps([{'debugId': debug_id, 'data': {'type': 'dbg', 'features': ['debug']}}]))
elif name == 'llm':
    log = sys.stdin.read()
    if '-s' in args and 'developer' in args[args.index('-s') + 1]:
        print('Untested work summary')
    elif '-s' in args and 'App Store' in args[args.index('-s') + 1]:
        with (base / 'notes-input').open('a') as stream:
            stream.write(log)
        print(os.environ.get('LLM_OUTPUT', 'Generated public notes'))
    else:
        print('Generated release notes')
elif name == 'xcbeautify':
    print(sys.stdin.read(), end='')
elif name == 'mktemp' and '-d' not in args:
    descriptor, path = tempfile.mkstemp(dir=base)
    os.close(descriptor)
    print(path)
elif name == 'mktemp':
    path = base / 'logs'
    path.mkdir(exist_ok=True)
    print(path)
elif name == 'gh':
    releases = base / 'releases'
    created = releases.read_text().split() if releases.exists() else []
    if args[:2] == ['release', 'view'] and args[2] not in created:
        sys.exit('release not found')
    if args[:2] == ['release', 'create']:
        releases.write_text(' '.join(created + [args[2]]))
    if args[:2] == ['release', 'create'] and os.environ.get('CORRUPT_RECEIPT'):
        (base / 'repo/.git/podhaven-last-upload').write_text('v9.9b999\n')
elif name == 'rm':
    pass
else:
    raise SystemExit('Unexpected command: ' + name)
'''


class AppStoreCommandTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="podhaven appstore ")
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name).resolve()
        self.repo = self.base / "repo"
        (self.repo / "bin").mkdir(parents=True)
        (self.repo / "PodHaven.xcodeproj").mkdir()
        self.project = self.repo / "PodHaven.xcodeproj/project.pbxproj"
        self.project.write_text("\tMARKETING_VERSION = 1.0.1;\n\tOTHER = keep;\n")
        for name in ("appstore", "_release_lock.py", "version", "deploy.sh", "release-notes"):
            shutil.copy2(ROOT / "bin" / name, self.repo / "bin" / name)
        (self.repo / "bin/shipit").symlink_to("deploy.sh")
        commands = self.base / "commands"
        home = install_gate(self.repo, commands)
        with (self.repo / ".gitignore").open("a") as ignored:
            ignored.write("build/\n")
        for name in ("fastlane", "xcodebuild", "llm", "xcbeautify", "mktemp", "gh", "rm", "sentry", "dwarfdump"):
            path = commands / name
            source = FAKE
            if name == "xcodebuild":
                source = ("import sys\nif '-version' in sys.argv or ({'test', '-showBuildSettings'} & set(sys.argv)"
                          " and 'platform=macOS,name=My Mac' in sys.argv):\n    exec("
                          + repr(GATE_FAKE) + ")\nelse:\n    exec(" + repr(FAKE) + ")\n")
            path.write_text(f"#!{sys.executable}\n" + source)
            path.chmod(0o755)
        self.env = {**os.environ, "PATH": str(commands) + os.pathsep + os.environ["PATH"],
                    "APPSTORE_FIXTURE": str(self.base), "TEST_ALL_FIXTURE": str(self.base), "GIT_CONFIG_NOSYSTEM": "1",
                    "APPSTORE_DEBUG_IDS": json.dumps(DEBUG_IDS),
                    "GIT_CONFIG_GLOBAL": os.devnull, "HOME": str(home)}
        for key in ("PODHAVEN_APPSTORE_NOTES", "GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE",
                    "PODHAVEN_RELEASE_LOCK_FD", "PODHAVEN_RELEASE_LOCK_PID"):
            self.env.pop(key, None)
        (self.base / "AuthKey.p8").write_text("fake key")
        self.env.update(ASC_KEY_PATH=str(self.base / "AuthKey.p8"), ASC_KEY_ID="key", ASC_ISSUER_ID="issuer")
        self.git("init", "-b", "main")
        self.git("config", "user.name", "Release Test")
        self.git("config", "user.email", "release@example.invalid")
        self.git("add", ".")
        self.git("commit", "-m", "Initial fixture")
        self.git("tag", "-a", "v1.0.1b569", "-m", "Previous build")
        remote = self.base / "remote.git"
        self.git("init", "--bare", str(remote))
        self.git("remote", "add", "origin", str(remote))
        self.git("push", "-u", "origin", "main")
        self.initial = self.git("rev-parse", "HEAD")

    def git(self, *args):
        return subprocess.check_output(["git", "-C", str(self.repo), *args], env=self.env,
                                       stderr=subprocess.PIPE, text=True).strip()

    def run_command(self, *args, **env):
        return hang_guard.run([sys.executable, str(self.repo / "bin/appstore"), *args],
                              cwd=self.base, env={**self.env, **env}, text=True,
                              capture_output=True)

    def events(self, name=None):
        path = self.base / "events"
        events = [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []
        return [event for event in events if name is None or event[0] == name]

    def gate_runs(self):
        path = self.base / "gate-events"
        events = [json.loads(line) for line in path.read_text().splitlines()] if path.exists() else []
        return [args for name, args in events if name == "xcodebuild" and "test" in args]

    def test_failed_local_tests_prevent_automatic_version_push_and_upload(self):
        result = self.run_command("--notes", "Fixes", TEST_SKIPPED="1")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertEqual(self.git("rev-parse", "origin/main"), self.initial)
        self.assertEqual(self.git("rev-list", "--count", "HEAD"), "2")
        self.assertFalse(any("-exportArchive" in event[1] for event in self.events("xcodebuild")))
        self.assertEqual(len(self.gate_runs()), 1)
        result = self.run_command("--notes", "Fixes")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.git("rev-list", "--count", "HEAD"), "2")
        runs = self.gate_runs()
        self.assertEqual(len(runs), 5)
        self.assertIn("-skip-testing:PodHavenTests/SiriLargeCatalogTests", runs[1])
        self.assertIn("-skip-testing:PodHavenTests/OPMLLargeImportTests", runs[1])
        self.assertIn("-only-testing:PodHavenTests/QueueTests", runs[2])
        self.assertIn("-only-testing:PodHavenTests/SiriLargeCatalogTests", runs[3])
        self.assertIn("-only-testing:PodHavenTests/OPMLLargeImportTests", runs[4])
        shutil.rmtree(self.repo / ".cache/test-all")
        result = self.run_command("--notes", "Fixes", TEST_BUILD_FAILURE="1")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.gate_runs(), runs)

    def test_fresh_versioned_upload_requires_full_gate(self):
        (self.repo / "change.txt").write_text("New release work")
        self.git("add", "change.txt")
        self.git("commit", "-m", "New work")
        self.git("push")
        result = hang_guard.run([str(self.repo / "bin/shipit")], cwd=self.repo,
                                env={**self.env, "TEST_MACRO_WARNING": "1"},
                                text=True, capture_output=True)
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertFalse(any("archive" in event[1] or "-exportArchive" in event[1]
                             for event in self.events("xcodebuild")))
        self.assertFalse(self.events("llm"))

    def test_checkout_changes_during_archive_prevent_upload(self):
        result = self.run_command("--notes", "Fixes", CHANGE_DURING_ARCHIVE="1")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertTrue(any("archive" in event[1] for event in self.events("xcodebuild")))
        self.assertFalse(any("-exportArchive" in event[1] for event in self.events("xcodebuild")))
        self.assertFalse(any("mode:submit" in event[1] for event in self.events("fastlane")))

    def test_unsupported_tools_stop_before_apple_or_version_changes(self):
        result = self.run_command("--notes", "Fixes", TEST_XCODE_VERSION="26.5")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("Xcode 27+", result.stderr)
        self.assertFalse(self.events("fastlane"))
        self.assertEqual(self.git("rev-parse", "HEAD"), self.initial)

    def test_status_is_read_only_for_current_version(self):
        result = self.run_command("--status", PODHAVEN_APPSTORE_NOTES="stale inherited text")
        self.assertEqual(result.returncode, 0, result.stderr)
        event = self.events("fastlane")[0]
        self.assertEqual(event[1], ["manage_appstore", "mode:status", "version:1.0.1"])
        self.assertIsNone(event[2])
        self.assertEqual(self.git("rev-parse", "HEAD"), self.initial)
        self.assertFalse(self.git("status", "--porcelain"))
        self.assertFalse((self.base / "gate-events").exists())

    def commit_app_change(self, message, tested=True):
        source = self.repo / "PodHaven/Player.swift"
        source.parent.mkdir(exist_ok=True)
        source.write_text((source.read_text() if source.exists() else "") + message + "\n")
        self.git("add", ".")
        self.git("commit", "-m", message)
        self.git("push")
        if tested:
            self.git("tag", "-f", "-a", "v1.0.2b100", "-m", "Build in testing")
            self.env["TESTED_BUILD"] = "100"

    def test_app_changes_testers_lack_stop_before_any_change(self):
        for args in ((), ("--notes", "Public notes")):
            with self.subTest(args=args):
                self.setUp()
                self.commit_app_change("Fix CarPlay skipping", tested=False)
                head = self.git("rev-parse", "HEAD")
                result = self.run_command(*args)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("Testers in Everyone don't have 1 app commit yet", result.stderr)
                self.assertIn("Fix CarPlay skipping", result.stderr)
                self.assertIn("Run testflight first", result.stderr)
                self.assertNotIn("newer build", result.stderr)
                self.assertNotIn("Retry the same command", result.stderr)
                self.assertEqual(self.git("rev-parse", "HEAD"), head)
                self.assertFalse(self.events("xcodebuild"))
                self.assertFalse(any("mode:preflight" in call[1] for call in self.events("fastlane")))
                self.assertFalse((self.base / "notes-input").exists())

    def test_report_names_a_newer_build_waiting_for_beta_review(self):
        self.commit_app_change("Fix CarPlay skipping", tested=False)
        self.git("tag", "-a", "v1.0.2b570", "-m", "Waiting build")
        pending = json.dumps({"build": "570", "version": "1.0.2", "state": "WAITING_FOR_BETA_REVIEW",
                              "submitted": "2026-11-02T16:52:25-08:00"})
        result = self.run_command("--notes", "Public notes", PENDING_BUILD=pending, TZ="America/Los_Angeles")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("A newer build, 570 (1.0.2), hasn't reached them: Apple lists it as waiting for beta review.",
                      result.stderr)
        self.assertIn("It was submitted for review Nov 2, 2026", result.stderr)
        self.assertIn("Wait for Apple's beta review of build 570", result.stderr)
        self.assertEqual(self.git("rev-parse", "HEAD"), self.git("rev-parse", "v1.0.2b570^{commit}"))
        self.assertFalse(any("mode:preflight" in call[1] for call in self.events("fastlane")))

    def test_release_without_a_build_in_testing_stops(self):
        result = self.run_command("--notes", "Public notes", TESTED_BUILD="")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Run testflight first", result.stderr)
        self.assertEqual(self.git("rev-parse", "HEAD"), self.initial)
        self.assertFalse(self.events("xcodebuild"))

    def test_default_release_generates_notes_since_the_live_build(self):
        self.commit_app_change("Fix CarPlay skipping")
        result = self.run_command()
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.events("fastlane")
        self.assertEqual(calls[0][1], ["distribute_testflight", "base:true"])
        calls = [call for call in calls if call[1][0] == "manage_appstore"]
        self.assertIn("mode:base", calls[0][1])
        self.assertTrue(all(call[2] == "Generated public notes" for call in calls[1:]))
        self.assertIn("version:1.1", calls[-1][1])
        self.assertIn("Fix CarPlay skipping", (self.base / "notes-input").read_text())

    def test_release_without_app_changes_uses_fixed_notes(self):
        result = self.run_command("--release", "2")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("version:2", self.events("fastlane")[-1][1])
        self.assertEqual(self.events("fastlane")[-1][2], "• Behind-the-scenes stability and performance improvements.")
        self.assertFalse((self.base / "notes-input").exists())

    def test_unusable_generated_notes_stop_before_changes(self):
        for case, env in (("blank", {"LLM_OUTPUT": "  "}), ("long", {"LLM_OUTPUT": "a" * 4001}),
                          ("untagged", {"LIVE_BUILD": "999"}), ("lookup", {"APPSTORE_FAIL_PHASE": "base"})):
            with self.subTest(case=case):
                self.setUp()
                self.commit_app_change("Fix CarPlay skipping")
                head = self.git("rev-parse", "HEAD")
                result = self.run_command(**env)
                self.assertNotEqual(result.returncode, 0)
                if case != "lookup":
                    self.assertIn("--notes", result.stderr)
                self.assertEqual(self.git("rev-parse", "HEAD"), head)
                self.assertFalse(self.events("xcodebuild"))
                self.assertFalse(any("mode:preflight" in call[1] for call in self.events("fastlane")))

    def test_retry_keeps_saved_notes_even_when_new_notes_differ(self):
        self.commit_app_change("Fix CarPlay skipping")
        result = self.run_command(APPSTORE_FAIL_PHASE="submit", LLM_OUTPUT="First notes")
        self.assertEqual(result.returncode, 23, result.stderr)
        result = self.run_command(LLM_OUTPUT="Newer notes")
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = self.events("fastlane")
        self.assertEqual(sum("mode:base" in call[1] for call in calls), 1)
        self.assertEqual(sum("base:true" in call[1] for call in calls), 1)
        self.assertEqual(calls[-1][2], "First notes")
        self.assertIn("version:1.1", calls[-1][1])

    def test_explicit_build_notes_end_at_that_build(self):
        self.commit_app_change("Fix CarPlay skipping")
        self.git("tag", "-a", "v1.1b570", "-m", "Uploaded release")
        self.commit_app_change("Unreleased later work", tested=False)
        result = self.run_command("--release", "1.1", "--build", "570")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.events("fastlane")[-1][1:3],
                         [["manage_appstore", "mode:submit", "version:1.1", "build:570"], "Generated public notes"])
        log = (self.base / "notes-input").read_text()
        self.assertIn("Fix CarPlay skipping", log)
        self.assertNotIn("Unreleased later work", log)

    def test_release_bumps_commits_uploads_and_submits_exact_build(self):
        notes = 'Fixed "playback".\nLiteral $HOME and `text`.'
        result = self.run_command("--release", "1.1", "--notes", notes)
        self.assertEqual(result.returncode, 0, result.stderr)
        calls = [call for call in self.events("fastlane") if call[1][0] == "manage_appstore"]
        self.assertEqual(calls[0][1], ["manage_appstore", "mode:preflight", "version:1.1"])
        self.assertEqual(calls[-1][1], ["manage_appstore", "mode:submit", "version:1.1", "build:570"])
        self.assertTrue(all(call[2] == notes for call in calls))
        self.assertEqual(self.project.read_text(), "\tMARKETING_VERSION = 1.1;\n\tOTHER = keep;\n")
        self.assertEqual(self.git("rev-list", "--count", "HEAD"), "2")
        self.assertEqual(self.git("diff", "--name-only", self.initial, "HEAD"),
                         "PodHaven.xcodeproj/project.pbxproj")
        self.assertFalse(self.git("status", "--porcelain"))
        self.assertEqual(sum("-exportArchive" in event[1] for event in self.events("xcodebuild")), 1)
        self.assertEqual(self.git("rev-parse", "HEAD"), self.git("rev-parse", "origin/main"))

    def test_release_upload_requires_archived_debug_symbols_in_sentry(self):
        result = self.run_command("--release", "1.1", "--notes", "Public notes")
        self.assertEqual(result.returncode, 0, result.stderr)
        events = [(event[0], event[1]) for event in self.events() if event[0] in ("xcodebuild", "sentry")]
        archive = self.repo / "build/release/v1.1b570/PodHaven.xcarchive"
        symbols = events.index(("sentry", ["debug-files", "upload", str(archive), "--wait"]))
        checks = [index for index, (name, args) in enumerate(events) if args[:1] == ["api"]]
        upload = next(index for index, (name, args) in enumerate(events) if "-exportArchive" in args)
        self.assertEqual(sorted(events[index][1][1].split("?query=")[1] for index in checks),
                         sorted(debug_id.lower() for debug_id in DEBUG_IDS.values()))
        self.assertLess(symbols, min(checks))
        self.assertLess(max(checks), upload)

    def test_notes_alone_release_the_next_minor_version(self):
        result = self.run_command("--notes", "Public notes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("version:1.1", self.events("fastlane")[-1][1])
        self.assertIn("MARKETING_VERSION = 1.1;", self.project.read_text())
        self.assertEqual(self.git("rev-parse", "HEAD"), self.git("rev-parse", "origin/main"))

    def test_automatic_versions_increment_minor_and_discard_patch(self):
        for current, expected in (("2", "2.1"), ("2.1", "2.2"), ("2.2.3", "2.3"), ("2.9.9", "2.10")):
            with self.subTest(current=current):
                self.setUp()
                result = hang_guard.run([str(self.repo / "bin/version"), current], cwd=self.repo,
                                        env=self.env, text=True, capture_output=True)
                self.assertEqual(result.returncode, 0, result.stderr)
                result = self.run_command("--notes", "Release from " + current)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("version:" + expected, self.events("fastlane")[-1][1])
                self.assertIn("MARKETING_VERSION = " + expected + ";", self.project.read_text())

    def test_automatic_retry_keeps_the_uploaded_build(self):
        result = self.run_command("--notes", "Fixes", APPSTORE_FAIL_PHASE="submit")
        self.assertEqual(result.returncode, 23, result.stderr)
        result = self.run_command("--notes", "Fixes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.events("fastlane")[-1][1],
                         ["manage_appstore", "mode:submit", "version:1.1", "build:570"])
        self.assertEqual(sum("-exportArchive" in event[1] for event in self.events("xcodebuild")), 1)
        self.assertEqual(self.git("rev-list", "--count", "HEAD"), "2")

    def test_automatic_retry_keeps_the_version_after_a_failed_push(self):
        hook = self.base / "remote.git/hooks/pre-receive"
        hook.write_text("#!/bin/sh\nexit 1\n")
        hook.chmod(0o755)
        result = self.run_command("--notes", "Fixes")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("MARKETING_VERSION = 1.1;", self.project.read_text())
        self.assertFalse(self.events("xcodebuild"))
        hook.unlink()
        result = self.run_command("--notes", "Fixes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("version:1.1", self.events("fastlane")[-1][1])
        self.assertEqual(self.git("rev-list", "--count", "HEAD"), "2")

    def test_repeating_a_completed_automatic_release_does_not_bump_again(self):
        for _ in range(2):
            result = self.run_command("--notes", "Fixes")
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("version:1.1", self.events("fastlane")[-1][1])
        self.assertEqual(sum("-exportArchive" in event[1] for event in self.events("xcodebuild")), 1)
        self.assertEqual(self.git("rev-list", "--count", "HEAD"), "2")

    def test_new_work_after_an_automatic_release_selects_the_next_minor(self):
        self.assertEqual(self.run_command("--notes", "Fixes").returncode, 0)
        (self.repo / "new-work.txt").write_text("Next release")
        self.git("add", "new-work.txt")
        self.git("commit", "-m", "New work")
        result = self.run_command("--notes", "Fixes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("version:1.2", self.events("fastlane")[-1][1])

    def test_automatic_retry_rejects_changed_notes(self):
        result = self.run_command("--notes", "Fixes", APPSTORE_FAIL_PHASE="submit")
        self.assertEqual(result.returncode, 23, result.stderr)
        count = len(self.events())
        result = self.run_command("--notes", "Different notes")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("same --notes", result.stderr)
        self.assertEqual(len(self.events()), count)

    def test_explicit_new_release_must_be_strictly_greater_than_current_version(self):
        for version in ("2", "2.0", "2.1"):
            for build in ([], ["--build", "600"]):
                with self.subTest(version=version, build=build):
                    self.setUp()
                    result = hang_guard.run([str(self.repo / "bin/version"), "2.1.0"], cwd=self.repo,
                                            env=self.env, text=True, capture_output=True)
                    self.assertEqual(result.returncode, 0, result.stderr)
                    result = self.run_command("--release", version, "--notes", "Fixes", *build)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("greater than", result.stderr)
                    self.assertFalse(self.events())

    def test_preparing_release_does_not_accept_unrelated_commits_on_retry(self):
        hook = self.base / "remote.git/hooks/pre-receive"
        hook.write_text("#!/bin/sh\nexit 1\n")
        hook.chmod(0o755)
        self.run_command("--notes", "Fixes")
        (self.repo / "unrelated.txt").write_text("Later work")
        self.git("add", "unrelated.txt")
        self.git("commit", "-m", "Later work")
        hook.unlink()
        count = len(self.events())
        result = self.run_command("--notes", "Fixes")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("checkout changed", result.stderr.lower())
        self.assertEqual(len(self.events()), count)

    def test_shipit_automatically_starts_the_next_testflight_version(self):
        result = self.run_command("--release", "1.1", "--notes", "Release notes")
        self.assertEqual(result.returncode, 0, result.stderr)
        result = hang_guard.run([str(self.repo / "bin/shipit")], cwd=self.repo, env=self.env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("MARKETING_VERSION = 1.1.1;", self.project.read_text())
        self.assertEqual(self.git("log", "-1", "--format=%s"), "Change version number to 1.1.1")
        self.assertEqual(self.git("rev-parse", "HEAD"), self.git("rev-parse", "origin/main"))
        self.assertEqual(self.git("rev-parse", "v1.1.1b571^{commit}"), self.git("rev-parse", "HEAD"))
        testflight = [event for event in self.events("fastlane") if event[1][0] == "distribute_testflight"]
        self.assertIn("base:true", testflight[0][1])
        self.assertIn("build:571", testflight[-1][1])

    def test_shipit_uses_zero_minor_for_a_major_only_release(self):
        result = self.run_command("--release", "2", "--notes", "Release notes")
        self.assertEqual(result.returncode, 0, result.stderr)
        result = hang_guard.run([str(self.repo / "bin/shipit")], cwd=self.repo, env=self.env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("MARKETING_VERSION = 2.0.1;", self.project.read_text())

    def test_shipit_retries_a_failed_version_push_before_uploading(self):
        self.assertEqual(self.run_command("--release", "1.1", "--notes", "Release notes").returncode, 0)
        hook = self.base / "remote.git/hooks/pre-receive"
        hook.write_text("#!/bin/sh\nexit 1\n")
        hook.chmod(0o755)
        for _ in range(2):
            result = hang_guard.run([str(self.repo / "bin/shipit")], cwd=self.repo, env=self.env,
                                    text=True, capture_output=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(sum("-exportArchive" in event[1] for event in self.events("xcodebuild")), 1)
        hook.unlink()
        result = hang_guard.run([str(self.repo / "bin/shipit")], cwd=self.repo, env=self.env,
                                text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.git("rev-list", "--count", "HEAD"), "3")

    def test_submission_retry_preserves_build_even_after_another_upload(self):
        result = self.run_command("--release", "1.1", "--notes", "Fixes", APPSTORE_FAIL_PHASE="submit")
        self.assertEqual(result.returncode, 23, result.stderr)
        self.assertIn("retry", result.stderr.lower())
        (self.repo / "later.txt").write_text("Later development")
        self.git("add", "later.txt")
        self.git("commit", "-m", "Later change")
        self.git("tag", "-a", "v1.1b571", "-m", "Later upload")
        (self.repo / ".git/podhaven-last-upload").write_text("v1.1b571\n")
        result = self.run_command("--release", "1.1", "--notes", "Fixes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("build:570", self.events("fastlane")[-1][1])
        self.assertEqual(sum("-exportArchive" in event[1] for event in self.events("xcodebuild")), 1)
        self.assertEqual(self.git("rev-list", "--count", "HEAD"), "3")

    def test_upload_failure_retries_without_another_version_commit(self):
        result = self.run_command("--release", "1.1", "--notes", "Fixes", FAIL_UPLOAD="1")
        self.assertEqual(result.returncode, 42, result.stderr)
        self.assertFalse(any("mode:submit" in event[1] for event in self.events("fastlane")))
        result = self.run_command("--release", "1.1", "--notes", "Fixes")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.git("rev-list", "--count", "HEAD"), "2")
        self.assertIn("build:570", self.events("fastlane")[-1][1])

    def test_preflight_failure_does_not_change_or_upload_the_project(self):
        result = self.run_command("--release", "1.1", "--notes", "Fixes", APPSTORE_FAIL_PHASE="preflight")
        self.assertEqual(result.returncode, 23, result.stderr)
        self.assertEqual(self.git("rev-parse", "HEAD"), self.initial)
        self.assertFalse(self.git("status", "--porcelain"))
        self.assertFalse(self.events("xcodebuild"))

    def test_dirty_tree_or_feature_branch_stops_before_contacting_apple(self):
        (self.repo / "unrelated.txt").write_text("User work")
        result = self.run_command("--release", "1.1", "--notes", "Fixes")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.events())
        (self.repo / "unrelated.txt").unlink()
        self.git("checkout", "-b", "feature")
        result = self.run_command("--release", "1.1", "--notes", "Fixes")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.events())

    def test_retry_rejects_changed_notes_or_another_unfinished_release(self):
        self.run_command("--release", "1.1", "--notes", "Fixes", APPSTORE_FAIL_PHASE="submit")
        count = len(self.events())
        for version, notes in (("1.1", "Different notes"), ("1.2", "Fixes")):
            result = self.run_command("--release", version, "--notes", notes)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(len(self.events()), count)

    def test_wrong_upload_receipt_is_never_submitted(self):
        result = self.run_command("--release", "1.1", "--notes", "Fixes", CORRUPT_RECEIPT="1")
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(any("mode:submit" in event[1] for event in self.events("fastlane")))

    def test_explicit_uploaded_build_needs_its_local_tag(self):
        result = self.run_command("--release", "2.0", "--notes", "Fixes", "--build", "568")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("v2.0b568", result.stderr)
        self.assertFalse(any(call[1][0] == "manage_appstore" for call in self.events("fastlane")))

    def test_explicit_uploaded_build_requires_release_and_skips_upload(self):
        self.git("tag", "-a", "v2.0b568", "-m", "Uploaded release")
        result = self.run_command("--release", "2.0", "--notes", "Fixes", "--build", "568")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.events("fastlane")[-1][1],
                         ["manage_appstore", "mode:submit", "version:2.0", "build:568"])
        self.assertFalse(self.events("xcodebuild"))
        self.assertEqual(self.git("rev-parse", "HEAD"), self.initial)

    def test_bad_arguments_do_not_contact_apple_or_change_files(self):
        for args in (("--notes", ""), ("--notes", "Fixes", "--build", "569"),
                     ("--status", "--release", "1.1"), ("--status", "--notes", "Fixes"),
                     ("--release", "1.1", "--notes", ""),
                     ("--release", "1.1", "--notes", "a" * 4001), ("--build", "569"),
                     ("--release", "1.1", "--notes", "Fix", "--build", "latest"),
                     ("--release", "1.1;OTHER", "--notes", "Fix"),
                     ("--release", "1.1.1", "--notes", "Fix"),
                     ("--release", "1.1.1", "--notes", "Fix", "--build", "569"),
                     ("--release", "1.0", "--notes", "Fix")):
            with self.subTest(args=args[:2]):
                self.setUp()
                result = self.run_command(*args)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.events())
                self.assertEqual(self.git("rev-parse", "HEAD"), self.initial)
                self.assertFalse(self.git("status", "--porcelain"))

    def test_a_missing_api_key_stops_before_anything(self):
        for args, env, message in ((("--status",), {"ASC_KEY_PATH": ""}, "need an API key"),
                                   (("--notes", "Fixes"), {"ASC_ISSUER_ID": ""}, "need an API key"),
                                   (("--api-key-id", "key", "--notes", "Fixes"), {"ASC_KEY_PATH": "", "ASC_KEY_ID": ""},
                                    "need an API key"),
                                   (("--api-key", "missing.p8", "--status"), {}, "does not exist")):
            with self.subTest(args=args):
                self.setUp()
                result = self.run_command(*args, **env)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn(message, result.stderr)
                self.assertFalse(self.events())
                self.assertEqual(self.git("rev-parse", "HEAD"), self.initial)

    def test_release_accepts_a_major_version_without_dots(self):
        result = self.run_command("--release", "2", "--notes", "Major release")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("version:2", self.events("fastlane")[-1][1])

    def test_help_does_not_contact_apple(self):
        result = self.run_command("--help")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("--release", result.stdout)
        self.assertFalse(self.events())

    def test_existing_api_key_flags_and_failure_exit_are_preserved(self):
        (self.base / "key.p8").write_text("fake key")
        result = self.run_command("--status", "--api-key", "key.p8", "--api-key-id", "key",
                                  "--api-issuer-id", "issuer", APPSTORE_FAIL_PHASE="status")
        self.assertEqual(result.returncode, 23, result.stderr)
        self.assertEqual(self.events("fastlane")[0][3], str(self.base / "key.p8"))

    def test_parallel_release_is_rejected(self):
        with (self.repo / ".git/podhaven-release.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            lock.write("pid 1 since 2026-11-24 09:00:00 PST: bin/testflight in elsewhere\n")
            lock.flush()
            result = self.run_command("--release", "1.1", "--notes", "Fixes")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("bin/testflight in elsewhere", result.stderr)
        self.assertFalse(self.events())

    def test_the_upload_inherits_the_release_lock_and_tags_with_the_notes(self):
        notes = "# Better playback\n• Fixed skipping."
        result = self.run_command("--release", "1.1", "--notes", notes)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.git("tag", "-l", "--format=%(contents)", "v1.1b570"), notes)
        self.assertFalse(any(event[0] == "llm" for event in self.events()))
        with (self.repo / ".git/podhaven-release.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)


if __name__ == "__main__":
    unittest.main()
