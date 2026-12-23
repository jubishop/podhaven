"""Exercise bin/with-my-mac-lock in a disposable checkout; Project Starter tests the slots and lock it takes."""

import fcntl
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import unittest

import fake_caffeinate
import hang_guard
import service_guard

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT / "bin"))
from _worktrees import SHARED_PACKAGES, xcode_hash, xcode_project

SCRIPTS = ("with-my-mac-lock", "_ios_build_slot.py", "_ios_lane_host.py", "_ios_slots.py", "_ios_step.py",
           "_knowledge.py", "_worktrees.py")
PROBE = r'''
import fcntl, os, pathlib, sys
sys.path.insert(0, os.environ["FAKE_CAFFEINATE_PATH"])
import fake_caffeinate
print(os.getpid())
for name in ("validation-slot-1.lock", "my-mac-tests.lock"):
    with (pathlib.Path.home() / ".cache/ios-app" / name).open("a+") as probe:
        probe.seek(0)
        record = probe.read().strip()
        try:
            fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
            print("free", record)
        except BlockingIOError:
            print("held", record)
print(len(fake_caffeinate.holders(os.getpid())))
sys.exit(3)
'''
# Limits builds as this Mac's own wrapper does: it takes the slot, unless the caller passed it on, and becomes the next
# xcodebuild on PATH. While it waits for the slot, it says which of the locks its caller holds.
WRAPPER = r'''
import fcntl, os, pathlib, sys
if "FAKE_NO_SLOT" in os.environ:
    sys.exit(75)
slot = pathlib.Path(os.environ["FAKE_BUILD_SLOT"])
try:
    passed = os.fstat(int(os.environ["BUILD_SLOT_FD"])).st_ino == slot.stat().st_ino
except (KeyError, OSError):
    passed = False
if not passed:
    for name in ("validation-slot-1.lock", "my-mac-tests.lock"):
        with (pathlib.Path.home() / ".cache/ios-app" / name).open("a") as probe:
            try:
                fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                print("waiting with", name, file=sys.stderr)
    lock = os.open(slot, os.O_RDWR | os.O_CREAT)
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    os.set_inheritable(lock, True)
    os.environ["BUILD_SLOT_FD"] = str(lock)
tool = next(path for folder in os.environ["PATH"].split(os.pathsep)
            if (path := os.path.join(folder, "xcodebuild")) and os.path.exists(path)
            and os.path.basename(os.path.realpath(path)) != "build-slots")
os.execv(tool, [tool, *sys.argv[1:]])
'''
# Succeeds only when the build slot is held, and by a descriptor that reached this command.
HOLDS_BUILD_SLOT = r'''
import fcntl, os, sys
slot = os.environ["FAKE_BUILD_SLOT"]
assert os.fstat(int(os.environ["BUILD_SLOT_FD"])).st_ino == os.stat(slot).st_ino
with open(slot) as probe:
    try:
        fcntl.flock(probe, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit(3)
'''


