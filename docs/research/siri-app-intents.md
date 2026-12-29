---
status: current
---

# Siri requests through App Intents

Can iOS 27's App Intents audio actions take over the requests that
[Siri media playback](../siri-media-playback.md) serves with an Intents
extension and a catalog file? Researched December 27, 2026 for
[#1344](https://github.com/jubishop/podhaven/issues/1344), with Xcode 27.3
(27C47) and the iOS 27.3 Simulator. [Fixed phrases](#fixed-phrases) were checked
the next day for [#1372](https://github.com/jubishop/podhaven/issues/1372).

## Recommendation

**Add App Intents beside the extension. Don't replace it.**

- The older Siri ignores the new actions. An app that offers only them doesn't
  exist to it, and it still serves everyone without Siri AI, on iOS 27 too. App
  Intents therefore can't replace the extension, even once
  [#1338](https://github.com/jubishop/podhaven/issues/1338) makes PodHaven
  require iOS 27.
- CarPlay's assistant button is documented to need `INPlayMediaIntent`, and
  nothing found says App Intents satisfies it.
- The new actions are small and need no catalog. They played a saved podcast
  and an episode by name with the app not running.
- App Intents is the route Apple documents for Siri AI. Siri AI probably prefers
  it in an app that also has the extension, but that is
  [untested with audio](#coexistence), so the first TestFlight build must log the
  route each request takes.

A [third route](#handling-sirikit-in-the-app) could delete more, sooner: handle
`INPlayMediaIntent` in the app, with no extension. It needs the same
verification first.

[#1348](https://github.com/jubishop/podhaven/issues/1348) added the actions and
the logging, which [Siri media playback](../siri-media-playback.md#two-routes)
describes, and
[#1349](https://github.com/jubishop/podhaven/issues/1349) uses the logs to
decide what can be deleted. Those logs can show SiriKit on a locked phone only
from builds with [#1351](https://github.com/jubishop/podhaven/issues/1351),
which [lifted the restriction](#not-running-and-locked) on it.

## Answers

| Question | Answer | Basis |
| --- | --- | --- |
| Works when the app isn't running? | Yes, called directly. Through Siri: unverified | Measured, Simulator |
| Works when the phone is locked? | App Intents: unverified. It ran from the Simulator's lock screen, which has no passcode and never locks its files. SiriKit: it [should](#not-running-and-locked) since #1351, by Apple's documentation | Measured, Simulator; documented |
| Does CarPlay's assistant button still need `INPlayMediaIntent`? | Yes, by Apple's documentation. Untested | Documented |
| Can both systems coexist? | Yes with the older Siri, which uses only SiriKit. With Siri AI: probably, through App Intents, but untested with audio | Measured; one developer's report |
| What must ship together? | `playAudio` and the search query that finds its audio | Documented |
| What could be deleted now? | Nothing | Follows from the above |

## Not running and locked

The throwaway prototype was one 300-line file: podcast and episode entities, an
`IntentValueQuery` for `AudioSearch`, and a `playAudio` action that looked names
up in the app's database and played through `PlayManager`. A UI test called it
from another process with `AppIntentsTesting`. Each row is one run:

| Start | Search began, from process launch | Playing | App state |
| --- | ---: | ---: | --- |
| App open | already running | 0.6 s after search | foreground |
| Not running, episode by name | 1.2 s | 1.8 s | background, no scene |
| Not running, lock screen showing, podcast by name | 1.2 s | 1.7 s | background, no scene |

The lock screen showed the episode in its player. On a phone, two things could
still differ: whether Siri asks for an unlock, and whether the files are
readable. Apple says
[`alwaysAllowed`](https://developer.apple.com/documentation/appintents/intentauthenticationpolicy/alwaysallowed)
actions run while the device is locked. Before the first unlock after a
restart, the library is unreadable and any route must fail.

When this was researched, SiriKit requests should have needed an unlock first.
The app and the extension both restricted `INPlayMediaIntent` while protected
data was unavailable, and Apple
[says](https://developer.apple.com/documentation/bundleresources/information-property-list/inintentsrestrictedwhileprotecteddataunavailable)
an app can't handle such an intent while the phone is locked. Its page covers the
app's key, not the extension's, and this hasn't been seen on a phone. Playback
doesn't need the restriction, since the library stays readable after the first
unlock, so [#1351](https://github.com/jubishop/podhaven/issues/1351) removed it.
[Locked phones](../siri-media-playback.md#locked-phones) says how requests behave
now.

## The older Siri

The Simulator runs only the older Siri; it logged Siri AI as unavailable. A UI
test sent it "Play the episode … in PodHaven" as text. Siri's audio component
logs the apps it considers for `INPlayMediaIntent`:

| Build | Apps Siri considered | Siri's reply |
| --- | --- | --- |
| Today's extension | PodHaven | Asked which app to use, offering PodHaven |
| Extension and App Intents | PodHaven, through SiriKit | The same |
| SiriKit in the app, no extension | PodHaven | The same |
| App Intents only | None; it fell back to Apple Music | Never offered PodHaven |

Two runs of each of the first three builds agreed. For roughly the first minute
after an install, Siri said it found no app; then it recognized them. The App
Intents only row rests on one run, since the other got no further than that
reply.

No build got further, today's included. After PodHaven was tapped, or named by
text, Siri's next request timed out, and neither the extension nor the app was
called. The Simulator can therefore show which apps Siri recognizes, but not a
request arriving.

### Fixed phrases

The same Siri ran no fixed phrase, the App Shortcuts that
[Siri media playback](../siri-media-playback.md#fixed-phrases) describes. A UI
test sent it phrases as text with the app not running and Up Next full. It never
launched the app, and Up Next never changed:

| Phrase, followed by "in PodHaven" | Siri's reply |
| --- | --- |
| "Play the next episode" | Asked for its own Location Services access |
| "Play the next podcast", "Skip to the next episode" | "Sorry, I couldn’t skip this." |
| "Resume my podcast" | "Sorry, I can’t play that right now." |
| "Resume PodHaven", sent as is | None seen |
| "Zebra marmalade", added to one build as a control | Searched the web |

The replies say nothing about the wording. The control was a phrase of the same
App Shortcut that no other feature would claim, and Siri didn't know it any of
the three times it was sent. The system indexed the app's shortcuts two to three
minutes after each install, and that build's phrases came two to four minutes
later. The same phrases, sent to an earlier build mostly before indexing, got the
same replies.

The Simulator therefore can't show whether the older Siri on a phone runs these
phrases. Called directly through `AppIntentsTesting`, both actions worked with
the app not running.

## CarPlay

Apple's
[assistant cell page](https://developer.apple.com/documentation/carplay/cpassistantcellconfiguration)
says CarPlay expects the Intents extension to implement `INPlayMediaIntent` and
"raises an exception" otherwise. The SDK header says audio apps must support it.
PodHaven shows that cell on Up Next, so removing the extension could crash the
app in a car, not just lose the button.

This couldn't be tested here. CarPlay started in the Simulator without its
window, but it reported the added screen as not a car display and drew nothing.

The app gets no callback when someone selects the cell, so logs can show a Siri
request arriving during a CarPlay connection, but not that the cell started it.
Only a build without the extension can show whether the cell needs it.

## Coexistence

With both systems installed, the older Siri considered PodHaven only through
SiriKit. No request reached the app, so handling a request twice was neither
seen nor ruled out.

For Siri AI there is only indirect evidence, but it agrees:

- Its audio tool, in the iOS 27.3 Simulator's private binaries, has an App
  Intents strategy, a SiriKit fallback, and a check named
  `appSupportsUseCaseOverAppIntents`. That suggests one route per request,
  with App Intents first. It also suggests Siri AI can already reach apps that
  have only SiriKit. This is inferred from names, not observed.
- A developer whose app has both a SiriKit task intent and the matching reminder
  schema [reported](https://developer.apple.com/forums/thread/838792) that iOS 27
  beta 4 used SiriKit on a device without Apple Intelligence and the schema on
  one with it.

Neither shows an audio request. If Siri AI chose SiriKit for audio, the new
actions would add nothing to Siri until the extension is gone. Either way, both
routes should go through the existing `PlaybackHandoff`, where a newer request
supersedes an older one, so a duplicate can't start two playbacks.

Siri AI is a beta with
[device, language, and region limits](https://support.apple.com/en-us/148218).
The older Siri still serves everyone else.

## Actions that ship together

Apple's
[audio domain page](https://developer.apple.com/documentation/appintents/app-schema-domain-audio)
defines one group for playback: `playAudio` and the `IntentValueQuery` that
returns its audio. It says Xcode warns when an app has one without the other.
Xcode 27.3 didn't. Five small apps, with the action alone, the query alone, both,
a follow action alone, and all three, built without that warning, although the
action was in the built metadata. Don't rely on the build to catch a missing
half; test for both.

`playAudio` also needs the `playbackAttributes` and `queueInsertionLocation`
enums and a `warmupAudioQueueResult` entity to compile. Its queue location
covers "play next" and "play last". Following a podcast is a separate action,
`addToLibrary`, which can come later.

## What each kind of check can show

| Behavior | Unit tests | Simulator, `AppIntentsTesting` | Simulator's Siri | TestFlight logs |
| --- | --- | --- | --- | --- |
| Name matching, episode choice, superseding | Yes | Yes | No | No |
| System finds and runs the actions | No | Yes | No | Yes |
| Launch in the background | No | Yes | No | Yes |
| The older Siri recognizes the app | No | No | Yes | Yes |
| A fixed phrase runs its action | No | No | No | Yes, but not which Siri ran it, or whether Shortcuts did |
| Phone locked with a passcode | No | No | No | Yes |
| Siri AI's choice of route | No | No | No | Yes |
| Requests during a CarPlay connection | No | No | No | Yes |
| CarPlay's assistant cell without the extension | No | No | No | Only in a build without it |

`AppIntentsTesting` works in a [Simulator check](../simulator-checks.md) driver,
so it needs no committed UI test target.

### What a TestFlight build should log

When this was researched, only slow and failed Siri requests reached Sentry, so
how often anyone used Siri with PodHaven was unknown. Each request, successes
included, needed one bounded record with no titles or queries, now its
[request record](../siri-media-playback.md#request-records):

- the route: resolved in the extension, by SiriKit in the app, or App Intents
- whether the request launched the app, and the time from launch to playing
- application state, whether protected data was available, and whether a CarPlay
  scene was connected
- match count and outcome
- whether another route's request arrived within a few seconds

Protected data unavailable at the time of a success shows that a request worked
on a locked phone. No SiriKit request from a build without #1351 should be able
to show that, so a lack of them there says nothing about SiriKit itself.

## What could be deleted

| Choice | Deletes | Keeps |
| --- | --- | --- |
| App Intents beside the extension | Nothing | Everything |
| SiriKit in the app | The extension, the catalog file, its publisher, and publication diagnostics | Name matching, the SiriKit handler, playback, and resolution diagnostics |
| App Intents only | All of those, the SiriKit handler, resolution diagnostics, and the assistant cell unless CarPlay accepts App Intents | Playback, adapted |

For scale, the extension, catalog, publisher, handler, and diagnostics are about
1,540 lines, and their tests, fakes, and Sentry smokes about 3,000 more, some of
which cover playback that stays. The `siriCatalogRevision` table and its triggers
came in shipped migrations, so dropping them takes a new one.

App Intents only becomes possible once the older Siri no longer matters.
Requiring iOS 27 isn't enough, since it also runs on phones without Siri AI.

### Handling SiriKit in the app

Since iOS 14, an app that supports multiple scenes can
[resolve and handle](https://developer.apple.com/documentation/sirikit/dispatching-intents-to-handlers)
a SiriKit intent itself. PodHaven already has multiple scenes, declares
`INPlayMediaIntent`, and returns a full handler from its app delegate. The only
missing piece was `INSupportedMediaCategories` in the app's `Info.plist`. With
it added and the extension removed, the older Siri offered PodHaven exactly as
it does today.

Requests may already skip the extension. Apple
[says](https://developer.apple.com/documentation/bundleresources/information-property-list/inintentssupported)
that when an app and its extension both list an intent, as PodHaven's do, iOS 14
and later route it to the app. No request arrived here to confirm that, so the
log must tell a request resolved in the app from one the extension resolved and
handed over.

In the app, name lookup can read the database, which is what makes the catalog
unnecessary. This route works with the older Siri, so it could arrive years
before App Intents only. It stays a candidate, not a recommendation, until a
request is seen reaching the app while it isn't running and while the phone is
locked, and until CarPlay's assistant cell is known to accept it.
