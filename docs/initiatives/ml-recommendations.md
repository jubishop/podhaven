---
status: current
---

# ML Recommendations

On-device ML recommendation engine for podcast episodes — infrastructure in PR #117, engine + UI on `worktree-appleMLRecommendations-UI`.

## Status

Split across two branches as of 2026-04-21:

- **PR #117 / `worktree-appleMLRecommendations`** — ratings schema + embedding pipeline + repo queries (no engine, no UI).
- **`worktree-appleMLRecommendations-UI`** — `RecommendationEngine.swift`, rating UI (PlayBarSheet, EpisodeDetailView, context menu), command-center handlers, `RecommendationEngineTests`. Depends on #117.

Plan at `.claude/plans/cozy-bouncing-shore.md`.

## Why

Users have no intelligent help choosing which episode to listen to next from their library.

## What was built (v1)

- Three-tier rating system (love/like/dislike) with `EpisodeRating` enum, CHECK constraint, rating propagated through `EpisodeFoundational` → `OnDeck` → all episode types.
- `EmbeddingService` using `NLContextualEmbedding` only (no sentence embedding fallback — waits for contextual assets to download). Text cleaning (incl. manual HTML-entity decode — `NSAttributedString` HTML import requires main thread and can't run in BG), separate title/description embedding (0.6/0.4; an episode whose cleaned title or description is empty embeds from the other alone and fails only when both are empty), podcast vector itself blended as title/description 0.6/0.4 (recipe v2, PR #144 — empty descriptions now produce title-only podcast vectors instead of nil), then episode/podcast blend 0.75/0.25, unit normalization. Recipe versioned via `EmbeddingService.recipeVersion` constant folded into source hashes so tuning knobs invalidate cache.
- `RecommendationEngine` with dual positive/negative centroids, scoring blend (similarity 0.80, podcast affinity 0.20) plus a multiplicative freshness gate, Bayesian smoothing, temporal decay, missing-feature renormalization, confidence floor.
- Signals split across two parallel lists in `ScoringContextInputs`: `ratedSignals: [SignalEpisode]` (rating + ratingDate) and `partialSignals: [PartialSignal]` (coverageRatio + lastPlayedDate). Engine processes them in two loops with separate weights — the DB layer hands them over already split. (The original v1 used a single `allSignalEpisodes()` query returning a `SignalKind`-tagged list including `.finished`; superseded by the listened-coverage signal — see "In progress" below.)
- Rating UI in PlayBarSheet (own row), EpisodeDetailView, and episode context menus (library episodes only).
- `EmbeddingTask` background processing using existing `BackgroundTaskScheduler`, serial computation, prioritized ordering. `Task.checkCancellation()` per episode means BG expiry preserves partial progress; next run resumes via `episodesNeedingEmbeddings`.
- `VectorStorable` protocol for DRY vector serialization across `EpisodeEmbedding` and `PodcastEmbedding`. Protocol requires `dimension` and asserts `dimension * 4 == vector.count` on read.
- `VectorMath` uses Accelerate `vDSP` (dot, multiply, add, sumOfSquares, divide) — cheap win since it's called per-candidate in the ranker.
- `Episode.hasSignal` and `Episode.candidate` SQL expressions defined once on `Episode` and reused across the signal/candidate fetches and `episodesNeedingEmbeddings`. (`Episode.hasSignal` is now `rated || (playbackCoverage IS NOT NULL)` — see "In progress." `episodesNeedingEmbeddings` no longer applies the `hasSignal || candidate` filter and embeds every episode ordered by `pubDate.desc` — see "Embed every episode".)
- Repo naming follows project conventions: `podcast(_)`, `embedding(for:)`, `embeddings(for:)`, `insertEmbedding`, `allCandidateEpisodes`. (Originally also `allSignalEpisodes` and `allPodcastTags` — both removed; see "In progress" and the deferred / dropped items list. `allRatedEpisodes` and `allUnratedListenedEpisodes` were removed too; `allScoringContextInputs` reads both kinds of signal.)

## Key architectural decisions

Reviewed via 3 rounds of Codex.

- Explicit ratings override implicit signals for the same episode.
- Disliked episodes excluded from positive centroid. They affect scoring three ways: (1) added to the negative centroid (subtracted from similarity in `scoreCandidate`), (2) podcast affinity via asymmetric 0.5 weight, (3) candidate filter excludes them from the candidate pool entirely.
- Candidate filter excludes on-deck, queued, finished, and explicitly rated episodes.
- `ratingDate` set to now on any change, nil on un-rate.
- `lastPlayedDate`/`playbackCoverage` NOT part of OnDeck decoding (avoids observation churn).
- `rating` IS part of OnDeck decoding (needed for cross-surface sync).
- Embedding cache serializes `[Float]` as raw bytes via `VectorStorable` + `unsafe withUnsafeBytes` (not JSON).
- **Deterministic ordering, no exploration jitter (decided 2026-04-23).** Rankings are fully deterministic by (score, pubDate, id). Considered adding daily-seeded ±0.02 score jitter to shuffle near-ties across days; rejected. Real movement already comes from: users finishing episodes (new positive signals update centroids), new episodes arriving from subscribed shows (candidate pool turnover), and the listened-coverage signal. Jitter is a solution looking for a problem — revisit only if users actually report recs feel stale.
- **Reasons threshold is `value > 0.5`, not `contribution > 0.05` (decided 2026-04-23).** Each feature's value is normalized to [0, 1] with 0.5 = neutral, so a reason fires only when the feature is actively positive for this episode. The old `(weight/totalWeight) * value > 0.05` rule caught almost everything (similarity and podcast affinity always cleared it) and turned the reasons list into a set of non-differentiators. Under the new rule, `.similarToLiked` means "genuinely similar," `.podcastAffinity` means "positive history with this show," `.recentlyPublished` means "fresher than the half-life threshold." Reasons may be empty if no feature clears neutral — that's intentional; no fallback.
- **Scoring weights (as of 2026-04-27):** similarity 0.80, podcast affinity 0.20. Freshness is no longer a summand; it is a cadence-derived multiplicative gate. Tag affinity and duration fit were removed (see deferred section).

## Rating-UI callsite contract (UI-branch work)

After `repo.updateRating(episodeID, rating:)`, the UI callsite must kick off a non-blocking `Task` that calls `EmbeddingService.upsertEpisodeEmbeddings(for: [episode], embedding: Container.shared.contextualEmbedding())` for the just-rated episode. This ensures the next recommendation generation has the rated episode's vector ready without waiting for the general embedding drain. `Repo` stays pure — embedding is NOT called inside `updateRating` itself.

**Why:** `BGProcessingTask` runs when iOS decides, which can be hours or days. "Rate an episode → recs reflect it soon" requires an on-demand embed pass at the callsite. Keeping it outside `Repo` preserves the Repo's single responsibility (DB access).

**How to apply:** When implementing rating UI actions on `worktree-appleMLRecommendations-UI`, after every `repo.updateRating` call, also spawn the single-episode embed task. Cheap (one episode = two inferences), no user-visible latency.

## In progress

### Listened-coverage signal (built 2026-04-27)

Replaces the simple `finished` heuristic with a bitmap-based partial-listen signal. Code landed in this branch; pending integration testing on device before being moved to "Shipped follow-ups."

**Schema (migration v41).** Two new columns on `episode`:
- `playbackCoverage` BLOB nullable — packed 1-bit-per-3-seconds bitmap of chunks actually heard.
- `lastPlayedDate` DATETIME nullable — timestamp of the last playback checkpoint.

No `listenedDuration` column. Coverage ratio is computed in Swift from the BLOB on engine rebuild — single source of truth, no integer-vs-bitmap consistency burden.

**`PlaybackCoverage` value type** (`PodHavenKit/Sources/PodHavenData/Recommendations/Models/PlaybackCoverage.swift`). Wraps the BLOB: `mark(startSeconds:endSeconds:)` OR-sets bits, `popcount × 3 / duration` gives the coverage ratio. ~150 bytes per hour-long episode at 3-second resolution. The 3s width aligns with the existing 3s playback checkpoint cadence so each checkpoint marks roughly one bit.

**Playback write path** (`Repo.updatePlayback` + `PodAVPlayer.savePlaybackTick`). The 3s checkpoint extends to read-modify-write the BLOB and stamp `lastPlayedDate`. Caller passes `playedFrom` (the previous-checkpoint position) so the OR-mark covers exactly the seconds elapsed since last save. Backward jumps (post-seek) leave the bitmap untouched but still bump currentTime. Pause and seek paths stay on the existing `updateCurrentTime` (no bitmap, no lastPlayedDate stamp) so they don't claim listening time the user didn't actually accrue.

**`Episode.hasSignal` SQL:** `rated || (playbackCoverage IS NOT NULL)`. A bitmap exists only after a real playback checkpoint, so next-button finishes (no checkpoint, no bitmap) never enter the signal pool. Whether the episode is currently in progress, abandoned, or even finished is irrelevant — what matters is that real listening occurred.

**`Episode.candidate` SQL:** unchanged — `unstarted && unfinished && !rated && unqueued`. Once `currentTime > 0`, the episode is permanently out of the candidate pool. No "re-admit long-abandoned episodes" clause — decided 2026-04-27 that if a user started something they saw it, regardless of how long ago.

**Two-list signal model.** `SignalKind` was removed. Instead, `ScoringContextInputs` carries two parallel lists:

```swift
struct ScoringContextInputs {
  let ratedSignals: [SignalEpisode]   // rated only — rating + ratingDate
  let partialSignals: [PartialSignal] // bitmap-derived — coverageRatio + lastPlayedDate
  // ...
}
```

The engine processes them in two separate loops. `.finished`-as-signal was bad data (next-button polluted the positive centroid); the bitmap-derived partial is immune both to next-button (no checkpoint → no bitmap) and scrub-to-end (jumping ahead doesn't fill bits). Partial signals are positive-only; only explicit `.rating(.disliked)` contributes to the negative centroid. Listening to a little is weak interest, never aversion.

**`finishDate` column kept.** Still drives queue/UI behavior, still excludes from `Episode.candidate` (so we don't re-recommend something the user dismissed via next-button), no longer feeds the centroid on its own.

**Engine weights:**
- `lovedWeight = 1.0`
- `likedWeight = 0.6` (up from 0.5 — wider gap to `partialWeight` reinforces explicit > implicit)
- `partialWeight = 0.4` (applied as `partialWeight × coverageRatio × decay`; fully covered ≈ 0.4, half covered ≈ 0.2, 10% covered ≈ 0.04 ≈ noise)
- `finishedWeight` removed

Temporal decay (existing 180-day half-life) applies to partials via `lastPlayedDate`, same role `ratingDate` plays for ratings.

**Observation strategy.** With hundreds of signal episodes per user, per-checkpoint observation re-fetches would steal cycles even at `.utility`. So we exclude playback-path columns from the observed region and refresh on explicit triggers:

- `SignalEpisode.databaseSelection` is `id, podcastId, rating, ratingDate`. The narrow GRDB observation only fires when rating columns change.
- Both call sites — the observation in `Observatory.scoringContextInputsWithoutPartialSignals()` and the engine's debounced rebuild in `Repo.allScoringContextInputs()` — share a single static builder, `Repo.scoringContextInputs(_:partialSignals:)`. The observation passes the default empty closure, so `partialSignals` is always `[]` and `playbackCoverage` / `lastPlayedDate` stay out of GRDB's tracked region; per-tick `updatePlayback` writes therefore do not wake the observation. The rebuild path passes a real `PartialSignal` fetcher.
- `RecommendationEngine` subscribes to `SharedState.$currentEpisodeID` and treats every transition (including nil → new) as a session boundary — that's the trigger that catches partial-signal staleness within a playback session. Both triggers (GRDB observation and current-episode transition) feed a single debounced rebuild that always re-reads `Repo.allScoringContextInputs()`, so whichever wins the debounce sees fresh DB state at fire time. A trigger that lands while that rebuild runs lets it finish and then reruns it once, so a steady stream of triggers, such as an embedding backfill's, can't keep cancelling it before it publishes; the Up Next pool rebuild debounces the same way.
- `prepareForForeground` already calls `engine.start()` — catches anything missed across launches.
- Pause does *not* trigger refresh — pauses-and-resumes for phone calls are routine; a pause-debounce would either flap or add staleness.

Accepted tradeoff: in a single playback session, the engine cache reflects coverage as of session start. A user who listens for an hour without finishing, changing episodes, or backgrounding sees slightly stale recs until next session boundary. Niche; revisit if reported.

**Files touched:**
- New: `PodHavenKit/Sources/PodHavenData/Recommendations/Models/PlaybackCoverage.swift`, `PodHavenKit/Sources/PodHavenData/Recommendations/Models/PartialSignal.swift`, migration `v41`, tests `PlaybackCoverageTests`, `PlaybackCoverageRepoTests`, `V41MigrationTests`.
- Modified: `PodHavenKit/Sources/PodHavenData/Recommendations/Models/SignalEpisode.swift` (rated-only), `PodHavenKit/Sources/PodHavenData/Recommendations/Models/ScoringContextInputs.swift` (two lists), `Recommendations/RecommendationEngine.swift` (weights + two-loop centroid), `PodHavenKit/Sources/PodHavenData/Database/Models/Episode.swift` (`hasSignal` SQL + `hasCoverage` + new column refs), `Database/Observatory.swift` (`scoringContextInputsWithoutPartialSignals()`), `Database/Repo.swift` (`updatePlayback`, `allUnratedListenedEpisodes`, `allScoringContextInputs()`), `Play/Utility/PodAVPlayer.swift` (`savePlaybackTick`).

## Deferred to v2

### Additional freshness tuning

Per-podcast freshness is now modeled as `FreshnessCadence`: `nil` means auto-infer from recent pubDates, and manual choices are hourly, twiceDaily, daily, twiceWeekly, weekly, monthly, and evergreen. Inference thresholds (`MaxMedianHours`) and the decay half-life (`halfLifeHours`) are expressed in hours so the sub-daily cadences resolve and decay on their own timescale. Each cadence's inference ceiling is ~1.5× its natural publish period (the same values as `halfLifeHours`), so a show at its nominal cadence (24h daily, 7d weekly) lands squarely in its own band. Do not resurrect the removed `freshnessHalfLifeDays` column.

### Per-podcast diversity / same-show cap

The engine sorts by score and returns `limit` results with no constraint on podcast repetition — top-N could all be from one show. Deferred 2026-04-23 after reviewing two options:

1. **Scaled hard cap** — `maxPerPodcast = ceil(limit / minDistinctPodcasts)` applied after sort, before confidence floor. Simple, predictable, fits the current sort → filter → prefix pipeline. Downside: can surprise users ("why did my 4.0 get dropped for a 3.2?").
2. **Soft demotion / greedy MMR** — multiply effective score by `repeatPodcastDemotion ^ prior_count` when selecting next pick. Scales naturally for any `limit`, more elegant, but requires a greedy re-selection loop that replaces the straight sort. A close-to-best candidate from a new show beats a just-slightly-better one from an already-picked show.

Revisit when there's an actual suggestions UI consuming this — design choice will feel different once it's visible. Start with option 1 for simplicity; fall back to option 2 only if score-drop surprise becomes a real complaint.

### Other deferred / dropped items

- Command Center like/dislike integration (dropped — low value).
- Suggestions UI (no consumer of recommendations yet).
- `NLEmbedding.sentenceEmbedding` fallback (removed — just wait for contextual assets).
- **Duration-fit feature.** Removed 2026-04-23. Reason: weak predictor (humans' preferred episode length varies by listening context — commute vs workout vs wind-down — so a single median-of-positives isn't meaningfully "fit"); the `min/max` symmetric ratio formula is decent but the signal itself doesn't justify the complexity. Redistributed the freed 10% to similarity (+5) and freshness (+5). If we ever want duration filtering, make it a hard filter ("hide episodes longer than X min") user-controlled, not a scoring feature.
- **Tag affinity feature.** Removed 2026-04-23 and its 15% weight folded into `similarityWeight` (0.40 → 0.55). Reasons: (a) user-applied tags are a derivative of podcast affinity (tags live at the podcast level, so episodes of already-liked-tagged shows double-counted at 20% + 15% = 35% for "you already like this show"); (b) the formula `overlap / likedTags.count` didn't penalize over-tagged podcasts (no Jaccard normalization); (c) semantic similarity at 40%+ already captures topical overlap between shows organically — e.g. another history podcast's embedding is already close to a loved history podcast's embedding. If we revisit, the better shape is Jaccard (`overlap / union`) and a much smaller weight (~5%), gated on the user having tagged ≥N podcasts so non-taggers don't pay for a silent-zero feature. Repo APIs removed with the feature: `allPodcastTags()` on `Databasing` / `Repo` / `FakeRepo`. `PodcastTag` model retained (used by tagging UI).

## Shipped follow-ups (post-v1)

### `ScoringContext` caching via `Observatory` — shipped 2026-04-24

`RecommendationEngine` caches the centroid+affinity result in `ThreadSafe<ScoringContext?>(nil)`. `Observatory.scoringContextInputsWithoutPartialSignals()` emits a `ScoringContextInputs` snapshot — small Sendable+Equatable struct (`ratedSignals`, `signalEmbeddings`, `hasAnyEmbeddings`, `currentRecipeEmbeddingCount`) so `removeDuplicates()` works without forcing Equatable on `Episode`/`UnsavedEpisode`, while deliberately excluding playback-path partial signals from the tracked region. Engine exposes a sync `func start()` matching the codebase convention (`startOnce.run { startObservingScoringContext() }`, mirroring `StateManager`/`CacheManager`/`WidgetSnapshotWriter`). The observation Task runs at `.utility` via `Container.shared.taskPriority()` so tests don't get starved by priority inheritance. **Public scoring methods don't await `start()`** — `recommendations(for:)` / `topRecommendations()` just read whatever the cache currently holds and return empty when it's nil. Lifecycle owners are responsible for hydration: AppLauncher calls `recommendationEngine.start()` during `prepareForForeground` so the cache is hot by the time any UI surface asks; tests call `engine.start()` after seeding their fixture and (when expecting non-empty results) poll `engine.topRecommendations()` via `Wait.forValue` until the cache lands. As of the listened-coverage work, rebuilds are debounced and re-read `Repo.allScoringContextInputs()` so GRDB observation emissions and current-episode session-boundary triggers collapse into one fresh snapshot.

Files: `PodHavenKit/Sources/PodHavenData/Recommendations/Models/ScoringContextInputs.swift`, `Observatory.scoringContextInputsWithoutPartialSignals()`, `RecommendationEngine.start()`. Tests: `ObservatoryScoringContextInputsTests` (initial empty, projection, embedding count semantics, re-emit on rating, re-emit on embedding, ignores irrelevant column changes) — engine end-to-end behavior covered by the existing `RecommendationEngineTests` with two helpers (`startAndWaitForRecs`, `startAndWaitForScores`) that capture engine into a local before the polling closure to dodge the test class's non-Sendable `self`.

Rejected alternatives: TTL cache, waiter-dict pattern (cache state ballooned to context+initialized+waiters), AsyncOnce-gated `start() async` (let public methods stay non-blocking instead), denormalized score column, bundling scores into Repo queries.

**Decision — 2026-11-24 (jubishop/podhaven#979):** scoring uses only embeddings of the current `NLContextualEmbedding` revision. The scoring inputs take that revision, so signal embeddings and `embeddingCount` cover only its rows; `scoreEpisodes` skips candidates embedded under another revision; and the whitening transform scans only its rows, with its cache keyed on that count, so it's recomputed as re-embedding after an OS update grows the new revision's corpus. Until an episode is re-embedded it gets no score, and re-embedding runs newest first, so recent episodes regain scores first. Keeping old-revision vectors with unwhitened or per-revision scoring was rejected: vectors from two models live in different spaces even when their dimensions match.

**Decision — 2026-11-26 (jubishop/podhaven#1094):** each `episodeEmbedding` row records the `EmbeddingService.recipeVersion` it was embedded under; migration v91 labels existing rows 2, the recipe then current. A recipe bump re-embeds every row in place, keeping its revision and the row count, so the scoring inputs replace `embeddingCount` with `currentRecipeEmbeddingCount`, which counts only current-revision rows of the current recipe, and the whitening cache keys on it: the observation re-emits and the growth bound recomputes the transform as re-embedding grows that count within the same process. `hasAnyEmbeddings` still covers every current-revision row, and the transform's scan, signal centroids, and candidate scores keep older-recipe rows, since their vectors come from the same model and share its space; restricting them to current-recipe rows was rejected because every score after a recipe bump would drop out, or rest on the few rows re-embedded first, until re-embedding finished. v91 also replaces v53's embedding-needs covering index with one that appends `recipeVersion`, so the observation counts current-recipe rows from the index instead of scanning vector rows.

### On-demand embedding processing — updated 2026-07-21

`EmbeddingProcessor` drains continuously while the app is active and keeps a `BGProcessingTask` pending while backgrounded only when embedding work may exist. The foreground observer still debounces content-change emissions before querying `episodesNeedingEmbeddings`; periodic one-hour submissions are gone. Background requests use the scheduler's on-demand mode with a one-minute earliest begin date, and draining an empty backlog cancels any successor request.

Demand is a persisted generation plus the last completed model/recipe version. Feed refreshes mark it after their database update commits and before the refresh task completes, then schedule the foreground drain or background request for the current lifecycle mode. Registration reconciles persisted demand with the database, and a model or recipe change forces one full verification pass so source hashes can be refreshed even when timestamps are current. The forced refresh also persists a pipeline-specific start time; each completed chunk advances its rows' verification dates beyond that boundary, so a task expiration or process restart resumes with the unfinished rows instead of restarting the library.

Clearing is race-safe: after processing, the processor re-queries the database and clears only if the backlog is empty and the persisted generation has not changed. A producer arriving during the final query therefore leaves demand pending. Cancellation, expiration, asset unavailability, query failure, and retryable embedding failure also preserve demand for the next background grant or foreground activation. No periodic timer or polling loop drives background scheduling.

Per-episode embedding failures persist in `episodeEmbeddingFailure`, keyed by the episode and podcast content timestamps plus model revision and recipe version. Matching failures remain eligible for three attempts; the third quarantines that exact input so it no longer sustains global demand or a successor background request. A successful compute or hash-stable verification clears prior failure state, while any content, model, or recipe change makes a quarantined episode eligible again. Migration v90 deletes every recorded failure once, so episodes quarantined before an empty cleaned title could embed from its description get fresh attempts. A forced pipeline refresh is marked complete after every row predating its start boundary has been verified, across as many background grants as needed, and any failed rows continue through the incremental query without restarting the library.

Asset readiness is now an `AsyncLatch<Void>` (`ContextualEmbedding.assetsLoaded`) instead of a plain `Bool` — the foreground task can `await embedding.assetsLoaded.wait()` cleanly without polling. The latch is a new general-purpose primitive in `PodHavenKit/Sources/PodHavenData/Utility/AsyncLatch.swift`: monotonic one-shot signal carrying a `Value: Sendable` payload, cancellation-safe waits. `DownloadTask` was migrated at the same time (`beganLatch` and `finishedLatch` replacing two `[CheckedContinuation]` arrays plus `begun: Bool` / `result: DownloadResult?` state), which also fixed a latent leak where a cancelled `downloadBegan()` caller would never have its continuation resumed.

Files: `PodHavenKit/Sources/PodHavenData/Utility/AsyncLatch.swift`, `PodHavenKit/Sources/PodHavenData/Recommendations/Embeddings/EmbeddingProcessor.swift`, `PodHavenKit/Sources/PodHavenData/Recommendations/Embeddings/EmbeddingWorkDemand.swift`, `PodHavenKit/Sources/PodHavenData/Recommendations/Embeddings/ContextualEmbedding.swift`, `PodHavenKit/Sources/PodHavenData/Feed/RefreshManager.swift`, `PodHavenKit/Sources/PodHavenData/Database/Observatory.swift`, `PodHavenKit/Sources/PodHavenData/Database/RecommendationRepo.swift`, `PodHavenKit/Sources/PodHavenData/Database/Models/EpisodeEmbeddingFailure.swift`, `PodHavenKit/Sources/PodHavenData/Database/Migrations/Migration_v69.swift`, `PodHavenKit/Sources/PodHavenData/Utility/DownloadManager.swift`. Tests: `AsyncLatchTests`, `EmbeddingProcessorTests` (demand persistence, on-demand scheduling, lifecycle handoff, draining, bounded per-input retries, and cancellation), `EmbeddingProcessorObservationTests` (idempotence and observation retry), `EmbeddingRepoTests` (failure eligibility and quarantine), `V69MigrationTests`, `RefreshManagerTests` (changed versus unchanged feeds), and the `assetsLoaded` waiter in `ContextualEmbeddingTests`.

### Contextual model preparation and recovery

Asset presence, Apple's asset-request result, and successful model loading are separate states. `Embeddable` preserves `NLContextualEmbedding.AssetsResult`; only `.available` permits a post-request load. A successful load opens the readiness latch. A failed load can trigger one asset re-request and one load retry in the current foreground activation. This is an experimental recovery strategy; Apple does not document it as a repair for compilation failures.

After exhaustion, another attempt needs a later foreground activation and at least 60 seconds since the previous sequence's most recent asset request. The check uses the monotonic clock. An activation inside the cooldown consumes that activation's opportunity without scheduling a timer. Scoring calls, background grants, repeated active notifications, and thermal recovery cannot restart an exhausted attempt. A cold background grant can still attempt an initial on-disk load, without downloading.

The processor's foreground activation starts when it enters `.active` after launch or `.background`; passing through `.inactive` alone does not start another activation. Thermal suspension retains the activation. One request remains in flight across lifecycle transitions. Apple's API has no request cancellation handle, so its completion records the outcome, but further loading or recovery waits until foreground and thermal eligibility allow it. An unfinished sequence resumes without another initial request. Duplicate completion callbacks are ignored. Callbacks weakly capture their originating actor instead of resolving another instance from Factory.

Episode-work observation continues while a request is pending. Demand remains persisted, and readiness releases waiting processing and refreshes non-cacheable unsaved scores. Model preparation does not change the per-episode failure quarantine, stored vectors, or background scheduling cadence.

Load errors remain errors. Only the observed `NLNaturalLanguageErrorDomain` code 7 asset-download timeout text is classified as a warning at the request boundary. Other code 7 failures remain errors; localized or changed timeout text therefore falls back to error severity. Request diagnostics include the result's raw value, revision, asset presence, prior/current model preparation state, operation, attempt counts, and duration. `modelSession` is a random identifier for that model instance, not a device identifier.

A previously failed model emits one warning-level `event=contextualEmbeddingRecovered` record when it becomes usable. This reaches the existing Sentry structured-log threshold; ordinary successful loads stay at info. Correlate the recovery with failures using `modelSession`, then existing environment/release attributes. Each model instance can emit only one recovery record; failed sequences are bounded by activation and cooldown. The identifier does not span process restarts. Routine loads and installs are not all visible in Sentry, so absent recovery logs do not establish uninterrupted failure or prove a distribution-channel transition.

The September 11 investigation found 66 logs across four affected installations with no observed channel switch. The switching hypothesis remains inconclusive. A Mac probe loaded successfully and did not reproduce the failure. Physical-device compilation recovery and TestFlight/App Store switching remain unverified; evaluate actual recovery outcomes after deployment before claiming the asset re-request repairs the Apple-side defect. See [issue #659](https://github.com/jubishop/podhaven/issues/659) for evidence and acceptance details.

### Embed every episode — shipped 2026-05-17

`episodesNeedingEmbeddings` previously gated on `Episode.hasSignal || Episode.candidate`, so queued, started-without-coverage, `notInterested`-rated, and finished-without-coverage rows never got embeddings. That surfaced as a "no embedding" indicator on every queued episode in `EpisodeListView`, and meant that any state transition flipping a row into `candidate` (unqueue, clear rating) waited for the next BG run to embed. Filter dropped; ordering switched from `hasSignal.desc` to `pubDate.desc` so freshest episodes get embeddings first when BG time is scarce. `Episode.hasSignal` itself removed (last caller gone). Downstream consumers (`allCandidateEpisodes`, `Observatory.recommendableListedEpisodes`, signal-embedding lookups) all still gate on `Episode.candidate && Episode.hasEmbedding` or on signal IDs, so the extra embeddings don't pollute recs. The whitening transform now scans a slightly larger corpus (includes queued / `notInterested`); growth-ratio guard at `RecommendationEngine.currentWhiteningTransform` absorbs the one-time count jump.

### Dislike bleed mitigation — addressed 2026-04-23

Chose mitigation option 2 (asymmetric weights): dislikes contribute at `dislikedAffinityWeight = 0.5` while positives stay at 1.0. Option 1 (drop negatives entirely) was considered cleaner but loses real show-level preference signal; asymmetric keeps the signal at half strength so repeated dislikes still register as show aversion without one bad episode tanking an otherwise-loved show.

## Known v1 design limitations (reviewed 2026-04-22, not blocking)

- **English-only embeddings.** `NLContextualEmbedding(language: .english)` is pinned at construction. Non-English podcast titles/descriptions get vectors from an English-tuned model — noisy but not meaningless. Revisit if a user reports poor recs on non-English content; fix would be per-text or per-podcast language detection via `NLLanguageRecognizer`, carrying the cost of multiple model loads.
