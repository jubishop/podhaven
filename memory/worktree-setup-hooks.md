---
name: worktree-setup-hooks
description: "Past worktree cache failures, stale SwiftPM artifact paths, and approaches that broke Xcode builds."
type: reference
---

# Worktree cache lessons

Use the [development workflow](../docs/development-workflow.md) for maintained setup instructions and [worktrees and Xcode caches](../docs/xcode-caches.md) for automatic cleanup. These historical failure reports explain the checks that preparation must preserve; re-verify tool-specific claims before relying on them.

## Stale SwiftPM artifact paths

The symptom is `error: There is no XCFramework found at '…/DerivedData/PodHaven-<hash>/SourcePackages/artifacts/…/Sentry.xcframework'`, though the artifacts still exist under the seed, `~/Library/Developer/SharedSourcePackages/PodHaven/artifacts/`: SwiftPM records absolute paths through whichever DerivedData resolved them, and they dangle once it is deleted. `xcodebuild -resolvePackageDependencies` does not fix it, since resolution succeeds without re-checking artifact paths.

Since jubishop/podhaven#1012, each checkout holds a private clone of the seed, and preparation moves the clone's recorded paths into it, including paths through a deleted custom DerivedData such as a repro's (jubishop/podhaven#1017). The failure now reaches only a checkout that still links the seed, such as one a branch from before jubishop/podhaven#1051 prepared, which keeps the link after it merges `main`, since the `post-merge` hook prepares nothing. `bin/prep-worktree` gives it a clone, as do the other commands the [Xcode caches page](../docs/xcode-caches.md#xcode-caches-and-automatic-cleanup) names; a raw `xcodebuild` or Xcode build before then can still fail (jubishop/podhaven#1077).

To prove a fix without repeating release side effects, use a warning-free
`xcodebuild build-for-testing` or archive-only run with
`-hideShellScriptEnvironment`, and confirm that Xcode copies and signs the
Sentry framework. Run a [release command](../docs/releases.md#release-commands)
only when the release path itself must be exercised, because it can create tag
and upload side effects.

Related symptom at the same time: "Provisioning profile … doesn't include signing certificate" — a stale iOS Team Provisioning Profile; one build with `xcodebuild -allowProvisioningUpdates` regenerates it.

## Failed Approaches

- **DerivedData symlink between hashes** — Xcode embeds absolute source paths; sharing DerivedData across paths causes full rebuilds
- **Stable symlink path** — Xcode resolves symlinks before computing DerivedData hash
- **SourcePackages symlink into main's DerivedData** — link target vanishes whenever main's DerivedData is cleaned, so worktrees silently fall back to fresh full copies; replaced by a shared clone path outside DerivedData
- **One SourcePackages folder linked into every checkout** — each checkout resolves its own `Package.resolved` there, so a checkout pinning other revisions switches the package checkouts under another's build, which fails or compiles the wrong revision (jubishop/podhaven#1012). SwiftPM also records absolute paths through the resolving checkout's link, in artifact paths and in each package checkout's Git alternates and origin, which dangle once that DerivedData is deleted. Replaced by a private APFS clone of the seed per checkout.
- **Background warm `xcodebuild` on worktree creation** — a second build on the same DerivedData hard-fails (`exit 65`, `build.db database is locked`), so if an agent builds within ~80s of creation its build dies, not the warm one. Couldn't be serialized without the build going through a wrapper the agent must opt into. Measured payoff was small anyway: fresh-worktree build ~73–84s, and the global content-addressed compilation cache only shaved ~11s across a new DerivedData path (absolute paths bust most cache keys). Dropped; the agent's first build is the warming pass.
- **Review-specific DerivedData under `/tmp` for runtime tests** — a confirmed
  PodHaven run compiled but XCTest bootstrap was blocked by
  AppleSystemPolicy/Gatekeeper. Keep runtime-test DerivedData out of `/tmp`
  (`bin/check-ios` keeps its own in the checkout's `.build/xcode/`), and
  inspect the result for bootstrap errors instead of treating compilation as
  proof that tests ran.
- **WorkspaceSettings in xcshareddata** — Xcode reverts shared DerivedData/caching settings; strictly per-user
- **`WorktreeCreate` hook** — Replaces default `git worktree` behavior (expects hook to create worktree and print path on stdout), not for running scripts alongside
- **`PostToolUse` with `EnterWorktree`** — Doesn't fire for `claude -w` (worktree created at startup before session)
- **Project-level `SessionStart` hook** — Worktrees get committed version, so changes require a commit first

## Key Technical Details

- **Xcode DerivedData hash**: MD5 of xcodeproj path → two uint64 (big-endian) → each as 14 base-26 lowercase letters = 28 char hash
- **Compilation cache**: `~/Library/Developer/Xcode/DerivedData/CompilationCache.noindex/` — shared across all projects, content-addressed
- **Historical `claude -w` file deletion report**: Worktrees via `claude -w` sometimes have hundreds of tracked files deleted. Manual `git worktree add` doesn't. Root cause unknown.
- **Stale worktrees cause hangs**: If a previous worktree at the same name wasn't cleaned up, `claude -w` hangs. Fix: `git worktree prune && git branch -d <branch>`
