---
status: current
---

# Embedding Model Alternatives

Which on-device model should make the recommendation engine's episode vectors
in place of `NLContextualEmbedding`. Surveyed 2026-05-11 and tested on a real
library 2026-12-29.

## Status

**Decision, 2026-12-29
([#1345](https://github.com/jubishop/podhaven/issues/1345)): adopt
`BGE-small-en-v1.5` on Core AI, if its speed, memory, and energy prove
acceptable on an iPhone.** It ranks held-out episodes clearly better than the
current model at either of the app's diversity settings, and its 16-bit file is
67 MB. EmbeddingGemma 2 also beats the current model, but not BGE by the
[test fixed beforehand](#held-out-comparison-december-2026), at nine times the
size. [#1394](https://github.com/jubishop/podhaven/issues/1394) measures it in a
TestFlight build, then adopts it only if the numbers are acceptable.

Until then the app keeps `NLContextualEmbedding`.

**Decision, 2026-12-29
([#1395](https://github.com/jubishop/podhaven/issues/1395)): Recommendation
Diversity defaults to Focused**, which only centers on the corpus mean (variant
B below). It had defaulted to Exploratory, which also removes the top three
principal components ("variant E3" / Mu et al.'s "All-but-the-top"), since May
2026, when that gave the most varied top 50. On the newer data Focused does
better on [accuracy and variety](#results). A stored choice stays as it is, and
Exploratory stays available until #1394 is decided. Rejected: keeping
Exploratory as the default, since it now loses on both, and removing the setting
now so everyone gets Focused. This is one library, so the better setting may
differ for others.

Reopen the choice of model if any of these happens:

- BGE's speed, memory, or energy on an iPhone is unacceptable. The fallback is
  then the current model, since EmbeddingGemma 2 has twice the layers and about
  six times the transformer weights.
- Apple ships a text embedding API built on a newer model.
- Recommendations must handle languages other than English, which BGE-small
  and the current setup don't. EmbeddingGemma 2 covers over 100.
- Many more ratings exist, enough to tell EmbeddingGemma 2 from BGE.

## Held-out comparison, December 2026

### Method

- **Library:** the owner's, exported 2026-12-27: 163 podcasts, 100,099
  episodes, and 432 positive signals, weighted as the app weights them: 23
  ratings and 409 partial listens. One disliked episode counts against.
- **Text:** a port of `EmbeddingService.cleanText`, which reproduced the stored
  source hash of 100,054 episodes. The current model's vectors are the stored
  ones, made on the iPhone.
- **Models:** both new models were converted for Core AI and run on a Mac's
  GPU. Only 14,419 episodes were embedded: every signal, every candidate fresh
  enough to reach the top 50, and random samples. The current model's vectors
  cover the whole library, and testing it against all 98,912 unheard episodes
  gave the same result as the sample, to within 0.1 points.
- **Test:** hold out a random quarter of the positive signals, build the
  centroids and podcast affinity from the rest, and score as the app does,
  without freshness, which is the same for every model. A held-out episode's
  result is the share of 4,000 random unheard episodes it outranks, so 50%
  is chance. Repeat for 4,000 random quarters.
- **Pass:** the central 97.5% of the differences between two models over those
  quarters lies above zero, the mean difference on the loved or liked
  episodes alone isn't negative, and no podcast fills more than half the top
  50. Each new model was tested in two setups fixed before scoring, hence 97.5%
  rather than 95%. Beating the Focused setting too was added after scoring the current
  model and before scoring a new one. The plan called for 400 quarters; the
  4,000, run afterward to steady the interval ends, gave the same verdicts.

The two setups were *drop-in*, the app's own recipe with E3, and *single
text*, which embeds the title and description together, as the models'
publishers intend, and only centers. Both blend in 25% podcast vector.
EmbeddingGemma 2 used its sentence similarity prompt for drop-in and its titled
document template for single text.

### Results

| Model and setup | Held-out episodes outrank | Top-50 podcasts | Largest podcast's share |
| --- | --- | --- | --- |
| Current, Exploratory (then the default) | 80.7% | 10 | 72% |
| Current, Focused | 85.0% | 27 | 26% |
| BGE-small, drop-in | 88.2% | 15 | 28% |
| **BGE-small, single text** | **90.3%** | **30** | **8%** |
| EmbeddingGemma 2, drop-in | 89.9% | 7 | 46% |
| EmbeddingGemma 2, single text | 91.4% | 35 | 8% |

Read the drop-in top 50s loosely. Estimating the three components from the
sample, as the new models had to, instead of the whole library changes
Exploratory's largest share from 72% to 50%. Setups that only center
barely move.

| Single text, difference in points | Mean | Central 97.5% |
| --- | --- | --- |
| BGE-small over Exploratory | +9.6 | +5.8 to +13.8 |
| BGE-small over Focused | +5.3 | +3.2 to +7.5 |
| EmbeddingGemma 2 over Exploratory | +10.7 | +6.7 to +15.0 |
| EmbeddingGemma 2 over Focused | +6.4 | +3.8 to +9.0 |
| EmbeddingGemma 2 over BGE-small | +1.0 | −0.3 to +2.4 |

The new models were centered on the same random episodes they were ranked
against. A separate repeat for BGE-small, in PyTorch with other random episodes
and the center fitted on none of those it was ranked against, agreed: +9.1 (5.8
to 12.6) over Exploratory, +5.4 (3.3 to 7.7) over Focused, and 10% of the top 50
for the largest podcast.

Three harder questions, for the single text setups, give each held-out
episode's average rank share:

| Question | Exploratory | Focused | BGE-small | EmbeddingGemma 2 |
| --- | --- | --- | --- | --- |
| Against unheard episodes of its own podcast | 59.4% | 59.1% | 63.2% | 66.9% |
| With every signal from its podcast removed | 61.3% | 67.3% | 74.5% | 73.7% |
| Replayed: earlier signals only, against episodes out by then, with freshness | 73.7% | 82.8% | 85.3% | 86.0% |

### What the numbers don't settle

- **EmbeddingGemma 2 may be slightly better than BGE-small.** Holding out half
  the signals instead of a quarter puts its lead at +0.2 to +1.9, above zero,
  and it leads within a podcast by 3.7 points (0.9 to 6.3). Resampling whole
  podcasts puts its lead at −0.8 to +3.5. A lead that small and unsure
  doesn't justify 603 MB against 67 MB, and 603 MB is over the
  [download limit](#hard-constraints) of about 550 MB.
- **Focused's held-out lead over Exploratory isn't certain.** The 4.3 points
  are above zero in 99% of held-out draws, but resampling whole podcasts puts
  them at −0.8 to +8.4. The replayed lead is firm, at 7.2 to 11.1 points.
- **Within a podcast, BGE-small's lead is less sure.** Resampling episodes puts
  it at −0.2 to +7.9 points over Exploratory and 0.7 to 7.5 over Focused.
- **Ratings alone are too few.** On the 23 loved or liked episodes BGE leads
  Exploratory by 11.9 points, but anywhere from −12 to +38. Listening progress
  carries the result.
- **It is one library, with its listening concentrated in a few podcasts.**
  Resampling whole podcasts still leaves BGE ahead of both current settings, by
  at least 5.9 and 2.7 points.
- **Speed and energy are unmeasured.** The Mac was too busy to time anything.

### What adoption needs to know

- **Setup:** embed `{title}. {description}` as one text, cut at 512 tokens,
  with BGE's first-token output, normalized. Keep the 75/25 podcast blend and
  only center. Removing principal components makes both new models worse.
- **Size:** 67 MB at 16 bits. On 120 episodes, the 16-bit model's vectors had
  a cosine of at least 0.9999 with the original's, both on the CPU alone and
  with the Neural Engine preferred. EmbeddingGemma 2's iPhone bundle is 571 MB
  of model and 32 MB of tokenizer, and its vectors matched the tested ones as
  closely on 113 episodes.
- **Storage:** BGE's 384 values take three quarters of the current 512's room,
  so 100,000 episodes drop from about 205 MB to 154 MB.
- **Background work:** iOS 27 keeps background apps off the GPU and, without
  an entitlement, [off the Neural Engine](background-inference.md). BGE-small
  runs on the CPU, so it needs neither, as the current model doesn't. A plain
  conversion also left some operations off the Neural Engine, so using it well
  would take a version written for it, as Apple's
  [coreai-models](https://github.com/apple/coreai-models) has for
  EmbeddingGemma 2.
- **Swap:** change `embeddingRevision`, not only `recipeVersion`: scoring and
  the centering transform keep rows from older recipes of the current revision,
  which share its model's space, and leave out only other revisions' rows.

## Speed on iPhones: the TestFlight measurement

Builds after 1.11b604 carry BGE-small and, for TestFlight testers, time it
beside the current model (jubishop/podhaven#1412), to decide whether to adopt
it (jubishop/podhaven#1394). The measurement embeds up to 16 random episodes
with each model, one model after the other, on the CPU, and saves no vector.
It runs after the app's own embedding work, and never starts in Low Power
Mode, on a hot phone, or with problem reports turned off. Each app state on a
phone gets four completed sessions, at most one per launch, or eight started
ones when some fail or are interrupted. The App Store version never runs it,
but carries the 67 MB until jubishop/podhaven#1394 adopts the model or removes
it. The measurement goes either way.

Each model logs one `event=embeddingModelSpeed` warning per session. One that
fails also logs `event=embeddingModelFailure` with the error, and only that
when it can't load. Fetch both as
[Sentry log sampling](../../memory/sentry-log-sampling.md) describes, within
30 days, with the query `message:"event=embeddingModel*"` and the added fields
`device.model`, `os.version`, and `release`. Reading them:

- **Compare within a session.** Lines that share a device, `appState`, and
  `session` embedded the same episodes. Keep `outcome=completed`; `first` says
  which model went first, which alternates.
- **Speed:** `wallSeconds` over `episodes` leaves out loading and pauses.
  `tokens` counts what BGE read; the current model reads the title and the
  description in separate calls.
- **Energy:** `energyJoules` and `cpuSeconds` are the whole process's while
  each episode was embedded, so playback or a transcription adds to them.
  Energy covers the CPU alone, which both models run on. MetricKit reports
  no energy, and its CPU totals can't tell the models apart.
- **Memory:** `peakGrowthMegabytes` is how far the model raised the process's
  highest footprint. Zero means it stayed under a peak the app had reached
  before.
- **Loading:** use `sessionInLaunch=1`, since both runtimes keep some memory
  after a model is released. `specialized=true` marks the slower first load
  after an install or update. The current model's load is the app's own, at
  its usual time.

A faster model alone doesn't make re-embedding a library faster: a background
run embeds one slice of 16 episodes. Weigh seconds per episode against the
background time iOS grants, and raise the slice size with adoption.

On an M-series Mac's CPU in December 2026, BGE took 4 ms for 128 tokens and
20 ms for 512; the current model took 7 to 10 ms for each of an episode's two
calls. BGE's first load took 0.2 seconds or less and 12 MB.

`bin/fetch-embedding-model` downloads the model while Xcode builds; see
[the embedding model](../development-workflow.md#the-embedding-model).

## Why this doc exists

`NLContextualEmbedding` is BERT-family and exhibits the well-documented anisotropy that all masked-language-model embeddings have: vectors collapse into a narrow cone around the corpus mean, raw cosine similarities sit in `~[0.85, 0.99]` regardless of semantic relevance, and the `(sim + 2) / 4` remap in `RecommendationEngine.scoreCandidate` squashes everything to `~[0.50, 0.55]`. We patched that with corpus-mean centering (see `RecommendationEngine.whiten(_:mean:)`), but whitening is *working around* a model property that newer architectures don't have. This doc tracks what a real swap would look like.

## Hard constraints

Anything we'd consider has to be:

- **On-device.** No paid API, no server we have to run.
- **Free for the user.** Bundled in the app or downloaded once, no per-user costs. A download of up to about 550 MB is acceptable (jubishop, 2026-12-27).
- **Privacy-preserving.** No phoning out with the user's library.

Those constraints kill cloud embeddings (OpenAI, Voyage, Cohere, Gemini) and any hybrid that requires us to stand up an embedding pipeline server-side. Both are technically attractive — Voyage 3-large beats every open model on retrieval benchmarks, and a server-side precompute mirrors how Spotify/Apple Music do it — but they're out of scope here.

## What Apple actually ships (iOS 27.3)

| API | suitable? | why |
|---|---|---|
| `NLContextualEmbedding` | current baseline | BERT-family, anisotropic; centering helps |
| `NLEmbedding` (word + sentence) | no | older architecture (predates `NLContextualEmbedding` by several iOS versions), same cone problem, less expressive |
| `FoundationModels` | no | generation only; its iOS 27.3 interface has no embedding API |
| `VNGenerateImageFeaturePrintRequest` | wrong modality | image embeddings only |
| Core AI | runtime, not a model | runs converted models; Apple's coreai-models adds an embedding runtime and an EmbeddingGemma 2 export, but nothing ships in the OS |

WWDC 2026 added no text embedding API, so a better model means shipping one.

## Post-processing experiments (run against my own DB, 2026-05-11)

These judged variants by the variety of the top 50. The
[held-out test](#held-out-comparison-december-2026) later found E3 worse than
plain centering, variant B, on the same library's newer data.

Two rounds of Python simulation against a snapshot of my real `episodeEmbedding` table (~94k embeddings, 27 rated signals, 25 partial-listen signals). All variants share the same scoring (centroids, affinity, freshness, 2× cadence half-life). Only the embedding post-processing differs.

### Round 1: pre-ship comparison

Tested before the corpus-mean centering landed, to validate it was the right approach.

| variant | max raw | episodes >0.55 | episodes >0.70 | top-50 podcasts |
|---|---|---|---|---|
| **A** baseline (no post-processing) | 0.553 | 79 | 0 | **100% Gastropod** |
| **B** corpus-mean centering + re-normalize *(shipped; now Focused)* | 0.718 | 2,071 | 1 | 23 Science History, 21 Gastropod, 3 Fresh From the Labs, 1 Dylan Curious (weekly, 1d), 1 Doom Debates (weekly, 3d), 1 Land of the Giants |
| **C** empirical baseline/spread remap of `(sim_pos − sim_neg)` | 0.983 | 5,984 | 3,764 | 21 Gastropod, 21 Science History, +misc |

Why B over C: C technically maxes out near 1.0 but is mis-calibrated — it stretches whatever the candidate distribution looks like onto `[0, 1]`, so 3,764 episodes scoring above 0.70 means "0.70" no longer means anything. C also doesn't address the underlying anisotropy — same Gastropod bias, just rescaled.

### Round 2: tricks beyond what we shipped

Tested seven more post-processing variants on top of variant B's foundation. Five target the cone problem more aggressively than mean-only centering; two swap the metric.

| variant | what it does | max raw | episodes >0.55 | top-50 distinct podcasts | top-1 podcast share |
|---|---|---|---|---|---|
| A baseline | none | 0.553 | 79 | 1 | 100% |
| **B** mean center *(originally shipped; now Focused, the default)* | subtract corpus mean, re-normalize | 0.718 | 2,071 | 6 | 46% |
| E1 all-but-the-top (k=1) | mean center + remove top-1 PC | 0.684 | 4,004 | 11 | 56% |
| E2 all-but-the-top (k=2) | mean center + remove top-2 PCs | 0.687 | 4,087 | 11 | 46% |
| **E3 all-but-the-top (k=3)** *(shipped next; now Exploratory)* | mean center + remove top-3 PCs | 0.662 | 2,243 | **13** | **22%** |
| E4 all-but-the-top (k=4) | mean center + remove top-4 PCs | 0.675 | 2,657 | 10 | 36% |
| E5 all-but-the-top (k=5) | mean center + remove top-5 PCs | 0.644 | 1,350 | 4 | **84%** *(catastrophic)* |
| H ZCA whitening | full covariance normalization | 0.588 | 70 | 3 | 96% |
| I per-dim z-score | center + scale per dimension | 0.713 | 2,299 | 6 | 48% |
| J Mahalanobis similarity | center, then `aᵀ Σ⁻¹ b` instead of cosine | 0.599 | 73 | 3 | 96% |

### Top-10 trajectory across k for "all-but-the-top"

| variant | top 10 podcast composition | character |
|---|---|---|
| B (k=0) | 9 Gastropod, 1 Dylan Curious | one-podcast monopoly, on-topic |
| E1 (k=1) | 7 Morbid, 2 Gastropod, 1 Version History | format-axis lift, off-topic |
| E2 (k=2) | 5 Morbid, 4 Gastropod, 1 Version History | mixed, half off-topic |
| **E3 (k=3)** | **4 Fresh From the Labs, 2 Rest Is History, 2 Science History, 1 Gastropod, 1 Dylan Curious** | **diverse + on-topic — this is what we shipped** |
| E4 (k=4) | 6 Rest Is History, 1 Revisionist History, 1 Morbid, 1 Gastropod, 1 Fresh From the Labs | history-show dominance returns |
| E5 (k=5) | **10 Rest Is History** | catastrophic single-podcast collapse |

### Why E3 specifically — investigating Morbid

E1 and E2 both surface heavy doses of *Morbid* (true crime narratives) despite no Morbid episode being rated. Investigation showed the top 2 principal components of NLContextualEmbedding's corpus-centered matrix encode **"daily news/pundit show vs. long-form narrative storytelling"** — the podcasts most aligned with PC1+PC2 are Pivot, World in Brief, Morning Brew Daily, WSJ Tech News, Consider This (NPR), Bloomberg Daybreak, Up First (NPR), Apple News Today, Bloomberg Tech.

When E1 strips PC1 and E2 strips PC1+PC2, the residual centroid is dominated by the user's *narrative-format* preference (their loved/liked content is mostly long-form storytelling: The Last Invention, Hard Fork, Freakonomics, Radiolab-adjacent shows). Morbid then surfaces because it shares that *format* — not because of any topical match.

Direct check on Morbid's similarity to the user's positive centroid:

```
under B (k=0): +0.151
under E1 (k=1): much higher
under E2 (k=2): +0.371   (delta from B: +0.220 — more than doubled)
under E3 (k=3): drops out of top 10 entirely
```

E3 strips one more PC, which appears to encode something like "true crime narrative vs. analytical/explanatory narrative." Removing it cancels Morbid's lift and leaves the residual centroid actually correlated with the user's *content* preferences (tech, AI, science, history). The top 10 under E3 is dominated by Fresh From the Labs (AI/tech narrative, the user's actual interest area), Rest Is History (history narrative), Science History.

### Why not k=4 or k=5

E4 collapses partially into history-show dominance (6 of top 10 are Rest Is History — the user has 704 episodes of it in their library, and once enough orthogonal axes are stripped the remaining centroid direction projects strongly onto whatever happens to be densely represented). E5 is catastrophic: 10 of 10 top picks are Rest Is History, 84% of the top 50 — *worse* than B on the monopoly axis.

The general lesson: **top-k PC removal is not monotonically better**. There's a sweet spot determined by which axes the cone happens to encode for a given corpus. We empirically found it at k=3 for this library; the right k could differ for other users with different signal compositions, but the same comparison can re-derive it.

### Why ZCA, Mahalanobis, and per-dim z-score didn't work

**ZCA whitening (H) and Mahalanobis (J) over-correct.** Both flatten the *entire* anisotropy spectrum, including dimensions that carry actual semantic signal. End result: similarity discrimination collapses below the baseline (only 70–73 episodes above 0.55, worse than the no-post-processing case). The scoring math gets dominated by the 0.5 + small-affinity-bump pattern again, and Gastropod's monopoly returns. The lesson: blindly equalizing all variance directions destroys what little signal NLContextualEmbedding produces.

**Per-dim z-score (I) is essentially indistinguishable from B.** The discriminative work was done by mean centering; per-dim scaling adds nothing.

## Future directions

Things worth revisiting if another piece of the puzzle changes.

### Other models to convert

Small contrastive-trained models considered in May 2026, before the
[December test](#held-out-comparison-december-2026) picked BGE-small. Sizes are
at 16 bits, from each model's published parameter count:

| model | dims | size (fp16) | MTEB retrieval | notes |
|---|---|---|---|---|
| `all-MiniLM-L6-v2` | 384 | 45 MB | ~42 | Smallest, but the weakest |
| `BGE-small-en-v1.5` | 384 | 67 MB | ~52 | Chosen |
| `gte-small` | 384 | 67 MB | ~50 | Comparable to BGE-small |
| `BGE-base-en-v1.5` | 768 | 219 MB | ~55 | The next step up if BGE-small isn't enough |
| `Qwen3-Embedding-0.6B` | up to 1024 | 1,192 MB | ~64 | Over the 550 MB download limit |

### Hybrid (server-precomputed embeddings)

Out of scope today — explicitly ruled out by the "no paid service or self-hosted server" constraint — but the architectural option still exists. Server bulk-embeds via the best cloud model, ships vectors as part of podcast metadata; clients do similarity math locally. This is how Spotify/Apple Music actually work. Best quality + on-device retrieval + zero per-user cost + perfect privacy (the server only sees public podcast feeds, not who's listening). Cost: standing up the embedding pipeline + a vector distribution channel.

### Derive `k` per user

We picked `k=3`, then the `k=0` default, from a single library (mine). The right `k` likely depends on the signal composition: a user with a heavily news-skewed library might want a different stripping depth, and a user whose loved/liked content is nearly uniform across formats might do best at `k=0` (mean centering only). The December test bears this out: on the same library, seven months of signals later, `k=0` beat `k=3`. To personalize the depth, pick `k` by held-out ranking, not by top-50 diversity alone.

### Things tried and confirmed not to work

So we don't re-litigate them:

- **ZCA whitening / full covariance normalization.** Over-corrects. Discrimination collapses below baseline.
- **Mahalanobis similarity** (`aᵀ Σ⁻¹ b` instead of cosine). Same failure mode as ZCA — flattens semantic signal along with cone bias.
- **Per-dim z-score / standardization.** Indistinguishable from plain mean centering.
- **k=4 or k=5 PC removal.** Strips actual topic signal; rankings collapse into single-podcast monopolies.
- **Empirical baseline-spread remap of similarity** (variant C from round 1). Mathematically rescales but doesn't address the underlying anisotropy; same Gastropod bias as baseline.

## Sources

- [Ethayarajh, "How contextual are contextualized word representations?"](https://kawine.github.io/blog/nlp/2020/02/03/contextual.html) — original BERT/ELMo/GPT-2 anisotropy analysis
- [Apple Foundation Models framework](https://developer.apple.com/documentation/FoundationModels) — confirmed: no public embedding API through iOS 27.3
- [Apple's coreai-models](https://github.com/apple/coreai-models), which exported EmbeddingGemma 2 and whose converter BGE-small used
- [BGE-small-en-v1.5](https://huggingface.co/BAAI/bge-small-en-v1.5) and [EmbeddingGemma 2](https://huggingface.co/google/embeddinggemma-2) model cards
- [MTEB leaderboard snapshot, March 2026](https://awesomeagents.ai/leaderboards/embedding-model-leaderboard-mteb-march-2026/)
- [Voyage 3-large announcement](https://blog.voyageai.com/2025/01/07/voyage-3-large/) — for the cloud-option benchmarks we ruled out
- [OpenAI text-embedding-3 announcement](https://openai.com/index/new-embedding-models-and-api-updates/) — same
