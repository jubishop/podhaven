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

## Package tests

`PodHavenKit`'s tests run with `swift test` on the Mac and, in the `PodHaven`
plan, on iOS, in a process without the app. The package has two test products:

- **`PodHavenKitTests`** holds the tests. A test of code that macOS lacks goes in
  `#if os(iOS)`.
- **`PodHavenKitTesting`** holds what those tests share with the app's: a fake for
  each system service and repository protocol that the package declares, each
  test's database, the [fixtures](#fixtures), and helpers such as `Wait`,
  `TestFiles`, `LogCapture`, `CacheHelpers`, `PlayHelpers`, `TestContainerTrait`,
  and `Create`, which builds models and saves them.

`PodHavenData`'s tests, those of its migrations and repositories included, are in
`PodHavenKitTests` too, since a process has room for one `autoRegister()`. Package
tests don't use `@testable`, so give a declaration that a library uses itself, and
that only they call from outside it, `package` access. A helper that only tests call
never goes in `PodHavenKit` or `PodHavenData`: keep it with the tests that call it,
or in `PodHavenKitTesting` when the app's tests share it.

A repository's fake, such as `FakeRepo`, wraps the real one, so a test can count,
hold, or fail its calls. `SmartListRepo` has no protocol, so tests use the real
one. A test stays in `PodHavenTests` when it needs code that is still in the app,
as those that play through a widget intent, Siri, or CarPlay do, and those that
start Sentry as `AppLauncher` configures it. So does one that answers an alert: `answerAlert` taps its button in a window, through the app's
`customAlert`. A package test can only read `Container.shared.alert().config`.

What only the app can do for the package, it registers or passes in, and each side
has its tests:

- **Database launch:** `AppDB.Hooks` holds what the app adds, such as launch
  milestones. Package tests pass their own, and `AppDBLaunchTests` and
  `LaunchMilestoneTests` check the app's.
- **Background tasks:** the package starts one with `startBackgroundTask`. Its
  tests check what it asks for through `FakeBackgroundTasks`, and
  `BackgroundTaskTests` checks what the app answers.
- **Feed refreshes:** a refresh asks the app whether it is active, and to start what a
  background launch needs. Package tests answer through `FakeAppServices`, and
  `AppServicesTests` checks the app's own answers, which `registerAppServices()`
  supplies.
- **Playback:** `PlayManager` asks the app to name its state for the logs.
  `AppServicesTests` checks the app's own answer.
- **Artwork:** `PlayManager`, the podcast page, and notifications have the app load it.
  Package tests answer through `FakeArtworkLoader`, on iOS only, and
  `AppServicesTests` checks the app's own answer.
- **Navigation:** `Navigation` has the app end text editing before a new screen
  opens, which does nothing in package tests. `KeyboardSafetyTests` checks the app's
  own answer.
- **Now playing sheets:** `Navigation` has the app open the play bar's sheet and the
  on-deck episode's detail. Package tests record each opened sheet in
  `FakeAppServices`, and `AppServicesTests` checks the app's own answers.
- **OPML imports:** `OPMLViewModel` has the app open the import sheet. Package tests
  record each opened sheet in `FakeAppServices`, and `SheetAlertPresentationTests`
  checks the app's own answer.
- **Siri request records:** `SiriRequestDiagnostics` asks the app to name its state,
  and whether the phone is unlocked and CarPlay connected. Package tests answer
  through `FakeAppServices`, and `AppServicesTests` checks the app's own answers.
- **Distribution:** `AppInfo` asks the app how it was distributed, which a test
  answers with a registration of its own. Nothing tests the app's own answer, which
  only a release build gives.
- **Remote commands:** `CommandCenter` has the app prepare for playback before it
  passes on each command. `BackgroundCommandCenterLaunchTests` checks the app's own
  answer.

**Registering fakes:** `registerKitFakes()` in `PodHavenKitTesting` gives each of
those services its `.test` context. Factory calls one `autoRegister()` in a
process, so each test target declares its own, which calls that first and then
registers fakes for services of its own. `PodHavenKitTests` adds only what the
app would supply: a `FakeBundle`, since its process has no app bundle,
`FakeBackgroundTasks`, `FakeAppServices`, and `FakeArtworkLoader`. Each target
also declares its own `.container`, a `TestContainerTrait` that ends the
long-lived tasks and sleeps a test leaves running, and what the target's own
services do. When a service moves into the package, move its fake to
`PodHavenKitTesting` and its registration to `registerKitFakes()`. Keep what a
fake does with the app's own types in the app's tests.

