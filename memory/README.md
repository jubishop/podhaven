# Memory

Long-lived repo notes for LLM agents: user guidance, incidents, gotchas, post-mortems, library quirks, debugging recipes, and external refs.

Not auto-loaded; discover pages with `git knowledge`. Before writing, run `git knowledge search` and update an existing related page when possible.

## Scope

- User preferences, feedback, corrections, validated approaches.
- Open incidents and active investigations.
- Gotchas, library quirks, workarounds, post-mortems.
- Pointers to external systems (dashboards, issue projects, email threads).

Do not use memory for:

- Code patterns, conventions, file paths: derivable from the code.
- Git history, recent changes: `git log` / `git blame` are authoritative.
- Intentional architecture / planning: use [`../docs/`](../docs/README.md).
- Tasks and progress: use GitHub issues.

## Format

Each page is one `.md` file with frontmatter:

```yaml
---
name: kebab-case-slug
description: one-line summary, used in search snippets
type: user | feedback | project | reference
status: active | resolved   # project notes only; omit on other types
---
```

The filename must match `name`: `kebab-case-slug.md`. Each page needs a top-level title. Use ordinary relative Markdown links, including `.md`. Quote descriptions that contain YAML punctuation.

This schema applies to memory **pages**. Tool-managed ledgers under `pr_reviews/` are exempt — they keep their owning skills' frontmatter; see [PR review ledgers](#pr-review-ledgers).

Types:

- `user`: user facts and preferences.
- `feedback`: user corrections and validated approaches.
- `project`: non-derivable ongoing context; convert relative dates to absolute.
- `reference`: library quirks, external refs, and other durable learnings.

`project` notes must include `status: active` while the incident or investigation is live. Set `status: resolved` and move to `memory/archive/` when verified done.

For `feedback` and `project`, lead with the rule/fact, then:

```
**Why:** <reason: past incident, constraint, strong preference>

**How to apply:** <when/where this kicks in>
```

Use `[Page title](page-name.md)` to cross-link pages.

## Page organization

