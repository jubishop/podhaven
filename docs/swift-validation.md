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

1. It fails when a pin in the macro package's `Package.resolved` differs from
   the app's; see [package dependencies](development-workflow.md#package-dependencies).
2. The [ios-app bundle](ios-app/README.md)'s `bin/check-ios --reuse` checks the
   Swift formatting, tests the macro package, builds the app's Release variant
   for the Simulator, and runs the `PodHaven` test plan on My Mac (Designed
   for iPhone), here or on the [second Mac](#second-mac).
3. [PodHaven's own phases](#podhavens-own-swift-phases) run on this Mac.

Every test must pass with none skipped and no build warning or runtime
diagnostic. A pass of steps 2 and 3 is recorded for the app's committed files,
as the bundle's `checkedPaths` setting names them, the toolchain, and the
check scripts, so later runs in any worktree of this clone skip them for 7
days. `bin/check` also reuses its whole pass on the same clean tree for 12
hours; `bin/check --full --no-reuse` runs the tooling checks again. A run over
uncommitted app files checks them but records no pass.

The bundle keeps its newest runs' logs and result bundles in
`.build/xcode/check/`, and PodHaven's phases keep theirs in
`.build/xcode/podhaven/`; the output names both folders. When full validation
is required, keep them through the push, merge, or release. The
[push gate](tooling-tests.md#tooling-pre-push-gate) keeps them only when its
checks don't pass.

**Decision — 2026-12-21:** The owner chose to replace PodHaven's own full gate,
`bin/test-all`, and its second-Mac client with the bundle's
(jubishop/podhaven#1264). Improvements to bundled commands go to
[Project Starter](https://github.com/jubishop/project-starter), where every
adopter gets them.

`PodHaven.xctestplan` runs at most 36 test cases at once, by setting Swift
Testing's experimental `SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH`.
Without it, Swift Testing starts all of them together, and they queue for the
main actor. On 2026-12-29, at 1-minute loads of 30–46 on 18 cores, 36 cut the
main actor's median delay from 0.8 to 0.06 seconds and the test run from 43 to
38 seconds; 128 was as fast, with twice the delay of 36
(jubishop/podhaven#1397).

My Mac also runs hosted UI tests that the iOS Simulator skips. When a change
needs the app running in the Simulator, use a
[Simulator check](simulator-checks.md). Development checks use local targets;
physical-device testing belongs to separate release workflows and must respect
the [device restriction](../AGENTS.md#repo-guardrails).
The local run is the test gate; GitHub does not run test CI.

## PodHaven's own Swift phases

`bin/_swift_phases.py` holds these phases, which only PodHaven needs:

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
- **Database pool:** app tests open an in-memory `DatabaseQueue`, but
  production opens a file-backed `DatabasePool`, so the suites that use the
  database types directly run again on a pool. They are the top-level suites
  in the files that `DATABASE_POOL_SUITES` matches; the phase fails before it
  runs when a pattern matches no file or suite, or when it can't read the name
  of each top-level `@Suite` in a file. It sets
  `TEST_RUNNER_PODHAVEN_TEST_DATABASE=pool`, which `xcodebuild` passes to the
  test host as `PODHAVEN_TEST_DATABASE`, and the test container then opens
  each test's database with `AppDB.onDisk(at:)` under
  `TestFiles.uniqueURL()`. Set that variable before the
  [suite command](../README.md#run-a-specific-test-suite) to run a focused
  suite on a pool. A test that uses `SelectTrace` fails at once on a pool: a
  trace sees only the connection it is installed on, and a pool serves reads
  from its reader connections, which only a hook in production's pool
  configuration could trace (jubishop/podhaven#1205). Running every test on a
  pool, only the `Observatory` suites, or none was rejected, as were a Swift
  Testing scope trait, which runs each test once, and a database-kind argument
  on every test (jubishop/podhaven#930).
- **Priority arguments:** the worker and silence priority suites must pass
  with every argument that `ARGUMENTS` lists, so a removed one can't go
  unnoticed.
- **Timing:** the large Siri catalog suite and the large OPML import suite each
  run alone in their own test host, so their budgets exclude other tests'
  work. The OPML suite's main-thread budget counts the main thread's own CPU
  time, which other tests' main-actor work would inflate.
  `PodHaven.xctestplan` skips both, and `PodHavenTiming.xctestplan` holds
  them.
- **Test files:** tests write under `TestFiles.uniqueURL()`, which keeps one
  root per test process. The process removes its root when it exits, and the
  next test process removes any root that a crashed one left. The check fails
  when its tests left another entry in the test host's temporary directory,
  `Data/tmp` in the `com.artisanalsoftware.PodHaven.debug` container; only the
  system's `TemporaryItems` and saved-state folders are exempt. For
  `bin/check-ios`'s tests, a reused pass's included, it reads that directory
  on the Mac that ran them, over SSH for the second Mac, before the phases
  above, and runs `bin/check-ios` again here when it can't. Finding no entry
  is recorded beside the pass, so until `bin/_test_host_files.py` changes,
  later runs can reuse it without that Mac or the worktree that made it.
  Finding one is recorded too, so deleting it doesn't clear the pass:
  `bin/check-ios` then runs again here. After a rerun, only what the rerun left
  counts, since the killed test host of the run before it couldn't remove its
  own files. Reading the directory here needs access to PodHaven's data: in
  System Settings → Privacy & Security → Files & Folders, expand the terminal
  or app running tests and enable PodHaven. On each Mac,
  `bin/_test_host_files.py` also removes the coverage folder that each ended
  test host left in that container.

The test phases build in `bin/check-ios`'s DerivedData,
`.build/xcode/DerivedData`, which each first prepares with the bundle's
`prepare_builds()`: a package update starts it over, and the next
`bin/check-ios` keeps what the phases built. Every phase runs under a
[validation slot](#validation-slots-and-the-my-mac-test-lock) and one of the
Mac's build slots, and the test phases under the My Mac test lock too. A
script that a phase runs must start `xcodebuild` with the descriptors it
inherited, as `bin/_sentry_smoke.py` does with `close_fds=False`. Without the
build slot's, an unattended check waits for a second slot while it holds the
first.

## Warnings

A Swift warning fails every target's build, since the project's build
configurations set `SWIFT_TREAT_WARNINGS_AS_ERRORS` and
`bin/tests/test_xcode_project.py` keeps any target from overriding it; the
macro package treats its own as errors too. An incremental build compiles only
what changed, so its log misses a warning in a file that an earlier build
compiled (jubishop/podhaven#1007). As an error, the warning instead fails each
build until it is fixed. `bin/test-all` used to remove the project's builds
before every full run to show such warnings again.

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

## Focused tests

Use My Mac by default with `-destination 'platform=macOS,name=My Mac'`. Select
a complete suite/class with `-only-testing:PodHavenTests/SomeSuite`; method
filters can report success while running zero tests. The timing suites need
`-testPlan PodHavenTiming`, since the main plan skips them.

On an iPhone Simulator, run them with `bin/test-ios` instead, as
[focused runs](ios-app/README.md#focused-runs) describes, with
`--test-plan PodHavenTiming` for the timing suites. It applies
`bin/check-ios`'s rules itself, so it needs none of the commands below.

Run focused tests on My Mac with the README's
[suite command](../README.md#run-a-specific-test-suite). Its
`bin/with-my-mac-lock env -u SDKROOT` prefix takes a validation slot, a build
slot, and the My Mac test lock, and lets Xcode select the SDK for the requested
destination.
It also passes these flags:

- `-hideShellScriptEnvironment` keeps inherited environment values out of the
  log.
- `-skipMacroValidation`: without it, the build stops at package macros Xcode
  hasn't been told to trust.

Then run `bin/check-swift-results <bundle.xcresult> --build-log
<xcodebuild.log>`, which requires passing tests, none skipped, no build
diagnostic or raw build warning, no framework runtime diagnostic in the tests'
output, and no `Runtime Warning` node, such as a Thread Performance Checker
priority inversion, in the result bundle.

Keep each test host of a repeated focused run, such as a flaky test's
50-iteration acceptance run, under 100 presented alerts. A My Mac host keeps
every AppKit window alive until its Swift Testing run ends, each alert's
`_NSAlertPanel` included: XCTest waits out the run in one autorelease pool it
never drains, and on each turn of that wait, AppKit's UIKit event handling lists
the app's windows, autoreleasing every live one into that pool. Past 100 live
windows, AppKit logs `NSWindow has detected an excessive live window count`
(jubishop/podhaven#1054). So split the iterations across runs, each with its
own result bundle and check, such as five runs of `-test-iterations 10` for
`SheetAlertPresentationTests`, which presents five alerts per iteration.
`-test-repetition-relaunch-enabled YES` doesn't help: each relaunched host runs
every Swift Testing iteration again.

The live Sentry log test, `.agents/scripts/sentry-cli/test_sentry_skills.sh`,
and real QMD smoke tests remain separate because they need external
credentials, current service data, or installed models. Run the relevant one
when those integrations change; they do not replace the automated suite.

## Validation slots and the My Mac test lock

Concurrent sessions queue for the bundle's Mac-wide validation slots instead
of saturating the Mac, and only one My Mac test run at a time uses the test
host; see [concurrent My Mac test runs](../memory/concurrent-my-mac-test-runs.md).
`bin/_ios_slots.py` describes both. Every ios-app adopter on the Mac shares
them, in `~/.cache/ios-app`, and `IOS_APP_VALIDATION_SLOTS`, 2 by default, sets
the slot count. Set it outside the repository, so every checkout shares one
count. Besides `bin/check-ios`, these take a slot:

- `bin/check-application`, for its tooling checks and again for PodHaven's
  Swift phases. It holds none while `bin/check-ios` runs, which takes its own
  only when it runs here.
- [Simulator checks](simulator-checks.md) with `bin/simulator-check`, which
  then takes one of the Mac's build slots.
- Focused runs under `bin/with-my-mac-lock COMMAND [ARG...]`, which then takes
  one of the Mac's build slots and the My Mac test lock, and keeps the display
  awake until the command exits.

A run that waits for a build slot gives its validation slot back meanwhile, so
another run can use it, and takes one again once it has the build slot.

A run that needs the My Mac test lock takes its build slot first. If it waited
for one while it held the lock, it could deadlock with a run that holds the
last build slot and waits for the lock.

The fast `bin/check`, `bin/format-swift`, and the macro `swift test` take no
slot when run on their own. Xcode's own test action takes neither. If a holder
hangs, stop its run, including its `xcodebuild`, to release both.

**Decision — 2026-11-09:** The slots exist because that day about ten sessions
each ran the full gate at once, load averages reached 289–510 on 18 cores, and
every run failed with timeouts that said nothing about the code under test.

A screen saver or a locked screen doesn't background hosted tests while the
display is on, so runs hold neither off. On 2026-11-24, hosted suites passed
under a screen saver started before and during their run, and a full run passed
on a Mac whose screen stayed locked with a password while its display was on
(jubishop/podhaven#1061).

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

PodHaven's own Swift phases and uncommitted changes always run here. When the
Mac mini can't sign the build, such as for a profile a new extension needs,
`bin/check-application` asks it to renew its signing, by creating the request
file its renewal job watches, and runs `bin/check-ios --here`.
