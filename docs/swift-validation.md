---
status: current
---

# Swift validation

How to run PodHaven's Swift checks, in full or focused. The
[validation table](development-workflow.md#checks-and-project-extensions) says
which a change needs.

## Current-revision Swift validation

Use this full-suite procedure when the [validation policy](development-workflow.md#checks-and-project-extensions)
requires it for functionally material changes. For a PR merge, integrate its
current head with the latest `main` before validation and verify the merge
will contain the tested tree. For the final clean revision, run:

```sh
bin/check --full
```

After the foundation and tooling checks, `bin/check-application` runs the
Swift checks on a Mac, stopping at the first that fails:

1. It fails when a pin in a local package's `Package.resolved` differs from
   the app's; see [package dependencies](development-workflow.md#package-dependencies).
2. The [ios-app bundle](ios-app/README.md)'s `bin/check-ios --landing --reuse`
   checks the Swift formatting, tests the local packages, builds the app's Release
   variant for the Simulator, and runs each [test plan](#test-plans) on an iPhone
   Simulator of its own, here or on the [second Mac](#second-mac). It leaves out
   the UI tests that the change doesn't
   [select](writing-tests.md#which-ui-tests-a-landing-runs).
3. [PodHaven's own phases](#podhavens-own-swift-phases) run on this Mac.

Every test must pass with none skipped and no build warning or runtime
diagnostic. A pass of steps 2 and 3 is recorded for the app's committed files,
as the bundle's `checkedPaths` setting names them, the toolchain, and the
check scripts, and step 3's for this Mac's macOS too, so later runs in any
worktree of this clone skip them for 7 days. After a change to only
`bin/format-swift` or `.swift-format`, step 2 runs
[just its format step](ios-app/README.md#a-new-formatter), and step 3's pass
still counts. `bin/check` also reuses its whole pass on the same clean tree for
12 hours; `bin/check --full --no-reuse` runs the tooling checks again. A run over
uncommitted app files checks them but records no pass.

The bundle keeps its newest runs' logs and result bundles in
`.build/xcode/check/`, and PodHaven's phases keep theirs in
`.build/xcode/podhaven/`; the output names both folders. When full validation
is required, keep them through the push, merge, or release. A release runs its
checks in a temporary worktree, but both folders' runs stay in the checkout it
started from (jubishop/podhaven#1445). The
[push gate](tooling-tests.md#tooling-pre-push-gate) keeps them only when its
checks don't pass.

**Decision — 2026-12-21:** The owner chose to replace PodHaven's own full gate,
`bin/test-all`, and its second-Mac client with the bundle's
(jubishop/podhaven#1264). Improvements to bundled commands go to
[Project Starter](https://github.com/jubishop/project-starter), where every
adopter gets them.

`bin/check-ios --reuse` without `--landing` runs every UI test, and its pass
counts for a landing too. `bin/check-release`, the
[release gate](releases.md#release-commands), requires one.

When a change needs the app running in the Simulator, write a
[UI test](writing-tests.md#ui-tests), or use a
[Simulator check](simulator-checks.md) for a one-off question. Physical-device testing belongs to
separate release workflows and must respect the
[device restriction](../AGENTS.md#repo-guardrails). The local run is the test
gate; GitHub does not run test CI.

## Test plans

`bin/check-ios` runs three plans, which
`bin/tests/test_test_plans.py` holds to the suites each is for:

- **`PodHaven`** runs every suite but the timing ones, `PodHavenKit`'s on iOS
  included, and the [UI tests](writing-tests.md#ui-tests). Only this plan has
  them, since a landing check chooses UI tests from no other.
- **`PodHavenDatabase`** runs the suites that use the database types directly,
  which are all in `PodHavenKitTests`, again, on a file-backed `DatabasePool`, as
  production opens. Tests otherwise open an in-memory `DatabaseQueue`. The plan sets
  `PODHAVEN_TEST_DATABASE=pool`, and the test container then opens each test's
  database with `AppDB.onDisk(at:)` under `TestFiles.uniqueURL()`. A test that
  uses `SelectTrace` fails at once on a pool: a trace sees only the connection
  it is installed on, and a pool serves reads from its reader connections, which
  only a hook in production's pool configuration could trace
  (jubishop/podhaven#1205). Running every test on a pool, only the
  `Observatory` suites, or none was rejected, as were a Swift Testing scope
  trait, which runs each test once, and a database-kind argument on every test
  (jubishop/podhaven#930).
- **`PodHavenTiming`** runs the large Siri catalog and OPML import suites one
  test at a time, on a Simulator that has settled, so their budgets exclude
  other tests' work. The OPML suite's main-thread budget counts the main
  thread's own CPU time, which other tests' main-actor work would inflate. On
  2026-12-30, five runs on each Mac kept well within the budgets, which the move
  to a Simulator left as they were:

  | Budget | Limit | Slowest here | Slowest on the Mac mini |
  | --- | --- | --- | --- |
  | Siri resolution | 5 s | 0.23 s | 0.38 s |
  | Stopping an OPML import | 5 s | 0.10 s | 0.15 s |
  | Importing 5,000 feeds | 60 s | 12.7 s | 21.7 s |
  | Main thread's longest work | 250 ms | 66 ms | 99 ms |

**One Simulator per plan:** no plan sets `parallelizable`. With it `true`,
`xcodebuild` boots clones of the Simulator, though Swift Testing runs every test
in one process, on the first. Without it, the tests still run in parallel, on one
Simulator. On 2026-12-30, at 1-minute loads of 20–52 on 18 cores, `PodHaven`'s
3,063 tests took 71 seconds so, and 149 with clones, their boot included
(jubishop/podhaven#1402). `false` would run them one at a time.

The UI tests don't set it either. On 2026-12-31, on the second Mac, all six, with
their [audits](writing-tests.md#audits), took 155 seconds on two clones, their boot
included, and about 200 one after another, which saves too little for two more
Simulators beside those that a check already runs.

**At most 36 tests at once:** the first two plans set Swift Testing's
experimental `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`. Without it, Swift
Testing starts all of them together, and they queue for the main actor. On
2026-12-29, in a test host on the Mac itself, at 1-minute loads of 30–46 on 18
cores, 36 cut the main actor's median delay from 0.8 to 0.06 seconds and the test
run from 43 to 38 seconds; 128 was as fast, with twice the delay of 36
(jubishop/podhaven#1397).

**Decision — 2026-12-29:** The owner chose to run the tests on an iPhone
Simulator, as the other iOS apps do, not in the iPhone app on a Mac. There, only
one run at a time could use the test host, text ignored Dynamic Type, and hosted
views stopped drawing whenever the host's window left the screen
(jubishop/podhaven#1402). The app itself still runs on Macs.

## PodHaven's own Swift phases

`bin/_swift_phases.py` runs what no test plan can hold, on this Mac:

- **Sentry probes:** each `bin/sentry-*-smoke --build-only`, whose
  `--evidence` option puts the build's log and result bundle in the phases'
  own run, so the push gate keeps them too (jubishop/podhaven#1309). The
  `bin/integration` probes compile app sources into apps of their own, which
  no other phase builds, so an app change could break one unseen until its
  smoke next ran, as removing `Schema.migrate(_:)` broke the Siri publication
  probe (jubishop/podhaven#1229). The mode builds the probe as a full smoke
  run does, for any iOS Simulator, installing and launching nothing and
  contacting no Sentry service, into `SentryProbes/<probe>` in the checkout's
  DerivedData, which the cache sweep removes with its checkout. A package update
  keeps a probe's output, which the [compilation cache](xcode-caches.md#compilation-cache)
  keeps current. On this Mac on 2026-12-03, at 1-minute loads of 13–17 on 18
  cores, a checkout's first builds of the four probes took about two minutes
  and left 5.4 GB of DerivedData, and builds with nothing to compile took 5–8
  seconds each. Building them only in the Mac mini's nightly runs, or not at
  all, was rejected.
- **Embedding model:** `bin/check-embedding-model` has the app's own code embed
  two texts with the bundled model and compares the vectors with the original
  model's. The model needs Core AI, which the Simulator lacks, so the script
  builds that code for the Mac, with the app target's Swift settings. No check
  builds the app for a device, so this is the only one that compiles the code
  under `canImport(CoreAI)`. A release's archive is the first build to compile
  any other device-only code, such as the end of `AppInfo.detectEnvironment()`.

Every phase runs under a [validation slot](#validation-slots) and one of the
Mac's build slots. A script that a phase runs must start `xcodebuild` with the
descriptors it inherited, as `bin/_sentry_smoke.py` does with
`close_fds=False`. Without the build slot's, an unattended check waits for a
second slot while it holds the first.

## Warnings

A Swift warning fails every target's build, since `Config/Base.xcconfig` sets
`SWIFT_TREAT_WARNINGS_AS_ERRORS` and `bin/tests/test_xcode_project.py` keeps any
target from overriding it; the macro package treats its own as errors too. An
incremental build compiles only what changed, so its log misses a warning in a
file that an earlier build compiled (jubishop/podhaven#1007). As an error, the
warning instead fails each build until it is fixed. `bin/test-all` used to
remove the project's builds before every full run to show such warnings again.

Other warnings, such as the linker's or the asset compiler's, stay warnings,
and an incremental build doesn't repeat them either. A build in the gate that
prints one therefore fails, and marks its folder even when something stops it
first, so the next build there starts over and prints it again. The one
exception is a Sentry probe that warns only of objects its kept output names
and the [compilation cache](xcode-caches.md#compilation-cache) dropped: it
builds again from scratch in the same run.

No warning is approved. The two functions that call Sentry's deprecated App
Hang tracking silence that warning in the source, as
[recovered-hang diagnostics](sentry-recovered-hang-diagnostics.md) explains.
Intentional application warning and error logs from error-path tests are
distinct from compiler and framework diagnostics and remain available.

### A priority inversion's backtrace

A UI test fails when the Simulator's Thread Performance Checker reports that a
thread waited on one of lower priority. The result bundle can hold such a
report's frames with every address 0, so `XCUIApplication.podHaven` has the
checker print the backtrace too. The failed run names the file and line, in
`StandardOutputAndStandardError-com.artisanalsoftware.PodHaven.dev.txt`, and the
backtrace follows that line.

One report has no known cause. On iOS 27.3 on 2027-01-01, the main thread waited
on a thread of Default priority in `PlaybackTests`, about 0.6 seconds after a tap
on Stop After This Episode, and its frames were lost. Another 60 launches of those
tests drew no report, even with the checker told to report waits as short as 1 ms,
not its usual 32 (jubishop/podhaven#1477). If a UI test fails on a priority
inversion, file an issue with its backtrace.

To see a known report print, leave the suppression file below out of
`Journeys.swift` and run a UI test on the code from before UI tests ran background
work [at a higher priority](writing-tests.md#starting-data), since a launch on
later code didn't draw it:

```sh
bin/test-ios --at e9b9725c --with PodHavenUITests/Journeys.swift \
  -only-testing:PodHavenUITests/TabTests/testEachTabOpensItsScreen
```

### A false priority inversion

On iOS 27.3 on 2026-12-31, the Simulator's Thread Performance Checker reported a
priority inversion in every launch of a UI test run, at the semaphore in GRDB's
`Pool.get()`. Nothing waits there. With a count added to the pool, six launches
that each drew the report used at most 5 of its 10 connections at once.

The checker goes by how many reads came before, not by whether a connection is
free. In a copy of GRDB's class, it reported a high-priority read exactly when as
many lower-priority ones as the pool has connections had already finished. So no
setting fixes it:

- A `maximumReaderCount` of 60 only moves the report from the 11th read to the
  61st, which a short launch never reaches but a longer one can.
- A `qos` of `.userInteractive` leaves it, since a read from a background task
  still ends at that task's priority.
- GRDB 7.12.1, the newest release that day, has this class.

The `PodHavenDatabase` plan, whose tests share a process with no app in it, draws
the same report.

So the UI tests and that plan set `PERFC_SUPPRESSION_FILE` to
`PodHavenUITests/PerformanceCheckerFalseReports.txt`, which Apple documents for
[suppressing a class or method](https://developer.apple.com/documentation/xcode/diagnosing-performance-issues-early).
It names that one closure of GRDB's by its mangled name, the narrowest entry the
file allows. That also hides a real inversion inside the closure: a read that
waits because every connection is in use, or a wait while GRDB opens one. An
inversion anywhere else, such as in a read's own block, still fails the check.
Add no entry without the same kind of proof. An update of GRDB that changes the
closure brings the report back, under its new name.

## Focused tests

Test `PodHavenKit`'s code on the Mac, which needs no Simulator:

```sh
swift test --package-path PodHavenKit
swift test --package-path PodHavenKit --filter SomeSuite
```

That leaves out the tests of code that macOS lacks, such as Siri's media intents,
which are in `#if os(iOS)`. Run those, and the app's tests, with `bin/test-ios`,
as [focused runs](ios-app/README.md#focused-runs) describes:

```sh
bin/test-ios -only-testing:PodHavenKitTests/SomeSuite
bin/test-ios -only-testing:PodHavenTests/SomeSuite
bin/test-ios -only-testing:PodHavenUITests/SomeTests
# On the file-backed pool that production opens.
TEST_RUNNER_PODHAVEN_TEST_DATABASE=pool bin/test-ios -only-testing:PodHavenKitTests/SomeSuite
bin/test-ios --test-plan PodHavenTiming
```

To run one test, add its name with the parentheses, such as
`SomeSuite/savesQueue()`. Without them it matches no test, and the run fails,
naming it. A UI test's name takes none, as in `TabTests/testEachTabOpensItsScreen`.
The command makes its own Simulator, holds the run to
`bin/check-ios`'s rules, and uses the second Mac when a lane there frees first.

The live Sentry log test, `.agents/scripts/sentry-cli/test_sentry_skills.sh`,
and real QMD smoke tests remain separate because they need external
credentials, current service data, or installed models. Run the relevant one
when those integrations change; they do not replace the automated suite.

## Validation slots

Concurrent sessions queue for the bundle's Mac-wide validation slots instead of
saturating the Mac. Every ios-app adopter on the Mac shares them, in
`~/.cache/ios-app`, and `IOS_APP_VALIDATION_SLOTS`, 2 by default, sets the slot
count. Set it outside the repository, so every checkout shares one count.
Besides `bin/check-ios` and `bin/test-ios`, these take a slot:

- `bin/check-application`, for its tooling checks and again for PodHaven's
  Swift phases. It holds none while `bin/check-ios` runs, which takes its own
  only when it runs here.
- [Simulator checks](simulator-checks.md) with `bin/simulator-check`, which
  then takes one of the Mac's build slots.

A run that waits for a build slot gives its validation slot back meanwhile, so
another run can use it, and takes one again once it has the build slot.

The fast `bin/check`, `bin/format-swift`, and a package's `swift test` take no
slot when run on their own, nor does Xcode's own test action. If a holder hangs,
stop its run, including its `xcodebuild`, to release both.

**Decision — 2026-11-09:** The slots exist because that day about ten sessions
each ran the full gate at once, load averages reached 289–510 on 18 cores, and
every run failed with timeouts that said nothing about the code under test.

## Second Mac

`bin/check-ios` runs a commit's check on the Mac mini that the private
jubishop/home-infra repository keeps as a test host whenever one of that Mac's
lanes is free, to take load off this Mac, whose load comes from all its
sessions. The [bundle](ios-app/README.md) owns the lanes, which every adopter
shares; home-infra's `memory/mac-mini.md` covers the host's toolchain, signing,
and scheduled jobs. The Git config value `podhaven.testHost` names the host as
an SSH destination. Set it in the primary checkout with
`git config podhaven.testHost mac-mini`, so every worktree shares it; the
repository is public, so the destination stays out of it.

PodHaven's own Swift phases and a check of uncommitted changes always run here.
The Simulator builds need no signing, so neither do the lanes' runs.