**One copy of FactoryKit and Sentry:** a second copy of FactoryKit has a container
of its own, where no fake is registered, and a second copy of Sentry an SDK of its
own, which nothing starts. A test bundle that runs in the app links
`PodHavenKitTesting` and never `PodHavenKit`, `PodHavenData`, `GRDB`, `FactoryKit`,
`AppTelemetry`, or `Sentry`, which its files still import, and nothing links
`FactoryTesting`. See [Factory v3](../memory/factory-v3-migration.md).

## Fixtures

The recorded feeds, OPML files, iTunes results, transcripts, and audio that tests
read are in `PodHavenKit/Sources/PodHavenKitTesting/Fixtures`, one copy for the
package's tests and the app's. Load one with `TestBundle.loadAsset(named:in:)`,
whose `AssetFolder` names its folder, or find a recording in `Audio` with
`TestBundle.audioURL(named:)`. To add one, put its file in that folder.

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

## UI tests

`PodHavenUITests` holds XCUITest journeys through the running Development app, on
an iPhone Simulator. Add one for a gesture, a presentation, or navigation that
unit and hosted tests can't reach. Keep the checks of rules, such as which
episodes a Smart List matches, in unit tests: a journey takes about 10 seconds,
and each screen it [audits](#audits) about 7 more.

Group journeys in a class for each feature, marking test methods `@MainActor`,
and put the steps they share in `Journeys.swift`. Each class needs an entry in
[the map](#which-ui-tests-a-landing-runs), which also lists the sample data,
`Journeys.swift`, `Audit.swift`, and `TextColors.swift`, since every journey uses
them. Run one class, or one test, with:

```sh
bin/test-ios -only-testing:PodHavenUITests/OnDeckTests
```

See a new journey fail with its feature broken, such as with the modifier it
tests removed. Use a [Simulator check](simulator-checks.md) instead when the
question needs answering only once.

### Starting data

`XCUIApplication.podHaven(_:settings:dark:largeType:)` launches the app with
`PODHAVEN_UI_TEST` in its environment, which only a debug build reads, in
`PodHaven/UITesting/`. The app then:

- erases its files and settings, so no journey sees what another left;
- starts with an `empty` library, or with the `sample` podcasts and queue that
  `SamplePodcast` and `SampleLibrary` make up;
- answers every request in its own process, in `SampleNetwork`, from the same
  sample podcasts: searches, charts, feeds, artwork, and audio. It fails any
  other request and logs an error;
- reads Siri and notification permission as denied, so no prompt covers the app;
- offers transcription, on every Simulator, with a speech model that never
  finishes downloading, so a transcription stays at its beginning;
- runs the work it would start at a low priority, such as transcription, at the
  priority of whatever starts it, since a busy Mac can leave low-priority work
  waiting longer than a journey does (jubishop/podhaven#1475);
- keeps UIKit's animations off.

The `settings` argument names stored settings for that launch, as in
`["showNowPlayingInUpNext": true]`. `dark: true` turns on the app's dark mode, and
`largeType: true` the largest type.

The queue's three episodes have black, pure green, and white artwork in turn, for
what the player shows over it. Of 152 colors measured on iOS 27.3 on 2027-01-01,
text had the least contrast in dark mode over green on the player's glass and in
its speed popover, and over white on the transcript panel. In light mode, it had
the least over black on all three. The same colors leave the glass nearest to its
icons.

### An app reported ended too late

`launch()` first ends the app that the last launch left running. On a busy Mac, it
can fail a journey that has done nothing wrong, after 60 seconds:

```text
Failed to terminate com.artisanalsoftware.PodHaven.dev:54234: Failed to terminate com.artisanalsoftware.PodHaven.dev:0
```

The app had exited, and the Simulator said so too late. `bin/test-ios` and
`bin/check-ios` look for that exit in the runner's `Session-*.log` and, when it shows
one in time, run the test once more. Otherwise they fail, and say that no log shows
it. They leave the log under `diagnostics` in the `.validation` folder beside the
result bundle.

A [Simulator check](simulator-checks.md) does neither. Export its log with
`xcrun xcresulttool export diagnostics --path <result bundle> --output-path <folder>`,
and look for the process that the failure names:

- **The Simulator was late** if "Automation session connection to pid 54234
  interrupted" comes right after "Waiting for termination", long before "Failed to
  terminate … after 60.0s". Run the test again.
- **The app was still running** if that line is missing or comes after the failure,
  which is also when `bin/test-ios` and `bin/check-ios` fail. File an issue, since
  that hasn't been seen without freezing the Simulator's `launchd_sim`.

On iOS 27.3 on 2027-01-01, that line came within 6 milliseconds of the request in
all 91 ends measured under `cpu-load`, while the Simulator took up to 58 seconds to
report one. Its `runningboardd`, which passes the news on, was left waiting for a
CPU at background priority (jubishop/podhaven#1479).

### Finding controls

Find a control by the text it shows. A button that shows only an icon has its
symbol's label, which Apple words and can change, so each `AppIcon`'s
`imageButton` and `swipeButton` has its title as an accessibility identifier:
`app.buttons["Queue at Bottom"]`. Give another control an identifier only when a
UI test needs one.

Swipe with an element's `swipeLeft()` or `swipeRight()`, never with a drag between
coordinates, which [opens no swipe actions](simulator-checks.md#settings-and-the-iphone-duo-in-a-driver)
on some devices.

### Audits

A journey calls `app.performPodHavenAudit()`, in `Audit.swift`, once each screen
it covers has loaded. That checks the screen's hit regions, contrast, clipped
text, and Dynamic Type. A failure names only the check, so the log's `Audit issue`
line and the attachment of that name give the element. A journey needn't audit a
screen that it only passes through and another audits.

Run a journey that audits again with `dark: true`, where the audit checks
contrast alone, since no other check depends on the colors. That takes about a
second a screen.

A form or grid longer than the screen gets `.longForm`, for hit regions and
contrast alone. The clipped text and Dynamic Type checks enlarge the type, which
moves rows off the screen, and they misread those. Look at a change to such a
screen at the largest type in a [Simulator check](simulator-checks.md).

Scroll to the middle of a screen that gets audited with `app.scrollDown()`, which
always stops in the same places. A swipe coasts to a different place each time, and
at some of them the contrast check
[never finishes](ios-app/README.md#accessibility-audits).

No journey audits Send Feedback, in Settings, which only release builds show,
since UI tests run a debug build.

The contrast check reads only texts. A control's icon needs 3:1, so measure one
that can fall short, as on glass, with `app.expectContrast(of:atLeast:)`, as
`PlaybackTests` does for the player's. It leaves out disabled ones, which are dim on
purpose: Transcribe once the episode has a transcript, Next Chapter in the last
chapter, Loading in place of Play, and the others while the speed popover is open.

Fix what an audit finds:

- **Contrast:** use the text colors in `TextColors.swift`, `.muted`, `.danger`, and
  `.accentText`, and `TitledSection` for a section with a title.
- **Menu pickers:** the check passes over a picker's value, which the system draws in
  its own gray, so give each menu picker `.tint(.muted)`.
- **Placeholders:** the check passes over these too, and the system's grays fall as
  low as 1.7:1. Make each field with `TextField(placeholder:text:)`, and give a
  `searchable` screen, which ignores a style on its prompt, `.mutedSearchPrompt()`.
  `TextColorTests` measures every placeholder and menu picker, so add a new one's
  screen to it.
- **Hit regions:** iOS takes taps up to 44 points a side around a small button, but
  the check sees only its frame. Give one that should stay small
  `.contentShape(.accessibility, HitRegion())`, as `AppIcon`'s `imageButton` does.
- **Toolbar buttons:** show an icon, since the check can't read text on glass.

Exempt only an element that fails on purpose or that the audit misreads:

- `AuditExemption` lists those on every screen, by name and with the reason, such
  as the rows that [stop growing](../AGENTS.md#exceptions-to-the-shared-ios-rules)
  at a large text size.
- `measuring` names text that the contrast check misreads, which the helper
  measures from its pixels instead. The check compares the two commonest colors,
  which on glass or in a shadow are two shades of the background, and beside a
  solid icon can be the icon's. It skips text that a bar covers.
- `covered` names text that a sheet's header covers, where the check reads the
  header. It finds what a navigation bar, the play bar, or the keyboard covers by
  itself.
- `pushedOff` names text that larger type pushes off the screen, which the Dynamic
  Type check then can't find.

### Which UI tests a landing runs

A [landing check](ios-app/README.md#landing-checks), which `bin/check --full`
includes, runs only the UI tests that the change selects by
[`ui-tests.json`](../ui-tests.json), or `TabTests`, the smoke set, for a file that
the map doesn't place. Every release runs them all.
