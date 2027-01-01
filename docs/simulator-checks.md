---
status: current
---

# Simulator checks

`bin/simulator-check <driver.swift>` is how a session, attended or not, answers a
one-off question about the running app in the iOS Simulator, such as how a screen
looks or what a new iOS release does. A behavior that should keep working gets a
[UI test](writing-tests.md#ui-tests) instead, which every release runs. The
command needs no screen-control grant, which unattended runs can't request for
computer use. The driver is one throwaway Swift file of XCTest UI tests. The
command:

- has `bin/new-simulator` make a
  [muted Simulator](ios-app/README.md#simulators-of-your-own) of its own, on the
  newest available iOS runtime, as its first listed iPhone or the one
  `--device-type` names;
- builds the driver as a UI test bundle with no target app, then the
  Development app, each into build output of its own, the app with the
  checkout's package clone and default Simulator signing, since a build
  without signing lacks the app group entitlement and stops at launch;
- boots the Simulator and applies the
  [settings options](#simulator-check-settings);
- installs the app, runs the driver with parallel testing off, since a cloned
  Simulator lacks the app, and prints the result, any failures or build
  errors, and the paths of the attachments it exported and of the app's log;
- deletes the Simulator and the build output, also when interrupted.

It exits 0 only when at least one test ran and every test passed.

Each run takes a
[validation slot](swift-validation.md#validation-slots),
then one of the Mac's build slots where a wrapper limits builds, giving the
validation slot back while it waits, and holds both until it ends. It also holds
a lock of its own under `~/.cache/podhaven/simulator-check`. Before creating its
Simulator, a run deletes each Simulator named `PodHaven simulator-check <run>`
and each build folder there whose run holds no lock, so a killed run's leftovers
go with the next run from any checkout. Logs, the result bundle, attachments,
any video, and `result.json` stay under `.cache/simulator-check/<run>`, for the
newest `RETAINED_RUNS` runs. On this Mac on 2026-12-01, a one-test run took about
two minutes, one of them for the app build.

Write the driver as below. Name each screenshot attachment and keep it with
`.keepAlways`; the export names its file for the attachment. The driver builds
in Swift 6 mode, so keep the class `@MainActor`.

```swift
import XCTest

@MainActor
final class HubCheck: XCTestCase {
  func testEpisodesHub() {
    continueAfterFailure = false
    let app = XCUIApplication(bundleIdentifier: "com.artisanalsoftware.PodHaven.dev")
    app.launch()
    let episodes = app.tabBars.buttons["Episodes"].firstMatch
    XCTAssertTrue(episodes.waitForExistence(timeout: 30))
    episodes.tap()
    XCTAssertTrue(app.staticTexts["Saved"].firstMatch.waitForExistence(timeout: 30))
    let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    screenshot.name = "01-episodes-hub"
    screenshot.lifetime = .keepAlways
    add(screenshot)
  }
}
```

- Icon-only buttons and menus expose their SF Symbol's label, such as `Trash` for
  `AppIcon.delete`. Find an `AppIcon`'s `imageButton` or `swipeButton` by its
  title, as [UI tests](writing-tests.md#finding-controls) do.
- A fresh install seeds the default Smart Lists, so hub checks need no
  fixture data; checks that need subscriptions or a queue need seeded data.
- To seed data, launch with `app.launchEnvironment["PODHAVEN_UI_TEST"] = "sample"`,
  which also replaces the network and skips the Siri prompt, as for the
  [UI tests](writing-tests.md#starting-data). For other data, launch and terminate
  the app so it creates its database, then open
  `Documents/PodHavenDev/db.sqlite` in its container with `SQLite3`. The runner
  can find that container among the folders beside its own `NSHomeDirectory()`.
  The app won't decode an episode without a `duration`.
- Otherwise, a fresh install asks for Siri permission shortly after its first launch. Until
  the driver answers, such as by tapping `Don’t Allow` in
  `com.apple.springboard`, the app's elements don't exist for the driver, the
  prompt covers screenshots, and a relaunched app stays on "Loading..." behind
  it.
- An app that `XCUIApplication` launches never runs out of background time, since
  `testmanagerd` keeps it running. To check suspension or background task
  expiration, open the app by tapping its icon in `com.apple.springboard`.
- In an `async` test, a tap on a missing element can hang the run in teardown,
  so wait for the element and throw when it never appears.
- `print` output isn't kept, so attach any text the driver should report.
- To see what the app did, read the run's `app.log`, which holds what it and its
  extensions wrote to the unified log, debug entries included, without Apple's
  frameworks' entries. Don't have the driver read the app's `log.ndjson`: the app
  writes it at background priority, so on a loaded Mac the driver may not see a
  line for over 20 seconds.

## Siri in a driver

`XCUIDevice.shared.siriService.activate(voiceRecognitionText:)` sends the older
Siri a request as text, once it is on. On iOS 27.3 on 2026-12-28:

- To turn it on, run `simctl spawn <udid> defaults write <domain> <key> -bool true`
  from the Mac after the Simulator boots, for `Assistant Enabled` in
  `com.apple.assistant.support` and `com.apple.assistant.backedup`, and
  `SiriPrefStashedStatus` in `com.apple.Siri`. Once the app is installed,
  `simctl privacy <udid> grant siri <bundle id>` avoids its permission prompt.
- Read Siri's reply from a screenshot about two seconds after the request.
  Querying the `com.apple.siri` app's elements timed out and hung an `async` test.
- The older Siri [runs no App Shortcut](research/siri-app-intents.md#fixed-phrases)
  here. Call an app's actions with `AppIntentsTesting` instead.

## Simulator check settings

A driver runs inside the Simulator and can't call `simctl`, so these options
apply before the driver launches the app, and `result.json` records them:

- `--reduce-motion` turns on Reduce Motion with
  `simctl spawn <udid> defaults write com.apple.Accessibility ReduceMotionEnabled -bool true`.
  A new Simulator's one-time accessibility reset,
  `+[AccessibilitySettingsLoader _resetD22ReduceMotion]`, turned that write
  back off unless `AXSDidResetD22Preferences` already recorded the reset, so
  the command writes that flag first. On iOS 27.0 on 2026-12-01, a runner
  launched after the write, as the app is, read Reduce Motion as off without
  the flag and as on with it, without a SpringBoard restart.
- `--content-size <category>` sets the Dynamic Type size with
  `simctl ui <udid> content_size <category>`, such as
  `accessibility-extra-extra-extra-large`.
- `--record-video` records the driver's run with
  `simctl io <udid> recordVideo` into the run's `video.mov`, which the command
  prints with the attachments. The driver starts once simctl reports the first
  frame recorded, and SIGINT stops the recording, which finishes the file with
  the default HEVC codec. Screenshots can't show whether something animates;
  the video can, such as through frames `ffmpeg` extracts.

A driver can confirm the settings took effect, since the runner reads the same
system settings as the app: assert `UIAccessibility.isReduceMotionEnabled` and
`UIApplication.shared.preferredContentSizeCategory`. Comparing a setting on
with off takes two runs; no option changes a setting partway through one.

## Settings and the iPhone Duo in a driver

- A launch argument can set a stored setting for one launch. The app stores
  each as JSON data, so pass its bytes as a property-list value: `["-showNowPlayingInUpNext", "<74727565>"]`,
  the bytes of `true`, shows the On Deck card in Up Next.
- For dark mode, launch with `["-appearanceMode", "<224461726b22>"]`, the bytes
  of `"Dark"`. On iOS 27.3 on 2026-12-28, setting
  `XCUIDevice.shared.appearance = .dark` while the app ran left it light.
- With `--device-type "iPhone Duo"`, a driver opens the device with
  `XCUIDevice.shared.hinge?.angle = .pi` and closes it with `0`; `hinge` is
  nil on every other iPhone. Allow about 1.5 seconds before a screenshot. On
  iOS 27.3 on 2026-12-27, the window measured 466 × 678 points closed and
  951 × 669 open, and `XCUIDevice.shared.orientation = .landscapeRight` turned
  the open one to 669 × 951.
- The closed device shows the tabs, toolbar buttons, and back button in a column
  at the side, outside `app.tabBars` and the navigation bar, so find them with
  `app.buttons`, on iOS 27.3 on 2026-12-29.
- Screenshots of the open device come out turned a quarter: rotate them 90°
  clockwise.
- On the open device, a drag between two coordinates of the app opened no swipe
  actions, on a list row either, on iOS 27.3 on 2026-12-28. An element's
  `swipeLeft()` and `swipeRight()` did.
- After a fold on Podcast Detail, each tap waited 60 seconds for an animation
  that XCUITest never saw end. Capture a screen folded and unfolded after the
  driver's last tap there.
