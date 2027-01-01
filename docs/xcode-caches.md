---
status: current
---

# Worktrees and Xcode caches

How each checkout gets its own Xcode build output and packages, and how they
are cleaned up once the checkout is gone.

## Worktrees

Shared worktree, model, and recovery rules are in
[knowledge search](foundation/knowledge-search.md#worktrees-and-models).

After removing a worktree, run `bin/post-worktree-remove` from the primary
checkout. It runs `bin/prune-worktree-caches --apply`, which deletes the
DerivedData of removed checkouts. A removal not followed by it is covered by
the next preparation or hourly sweep.

## Xcode caches and automatic cleanup

`bin/setup-application` prepares Xcode caches, after setting the SSH keepalive
that the [tooling pre-push gate](tooling-tests.md#tooling-pre-push-gate) relies on.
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
the Sentry smokes, `bin/simulator-check`, and each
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

A change to the agent's code goes live at its next hourly run once the primary
checkout has it, so it ships as production code, through a pull request.
[`.agents/production_paths.py`](../.agents/production_paths.py) names that code,
and says why it leaves out the module that Project Starter manages.

Cleanup only removes a DerivedData folder when its plist and path hash identify
an absent checkout owned by this clone, or, before Xcode has written that plist,
when its name is the path hash of a recorded checkout that is gone. Its private
packages go with it. This clone owns a checkout in its `worktrees/` or Git
directory, and any other that it recorded: preparation and each sweep record the
registered worktrees, and the Sentry smokes and `bin/simulator-check` record
their own checkout before they build, since a release's temporary worktree can
come and go between two sweeps (jubishop/podhaven#1445). Registered worktrees,
existing checkout directories, unrelated caches, the seed, and QMD model weights
are preserved.

The tooling names a checkout's folder as Xcode does, from the project's path
with symlinks resolved and without the `/private` that `/var` and `/tmp` link
into, and the Sentry smokes and `bin/simulator-check` write Xcode's plist when
they create it, so a cleanup that removes a temporary checkout along with each
folder whose plist names it removes their builds too.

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

## Compilation cache

Every target compiles with Xcode's compilation cache, which
`Config/Base.xcconfig` enables and `bin/tests/test_xcode_project.py` keeps any
target from overriding. The cache keys each explicit module by its inputs'
content. Without it, Xcode keeps a module whose inputs look older than it,
and a binary package's headers keep the times they were packaged with. So
after sentry-cocoa's pin changed, a focused or Xcode build of `PodHavenTests`
on DerivedData that had built the other pin compiled against that pin's
Sentry module and failed until its module caches were removed
(jubishop/podhaven#1069). Only the app target, which already cached, was
spared. The [Sentry probes](swift-validation.md#podhavens-own-swift-phases) build that target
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
compile still takes about 7 seconds. Having the repository's own test commands
reset the caches when `Package.resolved` changes would cost nothing between pin
changes, which are rare, but was rejected, since Xcode's own builds would still
fail. The shared cache,
`~/Library/Developer/Xcode/DerivedData/CompilationCache.noindex`, stays
within the 60 GB that `COMPILATION_CACHE_LIMIT_SIZE` in `Config/Base.xcconfig` sets.
Under Xcode's default, half the disk's free space, it held 147 GB on
2026-12-27; the first full check with the limit left 35 GB.
`xcodebuild -showBuildSettings` still prints the limit as 0, the value Xcode
gives build scripts so that a nested build never prunes the cache.

To stay within the limit, Xcode drops the cache's oldest generation, which can
be only a day old. A Sentry probe's kept output names its modules by their IDs
in the cache, so a probe with a dSYM, as the MetricKit one has, that hasn't built
since then can warn `failed to load CAS object` for each dropped one, as
`dsymutil` makes the dSYM. When a build on
kept output prints only such warnings, `bin/_sentry_smoke.py` deletes that
output, builds the probe once more from scratch in the same run, and judges
only that build. The same warning from a new build, or any other warning,
still fails the probe (jubishop/podhaven#1429). Only the probes are known to
need this: `bin/check-ios` and `bin/test-ios` keep a cache of their own beside
their output. One for each probe was rejected, since the shared cache's one
limit would no longer bound them all.

## Validation checkout isolation

Shared rules are in [checkout isolation](foundation/engineering-policy.md#validation-checkout-isolation).
Xcode's synchronized target folders define application sources, and
`bin/format-swift` searches the bundle's `lintRoots`. Foundation
static checks use this checkout's Git file list, as do the
[tooling tests](tooling-tests.md#tooling-tests), found under `bin/tests` and
`.agents`. Preserve these boundaries when extending the commands.

Keep mutable test data, packages, and build output separate between checkouts,
as the per-checkout DerivedData and package clones described above do; do not
share them to save setup time.