Keep each page focused on one topic. Review a long page before adding more;
split independent topics into linked pages when that improves reading and
maintenance. Preserve the rule, reason, and evidence together. Follow the
[Markdown guidance](../docs/foundation/engineering-policy.md#markdown-pages).

## Archive

When a note is no longer relevant for day-to-day lookup — resolved incidents, superseded guidance, outdated context — move it to `memory/archive/`. Set `status: resolved` only on project notes; omit status on other types. Archived notes stay in git for history but are excluded from `qmd` indexing — the `memory` collection ignores `archive/**` — so stale pages do not compete with live notes in search.

## PR review ledgers

`memory/pr_reviews/<pr-number>.md` files are tool-managed review ledgers written by the `/review`, `/prfix`, and `/team-review` skills. They use those skills' own frontmatter (`pr`, `title`, `branch`, `base`, `repo`) rather than the page schema above, and are excluded from `qmd` indexing — the `memory` collection ignores `pr_reviews/**` alongside `archive/**`. `/team-review` only appends `pending` findings for a later `/review` pass; don't reformat ledgers to the page schema or hand-edit them; the skills own their lifecycle.

## Sentry history

Sentry history lives in GitHub issues, not in memory. Issues labeled
[`sentry-feedback`](https://github.com/jubishop/podhaven/issues?q=label%3Asentry-feedback)
track one feedback report each; the `analyze-sentry-feedback` skill creates
and updates them. Issues #760–#770 hold the triage logs that earlier versions
kept in `memory/sentry_feedback/`. Issues labeled
[`sentry-issue`](https://github.com/jubishop/podhaven/issues?q=label%3Asentry-issue)
track work from Sentry error issues; the `analyze-sentry-issue` skill creates
and updates them. Each issue keeps a sanitized Sentry record that outlives
Sentry's retention. Memory keeps only lessons that span issues, such as an
error accepted as noise.

## Active notes

Link every active note from the list below, one list item per note. When the
[memory audit](../docs/development-workflow.md#scheduled-memory-audit)
archives a note, it removes that note's entry.

- [Build variants: Development / Debug / Release](build-variants-dev-debug-release.md): PodHaven's three app build variants — Development (.dev), Debug (.debug), Release (production) — their bundle IDs, isolated on-disk data directories, which scheme action builds each, and how runtime environment (separate axis) drives logging.
- [CarPlay artwork test observability](carplay-artwork-test-observability.md): CPListItem.image returns CarPlay's downscaled copy, and Nuke memory-cache hits did not reach the pipeline delegate; observe row artwork size through a recording ImagePipeline delegate on a cache miss
- [Concurrent My Mac test runs](concurrent-my-mac-test-runs.md): Only one My Mac test run can use the PodHaven test host at a time; a machine-wide lock taken by bin/test-all and bin/with-my-mac-lock makes runs wait. An unlocked run kills the other's host, whose tests report "Test crashed with signal kill" at 0.000s.
- [CoreMedia MediaCache bound](coremedia-mediacache-bound.md): CoreMedia keeps AVFoundation's streaming cache in an app's tmp/MediaCache and trims it to its own size limit, so neither PodHaven nor its tooling prunes the debug container's MediaCache.
- [Device debug builds break background scheduling](device-debug-builds-break-background-scheduling.md): Installing a debug build on @jubishop's iPhone kills iOS background scheduling for every build on that device; the Simulator and TestFlight are the only run targets, and the physical device has no debugger.
- [Factory v3 migration](factory-v3-migration.md): How to define and migrate Factory closures for @MainActor / global-actor types after Factory v3.0
- [Finding what holds a leaked test container](leaked-test-container-diagnosis.md): How to find what keeps a finished test's container alive when the .container trait reports that it outlived its test, with the holders found so far.
- [FTS5 sync triggers don't survive a source-table rebuild](fts5-sync-triggers-and-table-rebuilds.md): Rebuilding the episode/podcast tables silently breaks the FTS5 search index; the rebuild must recreate the \*_fts virtual tables.
- [Legacy migrations touch real defaults](legacy-migrations-touch-real-defaults.md): Shipped migrations v26, v29, and v30 use the real UserDefaults.standard and app-group container, even in tests; an accepted exception, so v26 and v29 get no tests and v30 is tested through its file helper.
- [Listable projection purity](listable-projection-purity.md): Keep ListableEpisode/ListablePodcastEpisode as rendering-only projections; don't add columns just to make an unrelated caller simpler
- [Lucide icon asset resync](lucide-icon-asset-resync.md): Re-syncing vendored Lucide icons must preserve filter/fingerprint/waves rawValues, which are persisted in tag.icon and smartList.icon
- [Memory-audit model selection](memory-audit-model-selection.md): Run memory audits locally with Claude Code and Sonnet, billed to the Anthropic API key all memory audits share, with automatic fallback to the Claude subscription.
- [Metrickit disk write diagnostics](metrickit-disk-write-diagnostics.md): Why we drop MXDiskWriteException MetricKit diagnostics in Sentry, and why PODHAVEN-3W recurrences are not a PR #355 regression
- [Observation broadcast viewmodel](observation-broadcast-viewmodel.md): Broadcast notifies SwiftUI synchronously for main-actor writes (#399) and one main-turn late for off-main writes; that timing decides whether a @Broadcasted value can be read through an @Observable viewModel computed property
- [\`OPMLViewModel\` must be a \`.cached\` Container factory](opml-viewmodel-cached-factory.md): OPMLViewModel must be a .cached Container factory so ShareService and OPMLView share one instance, or the OPML import-progress sheet never appears.
- [Revoked credentials in Git history](revoked-credentials-in-git-history.md): A revoked Sentry organization token remains in PodHaven's public Git history (4cba91fc through 4a61939f); it is dead, history is deliberately not rewritten, and reviews should not report it again.
- [Search recommendation "top picks" latency](search-recommendation-embedding-perf.md): Search "top picks" latency is bound by the serialized embedding actor, not RSS fan-out; the podcast-context vector is computed once per feed.
- [Second Mac run timeline](second-mac-run-timeline.md): When a bin/test-all run on the second Mac, real or a tooling test's fake lane, leaves no evidence, the host's unified log still dates when each lane run started and ended and whether it reached its end checks.
- [Sentry CLI response cache](sentry-cli-response-cache.md): The sentry CLI caches GET responses on this machine for up to five minutes, so tooling that reads Sentry state after writing it must bypass the cache with --fresh or SENTRY_NO_CACHE=1.
- [Sentry explore log rows](sentry-explore-log-rows.md): sentry explore ignores --sort on the logs dataset, so raw log rows repeat and drop across its pages; fetch row-level log attributes from the events API with an explicit sort instead.
- [Stalled playback load](stalled-playback-load.md): Investigation notes for feedback podhaven:7514288031, where playback stayed in loading after selecting an episode. Use when a future report says an episode load sat on the loading indicator, especially around PlayManager.performLoad, Queue.unshift, or DB writer access.
- [\`Task.detached\` migration pattern](task-detached-migration.md): Why \`Task.detached\` is banned and how to hop off \`@MainActor\` for CPU work without it.
- [Worktree cache lessons](worktree-setup-hooks.md): Past worktree cache failures, stale SwiftPM artifact paths, and approaches that broke Xcode builds.
