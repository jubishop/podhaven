"""Push through the managed pre-push hook into a disposable remote and check bin/pre-push-application."""

import fcntl
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import threading
import unittest

import hang_guard
import service_guard
from test_check_application import SCRIPTS


ROOT = Path(__file__).resolve().parents[2]
STOPS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
# Stands in for the application checks: it records where it ran and leaves evidence as they do, waits while its checkout
# holds bin/hold until the test releases it, and fails while its checkout holds bin/broken. Stopped while it waits, it
# records whether its checkout outlasted its cleanup, or goes on waiting if its checkout holds bin/unstoppable.
APPLICATION = f"#!{sys.executable}\n" + hang_guard.limited("""
import os, pathlib, select, signal, sys, time
STOPS = (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
def clean_up(number, frame):
    for each in STOPS:
        signal.signal(each, signal.SIG_IGN)
    # Longer than a gate that doesn't wait for this takes to remove the checkout and end.
    time.sleep(1)
    with open(os.environ["CHECK_CALLS"] + " of cleanups", "a") as cleanups:
        cleanups.write("kept\\n" if pathlib.Path("bin/hold").exists() else "lost\\n")
    sys.exit(128 + number)
with open(os.environ["CHECK_CALLS"], "a") as calls:
    calls.write(os.getcwd() + "\\n")
for runs in ("check", "podhaven"):
    run = pathlib.Path(".build/xcode", runs, "run")
    run.mkdir(parents=True)
    (run / "tests.log").write_text(f"{runs} in {os.getcwd()}")
if pathlib.Path("bin/hold").exists():
    # A stop also writes to this pipe, so one that comes just before the wait begins still ends it.
    stopped, stopping = os.pipe()
    os.set_blocking(stopping, False)
    signal.set_wakeup_fd(stopping)
    for number in STOPS:
        signal.signal(number, signal.SIG_IGN if pathlib.Path("bin/unstoppable").exists() else clean_up)
    # Opened before the test hears of the wait, so a release can't come first either.
    hold = os.open(os.environ["CHECK_HOLD"], os.O_RDONLY | os.O_NONBLOCK)
    print("Holding the check", flush=True)
    select.select([hold, stopped], [], [])
sys.exit(1 if pathlib.Path("bin/broken").exists() else 0)
""")
# Stands in for bin/pre-push-ios: it records its arguments and input, and refuses a push while its checkout holds
# app-unchecked.
PRE_PUSH_IOS = f"""#!{sys.executable}
import json, os, pathlib, sys
with open(os.environ["CHECK_CALLS"] + " of pre-push-ios", "a") as calls:
    calls.write(json.dumps([sys.argv[1:], sys.stdin.read()]) + "\\n")
if pathlib.Path("app-unchecked").exists():
    sys.exit("no bin/check-ios pass covers the pushed files")
"""
# A skill script's test suite, run by the real bin/check-application; it records each run.
SKILL_TEST = """import os, unittest
import example


class ExampleTests(unittest.TestCase):
    def test_answer(self):
        with open(os.environ["CHECK_CALLS"], "a") as calls:
            calls.write(os.getcwd() + "\\n")
        self.assertEqual(example.answer(), 42)


if __name__ == "__main__":
    unittest.main()
"""
# Stands in for ssh as Git's simple SSH variant runs it: it skips the -o options and the host, then runs Git's
# remote command on this machine, so the disposable remote is reached over an SSH URL.
SSH = """#!/bin/sh
while [ "$1" = -o ]; do shift 2; done
shift
exec sh -c "$1"
"""
# Stands in for git, sending the gate each kind of later stop as it starts to remove its worktree. Git puts its own
# folder first on a hook's PATH, so only a gate the test starts itself finds this.
STOPPING_GIT = f"""#!/bin/sh
if [ "$1 $2" = "worktree remove" ]; then
    for stop in INT TERM HUP; do kill -"$stop" "$PPID"; done
fi
exec {shlex.quote(shutil.which("git"))} "$@"
"""


class PrePushApplicationTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="podhaven pre-push ")
        self.addCleanup(temporary.cleanup)
        self.base = Path(temporary.name).resolve()
        self.repo = self.base / "checkout"
        self.remote = self.base / "remote.git"
        self.calls = self.base / "check calls"
        self.holding = None
        # What the gates' commands put in the temporary folder goes with the test, even after a failure.
        (self.base / "tmp").mkdir()
        self.env = {key: value for key, value in os.environ.items() if not key.startswith(("GIT_", "IOS_APP_"))}
        self.env.update(HOME=str(self.base / "home"), GIT_CONFIG_NOSYSTEM="1", GIT_CONFIG_GLOBAL=os.devnull,
                        GIT_AUTHOR_NAME="Test", GIT_AUTHOR_EMAIL="test@example.com",
                        GIT_COMMITTER_NAME="Test", GIT_COMMITTER_EMAIL="test@example.com",
                        CHECK_CALLS=str(self.calls), CHECK_HOLD=str(self.base / "hold"), TMPDIR=str(self.base / "tmp"),
                        PYTHONDONTWRITEBYTECODE="1")
        self.git("init", "--quiet", "--bare", "--initial-branch=main", str(self.remote), cwd=self.base)
        (self.repo / "bin/hooks").mkdir(parents=True)
        self.git("init", "--quiet", "--initial-branch=main")
        for name in ("hooks/pre-push", "knowledge-hook", "_knowledge.py", "check", "_checks.py",
                     "pre-push-application"):
            shutil.copy2(ROOT / "bin" / name, self.repo / "bin" / name)
        for name, source in (("check-application", APPLICATION), ("pre-push-ios", PRE_PUSH_IOS)):
            (self.repo / "bin" / name).write_text(source)
            (self.repo / "bin" / name).chmod(0o755)
        (self.repo / ".config").mkdir()
        shutil.copy2(ROOT / ".config/knowledge.json", self.repo / ".config/knowledge.json")
        for area in ("docs", "memory"):
            (self.repo / area).mkdir()
            (self.repo / area / "README.md").write_text("# Index\n")
        (self.repo / ".gitignore").write_text(".build/\n.cache/\n")
        self.git("config", "core.hooksPath", "bin/hooks")
        self.git("remote", "add", "origin", str(self.remote))
        self.commit("Add the tooling")

    def git(self, *args, cwd=None):
        return subprocess.run(["git", *args], cwd=cwd or self.repo, env=self.env, text=True,
                              capture_output=True, check=True).stdout.strip()

    def commit(self, message):
        self.git("add", "--all")
        self.git("commit", "--quiet", "--message", message)
        return self.git("rev-parse", "HEAD")

    def push(self, *refs, remote="origin", options=(), env=None, cwd=None):
        return hang_guard.run(["git", *options, "push", remote, *refs], cwd=cwd or self.repo,
                              env={**self.env, **(env or {})}, text=True, capture_output=True)

    def hold(self):
        """Make the fake checks in a checkout that holds bin/hold wait until release closes the FIFO they read."""
        os.mkfifo(self.env["CHECK_HOLD"])
        reader = os.open(self.env["CHECK_HOLD"], os.O_RDONLY | os.O_NONBLOCK)
        self.holding = os.open(self.env["CHECK_HOLD"], os.O_WRONLY)
        os.close(reader)
        self.addCleanup(self.release)

    def release(self):
        if self.holding is not None:
            os.close(self.holding)
            self.holding = None

    def start_held(self, *command, env=None, **options):
        """Start a push or a gate, returning it and its checkout once its fake checks wait for release."""
        process = hang_guard.start(command, cwd=self.repo, env={**self.env, **(env or {})}, text=True,
                                   stdout=subprocess.PIPE, stderr=subprocess.PIPE, **options)
        self.addCleanup(hang_guard.stop, process)
        watchdog = threading.Timer(hang_guard.HANG_LIMIT, hang_guard.kill, (process,))
        watchdog.start()
        self.addCleanup(watchdog.cancel)
        # Git passes the pre-push hook its own standard output.
        for line in process.stdout:
            if line.startswith("Holding the check"):
                return process, Path(self.check_calls()[-1])
        self.fail("It never reached its checks:\n" + process.stderr.read())

    def start_held_push(self, *refs):
        return self.start_held("git", "push", "origin", *refs)

    def start_held_gate(self, commit, env=None):
        """Start the gate itself, as the hook does for a push of commit to a new main."""
        with tempfile.TemporaryFile("w+") as pushed:
            pushed.write(f"refs/heads/main {commit} refs/heads/main {'0' * 40}\n")
            pushed.seek(0)
            return self.start_held(str(self.repo / "bin/pre-push-application"), "origin", str(self.remote),
                                   env=env, stdin=pushed)

    def assert_removed(self, checkout):
        self.assertFalse(checkout.parent.exists(), checkout)
        self.assertEqual(self.worktrees(), [self.repo])

    def assert_kept(self, checkout, output):
        """Require that output says where the evidence of the checks in a removed checkout went, and return where."""
        named = re.search("^The logs and result bundles of the checks in " + re.escape(str(checkout)) +
                          " are now in (.+)$", output, re.M)
        self.assertTrue(named, output)
        kept = Path(named[1])
        self.assertTrue(kept.is_relative_to(self.repo / ".git"), kept)
        self.assertEqual({str(log.relative_to(kept)): log.read_text() for log in kept.rglob("*") if log.is_file()},
                         {f"{runs}/run/tests.log": f"{runs} in {checkout}" for runs in ("check", "podhaven")})
        return kept

    def assert_ended(self, gate):
        """Require that nothing the ended gate started still runs."""
        with self.assertRaises(ProcessLookupError):
            os.killpg(gate.pid, 0)

    def worktrees(self):
        listing = self.git("worktree", "list", "--porcelain", "-z")
        return [Path(field.removeprefix("worktree ")) for field in listing.split("\0") if field.startswith("worktree ")]

    def ssh_remote(self):
        """Add a remote that reaches the disposable remote over an SSH URL; return the stand-in ssh command."""
        ssh = self.base / "fake ssh"
        ssh.write_text(SSH)
        ssh.chmod(0o755)
        self.git("remote", "add", "ssh", "localhost:" + str(self.remote))
        self.git("config", "ssh.variant", "simple")
        return shlex.quote(str(ssh))

    def remote_head(self, branch="main"):
        return self.git("rev-parse", "--verify", "--quiet", "refs/heads/" + branch, cwd=self.remote)

    def check_calls(self, of=""):
        calls = Path(str(self.calls) + of)
        return calls.read_text().splitlines() if calls.exists() else []

    def test_refuses_a_push_until_the_pushed_tooling_passes_its_checks(self):
        accepted = self.git("rev-parse", "HEAD")
        self.assertEqual(self.push("main").returncode, 0)
        self.assertEqual(self.remote_head(), accepted)
        self.assertEqual(len(self.check_calls()), 1)
        (self.repo / "bin/broken").write_text("")
        self.commit("Break the tooling")
        # An uncommitted repair doesn't hide the failure of the revision being pushed.
        (self.repo / "bin/broken").unlink()
        result = self.push("main")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("bin/check --full failed", result.stderr)
        self.assertEqual(self.remote_head(), accepted)
        (self.repo / "bin/repaired").write_text("")
        repaired = self.commit("Repair the tooling")
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remote_head(), repaired)
        calls = self.check_calls()
        # The repair is a new tree, so its own check passes before Git accepts it.
        self.assertEqual(len(calls), 3)
        # Each check ran in a disposable checkout in the clone's Git directory that the hook removed afterward.
        for call in calls:
            self.assertTrue(Path(call).is_relative_to(self.repo / ".git"), call)
            self.assertFalse(Path(call).exists(), call)
        self.assertEqual(self.git("worktree", "list", "--porcelain").count("worktree "), 1)

    def test_checks_tooling_pushed_to_another_branch_only_once_main_gets_it(self):
        accepted = self.git("rev-parse", "HEAD")
        (self.repo / "bin/broken").write_text("")
        broken = self.commit("Break the tooling")
        result = self.push("HEAD:feature")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remote_head("feature"), broken)
        self.assertEqual(self.check_calls(), [])
        # A new main is checked although the remote already holds its commits on the branch.
        result = self.push("main")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("bin/check --full failed", result.stderr)
        self.assertEqual(self.git("for-each-ref", "--format=%(refname)", cwd=self.remote), "refs/heads/feature")
        self.assertEqual(len(self.check_calls()), 1)
        # So is a main that already exists.
        self.assertEqual(self.push(accepted + ":refs/heads/main").returncode, 0)
        result = self.push("main")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remote_head(), accepted)
        self.assertEqual(len(self.check_calls()), 3)

    def test_checks_a_forced_main_whose_replaced_commit_this_clone_lacks(self):
        self.assertEqual(self.push("main").returncode, 0)
        other = self.base / "other"
        self.git("clone", "--quiet", str(self.remote), str(other), cwd=self.base)
        (other / "README.md").write_text("# Notes\n")
        self.git("add", "--all", cwd=other)
        self.git("commit", "--quiet", "--message", "Add a page", cwd=other)
        self.git("push", "--quiet", "origin", "main", cwd=other)
        unfetched = self.remote_head()
        # Git refuses an unforced push only after the hook, so one that adds no tooling must not wait for the checks.
        (self.repo / "README.md").write_text("# Other notes\n")
        self.commit("Add another page")
        self.assertIn("fetch first", self.push("main").stderr)
        self.assertEqual(len(self.check_calls()), 1)
        (self.repo / "bin/broken").write_text("")
        self.commit("Break the tooling")
        self.assertEqual(self.push("HEAD:feature").returncode, 0)
        self.assertEqual(len(self.check_calls()), 1)
        result = self.push("--force", "main")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("bin/check --full failed", result.stderr)
        self.assertEqual(self.remote_head(), unfetched)
        self.assertEqual(len(self.check_calls()), 2)

    def test_checks_a_commit_pushed_to_main_and_another_branch_in_either_order(self):
        self.assertEqual(self.push("main", "main:earlier", "main:topic").returncode, 0)
        for count, (other, order) in enumerate((("earlier", ["earlier", "main"]), ("topic", ["main", "topic"])), 2):
            with self.subTest(order=order):
                (self.repo / "bin" / other).write_text("")
                commit = self.commit("Add " + other)
                result = self.push("main", "main:" + other)
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual([self.remote_head(), self.remote_head(other)], [commit, commit])
                _, pushed = json.loads(self.check_calls(of=" of pre-push-ios")[-1])
                self.assertEqual([line.split()[2] for line in pushed.splitlines()],
                                 ["refs/heads/" + branch for branch in order])
                self.assertEqual(len(self.check_calls()), count)

    def test_keeps_the_evidence_of_only_the_newest_three_failed_gates(self):
        # What a gate in a linked worktree keeps outlasts that worktree.
        worktree = self.base / "linked"
        self.git("worktree", "add", "--quiet", "-b", "feature", str(worktree))
        (worktree / "bin/broken").write_text("")
        self.git("add", "--all", cwd=worktree)
        self.git("commit", "--quiet", "--message", "Break the tooling", cwd=worktree)
        kept = []
        for _ in range(4):
            result = self.push("feature:main", cwd=worktree)
            self.assertNotEqual(result.returncode, 0, result.stderr)
            kept.append(self.assert_kept(self.check_calls()[-1], result.stderr))
        self.git("worktree", "remove", "--force", str(worktree))
        self.assertEqual([path.is_dir() for path in kept], [False, True, True, True])
        # A passing gate's evidence goes with its checkout.
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("logs and result bundles", result.stderr)
        self.assertCountEqual(kept[-1].parent.iterdir(), kept[1:])

    def test_a_stopped_push_removes_its_checkout_once_its_checks_clean_up(self):
        self.hold()
        (self.repo / "bin/hold").write_text("")
        self.commit("Hold the checks")
        for count, number in enumerate(STOPS, 1):
            with self.subTest(signal=number.name):
                push, checkout = self.start_held_push("main")
                self.assertIn(checkout, self.worktrees())
                # Ctrl-C, a closing terminal, or an agent's command timeout signals the push's whole process group.
                os.killpg(push.pid, number)
                # The gate, outliving Git, holds the push's output until it exits.
                _, stderr = hang_guard.finish(push)
                self.assertNotEqual(push.returncode, 0)
                self.assert_kept(checkout, stderr)
                self.assertEqual(self.check_calls(of=" of cleanups"), ["kept"] * count)
                self.assert_removed(checkout)
                self.assertEqual(self.git("for-each-ref", cwd=self.remote), "")

    def test_a_stopped_gate_stops_its_checks_and_ignores_later_stops_while_it_removes_its_checkout(self):
        self.hold()
        (self.repo / "bin/hold").write_text("")
        commit = self.commit("Hold the checks")
        tools = self.base / "tools"
        tools.mkdir()
        (tools / "git").write_text(STOPPING_GIT)
        (tools / "git").chmod(0o755)
        # Ctrl-C reaches the checks too, so the gate sends them nothing and only waits.
        for count, (number, send) in enumerate(((signal.SIGTERM, os.kill), (signal.SIGHUP, os.kill),
                                                (signal.SIGINT, os.killpg)), 1):
            with self.subTest(signal=number.name):
                gate, checkout = self.start_held_gate(commit, env={"PATH": f"{tools}:{self.env['PATH']}"})
                send(gate.pid, number)
                self.assertEqual(hang_guard.wait(gate), 128 + number)
                self.assertEqual(self.check_calls(of=" of cleanups"), ["kept"] * count)
                self.assert_ended(gate)
                self.assert_removed(checkout)

    def test_a_stopped_gate_outwaits_checks_that_never_stop(self):
        checks = self.repo / "bin/_checks.py"

        def shorten(seconds):
            source, shortened = re.subn(r"(?m)^CLEANUP_SECONDS = .+$", f"CLEANUP_SECONDS = {seconds}",
                                        checks.read_text())
            self.assertEqual(shortened, 1)
            checks.write_text(source)

        self.hold()
        for name in ("hold", "unstoppable"):
            (self.repo / "bin" / name).write_text("")
        # The pushed bin/check kills its checks after 3 seconds. The gate reads its own checkout's shorter limit, so one
        # that waited no longer than that would always kill bin/check first.
        shorten(3)
        commit = self.commit("Hold checks that never stop")
        shorten(1)
        gate, checkout = self.start_held_gate(commit)
        gate.send_signal(signal.SIGTERM)
        self.assertEqual(hang_guard.wait(gate), 128 + signal.SIGTERM)
        self.assert_ended(gate)
        self.assert_removed(checkout)

    def test_removes_checkouts_that_killed_gates_left_but_never_a_running_gates(self):
        self.hold()
        (self.repo / "bin/hold").write_text("")
        self.commit("Hold the checks")
        killed, abandoned = self.start_held_push("main")
        # SIGKILL can't be caught, so the gate leaves its checkout.
        hang_guard.stop(killed)
        self.assertIn(abandoned, self.worktrees())
        # Git keeps a registration whose folder is gone, as when macOS clears old temporary files.
        cleared = self.base / "tmp/podhaven-pre-push-cleared/checkout"
        self.git("worktree", "add", "--quiet", "--detach", str(cleared))
        shutil.rmtree(cleared.parent)
        # A gate from before gates took a lock may still be using a checkout whose folder holds none.
        unlocked = self.base / "tmp/podhaven-pre-push-unlocked/checkout"
        self.git("worktree", "add", "--quiet", "--detach", str(unlocked))
        (self.repo / "bin/feature").write_text("")
        running, held = self.start_held_gate(self.commit("Hold the checks on a feature"))
        (self.repo / "bin/hold").unlink()
        released = self.commit("Release the checks")
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remote_head(), released)
        # The gates removed the killed one's checkout and the cleared registration, but none a gate may still use.
        self.assertFalse(abandoned.parent.exists(), abandoned)
        self.assertCountEqual(self.worktrees(), [self.repo, held, unlocked])
        self.assertTrue(held.is_dir(), held)
        self.assertTrue(unlocked.is_dir(), unlocked)
        self.release()
        _, stderr = hang_guard.finish(running)
        self.assertEqual(running.returncode, 0, stderr)
        self.assert_kept(abandoned, stderr)
        self.assertCountEqual(self.worktrees(), [self.repo, unlocked])

    def test_removes_the_folders_that_killed_gates_left_unregistered(self):
        gates = self.repo / ".git/pre-push-gates"
        # Killed before it took its lock, before Git registered its worktree, or after Git dropped that.
        for name, files in (("unlocked", ()), ("locked", ("lock",)),
                            # Checks that outlived their gate wrote here while another gate removed the worktree.
                            ("outlived", ("checkout/.build/xcode/check/run/tests.log", "checkout/bin/tool"))):
            folder = gates / ("podhaven-pre-push-" + name)
            folder.mkdir(parents=True)
            for file in files:
                (folder / file).parent.mkdir(parents=True, exist_ok=True)
                (folder / file).write_text(name)
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual([path.name for path in gates.iterdir()], ["failed"])
        self.assertEqual([log.read_text() for log in gates.rglob("tests.log")], ["outlived"])

    def test_finishes_a_removal_killed_once_git_had_deleted_the_checkouts_git_file(self):
        checkout = self.repo / ".git/pre-push-gates/podhaven-pre-push-halfway/checkout"
        self.git("worktree", "add", "--quiet", "--detach", str(checkout))
        # Git deletes a worktree's files in no set order, so the rest can outlast this one.
        (checkout / ".git").unlink()
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("Could not remove", result.stderr)
        self.assert_removed(checkout)

    def test_removes_a_checkout_whose_gate_was_killed_as_git_wrote_its_record(self):
        checkout = self.repo / ".git/pre-push-gates/podhaven-pre-push-recording/checkout"
        self.git("worktree", "add", "--quiet", "--detach", str(checkout))
        record = self.repo / ".git/worktrees/checkout"
        # Git locks a worktree until it is complete, and lists none while one's commondir file is empty.
        (record / "locked").write_text("initializing\n")
        (record / "commondir").write_text("")
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assert_removed(checkout)
        self.assertFalse(record.exists())

    def test_waits_for_a_starting_gate_to_lock_its_folder_instead_of_removing_it(self):
        gates = self.repo / ".git/pre-push-gates"
        starting = gates / "podhaven-pre-push-starting"
        starting.mkdir(parents=True)
        # A gate holds the lock on the folder of all the gates' until it holds the one in its own.
        every = os.open(gates, os.O_RDONLY)
        self.addCleanup(os.close, every)
        fcntl.flock(every, fcntl.LOCK_EX)
        push = hang_guard.start(["git", "push", "origin", "main"], cwd=self.repo, env=self.env, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(hang_guard.stop, push)
        with self.assertRaises(subprocess.TimeoutExpired):
            push.wait(2)
        self.assertTrue(starting.is_dir())
        own = os.open(starting / "lock", os.O_RDWR | os.O_CREAT, 0o600)
        self.addCleanup(os.close, own)
        fcntl.flock(own, fcntl.LOCK_EX)
        fcntl.flock(every, fcntl.LOCK_UN)
        _, stderr = hang_guard.finish(push)
        self.assertEqual(push.returncode, 0, stderr)
        self.assertEqual(list(gates.iterdir()), [starting])

    def test_refuses_a_push_that_leaves_a_skill_script_failing_its_tests(self):
        for name in SCRIPTS:
            shutil.copy2(ROOT / "bin" / name, self.repo / "bin" / name)
        # Without xcodebuild on PATH, bin/check-application skips the Swift checks.
        tools = self.base / "tools"
        tools.mkdir()
        for tool in ("bash", "git", "node", "python3", "shellcheck"):
            if found := shutil.which(tool):
                (tools / tool).symlink_to(found)
        self.env["PATH"] = f"{tools}:/bin"
        (self.repo / "bin/tests").mkdir()
        (self.repo / "bin/tests/test_probe.py").write_text(
            "import unittest\n\n\nclass ProbeTests(unittest.TestCase):\n"
            "    def test_runs(self):\n        pass\n")
        scripts = self.repo / ".agents/skills/example/scripts"
        scripts.mkdir(parents=True)
        (scripts / "example.py").write_text("def answer():\n    return 42\n")
        (scripts / "test_example.py").write_text(SKILL_TEST)
        accepted = self.commit("Test the example skill script")
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remote_head(), accepted)
        (scripts / "example.py").write_text("def answer():\n    return 41\n")
        self.commit("Break the example skill script")
        result = self.push("main")
        self.assertNotEqual(result.returncode, 0, "Git accepted a push whose skill tests fail\n" + result.stderr)
        self.assertIn("bin/check --full failed", result.stderr)
        self.assertEqual(self.remote_head(), accepted)
        # Each gate ran the skill suite exactly once.
        self.assertEqual(len(self.check_calls()), 2)

    def test_refuses_app_changes_without_a_check_ios_pass_before_any_tooling_check(self):
        (self.repo / "app-unchecked").write_text("")
        pushed = self.commit("Change the app without checking it")
        result = self.push("main")
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("no bin/check-ios pass covers the pushed files", result.stderr)
        self.assertEqual(self.git("for-each-ref", cwd=self.remote), "")
        self.assertEqual(self.check_calls(), [])
        call, = Path(str(self.calls) + " of pre-push-ios").read_text().splitlines()
        self.assertEqual(json.loads(call), [["origin", str(self.remote)],
                                            f"refs/heads/main {pushed} refs/heads/main {'0' * 40}\n"])

    def test_skips_pushes_that_change_only_application_code_or_pages(self):
        self.assertEqual(self.push("main").returncode, 0)
        (self.repo / "PodHaven").mkdir()
        (self.repo / "PodHaven/App.swift").write_text("struct App {}\n")
        (self.repo / "Config").mkdir()
        (self.repo / "Config/Version.xcconfig").write_text("MARKETING_VERSION = 1.0.1\n")
        (self.repo / "Packages/AppTelemetry").mkdir(parents=True)
        (self.repo / "Packages/AppTelemetry/Package.swift").write_text("// swift-tools-version: 6.4\n")
        (self.repo / "README.md").write_text("# Notes\n\nApplication notes.\n")
        self.commit("Change the application and a page")
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.check_calls()), 1)
        # Tooling tests read skill prose, so pages under bin/ and .agents/ count as tooling.
        (self.repo / ".agents/skills/example").mkdir(parents=True)
        # bin/check --documents-only holds every skill's frontmatter to the Agent Skills rules.
        (self.repo / ".agents/skills/example/SKILL.md").write_text(
            "---\nname: example\ndescription: Use the example script.\ndisable-model-invocation: false\n---\n\n"
            "# Example\n\nUse the example script.\n")
        skill = self.commit("Describe the example skill")
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remote_head(), skill)
        self.assertEqual(len(self.check_calls()), 2)

    def test_skips_project_starter_syncs_that_change_no_tooling(self):
        self.assertEqual(self.push("main").returncode, 0)
        (self.repo / ".project-starter.json").write_text('{"version": "1.0.0"}\n')
        (self.repo / "README.md").write_text("# Notes\n\nSynced notes.\n")
        self.commit("Sync Project Starter 1.0.0")
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.check_calls()), 1)
        # A sync that also changes bin/ still runs the tooling tests.
        (self.repo / ".project-starter.json").write_text('{"version": "1.1.0"}\n')
        (self.repo / "bin/synced").write_text("")
        sync = self.commit("Sync Project Starter 1.1.0")
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remote_head(), sync)
        self.assertEqual(len(self.check_calls()), 2)

    def test_reuses_a_recent_pass_for_the_pushed_tree(self):
        subprocess.run([str(self.repo / "bin/check"), "--full"], cwd=self.repo, env=self.env, text=True,
                       capture_output=True, check=True)
        self.assertEqual(len(self.check_calls()), 1)
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.check_calls()), 1)

    def test_refuses_an_ssh_push_without_a_keepalive_after_running_its_checks_until_it_is_retried(self):
        self.git("config", "core.sshCommand", self.ssh_remote())
        commit = self.git("rev-parse", "HEAD")
        result = self.push("main", remote="ssh")
        # The remote can close the SSH connection Git left idle while the checks ran, so the gate keeps their
        # pass and asks for a retry instead of letting Git fail on the closed connection.
        self.assertNotEqual(result.returncode, 0, result.stderr)
        self.assertIn("bin/check --full passed for " + commit[:12], result.stderr)
        self.assertIn("Push again", result.stderr)
        self.assertEqual(self.git("for-each-ref", cwd=self.remote), "")
        self.assertEqual(len(self.check_calls()), 1)
        result = self.push("main", remote="ssh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remote_head(), commit)
        # The retry reused the recorded pass instead of running the checks again.
        self.assertEqual(len(self.check_calls()), 1)

    def test_accepts_an_ssh_push_with_a_keepalive_once_its_checks_pass(self):
        ssh = self.ssh_remote()
        keepalive = ssh + " -o ServerAliveInterval=30"

        def push_new_tooling(name, **options):
            (self.repo / "bin" / name).write_text("")
            commit = self.commit("Add " + name)
            result = self.push("main", remote="ssh", **options)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(self.remote_head(), commit)

        # Git takes its SSH command from GIT_SSH_COMMAND, then from -c options and repository settings.
        self.git("config", "core.sshCommand", keepalive)
        push_new_tooling("setting")
        self.git("config", "core.sshCommand", ssh)
        push_new_tooling("option", options=("-c", "core.sshCommand=" + keepalive))
        push_new_tooling("environment", env={"GIT_SSH_COMMAND": keepalive})
        # Each new tree's checks ran once, during its only push.
        self.assertEqual(len(self.check_calls()), 3)


if __name__ == "__main__":
    unittest.main()