@unittest.skipUnless(sys.platform == "darwin", "My Mac tests and package clones are macOS-only")
class WithMyMacLockTests(unittest.TestCase):
    def setUp(self):
        base = Path(self.enterContext(tempfile.TemporaryDirectory(prefix="podhaven with my mac lock "))).resolve()
        self.repo, self.home, commands = base / "checkout", base / "home", base / "commands"
        for folder in (self.repo / "bin", self.repo / "PodHaven.xcodeproj", self.home, commands):
            folder.mkdir(parents=True)
        for name in SCRIPTS:
            shutil.copy2(ROOT / "bin" / name, self.repo / "bin" / name)
        fake_caffeinate.install(commands)
        # lsof lists a process with files open in a folder in use, and otherwise fails.
        (commands / "lsof").write_text('#!/bin/sh\n[ -n "$FOLDER_IN_USE" ] || exit 1\n'
                                       'for last; do :; done\necho "Xcode 4242 user cwd DIR $last"\n')
        (commands / "lsof").chmod(0o755)
        self.commands, self.slot = commands, base / "slot-1.lock"
        self.env = {key: value for key, value in os.environ.items()
                    if not key.startswith(("GIT_", "IOS_APP_", "BUILD_SLOT"))}
        self.env.update(HOME=str(self.home), PATH=str(commands) + os.pathsep + os.environ["PATH"],
                        FAKE_CAFFEINATE_PATH=str(Path(fake_caffeinate.__file__).parent))
        subprocess.run(["git", "init", "--quiet"], cwd=self.repo, env=self.env, check=True)
        self.command = [sys.executable, "-B", str(self.repo / "bin/with-my-mac-lock")]
        self.probe = base / "probe.py"
        self.probe.write_text(PROBE)

    def run_locked(self, *command, **env):
        return hang_guard.run([*self.command, *command], cwd=self.repo, env={**self.env, **env}, text=True,
                              capture_output=True)

    def link_seed(self):
        """Link the checkout's packages to the shared seed, and return the link."""
        developer = self.home / "Library/Developer"
        seed = developer / "SharedSourcePackages/PodHaven"
        (seed / "artifacts").mkdir(parents=True)
        (seed / "artifacts/Sentry.xcframework").write_text("Seed artifact")
        packages = (developer / "Xcode/DerivedData" / ("PodHaven-" + xcode_hash(xcode_project(self.repo)))
                    / "SourcePackages")
        packages.parent.mkdir(parents=True)
        packages.symlink_to(seed, target_is_directory=True)
        return packages

    def test_the_command_holds_a_slot_and_the_lock_with_the_display_awake_until_it_exits(self):
        for nested in ([], self.command):
            with self.subTest(nested=bool(nested)):
                result = self.run_locked(*nested, sys.executable, str(self.probe))
                self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
                pid, *held, assertions = result.stdout.splitlines()
                self.assertEqual(assertions, "1")
                self.assertEqual(len(held), 2)
                for line in held:
                    self.assertTrue(line.startswith(f"held pid {pid} since "), line)
                    self.assertIn(str(self.probe), line)
                self.assertEqual(result.stderr, "")
                with (self.home / ".cache/ios-app/my-mac-tests.lock").open("a") as lock:
                    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def limit_builds(self):
        wrapper = self.commands / "build-slots"
        wrapper.write_text(f"#!{sys.executable}\n{WRAPPER}")
        wrapper.chmod(0o755)
        (self.commands / "xcodebuild").symlink_to(wrapper)
        self.env.update(FAKE_BUILD_SLOT=str(self.slot), IOS_APP_CHECK_LEND_SECONDS="0")

    def test_the_command_holds_a_build_slot_that_was_awaited_without_the_lock_or_the_validation_slot(self):
        self.limit_builds()
        for nested in ([], self.command):
            with self.subTest(nested=bool(nested)):
                result = self.run_locked(*nested, sys.executable, "-c", HOLDS_BUILD_SLOT)
                self.assertEqual(result.returncode, 3, result.stdout + result.stderr)
                self.assertEqual(result.stderr, "")
                with self.slot.open() as slot:
                    fcntl.flock(slot, fcntl.LOCK_EX | fcntl.LOCK_NB)

    def test_a_wait_for_a_build_slot_that_gives_up_stops_before_the_command(self):
        self.limit_builds()
        result = self.run_locked("/bin/echo", "ran", FAKE_NO_SLOT="1")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertNotIn("ran", result.stdout.splitlines())
        self.assertIn("got no build slot", result.stderr)
        self.assertNotIn("Traceback", result.stderr)

    def test_a_missing_command_or_an_invalid_slot_count_fails_clearly(self):
        for command, env, status, message in (
                ((), {}, 2, "usage: bin/with-my-mac-lock"),
                (("/nonexistent/command",), {}, 127, "/nonexistent/command: No such file"),
                (("/bin/echo",), {"IOS_APP_VALIDATION_SLOTS": "0"}, 2, "must be a positive integer")):
            with self.subTest(command=command):
                result = self.run_locked(*command, **env)
                self.assertEqual(result.returncode, status, result.stderr)
                self.assertIn(message, result.stderr)

    def test_a_checkout_linked_to_the_package_seed_gets_a_clone_of_it_first(self):
        packages = self.link_seed()
        result = self.run_locked("/bin/echo", "ran")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(result.stdout.endswith("ran\n"), result.stdout)
        self.assertFalse(packages.is_symlink())
        self.assertEqual((packages / "artifacts/Sentry.xcframework").read_text(), "Seed artifact")

    def test_a_link_that_must_stay_stops_the_command_before_it_takes_a_slot(self):
        packages = self.link_seed()
        result = self.run_locked("/bin/echo", "ran", FOLDER_IN_USE="1")
        self.assertEqual(result.returncode, 1, result.stdout)
        self.assertNotIn("ran", result.stdout.splitlines())
        self.assertEqual(result.stderr, f"with-my-mac-lock: {SHARED_PACKAGES}\n")
        self.assertFalse((self.home / ".cache/ios-app").exists())
        self.assertTrue(packages.is_symlink())


if __name__ == "__main__":
    unittest.main()
