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
    environment: isReleaseBuild ? .release("production") : .development
  ),
  hooks: TelemetryHooks(
    attachments: { [Attachment(path: recentLog.path, filename: "recent-log.ndjson")] }
  )
)
```

The hooks take Sentry's types, such as `Attachment` and `Event`, so the code
that writes them imports `Sentry` too.

- `isReporting` says whether the build reports to Sentry.
- `setUser(id:)` sets the opaque ID events carry, or with `nil`, none.
- `setEnvironment(_:)` renames the environment once the app learns it, such
  as a TestFlight install.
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
  location Sentry derived from the address.
- **User.** Events carry only the opaque ID the app sets: PodHaven's device
  identifier or Screenr's user ID. Until one is set, and after `setUser(id:
  nil)`, they carry no user, not even Sentry's installation ID, as in
  Screenr.
- **Privacy scrub.** Telemetry's scrub has the last word on every event,
  breadcrumb, span, and log: the user keeps only its ID, the device keeps no
  name, and logs lose user attributes. URLs lose their credentials, query,
  and fragment in requests, breadcrumbs, spans, exception values, and a
  captured error's details, but not in an event's message or a log's text.
  Beyond those URLs, it doesn't judge what the app writes, such as messages,
  log text, error descriptions, and breadcrumb data, since PodHaven reports
  its own messages and error details while Screenr removes member content.
  An app scrubs its content, URLs in its messages and logs included, in
  `processEvent` and `processBreadcrumb`, which run before the scrub, and in
  what its logging stack forwards, as Screenr's route patterns and content
  rules would. Breadcrumbs take their own hook, run as each is added, because
  feedback carries them without `processEvent`.
- **No captured screens.** Screenshots, view hierarchies, and session replay
  stay off, whatever `configureOptions` sets: they show what a person sees.
- **Failed requests.** Sentry's failed-request events stay off, as in both
  apps: they carry full URLs and repeat the app's own logs.
- **MetricKit.** On, with iOS's raw payload, as in both apps, since Sentry
  keeps only 250 frames of a hang's call tree.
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
  `processBreadcrumb` and the scrub saw as `SentrySDK.addBreadcrumb` added
  them.
- **SDK version.** `sentry-cocoa` is pinned exactly, so every app ships the
  version these tests passed with. An app that also depends on it directly
  accepts that version, which ends PodHaven's tracking of the `v9.x` branch.
- **Platforms.** iOS 26, PodHaven's deployment target, and macOS 26, so a
  package an app tests on the Mac can depend on it.
