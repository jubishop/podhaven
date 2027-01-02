// Copyright Justin Bishop, 2026

public import FactoryKit
public import Foundation
import Logging
public import PodHavenKit

extension Container {
  public var siriRequestDiagnostics: Factory<SiriRequestDiagnostics> {
    Factory(self) { SiriRequestDiagnostics() }.scope(.cached)
  }
}

// Sends one record of each Siri request, however it arrived. A request spans several calls from
// Siri, and iOS may end the app between them, so an open one stays saved until its record is sent.
public struct SiriRequestDiagnostics: Sendable {
  public enum System: String, Codable, Sendable {
    case siriKit
    case appIntents
    case appShortcut

    // The route of a request that reached the app only to play.
    var playbackRoute: SiriRequestRecord.Route {
      switch self {
      case .siriKit: .sirikitUnknown
      case .appIntents: .appIntents
      case .appShortcut: .appShortcut
      }
    }

    var asOtherRoute: SiriRequestRecord.OtherRoute {
      switch self {
      case .siriKit: .sirikitApp
      case .appIntents: .appIntents
      case .appShortcut: .appShortcut
      }
    }
  }

  private struct Request: Codable, DefaultsStorable {
    enum Phase: String, Codable {
      // Searching, or getting ready to play.
      case working
      // Siri knows what matched, and may ask to play it.
      case awaiting
      case finished
    }

    let id: UUID
    let launchID: UUID
    let system: System
    var record: SiriRequestRecord
    var phase: Phase
    var lastActivity: Date
    var operationID: UUID?
    // Why matching failed, which says more than that playback did.
    var matchFailure: SiriRequestOutcome?

    func ended(_ outcome: SiriRequestOutcome, at date: Date) -> Request {
      var request = self
      request.phase = .finished
      request.lastActivity = date
      request.record.outcome = outcome
      request.record.durationMs = date.milliseconds(since: record.startedAt)
      return request
    }

    // Ends a request that Siri took no further.
    func abandoned() -> Request {
      ended(record.outcome ?? .abandoned, at: lastActivity)
    }
  }

  private struct Arrival: Sendable {
    let date: Date
    let appState: String
    let protectedData: Bool
    let carPlay: Bool
    let launchedApp: Bool
  }

  private struct Storage {
    var didFinishLaunchingAt: Date?
    var siriKitArrival: Arrival?
    var starts: [(system: System, date: Date)] = []
  }

  private static let launchWindow: TimeInterval = 10
  private static let otherRouteWindow: TimeInterval = 5
  private static let requestLimit = 8
  private static let reportedLimit = 16
  private static let log = Log.as(LogSubsystem.Siri.requests)

  @DynamicInjected(\.dateProvider) private var dateProvider
  @DynamicInjected(\.launchProcess) private var launchProcess
  @DynamicInjected(\.problemReports) private var problemReports
  @DynamicInjected(\.siriResolutionDiagnostics) private var siriResolutionDiagnostics

  private let launchID = UUID()
  private let storage = ThreadSafe(Storage())
  // Held while sending, so records go out whole and in order.
  private let sending = ThreadSafe(())
  @PersistedThreadSafe("siriOpenRequests") private var requests: [Request] = []
  @PersistedThreadSafe("siriReportedExtensionRequests") private var reported: [String] = []

  fileprivate init() {}

  // MARK: - App State

  public func recordLaunch(at didFinishLaunchingAt: Date) {
    storage { $0.didFinishLaunchingAt = didFinishLaunchingAt }
  }

  // iOS can start a prewarmed process long before anything launches the app.
  private var launchedAt: Date? {
    let didFinishLaunchingAt = storage { $0.didFinishLaunchingAt }
    return launchProcess.prewarmed
      ? didFinishLaunchingAt : launchProcess.start ?? didFinishLaunchingAt
  }

  @MainActor private func arrival() -> Arrival {
    let appState = Container.shared.applicationStateName()()
    let now = dateProvider.now
    var launchedApp = false
    if let launchedAt, appState == "background" {
      launchedApp =
        now.timeIntervalSince(launchedAt) <= Self.launchWindow && storage { $0.starts.isEmpty }
    }
    return Arrival(
      date: now,
      appState: appState,
      protectedData: Container.shared.isProtectedDataAvailable()(),
      carPlay: Container.shared.hasCarPlayScene()(),
      launchedApp: launchedApp
    )
  }

  // MARK: - SiriKit

  // UIKit asks for a handler on the main thread before SiriKit calls it off the main thread.
  @MainActor public func siriKitArrived() {
    let arrival = arrival()
    storage { $0.siriKitArrival = arrival }
  }

