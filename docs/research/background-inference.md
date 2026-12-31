---
status: current
---

# Background inference on iOS 27

Whether iOS 27 slows PodHaven's transcription and embedding queues in the
background, and whether PodHaven should add Apple's Background Inference
entitlement
([#1343](https://github.com/jubishop/podhaven/issues/1343)).

**Provisional recommendation, 2026-12-27: don't add it.** Neither queue
appears to use the Neural Engine from PodHaven's own process, which is all the
entitlement covers, and background embeddings finish without it. The
foreground and background speeds aren't measured yet.
[#1347](https://github.com/jubishop/podhaven/issues/1347) reads them and makes
the recommendation final.

## What Apple requires

- iOS 27 "restricts background access to the Neural Engine, similar to GPU
  usage restrictions", which the
  [release notes](https://developer.apple.com/documentation/ios-ipados-release-notes/ios-ipados-27-release-notes)
  list among its changes "for Apple Intelligence capable devices".
- The [entitlement](https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.background-tasks.continued-processing.inference),
  `com.apple.developer.background-tasks.continued-processing.inference`, is
  required "for any Neural Engine access while your app is in the background,
  regardless of whether it's running a continued background task". So it
  applies in a `BGProcessingTask` too, which both queues use. The page names
  Core AI, Core ML, and Metal Performance Shaders Graph, and neither Speech nor
  Natural Language.
- Apple doesn't have to approve it. Xcode 27.3's capability list has Background
  Inference as public and editable, with no request form and no approval for
  distribution. Adding it means turning on the capability for the App ID and
  adding the key to the app's entitlements.
- Apple doesn't say what happens without it. In one developer's app, Core ML
  requests to the Neural Engine
  [were canceled](https://github.com/ggml-org/whisper.cpp/issues/3914) in the
  background, not moved to other hardware, until they added the entitlement or
  ran the model on the CPU.

## Where each model runs

| Queue | Evidence | Reading |
| --- | --- | --- |
| Embeddings, `NLContextualEmbedding` | Sampled for 4 seconds, a process computing embeddings held 469 frames in BNNS, Apple's CPU library, and none in the Neural Engine framework | In the app's process, on the CPU |
| Transcription, `SpeechAnalyzer` | Transcribing 159 seconds of audio took the calling process 0.2 seconds of CPU time and no model frames. The `localspeechrecognition` service that started for it held the BNNS and Neural Engine frames | In Apple's process, partly on the Neural Engine |

Both samples are from a Mac with macOS 27.0.1, so for an iPhone they are
inferences. iOS 27.3's `Speech.framework` holds the same service, and the
iPhone batches below agree about embeddings: none failed, as canceled Neural
Engine requests would have. Apple doesn't say whether iOS holds its speech
service to the background limits of the app that uses it, which only the
transcription speeds can show.

## Speeds measured so far

The recent logs on every field error event from 2026-11-27 to 2026-12-27, 13
events from iOS 27 devices, held these embedding batches. All ran in
background tasks on an iPhone 16 Pro (`iPhone17,1`) with iOS 27.2.1, and none
of their episodes failed. The time leaves out database work and the pauses
that pace background embedding.

| Batch, PST | Episodes | Embedding seconds | Episodes per second |
| --- | --- | --- | --- |
| Dec 4, 12:37 a.m. | 16 | 13.5 | 1.2 |
| Dec 4, 1:07 a.m. | 16 | 5.1 | 3.2 |
| Dec 4, 1:37 a.m. | 16 | 2.2 | 7.1 |
| Dec 4, 2:08 a.m. | 16 | 10.8 | 1.5 |
| Dec 16, 1:44 a.m. | 16 | 11.6 | 1.4 |
| Dec 16, 2:14 a.m. | 16 | 4.2 | 3.8 |

Together that is 2.0 episodes per second, with a sixfold spread between
batches of similar size. The logs held no foreground batch that computed an
embedding, and no finished transcription range in either state, so they can't
show a slowdown.

Slow background work wouldn't by itself justify the entitlement. One
developer [measured](https://linernotes.aves.ltd/en/blog/background-neural-engine/)
a CPU-only model 12–21 times slower in the background on an iPhone 16 with iOS
27, but at full speed while the app recorded audio.

## Reading the speed summaries

Since [#1346](https://github.com/jubishop/podhaven/issues/1346), each queue
logs `event=queueSpeed` when a transcription session or background embedding
run ends, and when the app enters or leaves the foreground. Each covers the
work since the queue's last summary:

| Field | Meaning |
| --- | --- |
| `queue` | `transcription` or `embeddings` |
| `appState` | `foreground`, `background`, or `backgroundPlaying` while an episode plays. It follows the phone's scene, so CarPlay alone counts as background, and differs from `mode` in `transcriptionTelemetry`, which names the drain that started the work |
| `audioSeconds` or `episodes` | Finished work. Audio counts the overlap between ranges, which is analyzed twice |
| `wallSeconds` | Time spent on the finished work alone |
| `items`, `slowestItemSeconds` | Audio ranges or episodes finished, and the longest one's time, which shows when a suspended app inflated the total |
| `unfinishedItems`, `unfinishedSeconds` | Work that failed or was canceled |

Work during which the state changed is left out. At most six summaries in 15
minutes log as warnings, the lowest level that `SentryLogHandler` forwards to
Sentry, and later ones stay on the device as `info`. To read them with each
device's model and iOS version, query the events API as
[Sentry log sampling](../../memory/sentry-log-sampling.md#getting-a-full-answer)
describes, with the query `message:"event=queueSpeed*"` and the added fields
`device.model` and `os.version`.
