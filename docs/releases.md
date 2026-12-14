---
status: current
---

# Versioning and releases

App Store versions have zero or one dot, such as `2` or `2.1`. TestFlight
versions have exactly two dots, such as `2.1.1`. Build numbers increase
separately on each new upload.

This deliberate PodHaven convention makes the intended release channel
immediately recognizable in version labels, logs, and bug reports. Preserve
the distinct numbering for that recognition benefit; it is our convention,
not an Apple requirement. Routine TestFlight uploads keep the same app
version throughout a testing cycle and increase only the build number,
except when an active beta review requires the next patch version.

## Nonfunctional changes

Documentation, agent instructions, comments, and other changes
that do not affect the shipped app may be committed and pushed without a
version change, TestFlight upload, or App Store release. Run the checks required
for the actual change. Assess any earlier unreleased changes before deciding
that a delivery is nonfunctional. An explicit request to release still applies.

## Read or change the version

```sh
bin/version
bin/version 2.1.2
```

Without an argument, `bin/version` only prints the current version. Setting a
version requires a fully clean working tree and a branch with a configured
upstream. The command changes all Xcode marketing-version settings, commits
only the project file with a message such as `Change version number to 2.1.2`,
runs the complete local test gate on that clean commit, and pushes it to the
configured upstream. It rejects version decreases.

If validation or the push fails, the version commit remains local. Repeat the same
`bin/version` command to retry the push without another commit. Deployment
also retries an unfinished version push before it can upload anything.

## Full local validation gate

`bin/version`, `bin/shipit`, and fresh `bin/appstore` releases check the
supported macOS, Xcode, and Swift versions before version changes or external
writes. Distribution with `--distribute-only` skips local build validation
because it uses an existing upload. Read-only version, status, and help commands do not
run tests or builds.

Before a version push or fresh archive, the commands use `bin/test-all --ensure`.
It requires a clean checkout and either runs the complete local suite or reuses
the newest retained passing report that still matches. Reuse requires the exact commit, tracked and
untracked file digest, unchanged toolchain and macOS version, My Mac destination,
and successful full-suite evidence. Both recorded checkout states must match
the current clean checkout. Logs and result-bundle files must still match their
recorded hashes. Missing, failed, skipped, warning-producing, or stale evidence
cannot authorize a push or fresh upload. An invalid cache requires a new full run.
Clear any Git `assume-unchanged` or `skip-worktree` flags before using release
evidence, then resolve any exposed edits. These flags can hide changes from
Git's clean-checkout check, so the release gate rejects them.

