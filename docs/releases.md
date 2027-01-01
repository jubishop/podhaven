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

## Release commands

The [ios-app bundle](ios-app/README.md) provides `bin/version`,
`bin/testflight`, its alias `bin/shipit`, and `bin/appstore`; each one's
`--help` gives what it does, its options, and what it needs. PodHaven's
[settings](../.project-starter.json) make them:

- release builds to the external Everyone group, through Beta App Review;
- tag builds `v<version>b<build>`;
- run `bin/check-release` as the release gate: a full `bin/check-ios --reuse`,
  so a release needs every [UI test](writing-tests.md#ui-tests), then
  `bin/check --full`, so it also needs PodHaven's
  [own Swift phases](swift-validation.md#podhavens-own-swift-phases) and tooling
  checks. `bin/check --full` alone would run only the UI tests that the change
  selects. A recent pass for the same files counts.

A typical cycle is App Store `2.1`, TestFlight `2.1.1` and `2.1.2`, then App
Store `2.2`. Use `bin/version` yourself only for a different version, such as
`bin/version 2.1.2` before `bin/testflight`.

**Decision — 2026-12-21:** The owner chose to replace PodHaven's own release
commands and their fastlane lanes with the bundle's
(jubishop/podhaven#1264). Nothing needs fastlane or Ruby any more, and a
change to a release command goes to
[Project Starter](https://github.com/jubishop/project-starter).

Tags up to `v1.7.1b595` hold an `llm` summary of the raw diff instead of the
build's release notes, so pass `--notes` when redistributing one of those.
