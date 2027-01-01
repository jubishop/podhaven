"""Run bin/check-application in a disposable repository with stand-in tooling suites."""

import itertools
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import unittest

import hang_guard
import service_guard


ROOT = Path(__file__).resolve().parents[2]
SUITES = ("bin/tests/test_example.py", ".agents/skills/example/scripts/test_example.py")
# How many suites bin/check-application runs at a time.
AT_ONCE = 3
# bin/check-application and each script it loads. The other suites that run it in a fixture checkout copy these too.
SCRIPTS = ("check-application", "_checks.py", "_ios_app.py", "_ios_build_slot.py", "_ios_lane_host.py",
           "_ios_simulators.py", "_ios_slots.py", "_ios_step.py", "_ios_stops.py", "_ios_tests.py", "_knowledge.py",
           "_swift_phases.py")
# What the repository checks run. Without xcodebuild on PATH, bin/check-application skips the Swift checks, which
# test_swift_phases.py covers.
TOOLS = ("actionlint", "bash", "fish", "git", "shellcheck")
# Holds a slot as HOLDER, then runs COMMAND the way managed bin/check starts bin/check-application, without passing
# it any descriptor, or without a command waits for a line on standard input.
DRIVER = r'''
import subprocess, sys
sys.path.insert(0, sys.argv[1])
from _ios_slots import validation_slot
with validation_slot(sys.argv[2]):
    print("held " + sys.argv[2], flush=True)
    if sys.argv[3:]:
        sys.exit(subprocess.run(sys.argv[3:]).returncode)
    sys.stdin.readline()
'''
# A suite that ends only once AT_ONCE suites have begun, adding + to a log as it begins and - as it ends.
MEETING = f"""
import pathlib, time, unittest

LOG = pathlib.Path("meeting")


def note(event, mark):
    print(__name__, event, flush=True)
    with LOG.open("a") as stream:
        stream.write(mark)


class MeetingTests(unittest.TestCase):
    def test_meets_the_others(self):
        note("began", "+")
        while LOG.read_text().count("+") < {AT_ONCE}:
            time.sleep(0.01)
        note("ended", "-")
"""


class CheckApplicationTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="podhaven check-application ")
        self.addCleanup(temporary.cleanup)
        self.repo = Path(temporary.name).resolve()
        (self.repo / "bin/tests").mkdir(parents=True)
        for name in SCRIPTS:
            shutil.copy2(ROOT / "bin" / name, self.repo / "bin" / name)
        (self.repo / "bin/tests/test_probe.py").write_text(
            "import unittest\n\n\nclass ProbeTests(unittest.TestCase):\n    def test_runs(self):\n        pass\n")
        self.env = {key: value for key, value in os.environ.items() if not key.startswith(("GIT_", "IOS_APP_"))}
        commands = self.enterContext(tempfile.TemporaryDirectory(prefix="podhaven check-application tools "))
        for tool in TOOLS:
            if found := shutil.which(tool):
                (Path(commands) / tool).symlink_to(found)
        self.env.update(HOME=str(self.repo / "home"), PATH=commands, GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                        PYTHONDONTWRITEBYTECODE="1")
        subprocess.run(["git", "init", "--quiet"], cwd=self.repo, env=self.env, check=True)

    def test_a_suite_fails_unless_it_runs_every_test(self):
        suites = {
            # Run as a script, this suite would exit cleanly without running its failing test.
            "without a main block": "import unittest\n\n\nclass ExampleTests(unittest.TestCase):\n"
                                    "    def test_answer(self):\n        self.fail('the suite ran')\n",
            "without tests": "import unittest\n\nif __name__ == '__main__':\n    unittest.main()\n",
        }
        if sys.platform == "darwin":
            # Suites that need a Mac skip their tests elsewhere.
            suites["with a skipped test"] = ("import unittest\n\n\nclass ExampleTests(unittest.TestCase):\n"
                                             "    def test_runs(self):\n        pass\n\n"
                                             "    @unittest.skip('later')\n    def test_skips(self):\n        pass\n")
        for case, source in suites.items():
            with self.subTest(case):
                for name in SUITES:
                    (self.repo / name).parent.mkdir(parents=True, exist_ok=True)
                    (self.repo / name).write_text(source)
                result = self.run_checks()
                self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
                failed = result.stderr.splitlines()[-1].removeprefix("Application checks failed: ")
                self.assertCountEqual(failed.split(", "), SUITES)

    def test_a_few_suites_run_at_a_time_and_each_ones_output_stays_together(self):
        names = [f"test_meeting_{number}" for number in range(AT_ONCE + 2)]
        for name in names:
            (self.repo / f"bin/tests/{name}.py").write_text(hang_guard.limited(MEETING))
        result = self.run_checks()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        for name in names:
            self.assertIn(f"{name} began\n{name} ended\n", result.stdout)
        running = itertools.accumulate(1 if mark == "+" else -1 for mark in (self.repo / "meeting").read_text())
        self.assertEqual(max(running), AT_ONCE)

    def set_handler(self, number, handler):
        """Set how this process takes a signal until the test ends. The checks also ignore one it ignores, and start
        with the default for one it handles."""
        self.addCleanup(signal.signal, number, signal.signal(number, handler))

    def signal_from_a_suite(self, *signals, then):
        """Run the checks with two suites that each start a command in a session of its own, as hang_guard does, then run
        this statement, once one of them has sent the checks these signals while both run."""
        command = [sys.executable, "-c", hang_guard.limited("signal.pause()")]
        for name, numbers in (("probe", signals), ("other", ())):
            (self.repo / f"bin/tests/test_{name}.py").write_text(hang_guard.limited(
                "import os, pathlib, subprocess, time, unittest\n\n\nclass SignalTests(unittest.TestCase):\n"
                "    def test_signals_the_checks(self):\n"
                f"        command = subprocess.Popen({command!r}, start_new_session=True)\n"
                "        self.addCleanup(command.wait)\n"
                "        self.addCleanup(command.kill)\n"
                f"        pathlib.Path('{name}.new').write_text(f'{{os.getpid()}} {{command.pid}}')\n"
                f"        os.rename('{name}.new', '{name}.pids')\n"
                "        while not all(os.path.exists(name + '.pids') for name in ('probe', 'other')):\n"
                "            time.sleep(0.01)\n"
                # The slot's holder is the checks' own process.
                "        checks = int(os.environ['IOS_APP_VALIDATION_SLOT'].partition(':')[0])\n"
                f"        for number in {[int(number) for number in numbers]}:\n"
                "            os.kill(checks, number)\n"
                f"        {then}\n"))
        return self.run_checks()

    def test_a_stop_ends_every_running_suite_and_what_it_started(self):
        for number in (signal.SIGINT, signal.SIGHUP):
            self.set_handler(number, signal.default_int_handler)
        # After a closed terminal's SIGHUP, bin/check sends a SIGTERM. Paused, the checks get both at once.
        closed_terminal = (signal.SIGSTOP, signal.SIGHUP, signal.SIGTERM, signal.SIGCONT)
        for stop, signals in ((signal.SIGINT, (signal.SIGINT,)), (signal.SIGTERM, (signal.SIGTERM,)),
                              (signal.SIGHUP, closed_terminal)):
            with self.subTest(stop=stop.name):
                result = self.signal_from_a_suite(*signals, then="time.sleep(20)")
                self.assertEqual(result.returncode, 128 + stop, result.stdout + result.stderr)
                self.assertNotIn("Traceback", result.stderr)
                for suite in ("probe", "other"):
                    pids = self.repo / f"{suite}.pids"
                    for pid in map(int, pids.read_text().split()):
                        with self.assertRaises(ProcessLookupError):
                            os.kill(pid, 0)
                    pids.unlink()

    def test_nohup_keeps_the_checks_running_past_their_closed_terminal(self):
        self.set_handler(signal.SIGHUP, signal.SIG_IGN)
        result = self.signal_from_a_suite(signal.SIGHUP, then="pass")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def run_checks(self, *arguments, **env):
        return hang_guard.run([sys.executable, str(self.repo / "bin/check-application"), *arguments], cwd=self.repo,
                              env={**self.env, **env}, text=True, capture_output=True)

    def test_help_and_unknown_arguments_take_no_slot_and_run_no_check(self):
        for argument, code in (("--help", 0), ("--ful", 2), ("extra", 2)):
            with self.subTest(argument):
                result = self.run_checks(argument)
                self.assertEqual(result.returncode, code, result.stdout + result.stderr)
                self.assertIn("usage: bin/check-application", result.stderr if code else result.stdout)
                self.assertNotIn("Running", result.stdout)
                # The slot's lock would go in the home folder.
                self.assertFalse((self.repo / "home").exists())

    def test_scripts_and_workflows_outside_foundation_checks_are_linted(self):
        cases = {
            "ShellCheck": (".agents/scripts/example/run.sh",
                           '#!/bin/bash\n# shellcheck source=lib.sh\nsource "$(dirname "$0")/lib.sh"\necho "$name"\n',
                           "#!/bin/bash\nif true; then\n"),
            "actionlint": (".github/workflows/example.yml",
                           "on: push\njobs:\n  test:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ok\n",
                           "on: push\njobs:\n  test:\n    runs-on: ubuntu-latest\n"),
            "fish syntax bin/example": ("bin/example", "#!/usr/bin/env fish\nif true\n    echo ok\nend\n",
                                        "#!/usr/bin/env fish\nif true\n"),
        }
        (self.repo / ".agents/scripts/example").mkdir(parents=True)
        (self.repo / ".agents/scripts/example/lib.sh").write_text("#!/bin/bash\nexport name=example\n")
        for path, valid, _ in cases.values():
            (self.repo / path).parent.mkdir(parents=True, exist_ok=True)
            (self.repo / path).write_text(valid)
        result = self.run_checks()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Skipped the Swift checks, which need a Mac with Xcode.\n", result.stdout)
        for label, (path, valid, broken) in cases.items():
            with self.subTest(label):
                self.assertIn("Running " + label + "\n", result.stdout)
                (self.repo / path).write_text(broken)
                try:
                    failed = self.run_checks()
                finally:
                    (self.repo / path).write_text(valid)
                self.assertEqual(failed.returncode, 1, failed.stdout + failed.stderr)
                self.assertIn("Application checks failed: " + label + "\n", failed.stderr)
                self.assertIn("Running bin/tests/test_probe.py\n", failed.stdout)

    def test_a_swift_file_of_the_line_limit_or_more_fails_naming_each(self):
        lengths = {"PodHaven/Under.swift": 999, "PodHaven/Tracked.swift": 1000, "PodHavenTests/Untracked.swift": 1001,
                   "build/Ignored.swift": 1200}
        for path, lines in lengths.items():
            (self.repo / path).parent.mkdir(parents=True, exist_ok=True)
            (self.repo / path).write_text("let value = 1\n" * lines)
        (self.repo / ".gitignore").write_text("build/\n")
        subprocess.run(["git", "add", "PodHaven"], cwd=self.repo, env=self.env, check=True)
        result = self.run_checks()
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("Swift files must stay under 1000 lines:\n  PodHaven/Tracked.swift: 1000 lines\n"
                      "  PodHavenTests/Untracked.swift: 1001 lines\nApplication checks failed: Swift file length\n",
                      result.stderr)
        self.assertNotIn("Under.swift", result.stderr)
        self.assertNotIn("Ignored.swift", result.stderr)
        self.assertIn("Running bin/tests/test_probe.py\n", result.stdout)
        for path in ("PodHaven/Tracked.swift", "PodHavenTests/Untracked.swift"):
            (self.repo / path).write_text("let value = 1\n" * 999)
        result = self.run_checks()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def start(self, command, **env):
        process = hang_guard.start(command, cwd=self.repo, env={**self.env, **env}, text=True,
                                   stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        watchdog = threading.Timer(hang_guard.HANG_LIMIT, hang_guard.kill, (process,))
        watchdog.start()
        self.addCleanup(watchdog.cancel)
        self.addCleanup(hang_guard.stop, process)
        return process

    def test_the_checks_hold_a_validation_slot_unless_they_run_inside_its_holder(self):
        (self.repo / "bin/tests/test_slot_record.py").write_text(
            "import pathlib, unittest\n\n\nclass SlotRecordTests(unittest.TestCase):\n"
            "    def test_prints_the_slot_record(self):\n"
            "        print((pathlib.Path.home() / '.cache/ios-app/validation-slot-1.lock').read_text(), end='')\n")
        application = (sys.executable, str(self.repo / "bin/check-application"))
        holder = [sys.executable, "-B", "-c", DRIVER, str(self.repo / "bin"), "holder"]
        # Managed bin/check starts bin/check-application without passing it the slot's descriptor.
        result = hang_guard.run([*holder, *application], cwd=self.repo, text=True, capture_output=True,
                                env={**self.env, "IOS_APP_VALIDATION_SLOTS": "1"})
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn("Waiting", result.stdout)
        self.assertRegex(result.stdout, r"\npid \d+ since .+: holder\n")
        held = self.start(holder, IOS_APP_VALIDATION_SLOTS="1")
        self.assertEqual(held.stdout.readline(), "held holder\n")
        checks = self.start(application, IOS_APP_VALIDATION_SLOTS="1")
        self.assertEqual(checks.stdout.readline(),
                         "Waiting for a validation slot (IOS_APP_VALIDATION_SLOTS=1), held by:\n")
        self.assertRegex(checks.stdout.readline(), rf"^  slot 1: pid {held.pid} since .+: holder\n$")
        held.stdin.close()
        self.assertEqual(hang_guard.wait(held), 0)
        output, errors = hang_guard.finish(checks)
        self.assertEqual(checks.returncode, 0, output + errors)
        self.assertIn("Took validation slot 1\n", output)
        self.assertIn(f"\npid {checks.pid} since ", output)
        self.assertIn(f": bin/check-application in {self.repo}\n", output)

    def test_an_invalid_validation_slot_count_fails_clearly(self):
        result = self.run_checks(IOS_APP_VALIDATION_SLOTS="0")
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertEqual(result.stderr, "bin/check-application: IOS_APP_VALIDATION_SLOTS must be a positive integer, "
                                        "not '0'\n")
        self.assertNotIn("Running", result.stdout)

    def test_a_missing_linter_fails_its_check_clearly(self):
        (self.repo / ".github/workflows").mkdir(parents=True)
        (self.repo / ".github/workflows/example.yml").write_text(
            "on: push\njobs:\n  test:\n    runs-on: ubuntu-latest\n    steps:\n      - run: echo ok\n")
        temporary = tempfile.TemporaryDirectory(prefix="podhaven check-application commands ")
        self.addCleanup(temporary.cleanup)
        commands = Path(temporary.name)
        (commands / "git").symlink_to(shutil.which("git"))
        result = self.run_checks(PATH=str(commands))
        self.assertEqual(result.returncode, 1, result.stdout + result.stderr)
        self.assertIn("actionlint is required for bin/check --full", result.stderr)
        self.assertIn("Application checks failed: actionlint\n", result.stderr)


if __name__ == "__main__":
    unittest.main()
