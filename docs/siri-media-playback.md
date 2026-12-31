---
status: current
---

# Siri media playback

## Two routes

Siri can reach PodHaven two ways, and the system picks which. Both find saved
podcasts and episodes by the same name matching and play through the same
`PlaybackHandoff`, so a request that arrives on both plays once: the newer one
supersedes the older.

| | SiriKit | App Intents |
| --- | --- | --- |
| Entry point | The Intents extension, or the app itself, handling `INPlayMediaIntent` | `AudioSearchQuery` and `PlayAudioIntent` in the app, on iOS 27's `.audio` schema |
| Used by | The older Siri, and CarPlay's assistant cell | Siri AI, by Apple's documentation, and Shortcuts |
| Looks names up in | The [catalog](#process-boundary) | The database |
| "Play next" and "play last" | Refused | Added to Up Next, without interrupting |
| Shuffle and repeat | Refused | Refused |

[The research](research/siri-app-intents.md) says why both exist. How Siri splits
requests between them is unknown until the [request records](#request-records)
show it.

A request that names no podcast or episode has two ways of its own: a
[fixed phrase](#fixed-phrases), or an [unnamed request](#unnamed-requests) on the
App Intents route. SiriKit still refuses one.

### App Intents

Siri needs both halves: the query that finds audio for a spoken name and the
action that plays it. Xcode doesn't warn when one is missing, so
`SiriRoutesTests` checks the built app's metadata for both.

`SiriLibrary` narrows the library with the title search index, then ranks those
titles with the catalog's own rules. It lists podcasts first, then the newest
episodes, up to a limit. A search that gives a URL finds nothing. The whole
phrase must match a title, so "an episode by a podcast"
doesn't.

An action plays a podcast's current unfinished episode, or else its newest, as
SiriKit does. Queueing a podcast adds its newest unfinished episode other than
the current one. In both, an episode that is still loading counts as the current
one, instead of the one it replaces. The action runs on a locked phone without
an unlock, needs no Siri authorization, and says why when it can't play. A
request that a newer one superseded ends quietly.

### Unnamed requests

When Siri passes on a request that names nothing, as
`AudioSearch.Criteria.unspecified`, the search returns the current episode, or
else the top of Up Next, for the playback action to play. With neither, it
throws an error saying that there is nothing to play. How Siri presents that
error is unverified.

### Fixed phrases

`SiriShortcuts` offers two App Shortcuts, with a few phrasings each, for both
"episode" and "podcast". Siri has run
[App Shortcuts](https://developer.apple.com/documentation/appintents/app-shortcuts)
since iOS 16, so unlike the `.audio` schema's actions they shouldn't need Siri
AI. That is unverified on a phone: the Simulator's older Siri
[ran none](research/siri-app-intents.md#fixed-phrases), not even a control
phrase.

| | Such as | With a current episode | With only Up Next |
| --- | --- | --- | --- |
| Next | "Play the next episode in PodHaven" | Marks it finished, then plays what follows | Plays the top |
| Resume | "Resume PodHaven" | Plays it | Plays the top |

An episode that is still loading counts as the current one for resume and for an
[unnamed request](#unnamed-requests), and next plays it instead of skipping it.
The episode it replaces goes back to the top of Up Next, unfinished. If the
current episode is itself starting to reload, as after a launch that couldn't
load it, next ends the reload and finishes it.

Next goes through `finishEpisode()`, as the Next Track button does when set to
Next Episode. Stop After This Episode therefore stops it, and an empty Up Next
leads to the top recommendation when that setting is on. On December 28, 2026,
the owner accepted the cost, that a misheard request can finish an episode
someone was still playing, over two alternatives:

- Moving the current episode to the end of Up Next, which nothing else in the
  app does.
- Returning it to the top, where a second "next" would go straight back to it.

Both run on a locked phone without an unlock. Each says why when it plays
nothing, including when next finished an episode that nothing followed.

A newer request supersedes next, but doesn't stop it partway, so the current
episode is still marked finished.

## Process boundary

The main app owns the library database and player. The Intents extension reads
only a versioned JSON catalog in the existing build-specific app group. It
never opens the app's Documents database, creates the app's dependency graph,
or starts audio. Debug, Development, and Release keep their existing separate
app groups and receive distinct extension bundle identifiers.

The catalog contains saved podcast and episode names, durable database IDs,
and source identities. Source identities prevent a reused database ID from
selecting different media. It contains no transcript, description, artwork,
playback history, or downloaded audio.

Schema version 2 stores each podcast's ID, feed URL, and title once. Each
podcast nests its episodes as positional ID, GUID, and title arrays, and the
writer leaves slashes unescaped. An episode's source identity combines its own
ID and GUID with its podcast's feed URL. The reader accepts only its own schema
version, so a file from another version fails truthfully until the app
republishes. See [catalog size](#catalog-size).

Launch database initialization never builds the catalog on the calling thread.
It moves the previous file aside, then queues the launch check on the database
writer once pending migrations finish, ahead of any library write. That job
registers the commit observer. It restores the set-aside file when it is
[verifiably current](#launch-freshness). Otherwise it hands republication to the
[commit publication](#commit-publication) run, which publishes the committed
library off the writer, so launch-time writes such as queue and refresh work
don't wait for it. A relevant write that lands first makes that catalog stale,
and the run publishes again. Until a catalog is kept or published, the
extension finds no catalog and fails truthfully rather than reading an
unverified snapshot. The main app's Siri handler waits for that check and any
republication, and for any commit publication in progress, before reading the
catalog, so a cold handoff resolves against the committed library.

Afterward, relevant commits, including background refresh and deletion,
republish the catalog off the database writer. A finish-state change is
relevant only while the current catalog omits episodes or a publication is
pending, because finish state otherwise cannot change it; see
[catalog size](#catalog-size). Before a relevant commit, the previous catalog
becomes unavailable. A crash or failed write therefore causes a truthful
temporary failure instead of silently trusting an obsolete snapshot. Rollback
restores the last published or kept catalog while it still reflects every
committed relevant change, unless a later publication failed. The app database stays in its current location. Each publication has a new generation
ID; a kept catalog keeps its generation. The main app checks that generation
after its asynchronous lookup and before playback.
Names, deletion, and publication dates invalidate pending selections, as does
finished state while the catalog omits episodes; routine position writes do
not.

### Commit publication

Republication used to run synchronously on the writer after each relevant
commit. Every later write, such as marking an episode finished, waited behind
it. In build 593, it held the writer for 2.3 seconds each time an episode
finished in a 190-podcast, 111,500-episode library. In the 14 days to
November 4, 2026, every sampled commit publication in Sentry logs took over a
second: 6.5–11 seconds for that library and up to 22 seconds for a
70-podcast, 45,000-episode one, mostly fetching rows.

A commit now returns without waiting for publication. One publication runs at
a time on a read snapshot, so it fetches, encodes, and writes the new catalog
beside the file while writes continue. It then swaps that file in atomically,
but only if no relevant commit has landed or begun since its snapshot.
Otherwise it discards the catalog and publishes again, so a burst of relevant
commits, such as one feed refresh, publishes once after the burst. The swap
and commit invalidation take the same lock, so a commit never waits for a
publication's fetch or catalog write. A relevant commit that is pending when
a publication would start stops it; that commit's outcome starts another.

The catalog stays unavailable from the first relevant commit until a
publication reflects every relevant commit. A commit doesn't stop a
publication already under way; that publication finishes before it is
discarded. The window therefore spans the burst plus up to two publications.
Extension requests in that window fail truthfully, as they did while the
writer was held. Each publication holds a UIKit background task, so
a background write's catalog normally lands before iOS suspends the app.
Launch removes a staged file that a crash left behind.

TestFlight 1.7.1 (595) was the first build with this design. From November 7
to 24, 2026, its commit publications that took at least a second had a median
of 4.3 seconds and a 90th percentile of 7.4 seconds in a 190-podcast,
112,000-episode library. Three publications, on two of its five devices and
likely spanning app suspension, took 8 to 60 minutes. Sentry held no Siri
resolution failure from any build. The owner decided that only an
`unavailable` resolution failure that lines up with a publication window, not
the window's length, would justify incremental or otherwise faster
publication, so coalescing alone stays.

### Launch freshness

Every launch used to rebuild the catalog, reading every episode row and
rewriting the file, even when the library had not changed. Sentry logs held 240
slow launch publications in the 14 days to October 30, 2026, nearly all in
background launches, typically 1–30 seconds and up to 68 seconds. Launch now
keeps a catalog it can prove current.

Migration v84 adds a one-row `siriCatalogRevision` table. Triggers replace its
random revision in the same transaction as every podcast or episode insert or
delete and every update of a column the commit observer treats as relevant.
Migration v85 moves episode finish dates to a separate random
`finishRevision`, so finishing an episode leaves the revision unchanged.
`SiriCatalogTests` holds the triggers to the observers' column sets, so a
migration that rebuilds either table must recreate them. A random value rather
than a counter keeps a restored or replaced database from matching a catalog
published from a different history.

Each publication records a `source`: that revision, the number of applied
migrations, and `SiriCatalogPublisher.policyVersion`. A catalog that omits
episodes also records the finish revision, because finish state chose its
omissions. Bump the policy version whenever the same library would publish a
different catalog, such as a change to the
[size-limit omission policy](#catalog-size). Launch keeps the set-aside
file only when it is nonempty, within the reader limit, has the current schema
version, and records the database's current source. Anything else republishes:

- A relevant commit whose republication never finished. Commits invalidate the
  file first, and the triggers change a revision the catalog records even if
  that invalidation failed.
- A launch migration. Its data changes fire the triggers, and any applied
  migration changes the count, which covers table rebuilds that bypass them.
- A catalog schema or publication policy change.
- An invalid or unstamped file, including one an earlier app version wrote.

The kept file's bytes become the publisher's rollback restore point. A check
that cannot keep the file removes the set-aside copy before handing off
republication, and the next launch's move replaces any copy a crash left behind.

Launch republication used to run inside the queued launch job, so every
launch-time write waited for it after each migration, often in a background
launch. It now uses the off-writer run, which holds a UIKit background task
like any commit publication.

The extension rereads the catalog for resolution, confirmation, and handling.
The system callback copies request fields into a Sendable value. An explicit
`@concurrent` boundary reads, decodes, and matches the catalog away from the main
actor. Framework resolution objects and callbacks stay on the worker. Only
main-app playback ownership crosses to the main actor. New handle requests invalidate older pending
catalog selections. Playback also reads its final generation check off the main
actor and rechecks cancellation, ownership, and authorization after that await.

Name matching uses a single-pass ASCII path or Foundation Unicode folding with
scalar separation. An album filter normalizes each podcast title once per
request and skips other podcasts' episodes. Publication does no additional
normalization or indexing. Matching normalizes case, diacritics, punctuation,
and whitespace. Exact names rank above prefixes and contained phrases. Equally ranked results use Siri's native
disambiguation. Unnamed recommendations, unsupported options, absent catalog
data, and missing authorization fail without opening the phone.

Audio handling returns `.handleInApp`. The main app receives
`application(_:handlerFor:)` and returns an `INPlayMediaIntentHandling` object.
The handler prepares shared background playback
and checks the requested ID and source identity against its current database.
This uses UIKit's supported replacement for the older
`application(_:handle:completionHandler:)` callback, deprecated since iOS 14.
A podcast resumes its current unfinished episode, otherwise its newest saved
unfinished episode, with episode ID breaking date ties. A named finished
episode can be replayed while the catalog includes it; see
[catalog size](#catalog-size). Explicit play resumes the current episode.

The main app owns request cancellation, deadlines, and callback completion,
through the `PlaybackHandoff` that CarPlay selection also uses.
Newer Siri or shared-player requests supersede obsolete work. A response reports
success only after the shared player is ready and playing the requested item.
CarPlay presentation remains owned by the current connection; voice playback
also works without a CarPlay scene.

## System configuration and validation

The extension supports `INPlayMediaIntent` and podcast media categories. See
[locked phones](#locked-phones) for when it may run. The main app declares Siri
usage and requests authorization during phone foreground startup. CarPlay
never requests permission or tells the driver to unlock the phone. One assistant
affordance belongs on the Up Next root, with native system visibility and
authorization gating.

Automated matching, catalog, delegate, playback, callback, App Intents, and
template tests cover the app-owned behavior. The accepted delivery evidence consists of these
tests and signed artifact checks for extension embedding, bundle identities,
app groups, and Siri capability. The exact final revision must pass
`bin/check --full`, including the existing CarPlay suites.

Real Siri-driven handoff across the extension and app processes is deferred
and remains unverified. In the iOS 27.3 Simulator, Siri recognizes PodHaven and
offers it for a named episode, but the request then times out before it reaches
the extension or the app; see
[the older Siri](research/siri-app-intents.md#the-older-siri). That neither
establishes the cause nor proves the app's system integration correct. The user
explicitly accepted the existing automated and signed configuration evidence; a
successful real Siri handoff is not a delivery, merge, after-merge, or
issue-closing requirement. Known app defects and failures in the required
automated app suite still block acceptance.

Spoken Siri, native assistant-cell activation, locked installed-file access,
vehicle audio, and hardware accessibility/input remain unverified unless
separately tested. These optional checks do not block delivery or closure.

See [CarPlay validation](carplay-validation.md) and Apple's
[Intents extension configuration](https://developer.apple.com/documentation/sirikit/creating-an-intents-app-extension),
[audio handoff](https://developer.apple.com/documentation/intents/inplaymediaintenthandling/handle(intent:completion:)),
and [Siri authorization](https://developer.apple.com/documentation/sirikit/requesting-authorization-to-use-siri).

### Locked phones

A request should play on a locked phone once it has been unlocked since its
last restart, because the library, the catalog, and downloads all stay readable
from then on. The app's and the extension's `Info.plist` therefore restrict
`INPlayMediaIntent` neither while the phone is locked nor while protected data
is unavailable, which Apple
[describes](https://developer.apple.com/documentation/bundleresources/information-property-list/inintentsrestrictedwhileprotecteddataunavailable)
as covering any locked phone. Builds from before
[#1351](https://github.com/jubishop/podhaven/issues/1351), 604 included, had the
second restriction. This comes from Apple's documentation and hasn't been seen
on a phone; the Simulator can't show it, because it has no passcode. The App
Intents action sets `alwaysAllowed` for the same reason. A `played`
[record](#request-records) with `protectedData=false` would show either working.

Before the first unlock, nothing can be read, so a request fails. The extension
can't read the catalog. The app
[quits as it launches](carplay-lifecycle.md#before-the-first-unlock), without a
crash.

## Resolution diagnostics and performance

Every file-backed resolution records read, decode, and match durations, bytes,
entry count, maximum title length in UTF-8 bytes, request kind and media type,
callback and worker thread flags, outcome, and a random operation ID. It also
names each request option other than the media type that resolution refuses as
unsupported, with an enumerated option's raw value, such as `sortOrder=1`, and
only the presence of any other, such as `artistName`. The app and extension each
retain at most 16 summaries in a 16 KiB atomic JSON journal. Records include
their original timestamp, process session, version, build, and commit. Each
phase replaces the same operation record, so an interrupted read or match leaves
a pending marker. These files contain no query, media title, media ID, GUID, or
feed URL.

Phase durations exclude synchronous journal writes. Total duration includes
diagnostic overhead between phases. In the app, it also includes any wait for
the launch catalog publication, which no phase measures. A cold handoff can
therefore be reported as slow; compare it with the same log session's
`siriCatalogPublication trigger=launch` summary.

Sentry receives an automatic event for a resolution taking at least one second
or returning a failure, limited to one event per category per minute in the
process. Slow successes and failures use separate categories, including when a
failure is also slow. An event for a request with refused options also names
them in its `siri-unsupported-options` tag. The extension retains its summaries
in the shared app group. The app reports eligible slow successes and failures on
its next Sentry startup, with separate origin and upload attribution and a
bounded receipt list to prevent repeat uploads. This deferred path needs a later
app launch. Both journals accompany Sentry events, including recovered and
delayed fatal hang events, through the existing attachment-hint callback. The
combined additional attachment bound is 32 KiB. Original record attribution must
be compared with the incident; nearby or previous-session work alone does not
establish a hang cause. Bounded history can be displaced by later operations.

`SiriLargeCatalogTests` exercises 100,100 entries with unknown and episode media
types, matching and mismatching album filters, no match, long Unicode titles,
and deterministic ambiguity. Each synthetic resolution has a five-second
completion budget; the callback regression proves that the main actor regains
control while catalog work is pending without using sleep-based assertions.
This synthetic budget is a regression gate, not a claim about every device or
pathological metadata distribution. `bin/check --full` runs this suite in a
[phase of its own](swift-validation.md#podhavens-own-swift-phases), which
keeps unrelated test scheduling out of the timing measurement while retaining
the same budgets.

An optimized local diagnostic benchmark used a 16,564,058-byte schema 1
catalog. Before the change, read/decode took about 2/420 ms and broad matching
took 429–665 ms; album matching took 214 ms. Afterward, read/decode took about
2/248 ms, broad matching took 113–139 ms, and album matching took 15 ms. Decode
code is unchanged, so its timing difference is run-to-run variation. This experiment does not
reproduce or fully explain the reported 98-second hang.

Run `bin/sentry-siri-smoke --device <iOS-Simulator-UDID>` with Sentry CLI
access. The helper uses its authenticated token for exact-byte downloads. It
builds an isolated probe from current sources, delays only its synthetic file
handle, and uses the real handler and production Sentry configuration. Before
the slow request, it resolves one that asks for a refused sort order, and after
it, it triggers a controlled recovered hang. The helper lists all three remote
events, downloads the retained summaries, and verifies bounds, phase data, the
refused event's named option, matching operation/session/build attribution, and
absence of the private sentinel metadata. Evidence stays in ignored
`.cache/sentry-siri-smoke/`, within the [smoke evidence
bound](sentry-recovered-hang-diagnostics.md#controlled-ios-verification). It
never installs on a physical device.

## Request records

Resolution diagnostics report only slow and failed lookups. So that Siri's use
and success rate can be counted, every request, successes included, also sends
Sentry Logs one bounded `siriRequest` record. It names no title, query, or ID.

| Field | Meaning |
| --- | --- |
| `route` | `sirikitExtension` or `sirikitApp`, whichever process resolved it; `sirikitUnknown` when the app was asked to play with no resolution found in either; `appIntents`, for the `.audio` schema; or `appShortcut`, for a [fixed phrase](#fixed-phrases) |
| `outcome` | `played`, `queued`, or why not. `abandoned` means Siri went no further after a match; `interrupted`, that the process ended first; `handoffLost`, that the extension handed over a request the app never got; `nothingToPlay`, that nothing was current or in Up Next, or nothing followed the episode it finished; `stoppedAfterEpisode`, that next stopped for Stop After This Episode |
| `matches` | How many titles matched before Siri asked anyone to choose |
| `queue` | `now`, `next`, or `last` |
| `launchedApp`, `launchToPlayMs` | Whether the request launched the app, and if it then played, the time from launch to playing |
| `durationMs` | From the request's start to its outcome, any questions Siri asked included |
| `appState`, `protectedData`, `carPlay` | When the request reached the app: its UIKit state, whether protected data was available, and whether a CarPlay scene was connected |
| `otherRoute` | A route that another request took within five seconds |
| `deferred` | Whether a later launch sent it |
| `build`, `startedAt` | The build and time of the request itself |

A field reads `unknown` when nothing could tell, such as the app's state for a
request that ended in the extension.

- **One record per request.** Siri resolves, confirms, and plays in separate
  calls. `SiriRequestDiagnostics` joins them when each follows the last within a
  minute, and joins an extension's to the app's through the extension's journal.
- **Late records.** An unfinished request is saved, so one that the app didn't
  live to finish goes out at the next launch. So do requests that ended in the
  extension, which can't send its own; its journal keeps only the last 16 calls.
  One that Siri abandons goes out with the next request or launch.
- **`appShortcut` isn't always speech.** The same two actions can run from
  Shortcuts, Spotlight, or the Action button. Its record doesn't hold the phrase,
  and its `matches` is always `unknown`.
- **Unnamed requests look like searches.** One that finds an episode reads
  `matches=1` and one that doesn't reads `nothingToPlay`, both by `appIntents`.
- **`otherRoute` is one-sided.** Only a request that ends after the other began
  can name it, so count a pair when either has it. In it, `sirikitApp` means any
  SiriKit request that reached the app.
- **Searches aren't all for PodHaven.** Siri may run the audio search for a
  request it then gives to another app, which would look like `noMatch` or
  `abandoned`.
- **Background sends can be lost.** Sentry holds logs for a few seconds before
  sending. If iOS suspends the app first and then ends it, the record goes with
  it, most likely for a request that played nothing.

`SentryLogHandler` forwards only warnings and above, so these go through its
separate `send`, at info level. Turning off
[Send Problem Reports](problem-reports-switch.md) stops them. A request made
while it was off is neither sent nor logged, even if it ends after reports are on
again, because a later report attaches the log. To read them, name their
severity, since the [log helper](sentry-triage.md#structured-logs) otherwise
fetches only warnings and above:

```sh
.agents/scripts/sentry-cli/fetch_sentry_logs.sh <period> --out <dir>/logs --query 'message:"siriRequest*" severity:info'
```

Run `bin/sentry-siri-request-smoke --device <iOS-Simulator-UDID>` with Sentry CLI
access. Its isolated probe seeds a private sentinel library, plays an episode by
name through the App Intents route, and searches for a name that isn't there. The
helper reads both records back and verifies their fields, bounds, build and
session attribution, and the absence of sentinel metadata. Evidence stays in
ignored `.cache/sentry-siri-request-smoke/`, within the
[smoke evidence bound](sentry-recovered-hang-diagnostics.md#controlled-ios-verification).

## Catalog size

`SiriCatalogFile.maximumBytes` bounds what the extension reads and decodes.
Schema 1 repeated each podcast's feed URL and title in every episode entry. On
October 25, 2026, TestFlight 1.5 (589) published 189 podcasts and 110,822
episodes as 31,123,436 bytes, 92.8% of the limit, or about 280 bytes per entry.
Once a catalog passes the limit, every Siri request fails.

`SiriCatalogFileTests` writes a synthetic library twice that size, 378 podcasts
and 221,644 episodes, with field lengths that match the measured bytes per
entry. Schema 1 encoded it as 62,867,963 bytes; schema 2 encodes it as
29,520,544 bytes, 88% of the unchanged limit. The real reader then resolves its
podcasts and episodes. In the Debug test host, schema 2 cut
`SiriLargeCatalogTests` decode time from about 200 ms to 30 ms and album
matching from about 20 ms to 2 ms. Broad matching stayed near 200 ms.

A library about 2.3 times the measured one would exceed the limit even in
schema 2. On October 29, 2026, the owner decided to bound what the publisher
writes. The limit and the schema stay unchanged; raising the limit would need
memory measurements from the Intents extension.

A catalog within the limit is published unchanged, with no extra query or
encoding. Otherwise the publisher keeps every podcast and omits episodes until
the encoded catalog fits:

1. Finished episodes go first, oldest publication date first, with episode ID
   breaking ties.
2. Unfinished episodes go only after every finished one, also oldest first.

Each pass estimates sizes before JSON escapes and encodes the result again,
until the catalog fits or no episodes remain. Omitted episodes cannot be
resolved by name. Podcasts stay resolvable, and the app picks a podcast's
episode from its own database. Publication dates always trigger republication,
and finished state does while the catalog omits episodes, so an episode joins
or leaves the catalog at the next relevant commit. Only when the podcasts alone exceed the limit do diagnostics
report `oversized=true`, and readers then fail truthfully.

`SiriCatalogTests` publishes a synthetic library through the database
observer: 3 podcasts and 16,800 episodes, 4,200 of them unfinished, with long
titles that contain escaped quotes. Unbounded, it encoded as 68,443,858 bytes,
about twice the limit, and the reader rejected it. Bounded, the publisher kept
every unfinished episode and the 4,031 newest finished ones, omitted 8,569,
and wrote 33,534,182 bytes. The real reader then resolves every podcast and
the kept episodes, and an omitted episode no longer matches. In the Debug test
host on My Mac, publication took 169 ms unbounded and 286 ms bounded.

## Publication diagnostics

Each catalog publication logs one bounded summary with fixed fields:

| Field | Meaning |
| --- | --- |
| `trigger` | `launch` for the launch check or the republication it hands off, `commit` afterward |
| `skipped` | Whether launch kept a current catalog instead of publishing; `false` for commits |
| `checkMs` | Launch [freshness](#launch-freshness) check time; `none` for commits |
| `publishMs`, `fetchMs`, `writeMs` | Total, row fetch and entry build, and JSON encode, any omission, plus atomic write; `none` when skipped |
| `podcasts`, `episodes` | Published entry counts; `none` when skipped |
| `omitted` | Episodes left out so the catalog fits the reader limit; `none` when skipped |
| `bytes`, `maxBytes`, `oversized` | Encoded or kept size, the extension reader's limit, and whether readers will reject it |
| `openMs` | Launch database open and migration time; `none` for commits |
| `appState` | UIKit application state when launch initialization began; `none` for commits |
| `suppressed` | Commit warnings kept as local debug summaries since the last one sent |

A summary becomes a warning when publication, the launch check, or launch open
time reaches one second, the publisher omits episodes, or the catalog exceeds
the reader limit. A kept catalog is never oversized, so a skipped launch warns
only when it is slow.
`SentryLogHandler` forwards warnings to Sentry Logs with its existing version,
build, commit, and log session attributes. Launch warnings occur at most once
per process. Commit warnings are limited to one per 15 minutes per process; the
rest stay as local debug summaries. Summaries contain no titles, feed URLs,
GUIDs, or media IDs.
Like the existing launch log, `appState` reflects UIKit during launch: the
foreground Simulator smoke launch reported `background`, so this field alone
does not prove a background launch.

A cold Siri handoff that arrives during the launch check or publication, or
during a commit publication, waits for it, so its latency includes the
remaining time. Extension requests in that window fail truthfully. Launch and
commit publications run off the writer, so their `publishMs` measures only the
publication that installed the catalog, from its snapshot fetch through the
swap, not writer time; a launch summary's `checkMs` is its only writer time. A
publication discarded for a later commit records no summary, so after a burst
the catalog was unavailable for longer than `publishMs`. A process emits at
most one launch summary: a kept catalog, or the launch republication that
first installs. A failed launch republication logs its error instead.

A local diagnostic benchmark seeded 110 podcasts and 110,000 episodes, giving a
27,709,630-byte schema 1 catalog. In a Debug test host on My Mac, the previous synchronous
launch path held the main thread for 546–587 ms. After the change, launch
initialization returned in 4.9–7.4 ms, and publication finished on the writer
about 0.8–0.9 seconds after initialization began. Phone hardware is slower; the
diagnostics report real devices.

A later benchmark seeded 110 podcasts and 110,000 episodes, giving a
17,722,120-byte schema 2 catalog. In a Debug test host on My Mac, a launch that
republished it took 276–282 ms from opening the database to
`siriCatalogPublished()`. A launch that kept it took 15–16 ms, including reading
the file and decoding its source. With the revision triggers, inserting 20,000
episodes, marking them all finished, and deleting them through their podcast
each stayed within the same run-to-run variation as without them.

Run `bin/sentry-siri-publication-smoke --device <iOS-Simulator-UDID>` with Sentry
CLI access. The helper builds an isolated probe from current sources and seeds a
private sentinel library. It then runs the production launch path with a delayed
catalog write and the production Sentry log configuration. It reads the remote log
back and verifies its fields, bounds, build and session attribution, and the
absence of sentinel metadata. Evidence stays in ignored
`.cache/sentry-siri-publication-smoke/`, within the
[smoke evidence bound](sentry-recovered-hang-diagnostics.md#controlled-ios-verification).
It never installs on a physical device.
