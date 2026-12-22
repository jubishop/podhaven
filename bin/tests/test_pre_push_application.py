"""Push through the managed pre-push hook into a disposable remote and check bin/pre-push-application."""

import json
import os
from pathlib import Path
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


ROOT = Path(__file__).resolve().parents[2]
# Stands in for the tooling tests: it records where it ran, waits while its checkout holds bin/hold until the test
# releases it, and fails while its checkout holds bin/broken.
APPLICATION = f"""#!{sys.executable}
import os, pathlib, sys
with open(os.environ["CHECK_CALLS"], "a") as calls:
    calls.write(os.getcwd() + "\\n")
if pathlib.Path("bin/hold").exists():
    print("Holding the check", flush=True)
    with open(os.environ["CHECK_HOLD"]) as hold:
        hold.read()
sys.exit(1 if pathlib.Path("bin/broken").exists() else 0)
"""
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


class PrePushApplicationTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="podhaven pre-push ")
        self.addCleanup(temporary.cleanup)
        self.base = Path(temporary.name).resolve()
        self.repo = self.base / "checkout"
        self.remote = self.base / "remote.git"
        self.calls = self.base / "check calls"
        self.holding = None
        # Gates put their checkouts in the temporary folder, which the test then removes even after a failure.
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
        (self.repo / ".gitignore").write_text(".cache/\n")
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

    def push(self, *refs, remote="origin", options=(), env=None):
        return hang_guard.run(["git", *options, "push", remote, *refs], cwd=self.repo,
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

    def start_held_push(self, *refs):
        """Start a push, returning it and its checkout once its fake checks wait for release."""
        push = hang_guard.start(["git", "push", "origin", *refs], cwd=self.repo, env=self.env, text=True,
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.addCleanup(hang_guard.stop, push)
        watchdog = threading.Timer(hang_guard.HANG_LIMIT, hang_guard.kill, (push,))
        watchdog.start()
        self.addCleanup(watchdog.cancel)
        # Git passes the pre-push hook its own standard output.
        for line in push.stdout:
            if line.startswith("Holding the check"):
                return push, Path(self.check_calls()[-1])
        self.fail("The push never reached its checks:\n" + push.stderr.read())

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

    def check_calls(self):
        return self.calls.read_text().splitlines() if self.calls.exists() else []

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
        # Each check ran in a disposable checkout that the hook removed afterward.
        for call in calls:
            self.assertFalse(Path(call).exists(), call)
        self.assertEqual(self.git("worktree", "list", "--porcelain").count("worktree "), 1)

    def test_removes_its_checkout_when_a_signal_stops_it_mid_check(self):
        self.hold()
        (self.repo / "bin/hold").write_text("")
        self.commit("Hold the checks")
        for number in (signal.SIGTERM, signal.SIGHUP):
            with self.subTest(signal=number.name):
                push, checkout = self.start_held_push("main")
                self.assertIn(checkout, self.worktrees())
                # A closing terminal or an agent's command timeout signals the push's whole process group.
                os.killpg(push.pid, number)
                # The gate, outliving Git, holds the push's output until it exits.
                hang_guard.finish(push)
                self.assertNotEqual(push.returncode, 0)
                self.assertFalse(checkout.parent.exists(), checkout)
                self.assertEqual(self.worktrees(), [self.repo])
                self.assertEqual(self.git("for-each-ref", cwd=self.remote), "")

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
        self.commit("Hold the checks on a feature")
        running, held = self.start_held_push("HEAD:feature")
        (self.repo / "bin/hold").unlink()
        released = self.commit("Release the checks")
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remote_head(), released)
        # That gate removed the killed gate's checkout and the cleared registration, but none a gate may still use.
        self.assertFalse(abandoned.parent.exists(), abandoned)
        self.assertCountEqual(self.worktrees(), [self.repo, held, unlocked])
        self.assertTrue(held.is_dir(), held)
        self.assertTrue(unlocked.is_dir(), unlocked)
        self.release()
        _, stderr = hang_guard.finish(running)
        self.assertEqual(running.returncode, 0, stderr)
        self.assertCountEqual(self.worktrees(), [self.repo, unlocked])

    def test_refuses_a_push_that_leaves_a_skill_script_failing_its_tests(self):
        for name in ("check-application", "_ios_app.py", "_ios_build_slot.py", "_ios_lane_host.py", "_ios_slots.py",
                     "_ios_step.py", "_swift_phases.py"):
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
        (self.repo / "Packages/AppTelemetry").mkdir(parents=True)
        (self.repo / "Packages/AppTelemetry/Package.swift").write_text("// swift-tools-version: 6.4\n")
        (self.repo / "README.md").write_text("# Notes\n\nApplication notes.\n")
        self.commit("Change the application and a page")
        result = self.push("main")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(len(self.check_calls()), 1)
        # A new branch adds no commits that the remote lacks.
        self.git("branch", "feature")
        self.assertEqual(self.push("feature").returncode, 0)
        self.assertEqual(len(self.check_calls()), 1)
        # Tooling tests read skill prose, so pages under bin/ and .agents/ count as tooling.
        self.git("checkout", "--quiet", "feature")
        (self.repo / ".agents/skills/example").mkdir(parents=True)
        # bin/check --documents-only holds every skill's frontmatter to the Agent Skills rules.
        (self.repo / ".agents/skills/example/SKILL.md").write_text(
            "---\nname: example\ndescription: Use the example script.\ndisable-model-invocation: false\n---\n\n"
            "# Example\n\nUse the example script.\n")
        skill = self.commit("Describe the example skill")
        result = self.push("feature")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.remote_head("feature"), skill)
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
