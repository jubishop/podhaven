---
name: "second-mac-run-timeline"
description: "When a bin/test-all run on the second Mac, real or a tooling test's fake lane, leaves no evidence, the host's unified log still dates when each lane run started and ended and whether it reached its end checks."
type: "reference"
---

# Second Mac run timeline

When a run on the [second Mac](../../docs/development-workflow.md#second-mac)
leaves no evidence, as a tooling test's fake lane whose temporary folder is
gone, the host's unified log still dates each lane run. Run
`/usr/bin/log show --style compact --start '<date> HH:MM:SS' --end '<date> HH:MM:SS'`
on the host, by full path, since over SSH its zsh runs its own `log` builtin
instead. `--start` and `--end` refuse fractions of a second, though the lines
show milliseconds. On macOS 27, on 2026-12-01, these lines marked a run:

- `kernel` `running binary "zsh"`: each SSH command's session. A run makes
  three, for its probe, its push's `git-receive-pack`, and its lane attempt,
  with `sh` and `bash` from the push's `GIT_SSH_COMMAND` before the second.
  The attempt ran `_test_lane_host.py` under `lockf` then; since 2026-12-03
  it runs it under home-infra's lane lock helper, another `/usr/bin/python3`.
- `Membership API: translate identifier`, logged as `python3` or `git`: each
  start of Apple's `/usr/bin/git` or `/usr/bin/python3`. A client's start made
  1 and then 12; a run there that passed ended with 3 more, for its
  `checkout_after`, and one that failed with none.
- `Python[<pid>] Retrieve Group by ID` from the `_test_lane_host.py` process:
  its archiving of the run's evidence, so the run's end.

That day, these showed that the holder in jubishop/podhaven#1203's flaky
`SecondMacTests` run ended about 1 second sooner than complete runs, with no
`checkout_after`: its run there failed after printing its xcodebuild line,
which freed the lane for the second run.
