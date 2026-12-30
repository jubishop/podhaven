---
status: current
---

# Writing tests

What a change's tests must show, and how to keep them fast and reliable.
[Swift validation](swift-validation.md) covers running them.

## Test-driven development

Every regression fix and functional change requires an automated test that
fails before implementation and passes afterward; this is stronger than the
[shared policy](foundation/engineering-policy.md#test-driven-development),
which allows exceptions. Preserve PodHaven's Swift Testing fixtures and
suite-level filters from [AGENTS.md](../AGENTS.md#testing), and use focused
`unittest` runs for tooling.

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
Foreground silence-priority tests use an already-analyzed cache fixture to
verify real worker priority and completion without waiting for audio I/O.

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
Keep views installed and preserve their rendered assertions.

My Mac renders text at the default size whatever Dynamic Type size a view or
its host sets, though views still read the size set. On 2026-11-27, body text
kept its default height at `.accessibility5` set through the `dynamicTypeSize`
modifier or environment value, or through a `preferredContentSizeCategory`
trait override on the hosting controller, window, or scene, and measured the
same through `sizeThatFits` outside a window at `.large` and
`.accessibility5`. `UIFont.preferredFont(forTextStyle:compatibleWith:)`
returned the default point size for the largest category
(jubishop/podhaven#1123). So on My Mac:

- Hosted tests can't check layout that depends on rendered text size, such as
  wrapping or truncation, at large sizes. A narrower row can stand in, as
  `SettingsRowLayoutTests` and `SilencePickerLayoutTests` do, and
  `bin/simulator-check` with `--content-size` checks real sizes; see
  [Simulator check settings](simulator-checks.md#simulator-check-settings).
- Hosted tests can check layout that branches on the environment's
  `dynamicTypeSize`, such as on `isAccessibilitySize`, by setting the size and
  measuring fixed-size views, as `SettingsRowLayoutTests` does.

On My Mac, hiding the test host, such as with Hide Others from another app,
minimizing its window, or switching to a Space without its window moves its
scene to the background, where SwiftUI stops rendering hosted views.
`withHostedTestWindow` therefore keeps the scene's window on screen while the
app is hidden, shows it on every desktop and on other apps' full-screen
Spaces, and disables its minimize button and Minimize command. Only an
accessory app's windows can join another app's full-screen Space, so the test
host becomes one, without a Dock icon or menu bar, and its window then appears
over a full-screen app during a run. It also brings back a minimized or hidden
window without activating the app, which covers a window minimized another
way, such as with Minimize All, and a test host hidden before its first
hosted test, which it also unhides. After a hide, UIKit treats the returned
window as off screen until it next checks the window, so the helper then posts
an active-Space change, which makes UIKit check it. A test that builds its own
window in that scene calls `keepTestSceneOnScreen` first.

On My Mac, `drawHierarchy(in:afterScreenUpdates:)` blends materials with the
desktop behind the test host's window, so moving that window changes their
pixels. A test that compares two captures of a view with a material renders
them with `layer.render(in:)`, which draws the view's own layers
(jubishop/podhaven#1204).
