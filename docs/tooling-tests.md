---
status: current
---

# Tooling tests and the push gate

What the repository's tooling tests cover, how they stay isolated, and when a
push runs them.

## Tooling tests

`bin/tests` covers cache ownership and package cloning; Project Starter tests
the knowledge tools. `bin/smoke-knowledge` checks real QMD retrieval and
linked-worktree isolation in disposable repositories. It reuses
`~/.cache/qmd/models` and does not publish changes.

Every tooling test suite, in `bin/tests` and `.agents`, imports
`bin/tests/service_guard.py`. It puts failing stand-ins for commands that
reach live services, such as `sentry`, `gh`, `ssh`, `llm`, and
`xcodebuild`, ahead of `PATH`. A test that runs one fails, even when the
script under test ignores the failure, instead of acting on real accounts.
Fake every such command a script under test runs. A test that runs one on
purpose claims the blocked calls with `service_guard.take_blocked()`.
Run one suite with `python3 -B -m unittest discover -s bin/tests -p 'test_swift_phases.py'`,
which keeps the guard importable; a dotted `bin.tests` module name fails to
import it instead of running unguarded.

Tooling tests run fixture commands through `bin/tests/hang_guard.py`, with
`hang_guard.run`, or `start` and `finish` for a command the test talks to
while it runs, instead of choosing their own timeouts. Fixture commands start
many fake commands, each a fresh interpreter, so a loaded machine can slow a
run far past its usual time although nothing hangs. The shared `HANG_LIMIT`
therefore only stops a real hang, and machine load never decides a test's
outcome. Each command starts in its own session; on a timeout, the helper
kills that whole process group and waits for it to end, so the test reports
one `TimeoutExpired` and its temporary directory still cleans up. A command
that dies early leaves its fakes running, where no timeout reaches them, so
wrap the script of one that waits, such as for a stop, in `hang_guard.limited`,
which ends it after `HANG_LIMIT`. Keep a short wait only where its expiry is
the assertion. Give each subtest that runs a release or gate command its own
fixture, so one interrupted or failed run can't fail the subtests after it.

### Suites that run together

`bin/check-application` runs a few test files at a time, inside the one
validation slot it holds, and prints each file's output whole once it ends. It
starts the longest files first and names each file that fails, runs no test,
or, on a Mac, skips one. Each file runs under the supervisor in
`bin/_ios_step.py`, so when the checks stop, even by SIGKILL, it ends too, with
the commands it started.

So a test file must share nothing with another: keep its home folder,
checkout, caches, locks, and records in a temporary directory of its own, and
only read the real checkout. That also keeps apart the runs of two worktrees
at once.

On this Mac on 2026-12-23, at 1-minute loads of 15–157 on 18 cores, all 204
tests took 151–167 s one file after another, 73 s two at a time, and 61–63 s
three, four, or six at a time. `test_swift_phases.py` alone takes about 60 s,
so only a shorter longest file would make the suites end sooner.

## Tooling pre-push gate

`bin/pre-push-application` first runs the bundle's `bin/pre-push-ios`, which
refuses a push that changes the app's covered files without a recorded
`bin/check-ios` pass for them. It never runs the check itself, so run
`bin/check --full` before pushing application changes.