  public func resolved(_ summary: SiriResolutionOperation.Summary) {
    guard summary.phase == .finished else { return }
    let failure: SiriRequestOutcome? =
      summary.outcome == "unique"
      ? nil : SiriRequestOutcome(rawValue: summary.outcome) ?? .failed

    if summary.mode == "handle" {
      _requests.update { requests in
        guard let index = requests.firstIndex(where: { $0.operationID == summary.operationID })
        else { return }
        requests[index].record.matches = requests[index].record.matches ?? summary.matches
        requests[index].matchFailure = failure
      }
      return
    }

    let followed = take(.siriKit) { request in
      summary.follows(
        askedForName: request.record.outcome == .needsName,
        endedAt: request.lastActivity
      )
    }
    var request =
      followed
      ?? open(
        .siriKit,
        route: summary.mode == "resolve" ? .sirikitApp : .sirikitUnknown,
        arrival: storage { $0.siriKitArrival },
        startedAt: summary.startedAt
      )
    request.record.matches = request.record.matches ?? summary.matches
    if summary.expectsFollowUp {
      request.phase = .awaiting
      request.lastActivity = dateProvider.now
      request.record.outcome = summary.asksForName ? .needsName : nil
    } else {
      request = request.ended(failure ?? .failed, at: dateProvider.now)
    }
    save(request)
    Task { await sendFinished() }
  }

  // MARK: - App Intents

  @MainActor public func beginSearch() -> UUID {
    abandonAwaiting(.appIntents)
    let arrival = arrival()
    let request = open(.appIntents, route: .appIntents, arrival: arrival, startedAt: arrival.date)
    save(request)
    return request.id
  }

  public func searched(_ id: UUID, matches: Int) {
    let now = dateProvider.now
    _requests.update { requests in
      guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
      requests[index].record.matches = matches
      requests[index].phase = .awaiting
      requests[index].lastActivity = now
    }
  }

  // MARK: - Playback

  // Takes up the request Siri just matched, if any.
  @MainActor public func beginPlayback(
    _ system: System,
    queue: SiriRequestRecord.QueueLocation = .now,
    operationID: UUID? = nil
  ) -> UUID {
    let arrival = arrival()
    var request =
      take(system) {
        arrival.date.timeIntervalSince($0.lastActivity)
          <= SiriResolutionOperation.Summary.followUpWindow
      }
      ?? open(
        system,
        route: system.playbackRoute,
        arrival: arrival,
        startedAt: arrival.date
      )
    request.phase = .working
    request.lastActivity = arrival.date
    request.operationID = operationID
    request.record.outcome = nil
    request.record.queue = queue
    save(request)
    return request.id
  }

  public func finish(_ id: UUID, _ outcome: SiriRequestOutcome) {
    end(id, outcome)
    Task { await sendFinished() }
  }

  private func end(_ id: UUID, _ outcome: SiriRequestOutcome) {
    let now = dateProvider.now
    let launchedAt = launchedAt
    _requests.update { requests in
      guard let index = requests.firstIndex(where: { $0.id == id }) else { return }
      let request = requests[index]
      requests[index] = request.ended(
        outcome == .failed ? request.matchFailure ?? outcome : outcome,
        at: now
      )
      if outcome == .played, request.record.launchedApp == true, let launchedAt {
        requests[index].record.launchToPlayMs = now.milliseconds(since: launchedAt)
      }
    }
  }

  // MARK: - Open Requests

  private func open(
    _ system: System,
    route: SiriRequestRecord.Route,
    arrival: Arrival?,
    startedAt: Date
  ) -> Request {
    storage { $0.starts = Array(($0.starts + [(system, startedAt)]).suffix(Self.requestLimit)) }
    return Request(
      id: UUID(),
      launchID: launchID,
      system: system,
      record: SiriRequestRecord(
        route: route,
        startedAt: startedAt,
        launchedApp: arrival?.launchedApp,
        appState: arrival?.appState,
        protectedData: arrival?.protectedData,
        carPlay: arrival?.carPlay
      ),
      phase: .working,
      lastActivity: startedAt
    )
  }

  private func save(_ request: Request) {
    _requests.update { $0 = Array(($0 + [request]).suffix(Self.requestLimit)) }
  }

