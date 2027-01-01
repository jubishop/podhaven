# AppTelemetry

AppTelemetry starts and configures Sentry for an iOS app: crash, error, hang,
and MetricKit reports from release builds only, under one naming and privacy
policy. The app keeps its own logging stack and capture calls, which reach
Sentry through the SDK as before.

Project Starter's `ios-app` bundle syncs this package into each app that
enables it, at `Packages/AppTelemetry`, and the bundle's
[page](../../docs/ios-app/README.md) gives the rest of what it syncs. Its
files are managed, and what builds into the app is production code there, so
improve the package in
[Project Starter](https://github.com/jubishop/project-starter), whose
`bundles/ios-app/tests` holds its tests.

## Use

Depend on the package by path, from the app's Xcode project or a package of
its own, such as `.package(path: "../../Packages/AppTelemetry")`, and start
it once, early in launch:

```swift
let info = Bundle.main.infoDictionary ?? [:]
let telemetry = Telemetry.start(
  TelemetryConfiguration(
    dsn: "https://<key>@<org>.ingest.us.sentry.io/<project>",
    bundleID: Bundle.main.bundleIdentifier ?? "",
    version: info["CFBundleShortVersionString"] as? String ?? "",
    build: info["CFBundleVersion"] as? String ?? "",
    gitCommit: info["GitCommit"] as? String ?? "",
    environment: isReleaseBuild ? .release("production") : .development,
    crashText: .drop
  ),
  hooks: TelemetryHooks(
    attachments: { [Attachment(path: recentLog.path, filename: "recent-log.ndjson")] }
  )
)
```

In an app that iOS can launch in the background, start it from the app
delegate's `application(_:willFinishLaunchingWithOptions:)`, not a SwiftUI
`App.init`. HealthKit delivery, background tasks, and silent pushes launch an
app there. So do two causes that need no background mode: a notification action
without the `.foreground` option, such as a reply, and an App Intent that runs
without opening the app, such as from Siri or Shortcuts.
`UIApplication.shared` is still `nil` in `App.init`, so sentry-cocoa takes the
launch for a foreground one, and its App Hang tracker reports fatal hangs that
never happened
([getsentry/sentry-cocoa#10161](https://github.com/getsentry/sentry-cocoa/issues/10161)).

`crashText` says whether crashes go with their text, which can hold what people
typed; [crash text](#decisions) says what each choice sends.

The hooks take Sentry's types, such as `Attachment` and `Event`, so the code
that writes them imports `Sentry` too.

- `isReporting` says whether the build reports to Sentry.
- `setUser(id:)` sets the opaque ID events carry, or with `nil`, none.
- `setEnvironment(_:)` renames the environment once the app learns it, such
  as a TestFlight install.
- `setReportChoice(_:)` turns the reports the app sends by itself off or on
  again, when someone changes the [report choice](#decisions) that the app
  passes at start.
- `sendFeedback(_:name:email:attachments:)` sends a person's report as Sentry
  user feedback, or returns `.unavailable` from a build that doesn't report.
- `TelemetryHooks` adds the app's attachments to every event, changes or drops
  events in `processEvent` and breadcrumbs in `processBreadcrumb`, and sets
  other Sentry options, such as tracing, in `configureOptions`. An
  `initialScope` set there runs after Telemetry's, so it can add tags or set
  the user, which the scrub cuts to its ID, while events keep the commit tag.

## Decisions

The package reconciles how PodHaven and Screenr set Sentry up before it
existed. Each choice, and what it changes for each app:

- **Release builds only.** `.development`, for Debug builds, the Simulator,
  and tests, never starts Sentry, so nothing is sent, as in both apps.
- **Release and dist.** The release is `bundleID@version+build` and the dist
  the build number, from the configuration, as Screenr set them. That is
  Sentry's default form, which PodHaven relied on. An event that names
  another build, such as a crash or hang from before an update, keeps both.
- **Environment.** The app names it. `setEnvironment(_:)` serves PodHaven,
  which learns after launch whether it runs from TestFlight or the App Store,
  and Telemetry stamps the current one on logs too, as PodHaven did, since
  Sentry otherwise gives logs the environment at start.
- **Commit tag.** Events carry the build's commit as `git-commit-hash`,
  PodHaven's tag, which its Sentry tooling reads.
- **No default personal data.** `sendDefaultPii` is off, as in Screenr, so
  Sentry records no IP address. PodHaven had it on and loses only the
  location Sentry derived from the address. Sentry also derives the sender's
  city, region, and country from the connection an event arrives over, which no
  SDK setting stops, so the app's project removes them with the rule that the
  [Sentry setup](../../.agents/scripts/sentry-cli/README.md#setup) adds.
- **User.** Reports carry only the opaque ID the app sets: PodHaven's device
  identifier or Screenr's user ID. Until one is set, and after
  `setUser(id: nil)`, they carry no user, as in Screenr. Sentry would otherwise
  fill in its installation ID, a random one it keeps for the install, in logs,
  metrics, and MetricKit's reports of an earlier run. Those reports go without a
  user even once the app sets one, since Sentry doesn't know whose run it was, so
  their issues count no users. `processEvent` sees no user on them either, so an
  app whose ID names the install, as PodHaven's does, can set that user there on
  an event that has none.
- **Sessions.** Off, though Sentry's default is on, as both apps had it, so its
  release health, such as crash-free users, stays empty. A session says when a
  person opened the app, for how long, how that ended, how many errors it met,
  and in which build and environment. It also carries the installation ID, never
  the user's, so it tells installs apart even in an app that sets no user, and
  it passes no callback that could scrub it. Apple's
  [privacy details](https://developer.apple.com/app-store/app-privacy-details/)
  count that as Product Interaction and Device ID. An app that wants sessions
  turns on `enableAutoSessionTracking` in `configureOptions`; no app does. With
  them off, Telemetry also deletes one that an earlier version left open or in a
  report Sentry held back, which Sentry would send with a crash.
- **Privacy scrub.** Telemetry's scrub has the last word on every event,
  breadcrumb, span, log, and metric: the user keeps only its ID, and the device
  keeps no name and no `device_app_hash`, Sentry's hash of the ID iOS gives the
  app's maker for the device. A path loses the ID that iOS makes up at each
  install for the folder of the app, its data, or its app group. Every stack and
  loaded image has the app's, and a file error or a file's span can have any. On
  a Mac, where the App Store offers an iPhone app unless its owner turns that
  off, a path also loses the name of the Mac's user and of the folder macOS
  keeps for them, which every app they run shares. URLs lose their credentials,
  query, and fragment. The scrub finds both in requests, breadcrumbs, spans,
  exception values, and a captured error's details, but not in an event's
  message or a log's text, nor in breadcrumb data other than a URL. Beyond those
  URLs and paths, it doesn't judge what the app writes, such as messages, log
  text, error descriptions, and breadcrumb data, since PodHaven reports its own
  messages and error details while Screenr removes member content. An app scrubs
  its content, URLs and paths in its messages and logs included, in
  `processEvent` and `processBreadcrumb`, which run before the scrub, and in
  what its logging stack forwards, as Screenr's route patterns and content rules
  would. Breadcrumbs take their own hook, run as each is added, because feedback
  carries them without `processEvent`. No callback sees the stack in the span of
  a file or a Core Data store, or a profile's images, so Telemetry leaves
  `enableFileIOTracing` and `enableCoreDataTracing` off, and an app that turns
  on either, or profiling, sends its folder's ID there.
- **Crash text.** A crash's text can hold what people typed: an exception's
  reason and user info can describe a view and what it shows, and a register can
  hold a string itself. So `crashText` has no default, and each app chooses:
  - `.keep` sends the reason, the Swift runtime's message, such as
    `Index out of range`, the exception's user info, every register, and the
    address of a bad memory access. When `configureOptions` turns them on, it
    also sends strings that Sentry finds in memory near a crash, in the reason's
    place (`enableMemoryIntrospection`), and iOS's raw diagnostic of a crash,
    which holds the reason (MetricKit's crash reports). It suits an app that
    reports its own messages and error details on purpose, as PodHaven does.
  - `.drop` sends none of that. A crash keeps its type, signal, exception code,
    and stacks, which show where it happened, and the `fp` and `sp` registers,
    which hold only addresses of the stack. Any other can hold text, since a
    Swift string of up to 15 bytes sits in two of them, and so can the address
    of a bad access, when the crash followed text as a pointer. Sentry also puts
    the link register's value in each stack it walks, a hang's included, so a
    stack address outside the code that was loaded goes as zero. MetricKit's
    report of a crash keeps its numbers and iOS's termination reason.

  The text goes before `processEvent` runs, so that hook never sees it. An
  exception whose mechanism the package doesn't know counts as a crash. What the
  app captures itself, such as an `NSError` with its details, stays the app's to
  scrub, and so do breadcrumbs: Sentry records each screen's title and each
  tapped button's label, which can show what people typed. An app that drops
  crash text strips both in `processBreadcrumb`.
- **Report choice.** An app can let people turn off what it sends by itself,
  while the feedback they send still goes, as Pantry Dates does. It stores their
  `ReportChoice`, passes it as `reportChoice` at each launch, and calls
  `setReportChoice(_:)` when they change it. The setting, its words, and the
  privacy text stay the app's. For an app that passes none, nothing changes. If it
  calls `setReportChoice(_:)` anyway, a debug build stops, while a release applies
  the choice until its next launch, though what waits can go as Sentry closes.
  - **Off,** Sentry gathers nothing by itself, and feedback goes without
    breadcrumbs. Telemetry checks each upload and drops one without feedback,
    such as what the app captures, or a kind that a later SDK adds.
  - **A change** holds at once: uploads under way end, and what waits to be sent
    is deleted, other than feedback and its attachments. A launch with reports
    off deletes what earlier runs left, such as a crash. If a file can't be
    deleted, nothing goes until the next launch or change, which tries again.
  - **No wait.** Sentry closes on the main thread, and by default waits there up
    to two seconds for its uploads, some at background QoS. A change has it close
    without that wait, so Sentry can still be storing what it caught just before,
    such as an error. While reports are off, that never goes, and the next upload,
    change, or launch deletes it. It goes only if reports are on by the time
    Sentry has stored it, a moment later.
  - **On again,** `.on(since:)` holds when that was. iOS can hand over its report
    of an earlier run days later, so nothing dated before then goes. Telemetry
    can't date what is inside a file the app attaches, so an app that attaches its
    log to events, as PodHaven does, must leave out what it logged before then.
    iOS doesn't date the values in MetricKit's metrics either, which no app turns
    on, so some from a period that spans the change can go.

  A change restarts Sentry, so `configureOptions` and its `initialScope` run
  again. The user and environment stay as the app last set them, but the app
  must set again whatever else it did through `SentrySDK` since launch, such as
  a tag or paused hang tracking, and read `SentrySDK.logger` for each log rather
  than keep it. A profile under way ends within a minute, so its end still goes
  when reports are turned on again sooner, and after a launch with reports off,
  none starts until the next one.
- **No captured screens.** Screenshots, view hierarchies, and session replay
  stay off, whatever `configureOptions` sets: they show what a person sees.
- **Failed requests.** Sentry's failed-request events stay off, as in both
  apps: they carry full URLs and repeat the app's own logs.
- **MetricKit.** On, with iOS's raw payload, as in both apps, since Sentry
  keeps only 250 frames of a hang's call tree. A hang's payload goes even from
  an app that drops [crash text](#decisions): in iOS 27's MetricKit it holds the
  stacks, the hang's length, the build, the device and its region setting, and
  the names of the code's signposts, and none of the app's text.
- **Hangs.** By default, `HangReporting.fatalOnly` sends only the App Hang
  tracker's fatal report, sent on the next launch after a hang ended the app,
  as Screenr did: the tracker's other events reported launch stalls that held
  no app code, and MetricKit's hang diagnostics, which iOS records, cover
  recovered hangs. `.all` keeps them, as PodHaven did to add its own
  diagnostics to each. PodHaven's pausing of the tracker while only CarPlay
  is in the foreground stays app code.
- **Logs.** Sentry logs are on, as in both apps. Each app's logging stack
  forwards to `SentrySDK.logger` itself.
- **Tracing.** Off unless `configureOptions` sets it, as Screenr does for one
  session in five; PodHaven doesn't trace.
- **Attachments.** The `attachments` hook's files go with every event
  through `beforeSendWithHint`, as PodHaven's recent logs did, since Sentry
  doesn't send a scope's attachments with an event from an earlier process,
  such as a crash report sent on the next launch. sentry-cocoa 9 deprecates
  that callback, and sentry-cocoa 10 adds the hint to `beforeSend`.
  Transactions, which hold only timings, go without the files, so an app
  that traces doesn't upload its logs with each one.
- **Feedback.** Sent with the name and email the person chose to give, as
  PodHaven asks for them, or none, as Screenr sends, and with the app's
  screenshots and logs as attachments. Sentry sends feedback without
  `beforeSend`, so neither `processEvent` nor the event scrub sees it. It
  carries the scope's user, only its ID, and breadcrumbs, which
  `processBreadcrumb` and the scrub saw as `SentrySDK.addBreadcrumb` added them.
  Telemetry takes `device_app_hash` out of the scope as Sentry starts, so
  feedback goes without it too.
- **Privacy manifest.** To delete only the reports stored before a time,
  Telemetry reads when Sentry stored each. Apple requires a declared reason to
  read file dates, even in an app that never passes a report choice, since the
  code is there. The package's `PrivacyInfo.xcprivacy` declares
  `NSPrivacyAccessedAPICategoryFileTimestamp` with reason `C617.1`, which covers
  files in the app's container. Apple wants the declaration in the bundle that
  holds the executable, and the package links into the app's, so an app with a
  `PrivacyInfo.xcprivacy` of its own adds the same category and reason there,
  and to that of each extension that links the package. The package's lists no
  collected data: what reports carry depends on what the app sets, so that stays
  the app's to declare.
- **SDK version.** `sentry-cocoa` is pinned exactly, so every app ships the
  version these tests passed with. An app that also depends on it directly
  accepts that version, which ends PodHaven's tracking of the `v9.x` branch.
- **Platforms.** iOS 26 and macOS 26, so an app that targets either or newer can
  depend on it, and so can a package that the app tests on the Mac.
