---
name: "concurrent-my-mac-test-runs"
description: "Only one My Mac test run can use the PodHaven test host at a time; a machine-wide lock taken by bin/check-ios, bin/check-application, and bin/with-my-mac-lock makes runs wait. An unlocked run kills the other's host, whose tests report \"Test crashed with signal kill\" at 0.000s."
type: "reference"
---

# Concurrent My Mac test runs

Only one `PodHaven` test run on the My Mac destination can safely run at a
time on this machine, across every checkout and agent session. When a second
`xcodebuild test` installs the test host, the first run's host is killed. The
result bundle then reports tests failed with `Test crashed with signal kill`
(or `Test crashed with signal kill before establishing connection`) at 0.000
seconds.

Observed on 2026-10-14. Two sessions started full test runs in different
worktrees about a minute apart. All 2395 tests in the later run failed this
way, and the earlier run failed its Siri performance phase. On 2026-10-28 a
separate `xcodebuild` install killed a running full suite's host after agents
had been asked to check `pgrep` first; that manual check is not enough.

`bin/check-ios`, PodHaven's Swift phases in `bin/check-application`, and
`bin/with-my-mac-lock` share a machine-wide lock, so runs wait for each other
instead. The
[Swift validation page](../docs/swift-validation.md#validation-slots-and-the-my-mac-test-lock)
describes it. Wrap every focused My Mac `xcodebuild test` in
`bin/with-my-mac-lock`. Runs that skip the lock, such as Xcode's own test
action or a checkout from before the lock existed, can still collide.

Treat a run whose failures are all `signal kill` at 0.000s as invalid evidence
and rerun it; it says nothing about the code under test. If the build is under
`/var` or `/tmp`, though, every run fails so, because macOS won't open the test
host there; see the
[push gate](../docs/tooling-tests.md#tooling-pre-push-gate).

The lock serializes only the `xcodebuild test` phases, not load. On 2026-11-09
about ten concurrent full test runs saturated the Mac and all failed. Heavy
runs now also queue for machine-wide validation slots, taken before this lock,
and `bin/check-ios` sends a committed revision's run to the
[second Mac](../docs/swift-validation.md#second-mac) when it has a free lane,
which takes that run off this Mac's lock; PodHaven's own Swift phases still run
here. A failure while the host is saturated can still come from load alone.