  // Removes the request Siri may be following up, or abandons it when this isn't that follow-up.
  private func take(_ system: System, where follows: (Request) -> Bool) -> Request? {
    let taken = _requests.update { requests -> Request? in
      guard
        let index = requests.lastIndex(where: { $0.system == system && $0.phase == .awaiting }),
        follows(requests[index])
      else { return nil }
      return requests.remove(at: index)
    }
    if taken == nil { abandonAwaiting(system) }
    return taken
  }

  private func abandonAwaiting(_ system: System) {
    _requests.update { requests in
      requests = requests.map {
        $0.system == system && $0.phase == .awaiting ? $0.abandoned() : $0
      }
    }
  }

  // MARK: - Sending

  @concurrent package func sendFinished() async {
    sending { _ in
      let finished = _requests.update { requests in
        let finished = requests.filter { $0.phase == .finished }
        requests.removeAll { $0.phase == .finished }
        return finished
      }
      guard !finished.isEmpty else { return }
      let extensionRequests = extensionRequests()
      for request in finished {
        send(completed(request, extensionRequests: extensionRequests))
      }
    }
  }

  // Sends what an earlier launch left open, and the requests that never left the extension, which
  // can't send its own.
  @concurrent public func sendEarlierRequests() async {
    _requests.update { requests in
      requests = requests.map { request in
        guard request.launchID != launchID else { return request }
        var request =
          switch request.phase {
          case .working: request.ended(.interrupted, at: request.lastActivity)
          case .awaiting: request.abandoned()
          case .finished: request
          }
        request.record.deferred = true
        return request
      }
    }
    await sendFinished()

    let now = dateProvider.now
    sending { _ in
      for request in extensionRequests() where request.isSettled(at: now) && report(request) {
        send(
          SiriRequestRecord(
            route: .sirikitExtension,
            startedAt: request.startedAt,
            build: request.build,
            outcome: request.outcome,
            matches: request.matches,
            durationMs: request.endedAt.milliseconds(since: request.startedAt),
            deferred: true
          )
        )
      }
    }
  }

  private func extensionRequests() -> [SiriExtensionRequest] {
    SiriExtensionRequest.requests(in: siriResolutionDiagnostics.extensionRecords())
  }

  // Whether this is the extension request's first report.
  private func report(_ request: SiriExtensionRequest) -> Bool {
    _reported.update { reported in
      guard !reported.contains(request.id.uuidString) else { return false }
      reported = Array((reported + [request.id.uuidString]).suffix(Self.reportedLimit))
      return true
    }
  }

  private func completed(
    _ request: Request,
    extensionRequests: [SiriExtensionRequest]
  ) -> SiriRequestRecord {
    var record = request.record
    if record.route == .sirikitUnknown,
      let resolved = extensionRequests.last(where: { $0.led(to: record.startedAt) }),
      report(resolved)
    {
      record.route = .sirikitExtension
      record.startedAt = resolved.startedAt
      record.matches = resolved.matches ?? record.matches
      record.durationMs = request.lastActivity.milliseconds(since: resolved.startedAt)
      if !record.deferred, record.launchedApp != true, let launchedAt,
        launchedAt >= resolved.startedAt
      {
        record.launchedApp = true
        record.launchToPlayMs =
          record.outcome == .played ? request.lastActivity.milliseconds(since: launchedAt) : nil
      }
    }
    record.otherRoute = otherRoute(
      near: record,
      of: request.system,
      extensionRequests: extensionRequests
    )
    return record
  }

  private func otherRoute(
    near record: SiriRequestRecord,
    of system: System,
    extensionRequests: [SiriExtensionRequest]
  ) -> SiriRequestRecord.OtherRoute? {
    func isNear(_ date: Date) -> Bool {
      abs(date.timeIntervalSince(record.startedAt)) <= Self.otherRouteWindow
    }
    let isInExtension = extensionRequests.contains { isNear($0.startedAt) }
    if record.route != .sirikitExtension, isInExtension {
      return .sirikitExtension
    }
    // Only this launch's requests are known.
    guard !record.deferred else { return nil }
    let starts = storage { $0.starts }
    guard let other = starts.last(where: { $0.system != system && isNear($0.date) })
    else { return SiriRequestRecord.OtherRoute.none }
    return other.system.asOtherRoute
  }

  private func send(_ record: SiriRequestRecord) {
    // Not even logged otherwise, since a later report attaches the log.
    guard problemReports.choice.covers(record.startedAt) else { return }
    SentryLogHandler.send("\(record.summary)", from: Self.log)
    Self.log.info("\(record.summary)")
  }
}

extension Date {
  fileprivate func milliseconds(since date: Date) -> Int {
    Int((timeIntervalSince(date) * 1_000).rounded())
  }
}
