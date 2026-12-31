---
name: "carplay-artwork-test-observability"
description: "CPListItem.image returns CarPlay's downscaled copy, so observe row artwork size through a recording ImagePipeline delegate"
type: "reference"
---

# CarPlay artwork test observability

A CarPlay quirk shapes any test that asserts the size of row artwork.

- `CPListItem.image` does not return the image passed to `setImage(_:)`.
  CarPlay stores a copy scaled to `CPListItem.maximumImageSize` at the current
  display scale. In a My Mac test run on October 9, 2026, a 1200 × 1200 pixel
  input read back as 44 × 44 points at scale 2 (88 pixels). Assertions on
  `row.image` cannot detect oversized input.
- The pipeline that the list uses is the observable boundary.
  `PodHavenTests/Fakes/ImagePipelineRecorder.swift` installs a test
  `ImagePipeline` whose delegate records the pixel size of every successful
  response, keyed by URL. Waiting for a recorded event keeps such a test from
  passing vacuously; a missing event fails it instead.
- The delegate also reports memory-cache hits, so a test needn't force a cache
  miss: in a macOS run of Nuke 14.0.2 on December 31, 2026, each repeat load
  sent `.finished` with a `cacheType` of `.memory`.

Origin: GitHub issue #734, which bounded CarPlay list artwork after main-thread
hangs on connect.