The suite includes My Mac hosted UI tests, macro tests, repository
checks, and automated skill and tooling tests. The result-bundle and raw-log
gate requires zero skipped tests and warnings. See the
[local test workflow](development-workflow.md#current-revision-swift-validation).

Evidence from the [second Mac](development-workflow.md#second-mac) counts like
evidence from this Mac. A clean release checkout's run may go there; it passes
only when it tested exactly the release commit's files with this Mac's Xcode,
Swift, and macOS, and its logs and result bundles come back into this
checkout's `.cache/test-all/`, where the same reuse and verification rules
apply.

Evidence stays under `.cache/test-all/`. A version push retry and the archive
following that push reuse unchanged evidence. Deployment verifies it again
before upload with `bin/test-all --verify`, which fails if the checkout,
toolchain, or artifacts changed during archiving. A completed upload retry
continues distribution or publication without testing or uploading another
build. Submitting an explicit existing App Store build also skips local builds.

## Release tooling

Both release commands match Screenr's, as Screenr's
[release commands decision](https://github.com/jubishop/screenr/blob/main/docs/ios-app.md#release-commands-shared-with-podhaven--2026-11-09)
records, so one set of flags and behavior covers both apps.

- **API key only:** every App Store Connect request, including Xcode's
  upload, uses the API key in `ASC_KEY_PATH`, `ASC_KEY_ID`, and
  `ASC_ISSUER_ID`, or in the `--api-key`, `--api-key-id`, and
  `--api-issuer-id` options. Without all three, a command stops before any
  other work. There is no Apple ID login, since it can ask for a two-factor
  code that an agent can't give. Keep the private key outside the repository.
  External distribution needs the App Manager or Admin role.
- **One release at a time:** `bin/testflight` and `bin/appstore` hold one lock,
  `podhaven-release.lock` in the clone's common Git directory, so it covers
  every checkout: two runs would pick the same build number from the same tags.
  A run that finds it held stops at once and names its holder. The upload that
  `bin/appstore` runs inherits its lock, and the tester options take none.
- **Processing wait:** both commands check processing every 30 seconds for up
  to two hours. `PODHAVEN_TESTFLIGHT_TIMEOUT_SECONDS` sets another positive
  whole number of seconds for both, and the lanes reject any other value
  before they log in.
- **Archives:** each build's archive and xcodebuild logs stay in
  `build/release/<tag>/`, which Git ignores. A fresh archive starts the folder
  over, a failed run leaves it for its logs, and each upload removes all but
  the newest three tags' folders.
- **Tag message:** a new tag's message is the build's release notes, kept
  verbatim: the "What to Test" notes for TestFlight, the public "What's New"
  notes for the App Store. Its GitHub release shows the same notes.
- **Fastlane pin:** the lanes in `fastlane/` build on fastlane's internal
  classes and match one of its error messages, so an upgrade could break
  releases while the tooling tests, which fake fastlane, still pass. fastlane
  2.241.2 was pinned with `brew pin fastlane` on 2026-11-09; leave it pinned
  until [issue #981](https://github.com/jubishop/podhaven/issues/981) replaces
  fastlane with a small direct client.

## Upload to TestFlight

`bin/testflight` and `bin/shipit` are aliases for the same release command.

```sh
bin/shipit
```

The command requires clean `main`; the existing `--force` option permits
another clean branch. Unless the run pushes a version change, the commit must
already be on origin's copy of the branch, such as `origin/main`. The command
fetches that branch and otherwise stops before notes, tests, or Apple requests,
naming the `git push` to run. Every uploaded build then exists beyond this Mac.
If the current version is an App Store version,
`shipit` first commits, fully validates, and pushes the next TestFlight version:

- `2.1` becomes `2.1.1`.
- `2` becomes `2.0.1`.
- `2.1.2` remains `2.1.2`.

The upload then uses that version and a new build number. The command waits
for processing and assigns the exact build to the external Everyone group with
[generated notes](#generated-release-notes), or with `--notes "What testers
should try"` when supplied. The notes become the build's tag message. Without
`--notes`, a rerun on the tagged commit reuses them.

Before every upload, the command sends the archive's dSYMs and other debug
files to Sentry. It then confirms that Sentry holds DWARF debug information for
the app's and each extension's binary. Without it, Sentry can't add file and
line numbers to crash frames, and it names local functions after the nearest
exported symbol. A missing debug file stops the command before upload; a retry
archives again.

Every upload, including App Store builds, also lists the commits since the
previous release tag on its Sentry release,
`com.artisanalsoftware.PodHaven@<version>+<build>`. Sentry then knows which
builds contain a fix, so an issue resolved in that fix's commit regresses only
in builds that contain it. The command needs an authenticated `sentry` CLI
and checks it before archiving. If the Sentry step fails after upload, retry
the same command; it reuses the upload.

After the Sentry step, the command pushes the build's tag to `origin` and
creates its GitHub release with `gh release create --verify-tag`, which refuses
to create a missing tag from the default branch's tip. Publication comes before
TestFlight distribution and is the last step of an App Store upload. A failure
stops the command with Git's or GitHub's error. Any failure after upload ends
with the exact command that retries without another upload. When the newest
build in testing for Everyone is already the tagged build at `HEAD`, the
command publishes whichever of its tag and release is missing before reporting
nothing to do.

TestFlight processing is checked every 30 seconds for up to two hours, or for
`PODHAVEN_TESTFLIGHT_TIMEOUT_SECONDS`. A timeout preserves the upload and
stops before distribution.
Check the build's status under TestFlight's Build Uploads in App Store Connect.
If processing is still pending, rerun the command; the completed upload is
reused. Apple can continue processing after the command stops. See
[Apple's build upload statuses](https://developer.apple.com/help/app-store-connect/reference/app-uploads/build-upload-statuses)
for processing failures and delays longer than 24 hours.

The command checks beta review before upload. After local
validation, it expires one older build of the same iOS version that is still
waiting for beta review, verifies expiration, and continues the upload.
Expiring the older build prevents testers from installing it. Approved builds,
other versions, and other platforms are preserved.

If Apple has started reviewing the older build, the command preserves that
review and increases the last version number: `1.3.1` becomes `1.3.2`.
It uses `bin/version` to commit, fully validate, and push the new version,
then builds, uploads, and submits with the original notes, including generated
ones. The same fallback
applies if Apple refuses expiration and a fresh read confirms active review.
Other API failures and ambiguous or newer review submissions stop the command.

The cancellation decision happens before a fresh upload, so the next build
number can use the new patch version. If review starts after upload, that
binary keeps its original version and tag; the command uploads another build
with the next patch version and build number. It advances the patch at most
once per invocation. If that version also has an active review, it stops with
an explanation. Completed upload receipts remain available for retry.

Use `bin/version` yourself when you want a different patch version. For
example, `bin/version 2.1.2` followed by `bin/shipit` uploads `2.1.2`.

### Distribute an existing TestFlight build

```sh
bin/testflight --distribute-only
```

Use `--distribute-only`, or its alias `--reuse`, to send an existing upload to
Everyone after the current commit has changed. It selects the highest build number among local TestFlight tags
such as `v2.1.2b600`; App Store tags are excluded. Release ordering uses the
numeric build number, not the full version string.

The selected tag must have a matching upload receipt in this checkout or
match the tag published to `origin`. The command stops if that evidence is
missing. It does not fall back to an older build or create a new upload.
Selection uses this checkout's tags; it does not fetch tags or discover
uploads made outside these release commands.

`--distribute-only` requires a clean `main` checkout; `--force` permits another
clean branch. It uses the notes in the tag's message unless `--notes` replaces
them, so it needs no `llm`. Tags up to `v1.7.1b595` hold an `llm` summary of the
raw diff instead, so pass `--notes` for one of those. It skips version
changes, local builds and tests, uploads, Git pushes, and GitHub release
publication. Fastlane waits for the
exact build, submits it for beta review when needed, enables tester
notifications, and verifies assignment to Everyone. Repeat the command to
retry distribution while that tag remains the newest local TestFlight build.
It can expire an older waiting review after validating the selected uploaded
build. If the older build is actively under review, `--distribute-only` stops
and asks for a normal `testflight` run, which can build the next patch version.

Without `--distribute-only`, a retry reuses a completed upload only when the
highest-numbered release tag still points to the current commit.

### Manage testers

```sh
bin/testflight --add-tester friend@example.com
bin/testflight --remove-tester friend@example.com
bin/testflight --testers
```

These options change or list the testers in Everyone without a release. They
repeat and combine, but not with `--notes`, `--distribute-only`, or `--force`,
and they need only the API key: no Git, Sentry, `llm`, or release lock. Emails
are matched without regard to case. A run removes, then adds, then lists, so
the listing shows its changes.

- **`--add-tester EMAIL`:** does nothing if the email is already in Everyone.
  Otherwise a tester the team already has, such as one shared with Screenr,
  joins the group, and anyone else is created in it. The command reads the
  membership back, and when App Store Connect still lists the tester as
  `NOT_INVITED` or `REVOKED`, it sends the TestFlight invitation itself, since
  Apple's documentation doesn't say whether adding a tester sends one.
- **`--remove-tester EMAIL`:** takes the tester out of Everyone only, so they
  stay on the team and in other groups and apps. It reads the removal back, and
  does nothing for an email not in the group.
- **`--testers`:** lists Everyone's testers with their name, email, state, and
  whether they joined by email or the public link.

The add and remove calls have run only against fakes, as in Screenr.

## Release on the App Store

```sh
bin/appstore
```

Plain `bin/appstore` starts a release. Use `bin/appstore --status` for read-only
status, which also names the iOS build testers in Everyone have and any newer
build in Everyone with its beta state and when it was submitted for review. The
default release number increments the minor number and removes the patch
number: `2.1.2` or `2.1` becomes `2.2`, and `2` becomes `2.1`.

Without `--notes`, the public "What's New" text is
[generated](#generated-release-notes) from the app changes since the live App
Store build, before the command changes the project. It does not copy TestFlight
notes, which cover only one build's changes. Notes must contain 1 to 4000
characters and are copied unchanged to every existing App Store listing language.

### Changes testers lack

Before a new release changes anything, the command finds the newest iOS build in
testing for Everyone, the same starting point `testflight` uses. If the release
revision has app commits that build lacks, it reports them. App commits here
are those the [generated notes](#generated-release-notes) read, plus any that
update dependencies in the workspace's `Package.resolved` or change
`PodHaven.xcodeproj/project.pbxproj`. A project change that only sets
`MARKETING_VERSION`, as `bin/version` does, doesn't count. The report shows:

- when that build's tag was created and how long ago;
- how many commits landed since, over which dates, and how many change the app;
- the newest later build in Everyone that testers don't have yet, such as one
  waiting for beta review: its build number, version, and state in App Store
  Connect, when it was submitted for review, and how many of the reported app
  commits its local release tag includes;
- the app commits: each with its date and full message when there are at most
  three, or an `llm` technical summary followed by a dated list when there are
  more.

Internal testers get each build once it finishes processing, without beta
review, so an internal tester can already have a build that Everyone lacks.

In a terminal it then asks whether to release anyway; the default is no.
Without a terminal it stops. It also stops when no build is in testing. Either
way, nothing has changed yet: run `testflight` first to give testers those
changes, or, when the later build is waiting for or in beta review and includes
every reported commit, wait for Apple to approve it. `--notes` does not skip the
check, and retrying a started release does not repeat it. An explicit `--build`
is checked through its local release tag.

Use either override when needed:

```sh
bin/appstore --release 3
bin/appstore --notes "Public release notes"
bin/appstore --release 3 --notes "Public release notes"
```

`--release` accepts only zero or one dot and must be strictly greater than the
current local version. For example, `2.1` is equal to `2.1.0` and is rejected.
Use this override for major version changes. A saved release retry can reuse
its original version even after the local version has changed to it.

The release command requires clean `main` and performs these steps:

1. Check that testers have the app changes, choose the version and notes, then check App Store Connect for an older version to replace or conflicting review items.
2. Set and commit the requested version, run the full local gate, and push with `bin/version`.
3. Verify the same full evidence, archive, and upload using the App Store upload mode.
4. Wait for that exact build to finish processing.
5. Replace an older pending version when present, set the public release notes, and submit for App Review.
6. Verify the selected build, notes, submission, and automatic release after approval.

Processing is checked every 30 seconds for up to two hours, or for
`PODHAVEN_TESTFLIGHT_TIMEOUT_SECONDS`, as for TestFlight. Apple review
continues after the command finishes. The local version remains at the
requested release number; the next `shipit` starts the next TestFlight patch.

A typical cycle is App Store `2.1`, TestFlight `2.1.1` and `2.1.2`, then App Store `2.2`.
The App Store upload is a fresh build with the release version; it does not
rename an existing TestFlight build.

An older pending App Store version is replaced automatically. For example,
when `1.1` is waiting for review, releasing `1.2` first uploads and validates
the new build. It then cancels the `1.1` submission, waits for Apple to confirm
cancellation, removes the old build selection, and changes that draft to `1.2`.
The existing listing metadata is retained. The new build and public notes are
selected before submitting again. Apple's review starts over.

An older editable draft is reused without cancellation. Replacement requires
exactly one older pending version and, if a review exists, that version must
be its only item. Newer pending versions, multiple pending versions or reviews,
unrelated review items, and states that cannot be cancelled stop the command.
`--status` and the initial readiness check remain read-only. A build or upload
failure leaves the old submission intact.

Uploads retain the existing Git tag and GitHub release behavior. The App Store
upload mode does not distribute to external TestFlight testers.

## Generated release notes

`bin/release-notes` writes plain-language notes with `llm` from the messages of
commits that change app code, in `PodHaven`, `PodHavenShare`, `PodHavenWidget`,
`PodHavenIntents`, or `PodHavenMacros`. Tooling, documentation, and test-only
commits are left out, and so are dependency updates and Xcode project changes:
a release with only those gets the fixed line about stability improvements,
which describes them generically. It starts at the release tag of a build that
people already have:

- TestFlight starts at the newest iOS build in the Everyone group that App Store
  Connect reports as in testing. Builds that expired while waiting for beta
  review never reached testers, so their changes stay in the next notes.
- App Store starts at the build of the live App Store version. A version
  replaced before release never reached listeners, so its changes stay too.

TestFlight notes are one or two casual sentences; App Store notes are at most
five bullets. Without app changes, the notes are a fixed line about stability
improvements. The notes are printed before any version change, test run, or
upload. When run in a terminal, the command asks whether to use them (`y` or
Enter), edit them in `$VISUAL` or `$EDITOR` (`e`), or stop with nothing changed
(`n`). Saving empty notes from the editor also stops. Non-interactive runs
continue with the generated notes.

The start tag must exist in the checkout and be an ancestor of the end
revision. If it is missing, no build is in testing, or the App Store has no
live version, the command stops before changes; fetch tags or supply `--notes`.
A TestFlight retry of a tagged build, with or without `--distribute-only`,
reuses the notes in its tag message, and an automatic patch version advance
keeps the run's notes. An App Store retry reuses the notes in its release
receipt.

## Retry a release

Repeat the same command after a push, upload, processing, or submission failure.
A checkout-local receipt retains the chosen version, notes, release commit, and
exact build number. A retry does not bump the version again or fetch different
notes. A completed upload is reused even if a newer build later appears in App
Store Connect. An unrelated change to the checkout cannot replace a release
whose upload has not completed.

Retries also resume after review cancellation, build removal, or draft renaming.
The command reads Apple's current state and continues with the saved release
version, notes, and uploaded build.

Repeating a completed automatic release from the same commit with the same
notes verifies the existing submission. After new commits, an automatic release
selects the next minor version. An unfinished release must be retried first.

The command keeps one release receipt in Git metadata. It replaces a completed
receipt when a new release starts and does not accumulate release history
there. The [release lock](#release-tooling) keeps another release command from
running meanwhile in any checkout of the clone.

To submit a known existing App Store build explicitly, including when the
local receipt is unavailable and the release number is above the local version:

```sh
bin/appstore --release 2.2 --build 600 --notes "Public release notes"
```

This form requires clean `main`, then waits for and submits only that build.
It does not change the local version or upload again. The build's version must
match `--release`. Omitting `--notes` generates notes for the changes from the
live App Store build through that build's tag.

A failed Apple validation, unresolved export-compliance requirement, or
conflicting review needs to be resolved before retrying. The command reports
the failure instead of selecting another build.
