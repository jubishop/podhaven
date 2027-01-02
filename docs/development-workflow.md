---
status: current
---

# Development workflow

This repository keeps knowledge as Markdown and searches it with QMD.
Each checkout has its own index. Git hooks refresh it in the background.

These parts of the workflow have pages of their own:

- [Worktrees and Xcode caches](xcode-caches.md): each checkout's build output
  and packages, automatic cleanup, and the compilation cache
- [Writing tests](writing-tests.md): regression tests, test cost, and hosted
  view tests
- [Swift validation](swift-validation.md): full and focused runs, PodHaven's
  own phases, warnings, validation slots, and the second Mac
- [Simulator checks](simulator-checks.md): checking the running app in the
  iOS Simulator
- [Tooling tests and the push gate](tooling-tests.md): the tooling suites'
  guards and what a push runs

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
The app and its extensions share one iOS 27 deployment target, since the
system won't load an extension that targets a newer iOS than the device runs.
A new Xcode target sets its own, so remove it: `Config/Base.xcconfig` sets
everyone's, and `bin/tests/test_xcode_project.py` fails on another.
Each local package also declares its minimum Swift tools version in its
`Package.swift`, and `PodHavenKit`'s names the platforms it supports.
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

**Decision — 2026-12-30:** The owner chose releases for the app's Swift
packages and for the macro package's swift-syntax and swift-tagged, as their
other iOS apps use (jubishop/podhaven#1406). Released code has had more
testing, and an update then says what changed. The accepted cost is waiting for
a release when a new Xcode breaks a package. Keeping every package on its
development branch, as PodHaven did before, was rejected.

Each requirement starts at a release and allows later ones up to the next major
version: `upToNextMajorVersion` in the project, `from:` in a local package's
manifest. Project Starter pins Sentry, as described below. One package stays on
its development branch:

- **swift-identified-collections**, on `main`: the newest release, 1.1.1, lacks
  the `sorted(by:)` that returns an `IdentifiedArray`, which `PowerList` uses.

These safeguards go with it:

- `Package.resolved` records each package's exact release and revision, so
  builds stay reproducible until someone updates packages.
- Every package update is a reviewed change that passes `bin/check --full`,
  which fails on a build warning.
- A package goes on its development branch only while no release builds
  without warnings on the current Xcode and has what PodHaven uses. Name it
  above with the reason, and at each package update, move it back if a newer
  release works.
- A release that needs a newer iOS than the app's deployment target waits until
  that target rises.

Project Starter sets the Sentry SDK's version: the bundle's
[AppTelemetry](../Packages/AppTelemetry/README.md) package pins one exact
release, 9.37.0 when PodHaven adopted it, and a sync that changes the pin
updates both the app's `Package.resolved` and `PodHavenKit`'s in the same
reviewed change. The owner chose this on 2026-12-21 (jubishop/podhaven#1264),
replacing PodHaven's own tracking of sentry-cocoa's `v9.x` branch
(jubishop/podhaven#1248). AppTelemetry's move to Sentry v10 happens in Project
Starter once a final 10.x release ships, and jubishop/podhaven#1249 then moves
PodHaven's own Sentry calls.

The app's `Package.resolved` and those of `PodHavenKit` and `PodHavenMacros`
pin those packages' dependencies separately. Xcode builds both from the app's
pins, while `bin/check-ios` tests each with `swift test` from its own. Before it
runs either, `bin/check-application` fails when a local package's pin differs
from or is missing in the app's file. After updating packages, copy the app's
new pins for those dependencies into each package's `Package.resolved`.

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

## The embedding model

A build phase runs `bin/fetch-embedding-model`, which puts BGE-small, its
vocabulary, and its MIT license in the app. It downloads them once per Mac
from a release of this repository, checks their pinned SHA-256, and keeps
them in `~/.cache/podhaven/embedding-model`, so only the first build needs the
network. The 67 MB model stays out of Git, whose history can never shrink,
while a release's file can be deleted.

To change the model, run `bin/convert-embedding-model`, which pins its sources,
publish the zip as a new prerelease, and update the URL and checksum in
`bin/fetch-embedding-model`. A conversion isn't reproducible byte for byte, so
never replace a published file. `bin/check-embedding-model`, which a full check
runs, compares the app's embeddings with the original model's on this Mac, since
the Simulator has no Core AI.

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

## Sentry triage commands

The bundle's [Sentry intake and triage](../.agents/scripts/sentry-cli/README.md)
files a tracking issue for each unresolved Sentry error and feedback item each
morning, `bin/snissue` and `bin/snfeedback` list them, and its skills triage
each. [Sentry triage](sentry-triage.md) holds what they need to know about
PodHaven, and [Sentry tooling](sentry-tooling.md) covers the log helpers, the
controlled probes and what a new one needs, and the intake's token.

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
| Pushing or merging functionally material changes | `bin/check --full` for the final clean revision, including integration with the latest `main` before a PR merge. |
| Releasing | Nothing more: each release command runs the [release gate](releases.md#release-commands), which also needs every UI test. |
| Focused checks leave material uncertainty | Full validation for the affected application or tooling. |
| A journey through the running app, such as a gesture, that unit and hosted tests can't reach | A [UI test](writing-tests.md#ui-tests), or `bin/simulator-check <driver.swift>` for a [one-off check](simulator-checks.md). |

When full validation is required, pending, skipped, or failed runs do not
satisfy the gate. GitHub does not run test CI. Follow the
[current-revision procedure](swift-validation.md#current-revision-swift-validation).

Batch related edits before checking. A conversational reply is not a release
gate. During development, reuse passing focused results while their relevant
inputs are unchanged. When required, the full gate needs evidence for the
final revision and integration base. Repeat a check when its inputs change or a failure
needs verification.

`bin/check --documents-only`, `bin/check`, and `bin/check --full` follow the
[shared check modes](foundation/engineering-policy.md#checks). Here,
`bin/check-application` lints what the foundation checks skip, then runs
every repository [tooling test](tooling-tests.md). ShellCheck lints every other shell script, such
as the Sentry log helpers under `.agents`, and follows the files they source;
actionlint lints the GitHub workflows; and fish checks its scripts' syntax. It
then runs each test file in `bin/tests` and under `.agents` in a process of its
own, [a few at a time](tooling-tests.md#suites-that-run-together). Next, it
fails on each Swift file that breaks the [line limit](#file-organization),
tracked or untracked but not ignored, naming it. Last, on a Mac, it runs the
[Swift checks](swift-validation.md#current-revision-swift-validation), which an earlier pass for
the same app files skips; documentation-only delivery needs none of this. It
runs every check and suite even after one fails.

`.project-starter.json` records the installed Project Starter release and the
hashes of its managed files. Update them with Project Starter's `bin/sync`.
PodHaven overrides no managed file: its Xcode preparation runs from the
project-owned `bin/setup-application`.

## Scheduled memory audit

Home's nightly audit engine, `~/docs/nightly-audit.md`, audits
PodHaven's [memory](../memory/README.md) notes against the code and GitHub
evidence when they come due, in place of Project Starter's weekly memory
audit, which 4.0.0 retired. That page covers when it runs, its model and
billing, how its changes land, and its failures.

It bills memory-note audits to `ANTHROPIC_MEMORY_AUDIT_API_KEY` in `~/.env`,
the key every adopter's memory-note audits share. The same line in the
primary checkout's `.env`, even with an empty value, would override the
shared key for PodHaven, so that file sets none. The
[model selection](../memory/memory-audit-model-selection.md) note records why.
