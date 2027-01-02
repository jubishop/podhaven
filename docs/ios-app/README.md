# iOS app tooling

Project Starter's `ios-app` bundle manages this page and the files it names;
change them in
[Project Starter](https://github.com/jubishop/project-starter/tree/main/bundles/ios-app),
not here. The bundle gives an iOS app built with Xcode and Swift packages:

- Swift checks: `bin/format-swift` and the rules in `.swift-format`,
  `bin/check-ios`, which can run on a second Mac, `bin/check-swift-results`,
  and the push gate `bin/pre-push-ios`.
- `bin/test-ios`, which runs [some of the tests](#focused-runs), on the second
  Mac too.
- `.agents/test-suites.json`, which names the app's
  [whole check](#the-whole-check-before-a-merge) for automated merges.
- `bin/new-simulator`, which makes a
  [Simulator for your own work](#simulators-of-your-own).
- Release commands: `bin/testflight`, its alias `bin/shipit`,
  `bin/refresh-testflight`, `bin/appstore`, and `bin/version`.
- [Sentry intake and triage](../../.agents/scripts/sentry-cli/README.md):
  a daily intake workflow, `bin/snissue`, `bin/snfeedback`, and their
  analysis skills.
- [AppTelemetry](../../Packages/AppTelemetry/README.md), the Swift package
  that starts Sentry in the app.
- The rules for iOS code that every app shares, in the managed block of the
  `AGENTS.md` beside the Xcode project.

Each command's `--help` gives what it does and its options.

## Adopting

Besides recording the [settings](#settings), an adopter:

1. Runs `bin/check-ios --landing --reuse` from `bin/check-application`, so
   `bin/check --full` runs a [landing check](#landing-checks), skipping it
   when the covered files, those `checkedPaths` names, `.swift-format`, and
   AppTelemetry's `Package.swift` and sources, have a recorded pass, or
   otherwise runs that check before it pushes. Since `bin/check-ios` fails without
   Xcode, `bin/check-application` runs it only where `xcodebuild` exists, as
   `bin/pre-push-ios` checks pushes only there. Every Mac has `xcodebuild`,
   so one without Xcode fails, while Linux, such as the CI that
   `.github/workflows/check.yml` runs, passes. With no other application
   checks, that file is:

   ```sh
   #!/bin/sh
   if command -v xcodebuild >/dev/null; then
     exec bin/check-ios --landing --reuse
   fi
   ```

2. Runs `bin/pre-push-ios "$@"` from `bin/pre-push-application`, passing
   Git's standard input on, so a push that changes the covered files, or the
   settings the check reads, needs a pass. A sync that changes only the
   bundle's check scripts, which `bin/sync` lists under `checked`, needs none
   to push, though the next check with `--reuse` runs again, or
   [only its format step](#a-new-formatter).
   With no other pre-push checks, that file is:

   ```sh
   #!/bin/sh
   exec bin/pre-push-ios "$@"
   ```

3. To run checks on a second Mac, sets the Git config value that
   `testHostConfig` names to that Mac's SSH destination. Its lanes take any
   app's checks, several of one app's at once too.
4. Sets up the
   [Sentry intake and triage](../../.agents/scripts/sentry-cli/README.md#setup)
   and [AppTelemetry](../../Packages/AppTelemetry/README.md#use) as their
   pages describe. That includes the rule that keeps the sender's location out
   of the app's Sentry project, and choosing whether crashes go with their
   text.
5. To release or manage TestFlight testers, sets `ASC_KEY_PATH`,
   `ASC_KEY_ID`, and `ASC_ISSUER_ID` for an App Store Connect API key, which
   Xcode also signs with, whose role can upload and submit builds, such as
   App Manager. A release also needs `sentry` and `gh` signed in, and `llm`
   unless `--notes` is given. `bin/version` needs none of them. An app that
   ships only through TestFlight also needs its builds
   [released again](#a-testflight-only-app) before they expire.
6. Adds its own iOS rules after the shared ones in that `AGENTS.md`, with each
   deliberate exception and its reason. An app whose `checkedPaths` cover that
   file excludes it, such as with `":(exclude,glob)**/*.md"`, so that a rule
   change needs no iOS check.

## Settings

`.project-starter.json` holds the settings under `bundles.ios-app`, and
`bin/sync` names each one missing. The Sentry intake's
[setup](../../.agents/scripts/sentry-cli/README.md#setup) gives `sentryOrg`,
`sentryProjects`, `sentryLabels`, and `sentryIntakePriority`.

### Swift checks

`bin/_ios_app.py` checks these settings' form and names each wrong one, and
the [release commands](#releases) share `project`, `scheme`, and
`checkedPaths`.

| Setting | What it holds |
| --- | --- |
| `project` | The Xcode project's path, such as `ios/App.xcodeproj` |
| `scheme` | The app's shared scheme |
| `testPlan` | The scheme's test plan that `bin/check-ios` runs |
| `moreTestPlans` | The [further test plans](#further-test-plans) that it runs after that one; optional |
| `destinations` | Where the test plan runs: `iPhone`, `iPad`, or both |
| `packageTests` | Swift package folders whose tests run with `swift test` on the Mac; may be `[]` |
| `lintRoots` | Folders whose Swift files, tests included, `bin/format-swift` formats and checks |
| `checkedPaths` | Git pathspecs, magic included, of the app's own files, which a pass covers and release notes read; both add AppTelemetry's `Package.swift` and sources, and a pass `.swift-format`, so name neither, nor another file the bundle manages, which a sync may change with no checks |
| `uiTestMap` | The path of the [map](#landing-checks) by which a landing check chooses UI tests, such as `ios/ui-tests.json`; `""` to run them all |
| `testHostConfig` | The Git config key that holds the second Mac's SSH destination, such as `app.testHost` |
| `testLane` | The name the adopter's checks go by in the second Mac's lanes, such as `app`, which no other app there uses |

#### Focused runs

Run part of the tests on a Simulator with `bin/test-ios`, not with `xcodebuild`
yourself. It takes a lane on the second Mac or a slot on this one, whichever is
free first, makes and deletes its Simulator, and holds the run to the check's
rules:

```sh
# The working tree as it is, uncommitted changes and new files included.
bin/test-ios -only-testing:AppUITests/ListTests
# A new test on the code from before its fix, where it should fail.
bin/test-ios --at HEAD~1 --with ios/AppUITests/ListTests.swift \
  -only-testing:AppUITests/ListTests/testAdd
# A test that may be flaky, until it fails.
bin/test-ios -only-testing:AppUITests/ListTests/testAdd \
  -test-iterations 20 -run-tests-until-failure
# A Swift Testing function, in quotes for the shell.
bin/test-ios '-only-testing:AppTests/PlayerTests/closes(by:)'
```

`xcodebuild` knows a Swift Testing function only by its full name, with its
parentheses and argument labels, and ignores any other without an error. Given
`AppTests/PlayerTests/closes`, `bin/test-ios` finds the full name in the Swift
files below a folder named `AppTests`, or in all of them when there is no such
folder. When several functions there share that name, it fails at once and lists
them. An XCTest method's name takes no parentheses.

It prints each test that failed, with why, and names a folder of
`.build/xcode/tests/` that holds the logs and the result bundle, wherever it ran.
Set a variable for the tests with the prefix `TEST_RUNNER_`, which they see
without it. Files that a test writes elsewhere on the second Mac stay there, so
attach what you need to the test's result. Stopping the command stops its run on
either Mac. It records no pass: only `bin/check-ios` does.

#### Further test plans

`moreTestPlans` lists test plans of the scheme that each check runs after
`testPlan`'s, on the same `destinations`. Leave it unset for none:

```json
"moreTestPlans": [
  {"name": "Timing", "minutes": 30, "alone": true},
  {"name": "Database"}
]
```

- `minutes` is the plan's time limit on each destination, or else the check's own,
  120 minutes.
- `alone` runs its tests one at a time, on a Simulator that has finished setting
  itself up, for tests that measure time.

Each plan gets a test host, a log, and a result bundle of its own, so give suites
that must not share a host a plan each. A plan's environment variables can run
the same suites in another mode, such as on another kind of database. The check's
rules hold for each plan, so one that the scheme lacks, or that runs no test, fails
the check. A pass covers them all, and a landing check runs each whole.

#### Landing checks

UI tests take most of a full check's time, so `bin/check-ios --landing` runs
only those that test the change since `origin`'s default branch most directly,
and everything else a full check does. The push gate accepts its pass when that
ran every UI test the pushed commit selects. A release doesn't: `releaseGate`
runs `bin/check-ios --reuse`, which needs a full check's pass, so a release to
TestFlight runs every test unless one already did for the same files. A gate of
`bin/check --full` would run only the landing check that
`bin/check-application` does. When a release fails,
[an issue says why](#a-failed-testflight-release). A full pass counts for a
landing too.

The map that `uiTestMap` names, kept among the covered files, chooses the tests:

```json
{
  "target": "AppUITests",
  "folder": "ios/AppUITests",
  "smoke": ["LaunchTests"],
  "covers": {
    "LaunchTests": [],
    "ListTests": ["ios/App/List*", "ios/AppKit/Sources/AppKit/ListModel.swift"]
  },
  "none": ["ios/AppKit/Tests/*", "ios/Config/Version.xcconfig", "ios/ui-tests.json"]
}
```

- `covers` maps each UI test class that the test plan runs to the covered
  files that it tests most directly. In a glob, `*` also crosses folders. A
  changed file selects each class whose globs match it.
- A changed file in `folder` that declares test classes selects those.
- `none` lists files that no UI test needs to run for, such as unit tests.
- Any other changed file, such as a helper the UI tests share, selects the
  `smoke` classes, and so does a change to the check's settings. Keep them few
  and quick, and map a file that keeps selecting them. `.swift-format` selects
  nothing, so it needs no place in the map.

Map a file to the few classes that test it most directly, not to every class
that passes through it or asserts text it holds. Have a file that most changes
touch, such as the main list's view or model, select at most about a quarter of
the UI tests' time.

A landing can then miss a UI bug outside the change's own screens. That is an
accepted cost, since the full check before a release finds it, so in review a
file missing from a class's entry is no defect. When a full check does find such
a bug, add the file that caused it to the entry of the class that caught it.

A new UI test class needs its entry in `covers`: a landing check fails, before
it builds, while the map leaves out a class or names one that is gone. An app
without UI tests sets `uiTestMap` to `""`, and its landing check is a full one.

#### A new formatter

Only a check's format step reads `bin/format-swift` and `.swift-format`. So when
nothing else that a pass covers has changed since it, `bin/check-ios --reuse`
runs that step alone, in seconds, and builds and tests nothing. It waits for no
lane or slot. Once the step passes, the earlier pass counts for the new formatter
or rules too, for the rest of its 7 days. Until then, `--verify`, the push gate,
and a release refuse it.

#### The whole check before a merge

Swift code uses another file's types without naming the file, so nothing can
tell which tests cover a change. `.agents/test-suites.json` therefore declares
one whole check, `bin/check --full`. Automated merge preparation runs it on the
merged code, when the branch changes any file but Markdown, before an agent
judges whether the merge needs another review.

An app whose own rules call for another check before a merge, or for one only
when some files change, replaces the file with its own and records the reason
under `overrides` in `.project-starter.json`:

```json
{
  "version": 1,
  "whole": {
    "command": ["bin/check-ios", "--landing", "--reuse"],
    "files": ["ios/*"]
  }
}
```

`command` starts with the path of a file in the repository. `files` holds path
patterns, where `*` also crosses folders, and only a change to a file they match,
Markdown aside, calls for the check.

#### Warnings and builds

A warning fails `bin/check-ios` until it is fixed, whatever the project's
settings: its builds make Swift warnings errors, except in the remote
packages whose warnings Xcode turns off.

A script of your own that builds in one of the check's folders, such as
`.build/xcode/packages/server`, first calls `prepare_builds()` in
`bin/_ios_app.py`, or the check deletes what it built.

Each step starts with the same soft limit on open files on either Mac,
1,048,576, so a package's tests that open many at once needn't raise it
themselves. macOS still stops a process at its own `kern.maxfilesperproc`, which
can be lower.

A test plan whose tests can run in parallel runs them on as many Simulators
as `bin/check-ios` allows: its lane's limit on the second Mac, and on this one
3, or 2 while another check holds a validation slot. The environment variables
`IOS_APP_SIMULATORS_ALONE` and `IOS_APP_SIMULATORS_BESIDE_ANOTHER` change
those two. When every target of the plan has `"parallelizable": true`, the
check also boots no Simulator of its own.

Each check clones its Simulator from a template, a shut-down Simulator whose
name starts with `ios-app-template`, which the first check after an Xcode or
iOS runtime update makes in about two minutes. Leave templates alone: a check
replaces one that has been booted, and deletes those it no longer clones.

The check's Simulators are muted, so VoiceOver isn't heard on the Mac, and a
test can still read its speech. Each system sound ends at once, and an app's
audio plays silently, at an output volume of 0, once the app activates its
`AVAudioSession`. Audio that an app plays without that is still heard.

So are those of a [focused run](#focused-runs), and for anything else, make one
with [`bin/new-simulator`](#simulators-of-your-own), which is muted too.

When tests fail only because something stopped their runner, as quitting
Xcode's Simulator app does, or because a Simulator didn't launch it, the check
runs those once more, says so, and passes if they pass. It does the same for a
UI test that only a starved Mac made late, in its app's launch or end, a query, or
an [accessibility audit](#accessibility-audits), and for one that
[VoiceOver](#voiceover-tests) didn't answer or failed to double tap in. Any other
failure fails the check.

A test that fails one check and passes another of the same covered files is
flaky, whichever session or worktree ran each. The passing check, or a `--reuse`
of its pass, names each such test once, with its failure text and the failed
check's evidence folder. Fix its cause, or file an issue for it. The pass still
counts. Failures are kept as passes are: for 7 days, and only on committed files,
for the same check scripts and Xcode, except that a change to only
`bin/format-swift` or `.swift-format` [leaves them standing](#a-new-formatter),
since no test reads either. A landing check names only tests that it ran, and
leaves the rest for a check that runs them.

Each step's output goes only to the log that the check names as the step starts.
Every 10 minutes in which that log grew, the check prints that the step is still
running and, if more tests have finished since it last did, about how many have.
xcodebuild names the tests that it runs in parallel only once the last one ends,
so until then, as during UI tests, a line without a count is no sign of a hang.

When the check stops a test run itself, at its time limit or after 15 minutes
without output, that takes over half a minute, since Xcode first finishes the
result bundle beside the run's log. The bundle names the test that hung, and has
why others failed and their attachments. Ctrl-C stops a run at once, without a
bundle.

#### VoiceOver tests

VoiceOver doesn't answer until a Simulator that has just booted is nearly done
setting itself up, which on a busy Mac can take minutes. Until then, each
`moveForward()` throws "Failed to send moveForward command". So have a test that
turns VoiceOver on repeat its first move for up to 5 minutes, and let that error
fail the test after that. `bin/check-ios` runs a test that failed so once more,
on its own Simulator once that has settled, which can take longer than the wait
would have. It can do that only when the test fails with that error itself, not
with an assertion of its own.

While VoiceOver runs late, a Simulator can also lose most double taps for minutes
on end, or press twice for one, and XCTest reports neither. Have a helper repeat a
double tap until what it should change has. Once some minutes have passed, or the
element is no longer hittable since the second press opened something over it, have
it call `XCTFail("VoiceOver failed to double tap: nothing changed in 6 minutes.")`,
or give another reason. When the text begins "VoiceOver failed to double tap: ",
`bin/check-ios` runs that test once more in the same way. A button that takes no
double tap fails that run too.

#### Accessibility audits

A starved Mac can make a UI test's accessibility audit run out of time, and the
contrast check never finishes at some layouts on any Mac. XCTest reports both
alike, so `bin/check-ios` runs such a test again only when the failure names a
check that always finishes, or the test's log shows that the audit finished
late. Have the app's audit helper run one check at a time, and name the one
that fails as `contrast`, `clipped-text`, `Dynamic Type`, or `hit-region`,
before the audit's own error:

```swift
struct AuditFailure: Error, CustomStringConvertible {
  let check: String
  let reason: String
  var description: String { "The audit failed in its \(check) check: \(reason)" }
}

do {
  try performAccessibilityAudit(for: .textClipped, handler)
} catch {
  throw AuditFailure(check: "clipped-text", reason: error.localizedDescription)
}
```

XCTest reports an error by its `description`, so an `errorDescription` alone
doesn't name the check. When the contrast check runs out of time, move what the
audit sees a few points, such as by scrolling to where every run stops the same
way, instead of skipping it.

#### Simulators of your own

To try the app, make a Simulator with `bin/new-simulator` and delete it once done.
[Focused runs](#focused-runs) of tests make their own. Its name says whose it is,
and its UDID is all the command prints on standard output:

```sh
udid=$(bin/new-simulator app-dev)
xcrun simctl boot "$udid"
# Install and launch the app.
xcrun simctl delete "$udid"
```

It clones the check's template, so it is muted as the check's Simulators are,
and so are the clones that `xcodebuild` makes of it. It has also settled, and its
keyboard never covers a test's taps with the introduction to sliding across the
letters. One that `simctl create` or Xcode makes plays through the Mac's
speakers, and so does one that `simctl erase` has reset.

It is of the newest iPhone on the newest iOS runtime, unless `--device-type`
names another device type, such as `"iPad mini (A20 Pro)"`. The first of each type
after an Xcode or iOS runtime update takes about two minutes more, for its
template, and first waits for a build slot on a Mac that limits builds. Each
type's template, about 1.7 GB, stays until the next such update.

### Releases

Besides `project`, `scheme`, `checkedPaths`, `sentryOrg`, and the first of
`sentryProjects`, the release commands read these.

| Setting | What it holds |
| --- | --- |
| `bundleId` | The app's bundle ID in App Store Connect |
| `appBinary` | The app's executable name inside its `.app` bundle |
| `versionFile` | The file that sets `MARKETING_VERSION`, such as an xcconfig or the `.pbxproj`; every configuration it sets must agree |
| `releaseGate` | The command, as a list, that must pass on a commit before a release pushes or uploads it, such as `["bin/check-ios", "--reuse"]` |
| `tagPrefix` | What release tags start with, such as `v` |
| `testflightGroup` | The TestFlight group's name; App Store Connect says whether it is external or internal |
| `appStore` | `true`, or `false` for an app that ships only through TestFlight, so that `bin/appstore` refuses to release it |
| `buildSecrets` | A local file of build-time secrets, such as `~/.config/app/build.env`, or `""`; a value can't have `$`, whitespace, or a final backslash, which Xcode would alter; release logs show a value as its setting's name, such as `<APP_KEY>`, so leave out a short ordinary value, such as `1`, which would be replaced throughout |
| `versionTrailers` | Trailers for version commits, such as a deploy skip, or `{}` |

`bin/testflight` and `bin/appstore` start from a clean `main` and work in a
temporary worktree of its commit, so what anyone commits, pulls, or edits in your
checkout meanwhile neither stops the release nor reaches it. Their archives, logs,
and check results stay in your checkout. The worktree lacks every file that Git
ignores, except that `buildSecrets` can name one, so a build that needs another
must make it, such as in a scheme's pre-action.

A release that changes the version commits the change and pushes it to `main`.
To release without a commit, first set the version in a pull request:

- **`bin/testflight`** moves an App Store version, such as 1.0, to its first
  TestFlight version, so set that one, 1.0.1. For an external group it can
  still commit: when Apple is already reviewing an older build of the version,
  it moves to the next patch version, 1.0.2.
- **`bin/appstore`** moves to the next minor version, or to `--release`'s,
  unless `main` already has an App Store version that no release tag has. Set
  that version, such as 2.0, then run `bin/appstore --release 2.0`. Without
  `--release` it takes 2.0 too, but once `main` has moved on, only
  `--release 2.0` stops instead of releasing another version. Release to
  TestFlight before that pull request merges, since from 2.0 `bin/testflight`
  moves on to 2.0.1. Keep other app changes out of the pull request:
  `bin/appstore` asks before it releases app changes that testers lack, and
  without a terminal it stops.

#### An app with a server

An app ahead of its server can lose what it sends, so deploy the server first.
`bin/testflight`, with or without `--distribute-only`, `bin/refresh-testflight`,
and `bin/appstore` refuse to release until production has every server change
that the released commit has. They stop before the release gate and any version
commit, and say what production lacks. When they can't tell, they stop too.

- **With the `vps-service` bundle,** they compare the commit with GitHub's last
  successful production deployment, by the rule that decides whether a push
  deploys, so a commit that skips deployment holds up nothing. Give
  `versionTrailers` the skip trailers that `docs/vps-service/README.md`
  describes, or list the app's folder in that bundle's `deploySkipPaths`.
  Otherwise, a release that fails after its version commit can't go on until
  that commit is deployed.
- **With a server deployed another way,** the repository adds an executable
  `bin/undeployed-change`. Run without arguments, it prints why production lacks
  a change that `origin/main`, as last fetched, has, or nothing when it lacks
  none, and exits 1 when it can't tell. It gets five minutes.
- **With neither,** the app counts as having no server.

#### A failed TestFlight release

When `bin/testflight` or `bin/appstore` fails, it files a GitHub issue in this
repository, labeled `bug` and `p1` where those labels exist, or comments on the
open one that tracks the same failure, even one that the other command filed. The
issue names the command and gives the commit, the version being released, the last
step, and the error, and for a release gate that ran `bin/check-ios`, what that
check found, such as the failing tests. An app's repository may be public, so it
leaves out email addresses and home folders, and copies only the errors from the
logs it names. What a failed test printed can be among them, so give tests only
sample data.

Neither files anything when someone stops the release, or when only the person who
ran it can go on: with uncommitted changes, off `origin/main`, while another
release runs, without the drafted notes, or while `gh` isn't signed in.
`bin/appstore` leaves these to that person too:

- app changes that the testers lack, or no build in testing
- arguments that don't match an unfinished release, a version that isn't newer, or
  a version change still to be pushed
- an app whose `appStore` setting is `false`
- no `--notes`, and no live version for a draft to start from
- a build or version that Apple rejected, that waits for an answer in App Store
  Connect, or that the versions and reviews already there rule out, and an Apple
  agreement to accept

`bin/appstore --status` files nothing.

An issue about an App Store release asks whoever fixes it to show that without
running `bin/appstore`, since only the person releasing the app submits it to App
Review.

#### A TestFlight-only app

A TestFlight build expires 90 days after its upload and then no longer opens, so
an app that ships only through TestFlight needs a new build by then, even when
nothing changed. `bin/refresh-testflight`, for a schedule to run daily, releases
`origin/main` once the newest build has 15 days or fewer left. When that commit
already has a TestFlight build, it first pushes the next patch version to
`main`. Your checkout's branch and changes don't matter to it.

`bin/refresh-testflight --dry-run` prints the newest build, when it expires, and
whether it would release one. Either way, exit status 3 says that the newest
build still has no install three days after its upload, since phones install one
by themselves only with TestFlight's Automatic Updates on for the app. `--help`
gives the rest, such as how to stop one that hangs.
