---
status: current
---

# Development workflow

This repository keeps knowledge as Markdown and searches it with QMD.
Each checkout has its own index. Git hooks refresh it in the background.

## First setup

Run from the repository root:

```sh
bin/setup
bin/install-cleanup-agent  # macOS, primary checkout only
bin/doctor
bin/doctor-xcode           # macOS
bin/check --full
```

Setup needs Git, Python 3, and QMD, plus direnv when the project has an
`.envrc`; see [required tools](foundation/knowledge-search.md#required-tools).
Install QMD using its
[official instructions](https://github.com/tobi/qmd#installation);
`bin/doctor` reports the installed QMD version. Checks also require
ShellCheck, available through the operating system's package manager;
`bin/check --full` also requires actionlint and fish.

Setup validates configuration, activates bundled hooks when no existing
integration would be displaced, prepares caches, and waits for the initial
index refresh. QMD may download local models on first use. Rerunning setup
preserves existing choices and skips indexing when inputs are unchanged.

The bundle omits `.envrc`. Create it only when the project needs environment
settings, and review it before running `direnv allow`. QMD does not need direnv
or shell-wide environment exports. Preserve useful existing environment
settings when adapting setup; remove an obsolete QMD-only file.

## Runtime and toolchain versions

Local development and tests require macOS 27 or later, Xcode 27 or later,
and Swift 6.4 or later, as declared in the [README](../README.md#prerequisites).
The app and its extensions share one iOS 26 deployment target, since the
system won't load an extension that targets a newer iOS than the device runs.
New Xcode targets default to the newest SDK, so match theirs to the app's;
`bin/tests/test_xcode_project.py` fails when any build configuration differs.
The macro package also declares its minimum Swift tools version in
`PodHavenMacros/Package.swift`.
Keep development, CI, and release tools compatible with these requirements.
Use the existing manifests and setup mechanisms instead of adding conflicting
version declarations.

When changing application commands, reject unsupported toolchains before
installation, tests, builds, or release work. Report the detected version,
the supported versions, and how to select a compatible toolchain. Check the
selected tools with `xcodebuild -hideShellScriptEnvironment -version` and
`xcrun swift --version`. Use `DEVELOPER_DIR` to select a different installed
Xcode for a command.

Coordinate toolchain upgrades across development, CI, and deployment after
dependency and behavior checks. Review automatic version selectors when
changing the supported major versions; do not silently widen that policy.
Document and foundation checks must remain independent of Xcode and Swift
because they do not use those tools.

## Package dependencies

The app's Swift package requirements, and the macro package's swift-syntax
and swift-tagged, deliberately track each project's development branch,
`main` or GRDB's `master`, instead of release versions. Fixes and support for
new toolchains, such as Swift 6.4 and Xcode 27, arrive as soon as they land
rather than with the next release. Version ranges from the newest releases and
exact release pins were considered and rejected. Only Swift Collections and
Sentry differ, as described below.

These safeguards make branch tracking safe:

- `Package.resolved` records each package's exact revision, so builds stay
  reproducible until someone updates packages.
- Every package update is a reviewed change that passes `bin/check --full`.
- A package whose development branch breaks the app's deployment target gets
  an exact release pin. Swift Collections uses release 1.6.0 because its
  development branch introduced a Swift runtime symbol that prevented the app
  from launching on OS 26. Keep dependency runtime requirements compatible
  with the app's deployment target.

Project Starter sets the Sentry SDK's version: the bundle's
[AppTelemetry](../Packages/AppTelemetry/README.md) package pins one exact
release, 9.37.0 when PodHaven adopted it, and a sync that changes the pin
updates `Package.resolved` in the same reviewed change. The owner chose this on
2026-12-21 (jubishop/podhaven#1264), replacing PodHaven's own tracking of
sentry-cocoa's `v9.x` branch (jubishop/podhaven#1248). AppTelemetry's move to
Sentry v10 happens in Project Starter once a final 10.x release ships, and
jubishop/podhaven#1249 then moves PodHaven's own Sentry calls.

The app's `Package.resolved` and `PodHavenMacros/Package.resolved` pin the
macro package's dependencies separately. Xcode builds the macros from the
app's pins, while `bin/check-ios` tests them with `swift test` from the macro
package's own. Before it runs either, `bin/check-application` fails when a
macro package pin differs from or is missing in the app's file. After updating
packages, copy the app's new pins for those dependencies into
`PodHavenMacros/Package.resolved`.

The agent configurations in `.mcp.json`, `.cursor/mcp.json`, and
`.codex/config.toml` pin the Apple documentation MCP server,
`@kimsungwhee/apple-docs-mcp`, to one exact version. It is a single-maintainer
package that runs with the user's full privileges on the Mac that holds the
release credentials, so a new release must not run unreviewed. Bump it only
after reviewing the release's changes, in all three files at once;
`bin/tests/test_mcp_config.py` requires every npx-launched server to name one
exact version everywhere.

The weekly MCP Releases GitHub workflow runs `bin/check-mcp-releases`, which
compares each pin with npm's `latest` release and never changes a pin. When a
release is newer, it opens one issue for that package, whose body's first line
is `<!-- mcp-release:<package> -->`, or rewrites the open one for the newest
version. The reviewed bump closes that issue; closing it as not planned skips
that release until a newer one ships. As with Sentry tracking, only issues
opened by the workflow's bot or the repository owner count. A failed registry
lookup fails the run after the other packages are checked.

## Worktrees

Shared worktree, model, and recovery rules are in
[knowledge search](foundation/knowledge-search.md#worktrees-and-models).

After removing a worktree, run `bin/post-worktree-remove` from the primary
checkout. It runs `bin/prune-worktree-caches --apply`, which deletes the
DerivedData of removed checkouts. A removal not followed by it is covered by
the next preparation or hourly sweep.

## Xcode caches and automatic cleanup

`bin/setup-application` prepares Xcode caches, after setting the SSH keepalive
that the [tooling pre-push gate](#tooling-pre-push-gate) relies on.
`bin/setup`, `bin/prep-worktree`, and the Git hook that sets up each new
worktree all run it.

**Decision — 2026-11-24:** The user chose to give each checkout packages of
its own, cloned from a shared seed (jubishop/podhaven#1012). When checkouts
shared one package folder, a checkout pinning other revisions switched its
package checkouts under another checkout's build, which then failed or
compiled the wrong revision. Failing fast once a build found the folder
switched would still fail builds, and serializing resolution can't hold raw
`xcodebuild` or Xcode.

Each checkout gets private DerivedData at Xcode's default path, and its
`SourcePackages` is an APFS copy-on-write clone of the seed,
`~/Library/Developer/SharedSourcePackages/PodHaven`. SwiftPM records absolute
paths through whichever folder resolved them, even a since-deleted custom
DerivedData, so preparation moves those in the clone's `workspace-state.json`
and in each package checkout's Git alternates and origin into the clone. It
refuses a clone whose checkouts or artifacts don't match that metadata, as
when the seed was caught mid-update, and Xcode then resolves the checkout's
packages afresh. Builds in a clone never update the seed, so a clone fetches
only what its pins need beyond it. When the default branch, which
`origin/HEAD` names, pins packages the seed doesn't, preparation and each
cleanup sweep replace the seed with a verified clone of a checkout's packages
resolved at exactly those pins, the primary's first; preparation does so
before it clones the seed. A refresh waits while a build or Xcode runs, that
checkout's packages are in use, or any DerivedData links the seed. So after a
package bump, the first checkout to build at the new pins fetches them, and
each checkout prepared once a refresh succeeds starts from them. Preparation
also replaces a checkout's earlier link to the seed with a clone once that
checkout's DerivedData is idle and the clone verifies, and so do
`bin/with-my-mac-lock`, the Sentry smokes, `bin/simulator-check`, and each
cleanup sweep, before its refresh, for every checkout of this clone while
no build or Xcode runs. Until then the link stays, because checkouts still
linking the seed may read paths it recorded through that link; the commands
fail before building, naming `bin/prep-worktree`, and the sweep reports a
deferral. A raw `xcodebuild` or Xcode build in such a checkout can still fail
on a missing XCFramework. Preparation makes a missing seed from a private
package folder. It copies missing per-user workspace settings from the primary
checkout and preserves existing settings. It does not start a warm-up build.
`bin/check-ios` and the release commands keep packages of their own in the
checkout's `.build/xcode/`, so they never use the seed.

`bin/install-cleanup-agent` installs an idempotent macOS LaunchAgent from the
primary checkout. It runs at login/load and once each hour while the user is
logged in. Cleanup also runs during `bin/prep-worktree` and from
`bin/post-worktree-remove`.
There is no routine maintenance command to remember. Reinstall the agent after
moving the primary checkout. Its plist is
`~/Library/LaunchAgents/com.jubi.podhaven.worktree-cleanup.plist`. The agent
starts uv's default `~/.local/bin/python3` through the owner's signed
`~/.local/bin/job-launcher --exec`, or through `/bin/sh` where that isn't
installed, so it follows Python updates without a reinstall: macOS pins a login
item to its program's signature, which the launcher and Apple's shell keep and
each new interpreter changes. Login Items lists the launcher's agents under its
developer, and the shell's as "sh" from an unidentified one. The installer
refuses to write the agent until `uv python install --default` has created that
interpreter.

Cleanup only removes a DerivedData folder when its plist and path hash identify
an absent checkout owned by this clone, or, before Xcode has written that plist,
when its name is the path hash of a recorded checkout that is gone. Its private
packages go with it. The tooling names a checkout's folder as Xcode does, from
the project's path with symlinks resolved and without the `/private` that `/var`
and `/tmp` link into, and the Sentry smokes and `bin/simulator-check` write Xcode's plist
when they create it, so a cleanup that removes a temporary checkout along with
each folder whose plist names it removes their builds too. Registered worktrees,
existing checkout directories, unrelated caches, the seed, and QMD model weights
are preserved.
Preparation and cleanup share a filesystem lock. Build-process and open-file
checks also guard deletion; Xcode does not take our lock. Ambiguous activity
causes deferral and a later automatic retry.

Inspect candidates with `bin/prune-worktree-caches --dry-run`. Use `bin/doctor-xcode`
to read the latest removal totals, deferred reasons, the seed refresh's
outcome, errors, whether this checkout's packages are private, and hourly job
state. The latest report
replaces its predecessor under the common Git directory's
`knowledge/xcode/cleanup.json`; fatal errors use a single
`.cache/worktree-cleanup/last-error.json`. Hourly output does not accumulate logs.
Caches with no trustworthy ownership metadata require manual investigation.

If Xcode uses custom cache locations, set absolute local Git values before setup:
`knowledge.xcodeDerivedDataPath` and `knowledge.xcodePackagesPath`, the seed.
The seed must stay outside DerivedData, on the same APFS volume. These
overrides also support isolated integration tests; they do not change Xcode's
own preferences.

### Compilation cache

Every target compiles with Xcode's compilation cache, which the project's
build configurations enable and `bin/tests/test_xcode_project.py` keeps any
target from overriding. The cache keys each explicit module by its inputs'
content. Without it, Xcode keeps a module whose inputs look older than it,
and a binary package's headers keep the times they were packaged with. So
after sentry-cocoa's pin changed, a focused or Xcode build of `PodHavenTests`
on DerivedData that had built the other pin compiled against that pin's
Sentry module and failed until its module caches were removed
(jubishop/podhaven#1069). Only the app target, which already cached, was
spared. The [Sentry probes](#podhavens-own-swift-phases) build that target
from a copy of the project, so a package update spares them too: on
2026-12-22, all four built on kept output from sentry-cocoa 9.35.0 to 9.37.0,
to 9.38.0, and back to 9.37.0.

On this Mac on 2026-11-25, at 1-minute loads of 5–22 on 18 cores, with
`build-for-testing`, caching every target built two switches each way between
sentry-cocoa fb53f5d9 and 5c9d0765 in 25–47 seconds, without removing any
cache; removing the build database and module caches, then building, took
41–53 seconds. It made an incremental build after a one-file test edit
16.5 seconds instead of 14.6, and a build recompiling every test file 30
seconds instead of 22. After a build that the cache served, as after a pin
switch or a full run, the next edit recompiles the whole target, as it already
did for the app: about 31 seconds for the tests. A build with nothing to
compile still takes about 7 seconds. Resetting the caches in
`bin/with-my-mac-lock` when `Package.resolved` changes would cost nothing
between pin changes, which are rare, but was rejected, since Xcode builds and
builds outside the lock would still fail. The shared cache,
`~/Library/Developer/Xcode/DerivedData/CompilationCache.noindex`, stays
within Xcode's default limit, half the disk's free space.

### Validation checkout isolation

Shared rules are in [checkout isolation](foundation/engineering-policy.md#validation-checkout-isolation).
Xcode's synchronized target folders define application sources, and
`bin/format-swift` searches the bundle's `lintRoots`. Foundation
static checks use this checkout's Git file list; tooling tests are discovered
under `bin/tests`. Preserve these boundaries when extending the commands.

Keep mutable test data, packages, and build output separate between checkouts,
as the per-checkout DerivedData and package clones described above do; do not
share them to save setup time.

## Diagnostics

`bin/doctor` checks the shared foundation; see
[diagnostics](foundation/knowledge-search.md#diagnostics).
`bin/doctor-xcode` reports Xcode cache and cleanup state and exits 1 when
something needs attention; `--json` prints the full report.

## File organization

Every Swift file must stay under 1000 lines, as required by
[AGENTS.md](../AGENTS.md#coding-standards) and enforced by
`bin/check --full`, counting lines as `wc -l` does; other files follow the
[file organization policy](foundation/engineering-policy.md#file-organization).
Preserve the Swift extension rules in AGENTS.md when splitting Swift types.

## Test-driven development

Every regression fix and functional change requires an automated test that
fails before implementation and passes afterward; this is stronger than the
[shared policy](foundation/engineering-policy.md#test-driven-development),
which allows exceptions. Preserve PodHaven's Swift Testing fixtures and
suite-level filters from [AGENTS.md](../AGENTS.md#testing), and use focused
`unittest` runs for tooling.

### Test cost and coverage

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
  [Simulator check settings](#simulator-check-settings).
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

### Current-revision Swift validation

Use this full-suite procedure when the [validation policy](#checks-and-project-extensions)
requires it for functionally material changes. For a PR merge, integrate its
current head with the latest `main` before validation and verify the merge
will contain the tested tree. For the final clean revision, run:

```sh
bin/check --full
```

After the foundation and tooling checks, `bin/check-application` runs the
Swift checks on a Mac, stopping at the first that fails:

1. It fails when a pin in the macro package's `Package.resolved` differs from
   the app's; see [package dependencies](#package-dependencies).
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
is required, keep them through the push, merge, or release.

**Decision — 2026-12-21:** The owner chose to replace PodHaven's own full gate,
`bin/test-all`, and its second-Mac client with the bundle's
(jubishop/podhaven#1264). Improvements to bundled commands go to
[Project Starter](https://github.com/jubishop/project-starter), where every
adopter gets them.

My Mac also runs hosted UI tests that the iOS Simulator skips. When a change
needs the app running in the Simulator, use a
[Simulator check](#simulator-checks). Development checks use local targets;
physical-device testing belongs to separate release workflows and must respect
the [device restriction](../AGENTS.md#repo-guardrails).
The local run is the test gate; GitHub does not run test CI.

#### PodHaven's own Swift phases

`bin/_swift_phases.py` holds these phases, which only PodHaven needs:

- **Sentry probes:** each `bin/sentry-*-smoke --build-only`. The
  `bin/integration` probes compile app sources into apps of their own, which
  no other phase builds, so an app change could break one unseen until its
  smoke next ran, as removing `Schema.migrate(_:)` broke the Siri publication
  probe (jubishop/podhaven#1229). The mode builds the probe as a full smoke
  run does, for any iOS Simulator, installing and launching nothing and
  contacting no Sentry service, into `SentryProbes/<probe>` in the checkout's
  DerivedData, which the cache sweep removes with its checkout. A package update
  keeps a probe's output, which the [compilation cache](#compilation-cache)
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
  above, and runs `bin/check-ios` again here when it can't. After a rerun,
  only what the rerun left counts, since the killed test host of the run
  before it couldn't remove its own files. Reading the directory here needs
  access to PodHaven's data: in System Settings → Privacy & Security → Files &
  Folders, expand the terminal or app running tests and enable PodHaven. On
  each Mac, `bin/_test_host_files.py` also removes the coverage folder that
  each ended test host left in that container.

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

#### Warnings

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
first, so the next build there starts over and prints it again.

No warning is approved. The two functions that call Sentry's deprecated App
Hang tracking silence that warning in the source, as
[recovered-hang diagnostics](sentry-recovered-hang-diagnostics.md) explains.
Intentional application warning and error logs from error-path tests are
distinct from compiler and framework diagnostics and remain available.

#### Focused tests

Use My Mac by default with `-destination 'platform=macOS,name=My Mac'`. Select
a complete suite/class with `-only-testing:PodHavenTests/SomeSuite`; method
filters can report success while running zero tests. The timing suites need
`-testPlan PodHavenTiming`, since the main plan skips them.

Run focused tests with the README's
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

#### Validation slots and the My Mac test lock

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
- [Simulator checks](#simulator-checks) with `bin/simulator-check`.
- Focused runs under `bin/with-my-mac-lock COMMAND [ARG...]`, which then takes
  one of the Mac's build slots and the My Mac test lock, and keeps the display
  awake until the command exits.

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

#### Second Mac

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

## Sentry triage commands

The bundle's [Sentry intake and triage](../.agents/scripts/sentry-cli/README.md)
files a tracking issue for each unresolved Sentry error and feedback item each
morning, `bin/snissue` and `bin/snfeedback` list them, and its skills triage
each. [Sentry triage](sentry-triage.md) holds what they need to know about
PodHaven, including its controlled probes and the intake's token.
`analyze-sentry-logs` stays PodHaven's own skill, with the log helpers beside
the bundle's: `fetch_sentry_logs.sh`, `collect_sentry_logs.py`, and
`filter_sentry_logs.py`.

A new probe that starts Sentry must tag its events `diagnostic-run`, and one
that sends logs must give them that attribute too. Each needs its own
`bin/<probe>-smoke`, whose `--build-only` mode
[full validation](#podhavens-own-swift-phases) runs.

## Checks and project extensions

**Decision — 2026-09-28:** Require the full local suite only for functionally
material changes. The user requested this to avoid full app runs for changes
that cannot affect functionality. Comments and formatting-only changes use
relevant syntax or formatting checks, including before push or merge. Since
2026-10-15, documentation is text under the
[foundation policy](foundation/engineering-policy.md#kinds-of-change), and
since 2026-11-05 it needs only `bin/check --documents-only` before it is
pushed.

Assess the complete change being delivered, not only the last commit. Changes
to application behavior, data or migrations, dependencies, executable tooling,
build or runtime configuration, tests, or release artifacts are functionally
material. A documentation commit does not exempt unvalidated functional work
in the same delivery. If the effect is uncertain, run the full suite. The
tradeoff is that non-functional deliveries do not produce fresh full-suite
evidence. Creating a versioned release or fresh archive still uses the
[release gate](releases.md#release-commands).

Choose validation by the changed files and the stage of the work:

| Work | Check |
| --- | --- |
| Discussion, planning, or read-only inspection | No checks. |
| Documentation-only delivery | `bin/check --documents-only`. |
| Comments or formatting only | Relevant syntax or formatting checks; no full app suite. |
| Ordinary application changes | Focused Swift build and suite-level tests locally during development. |
| Tooling edits during development | Focused tooling tests and `bin/check`. |
| Initial setup; changes to foundation tools, hooks, configuration, tests, or CI | `bin/check --full` after the edits are complete. |
| A tooling PR ready for review | `bin/check --full` once for the final changes. |
| Pushing, merging, or releasing functionally material changes | `bin/check --full` for the final clean revision, including integration with the latest `main` before a PR merge. |
| Focused checks leave material uncertainty | Full validation for the affected application or tooling. |
| A check of the running app, such as a gesture, that unit and hosted tests can't reach | `bin/simulator-check <driver.swift>`, as [Simulator checks](#simulator-checks) describes. |

When full validation is required, pending, skipped, or failed runs do not
satisfy the gate. GitHub does not run test CI. Follow the
[current-revision procedure](#current-revision-swift-validation).

Batch related edits before checking. A conversational reply is not a release
gate. During development, reuse passing focused results while their relevant
inputs are unchanged. When required, the full gate needs evidence for the
final revision and integration base. Repeat a check when its inputs change or a failure
needs verification.

`bin/check --documents-only`, `bin/check`, and `bin/check --full` follow the
[shared check modes](foundation/engineering-policy.md#checks). Here,
`bin/check-application` lints what the foundation checks skip, then runs
every repository tooling test. ShellCheck lints every other shell script, such
as the Sentry log helpers under `.agents`, and follows the files they source;
actionlint lints the GitHub workflows; and fish checks its scripts' syntax. It
then runs the suites in `bin/tests` together, then each Python skill and
helper suite under `.agents` on its own through unittest, so a suite runs its
tests even without a main block. Next, it fails on each Swift file that breaks
the [line limit](#file-organization), tracked or untracked but not ignored,
naming it. Last, on a Mac, it runs the
[Swift checks](#current-revision-swift-validation), which an earlier pass for
the same app files skips; documentation-only delivery needs none of this. It
runs every check and suite even after one fails.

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

`.project-starter.json` records the installed Project Starter release and the
hashes of its managed files. Update them with Project Starter's `bin/sync`.
PodHaven overrides no managed file: its Xcode preparation runs from the
project-owned `bin/setup-application`.

### Simulator checks

`bin/simulator-check <driver.swift>` is how a session, attended or not, checks
the running app in the iOS Simulator. It needs no screen-control grant, which
unattended runs can't request for computer use. The driver is one throwaway
Swift file of XCTest UI tests; the project commits no UI test target or UI
tests. The command:

- creates a Simulator of its own, on the newest available iOS runtime, as its
  first listed iPhone or the one `--device-type` names;
- builds the driver as a UI test bundle with no target app, then the
  Development app, each into build output of its own, the app with the
  checkout's package clone and default Simulator signing, since a build
  without signing lacks the app group entitlement and stops at launch;
- boots the Simulator and applies the
  [settings options](#simulator-check-settings);
- installs the app, runs the driver with parallel testing off, since a cloned
  Simulator lacks the app, and prints the result, any failures or build
  errors, and the paths of the attachments it exported;
- deletes the Simulator and the build output, also when interrupted.

It exits 0 only when at least one test ran and every test passed. Each run
holds a [validation slot](#validation-slots-and-the-my-mac-test-lock) and a
lock of its own under `~/.cache/podhaven/simulator-check`. Before creating its Simulator, a run
deletes each Simulator named `PodHaven simulator-check <run>` and each build
folder there whose run holds no lock, so a killed run's leftovers go with the
next run from any checkout. Logs, the result bundle, attachments, any video,
and `result.json` stay under `.cache/simulator-check/<run>`, for the newest
`RETAINED_RUNS` runs. On this Mac on 2026-12-01, a one-test run took about
two minutes, one of them for the app build.

Write the driver as below. Name each screenshot attachment and keep it with
`.keepAlways`; the export names its file for the attachment. The driver builds
in Swift 6 mode, so keep the class `@MainActor`.

```swift
import XCTest

@MainActor
final class HubCheck: XCTestCase {
  func testEpisodesHub() {
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.artisanalsoftware.PodHaven.dev")
    app.launch()
    let episodes = app.tabBars.buttons["Episodes"].firstMatch
    XCTAssertTrue(episodes.waitForExistence(timeout: 30))
    episodes.tap()
    XCTAssertTrue(app.staticTexts["Saved"].firstMatch.waitForExistence(timeout: 30))
    let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    screenshot.name = "01-episodes-hub"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }
}
```

- Icon-only buttons expose their SF Symbol's label, such as `Trash` for
  `AppIcon.delete`, not the `AppIcon` title.
- A fresh install seeds the default Smart Lists, so hub checks need no
  fixture data; checks that need subscriptions or a queue need seeded data.

#### Simulator check settings

A driver runs inside the Simulator and can't call `simctl`, so these options
apply before the driver launches the app, and `result.json` records them:

- `--reduce-motion` turns on Reduce Motion with
  `simctl spawn <udid> defaults write com.apple.Accessibility ReduceMotionEnabled -bool true`.
  A new Simulator's one-time accessibility reset,
  `+[AccessibilitySettingsLoader _resetD22ReduceMotion]`, turned that write
  back off unless `AXSDidResetD22Preferences` already recorded the reset, so
  the command writes that flag first. On iOS 27.0 on 2026-12-01, a runner
  launched after the write, as the app is, read Reduce Motion as off without
  the flag and as on with it, without a SpringBoard restart.
- `--content-size <category>` sets the Dynamic Type size with
  `simctl ui <udid> content_size <category>`, such as
  `accessibility-extra-extra-extra-large`.
- `--record-video` records the driver's run with
  `simctl io <udid> recordVideo` into the run's `video.mov`, which the command
  prints with the attachments. The driver starts once simctl reports the first
  frame recorded, and SIGINT stops the recording, which finishes the file with
  the default HEVC codec. Screenshots can't show whether something animates;
  the video can, such as through frames `ffmpeg` extracts.

A driver can confirm the settings took effect, since the runner reads the same
system settings as the app: assert `UIAccessibility.isReduceMotionEnabled` and
`UIApplication.shared.preferredContentSizeCategory`. Comparing a setting on
with off takes two runs; no option changes a setting partway through one.

### Tooling pre-push gate

`bin/pre-push-application` first runs the bundle's `bin/pre-push-ios`, which
refuses a push that changes the app's covered files without a recorded
`bin/check-ios` pass for them. It never runs the check itself, so run
`bin/check --full` before pushing application changes.

**Decision — 2026-11-06:** The pre-push hook enforces the tooling tests, so a
Project Starter sync or direct tooling push can't leave them failing on `main`
unnoticed. After the managed
[document checks](foundation/engineering-policy.md#pre-push-hook),
the gate runs `bin/check --full`, which includes the skill and helper tests
under `.agents`, on each pushed revision that changes tooling,
in a disposable linked worktree, and Git refuses the push when it fails or
cannot run. Uncommitted edits neither hide nor cause a failure.

A gate that Ctrl-C, SIGTERM, or SIGHUP stops, as a closing terminal or an
agent's command timeout does, ends its checks, waits for them to clean up, and
only then removes its worktree, ignoring later stops. The
[engineering policy](foundation/engineering-policy.md#pre-push-hook) sets how
long it waits. SIGKILL can't be caught, so each gate run first removes the
`podhaven-pre-push-*` worktrees that killed gates left registered. A running
gate holds a lock in its worktree's folder, so no other gate removes it, even
one pushing from another worktree of the clone.

Tooling is every path under `bin/` and `.agents/`, including pages, because
tooling tests read skill prose, and every other non-Markdown path outside the
application targets except `.project-starter.json`. No tooling test depends on
that manifest's contents, and every `bin/check` mode compares it with the
managed files, so a Project Starter sync that changes no other tooling skips
the gate. Pushes that change only the application targets, `Packages/`, or
other Markdown skip it too. A new branch counts only its commits that no
remote-tracking branch holds.

The gate reuses a recent passing `bin/check --full` for the same tree, so
running `bin/check --full` on the final clean commit before pushing makes the
gate nearly instant. Rebasing changes the tree, so the gate runs the tooling
tests again, though a pass of the Swift checks for the same app files still
counts.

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

## Scheduled memory audit

Home's nightly guidance review, `~/docs/guidance-review.md`, audits
PodHaven's [memory](../memory/README.md) notes against the code and GitHub
evidence when they come due, in place of Project Starter's weekly memory
audit, which 4.0.0 retired. That page covers when it runs, its model and
billing, how its changes land, and its failures.

It bills memory-note audits to `ANTHROPIC_MEMORY_AUDIT_API_KEY` in `~/.env`,
the key every adopter's memory-note audits share. The same line in the
primary checkout's `.env`, even with an empty value, would override the
shared key for PodHaven, so that file sets none. The
[model selection](../memory/memory-audit-model-selection.md) note records why.
