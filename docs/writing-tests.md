---
status: current
---

# Writing tests

What a change's tests must show, and how to keep them reliable.
[Swift validation](swift-validation.md) covers running them.

## Test-driven development

Every regression fix and functional change requires an automated test that
fails before implementation and passes afterward; this is stronger than the
[shared policy](foundation/engineering-policy.md#test-driven-development),
which allows exceptions. Preserve PodHaven's Swift Testing fixtures from
[AGENTS.md](../AGENTS.md#testing), and use focused `unittest` runs for tooling.

## Test cost and coverage

Shared rules are in [test cost and coverage](foundation/engineering-policy.md#test-cost-and-coverage).
PodHaven's Swift tests already support concurrency through per-test Factory
isolation. Preserve that design. Before adding concurrency elsewhere, identify
shared files, processes, data, and services and provide independent setup and
cleanup. Do not hide races with retries, longer timeouts, weaker assertions,
or serialization of the Swift suites.

Use event signals or database observations to wait for asynchronous work.
Keep the real work and its outcome assertions; avoid repeated prerequisite
journeys when an isolated fixture supplies the same starting state. Test each
worker's configured priority once, then cover actual priority execution and
overrides in the shared scheduler. Keep real audio decoding and the complete
download-to-analysis journey in their dedicated tests.

## Polled waits

`Wait.until` and `Wait.forValue` poll for a condition. New tests await its
event instead, as [AGENTS.md](../AGENTS.md#testing) says, and poll only where
no event exists.

A wait gives up once its budget of polls has passed on time, or after five
minutes. A poll is late, and uses up no budget, when its delay overran or the
main actor didn't answer during it: the test host is then too busy for the
awaited work too. So a real failure still fails in about 10 seconds on a quiet
host, and a wait on a busy one lasts until the work is done. A check that
something never happens expects its wait to run out, so it passes
`countLatePolls: true`, or a busy host could hold it for the full five minutes.

Polls run at the test's own priority, since work that a polled block starts
inherits it, a database observation's task included. Until 2026-12-30 they ran
at `.background`. In a full run on the Mac mini, such work then waited past the
budget in six tests that start it while they poll, and a seventh's container
outlived it (jubishop/podhaven#1402).

Both signs matter. On 2026-12-29, with every test started at once, 97% of the
polls' delays ended on time while the main actor took 0.8 seconds to answer at
the median and 7.4 at worst.

**Decision, 2026-12-29:** this replaced the rule against lengthening polls,
for `Wait` itself only (jubishop/podhaven#1397). That rule had tests converted
to events as they failed, but on a loaded Mac each full run failed new ones.
Don't raise a call site's budget, add retries, weaken assertions, or serialize
suites instead.

## Hosted view tests

Hosted view tests use `withHostedTestWindow` to perform their first layout
inside the test's dependency context and await UIKit appearance and teardown.
It lets a push or other transition that the test leaves running end before it
closes the window. On a busy host, closing during a push made UIKit report
unbalanced appearance calls, which fails the run (jubishop/podhaven#1433). Keep
views installed and preserve their rendered assertions.

Views render at the Dynamic Type size that they or their host set, so a hosted
test can check wrapping and truncation at a large size. A narrower row can stand
in for large text, as in `LargeTextLayoutTests`, when the test compares heights
that must share a text size. The Simulator's screen has three pixels to a point,
so a measured width or height can round up by a third of one.

`drawHierarchy(in:afterScreenUpdates:)` blends materials with what is behind
them, which can change between two captures, as the desktop did when the tests
ran on a Mac. A test that compares two captures of a view with a material
renders them with `layer.render(in:)`, which draws the view's own layers
(jubishop/podhaven#1204). On a Simulator, that draws neither the material nor
scroll edge effects, only the view's content, so `PlayBarSheetTests` compares
only the transcript's text. On a Mac, its captures twice differed by 402 bytes,
as many as the color bytes in one full-width row of the panel, for a cause never
found (jubishop/podhaven#1415).