**Decision — 2026-11-06:** The pre-push hook enforces the tooling tests, so a
Project Starter sync or direct tooling push can't leave them failing on `main`
unnoticed. After the managed
[document checks](foundation/engineering-policy.md#pre-push-hook),
the gate runs `bin/check --full`, which includes the skill and helper tests
under `.agents`, on a revision pushed to `main` that changes tooling,
in a disposable linked worktree, and Git refuses the push when it fails or
cannot run. Uncommitted edits neither hide nor cause a failure.

The worktree goes in `pre-push-gates/` in the clone's Git directory, never in
macOS's temporary folder: My Mac tests can't run from a build under `/var` or
`/tmp`. Those link into `/private`, which Xcode leaves out of the path it
installs the test host at, and macOS then won't let the host open:
`syspolicyd` logs `App wrapper check failed` and `Denying target with bad app
wrapper`. The run seems to hang, then fails after about five minutes with `Test
crashed with signal kill before establishing connection`. On 2026-12-23, one
suite failed so from `$TMPDIR` and was denied from `/tmp`, but passed from the
Git directory, also through an ordinary symlink, which Xcode resolves
(jubishop/podhaven#1303).

When the checks fail or are stopped, the gate moves their Swift logs and result
bundles to a folder in `pre-push-gates/failed/`, which keeps the newest three,
and prints its path. The next gate does the same for one that was killed. A
build that a stop's SIGTERM ends leaves only its log, since `xcodebuild` then
writes no result bundle.

A gate that Ctrl-C, SIGTERM, or SIGHUP stops, as a closing terminal or an
agent's command timeout does, ends its checks, waits for them to clean up, and
only then removes its worktree, ignoring later stops. The
[engineering policy](foundation/engineering-policy.md#pre-push-hook) sets how
long it waits. SIGKILL can't be caught, so each gate run first removes the
`podhaven-pre-push-*` worktrees that killed gates left, and any such folder in
`pre-push-gates/` that Git no longer lists or never did, since nothing else
clears the Git directory. A running gate holds a lock in its worktree's
folder, so no other gate removes it, even one pushing from another worktree of
the clone. A gate locks `pre-push-gates/` itself while it sweeps, and while it
makes and locks its own folder, so a sweep never takes a starting gate's.

Tooling is every path under `bin/` and `.agents/`, including pages, because
tooling tests read skill prose, and every other non-Markdown path outside the
application targets except `.project-starter.json`. No tooling test depends on
that manifest's contents, and every `bin/check` mode compares it with the
managed files, so a Project Starter sync that changes no other tooling skips
the gate. Pushes that change only the application targets, `Packages/`, or
other Markdown skip it too. When `main` is new on the remote, or its old
commit isn't in the clone, the gate counts the commits that the remote's `main`
didn't hold at the last fetch, even ones on its other branches, since pushing
them there checked no tooling.

**Decision — 2026-12-28:** The gate runs `bin/check --full` only for a push to
`main`, including one that also pushes other branches. A push to another branch
can't leave the tooling tests failing on `main`: landing the branch runs
`bin/check --full` on what it merges, and a direct push to `main` still meets
the gate. A gated branch push mostly repeated the landing's check, and one held
up a handoff for over an hour, waiting for a build slot
(jubishop/podhaven#1384). So a branch can be pushed with failing tooling, which
shows when it lands or someone runs `bin/check --full` on it. The document
checks and `bin/pre-push-ios` still cover every branch.

The gate reuses a recent passing `bin/check --full` for the same tree, so
running `bin/check --full` on the final clean commit before pushing to `main`
makes the gate nearly instant. Rebasing changes the tree, so the gate runs the
tooling tests again, though a pass of the Swift checks for the same app files
still counts.

**Decision — 2026-11-08:** Git opens an SSH connection and reads the remote's
refs before it runs the hook, then leaves that connection idle until the hook
finishes. GitHub can close it during a full run, so the push used to fail
after the checks passed, with exit status 141 and no other message. Smart
HTTPS remotes don't hold a connection across the hook. Two measures keep a
gated SSH push from failing that way:

- **Keepalive:** `bin/setup-application`, which `bin/setup`, `bin/prep-worktree`,
  and each new worktree run, sets the repository's `core.sshCommand` to
  `ssh -o ServerAliveInterval=30`. It leaves an SSH command that is already
  configured alone: `GIT_SSH_COMMAND`, `GIT_SSH`, or `core.sshCommand` in any
  scope.
- **Fallback:** when the gate runs the tooling tests in full for an SSH
  remote whose SSH command has no positive `ServerAliveInterval`, it lets
  them record their pass and then refuses the push, saying the checks passed
  and to push again. Git can still exit with status 141 after that message,
  because it writes to the closed connection as it disconnects. The retry
  reuses that pass at once. A keepalive set only in `~/.ssh/config` isn't
  detected, so such a push takes the retry.
