// Copyright Justin Bishop, 2026

import FactoryKit
import FactoryTesting
import Foundation
import SwiftUI
import Testing

@testable import PodHaven

@Suite("RecommendationEngine background rescan suppression tests", .container)
class BackgroundRescanSuppressionTests {
  @DynamicInjected(\.recommendationEngine) private var engine
  @DynamicInjected(\.recommendationRepo) private var recommendationRepo
  @DynamicInjected(\.sharedState) private var sharedState
  @DynamicInjected(\.sleeper) private var sleeper

  private var fakeSleeper: FakeSleeper {
    sleeper as! FakeSleeper
  }

  private var fakeRecommendationRepo: FakeRecommendationRepo {
    recommendationRepo as! FakeRecommendationRepo
  }

  // A backgrounded audio session has a tight CPU/memory budget, so a rescan
  // trigger that fires while backgrounded must not start a full-library scan.
  // Deferred triggers coalesce into exactly one rescan on the next foreground.
  @Test("a rescan trigger fired while backgrounded defers until the next foreground")
  func backgroundedTriggerDefersUntilForeground() async throws {
    let engine = self.engine
    let fakeSleeper = self.fakeSleeper

    // A signal + candidate library so the engine builds a non-empty cache.
    let (_, signals) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Signal",
      ratings: [.loved, .liked, .liked]
    )
    try await RecommendationHelpers.embedEpisodes(signals)
    let (_, candidates) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Candidate"
    )
    try await RecommendationHelpers.embedEpisodes(candidates)

    // Start the engine and quiesce every bootstrap rebuild.
    _ = try await RecommendationHelpers.startAndWaitForRecs()
    try await RecommendationScoringTestHelpers.settleRecommendationEngine()
    let revAfterStart = engine.scoringRevision

    // Background, then fire a rescan trigger via fresh rating signals.
    engine.handleScenePhaseChange(to: .background)
    let (_, moreSignals) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "More Signal",
      ratings: [.loved, .loved, .loved]
    )
    try await RecommendationHelpers.embedEpisodes(moreSignals)

    // Regression sentinel: poll a window, advancing the debounce each round,
    // for a rescan to run while backgrounded. The real-time delay lets the
    // trigger's DB observation reach the engine; advancing fires any rescan it
    // armed. Under the fix the trigger is deferred and the poll times out.
    do {
      try await Wait.until(
        maxAttempts: 100,
        countLatePolls: true,
        delay: .milliseconds(20),
        {
          await fakeSleeper.advanceTime(by: .milliseconds(400))
          return engine.scoringRevision != revAfterStart
        },
        { "regression sentinel — see Issue.record below" }
      )
      Issue.record(
        """
        regression: a full-library rescan ran while the app was backgrounded \
        ($scoringRevision \(revAfterStart) -> \(engine.scoringRevision)). A \
        backgrounded audio session must defer rescans to the next foreground.
        """
      )
    } catch TestError.waitUntilFailure {
      // Expected timeout under the fix: the trigger was deferred.
    }

    // Foreground: the deferred trigger runs as exactly one coalesced rescan.
    engine.handleScenePhaseChange(to: .active)
    do {
      try await Wait.until(
        maxAttempts: 100,
        delay: .milliseconds(20),
        {
          await fakeSleeper.advanceTime(by: .milliseconds(400))
          return engine.scoringRevision == revAfterStart + 1
        },
        { "" }
      )
    } catch TestError.waitUntilFailure {
      Issue.record(
        """
        Expected the deferred trigger to run as one coalesced rescan on the \
        next foreground ($scoringRevision \(revAfterStart) -> \
        \(revAfterStart + 1)), but it is \(engine.scoringRevision).
        """
      )
    }

    // The coalesced rescan settles without a second pass.
    for _ in 0..<20 {
      await fakeSleeper.advanceTime(by: .milliseconds(400))
      await Task.yield()
    }
    #expect(engine.scoringRevision == revAfterStart + 1)
  }

  // A debounce armed while active can still wake after the app backgrounded
  // during the debounce window. The background handler cancels the in-flight
  // debounce and re-queues the rescan via RescanGate; the debounced closure's
  // own gate re-check is the fallback for tasks that race past the cancel.
  @Test("a rebuild armed before background and firing mid-debounce is short-circuited")
  func midDebounceBackgroundDefersUntilForeground() async throws {
    let engine = self.engine
    let fakeSleeper = self.fakeSleeper

    let (_, signals) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Signal",
      ratings: [.loved, .liked, .liked]
    )
    try await RecommendationHelpers.embedEpisodes(signals)
    let (_, candidates) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Candidate"
    )
    try await RecommendationHelpers.embedEpisodes(candidates)

    _ = try await RecommendationHelpers.startAndWaitForRecs()
    try await RecommendationScoringTestHelpers.settleRecommendationEngine()
    let revAfterStart = engine.scoringRevision

    // Trigger a rebuild while active and wait for its debounce sleep to be
    // parked on FakeSleeper. This proves the trigger reached the engine and
    // the debounce window is open, without firing the action.
    let (_, moreSignals) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "More Signal",
      ratings: [.loved, .loved, .loved]
    )
    try await RecommendationHelpers.embedEpisodes(moreSignals)
    try await fakeSleeper.waitForSleepRequests(count: 1)

    // Background while the debounce is still sleeping.
    engine.handleScenePhaseChange(to: .background)

    // Regression sentinel: advance the debounce. Under the bug the closure
    // wakes and runs the full rebuild without re-checking the gate.
    do {
      try await Wait.until(
        maxAttempts: 100,
        countLatePolls: true,
        delay: .milliseconds(20),
        {
          await fakeSleeper.advanceTime(by: .milliseconds(400))
          return engine.scoringRevision != revAfterStart
        },
        { "regression sentinel — see Issue.record below" }
      )
      Issue.record(
        """
        regression: a rebuild armed while active still ran after the app \
        backgrounded mid-debounce ($scoringRevision \(revAfterStart) -> \
        \(engine.scoringRevision)). The debounce closure must re-check the \
        gate before running expensive work.
        """
      )
    } catch TestError.waitUntilFailure {
      // Expected timeout under the fix: the closure re-checked and returned.
    }

    // Foreground: the deferred rebuild runs as exactly one coalesced rescan.
    engine.handleScenePhaseChange(to: .active)
    do {
      try await Wait.until(
        maxAttempts: 100,
        delay: .milliseconds(20),
        {
          await fakeSleeper.advanceTime(by: .milliseconds(400))
          return engine.scoringRevision == revAfterStart + 1
        },
        { "" }
      )
    } catch TestError.waitUntilFailure {
      Issue.record(
        """
        Expected the deferred rebuild to run as one coalesced rescan on the \
        next foreground ($scoringRevision \(revAfterStart) -> \
        \(revAfterStart + 1)), but it is \(engine.scoringRevision).
        """
      )
    }

    for _ in 0..<20 {
      await fakeSleeper.advanceTime(by: .milliseconds(400))
      await Task.yield()
    }
    #expect(engine.scoringRevision == revAfterStart + 1)
  }

  // Transient `.inactive` (Control Center pull-down, banner, app switcher
  // peek) must not defer rescans — only true `.background` does.
  @Test("a rescan trigger fired while .inactive runs normally without deferral")
  func inactiveTriggerRunsNormally() async throws {
    let engine = self.engine
    let fakeSleeper = self.fakeSleeper

    let (_, signals) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Signal",
      ratings: [.loved, .liked, .liked]
    )
    try await RecommendationHelpers.embedEpisodes(signals)
    let (_, candidates) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Candidate"
    )
    try await RecommendationHelpers.embedEpisodes(candidates)

    _ = try await RecommendationHelpers.startAndWaitForRecs()
    try await RecommendationScoringTestHelpers.settleRecommendationEngine()
    let revAfterStart = engine.scoringRevision

    // Transition to .inactive (transient system event). Must not flip the
    // rescan gate to deferred.
    engine.handleScenePhaseChange(to: .inactive)

    // Fire a rescan trigger via a fresh rating signal while .inactive.
    let (_, moreSignals) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "More Signal",
      ratings: [.loved, .loved, .loved]
    )
    try await RecommendationHelpers.embedEpisodes(moreSignals)

    // The rescan should run normally without needing a foreground transition.
    do {
      try await Wait.until(
        maxAttempts: 100,
        delay: .milliseconds(20),
        {
          await fakeSleeper.advanceTime(by: .milliseconds(400))
          return engine.scoringRevision == revAfterStart + 1
        },
        { "" }
      )
    } catch TestError.waitUntilFailure {
      Issue.record(
        """
        Expected a rescan trigger fired during .inactive to run normally \
        ($scoringRevision \(revAfterStart) -> \(revAfterStart + 1)), but it \
        is \(engine.scoringRevision). Transient .inactive transitions must \
        not defer rescans — only .background.
        """
      )
    }
  }

  // Setting flips are used as the trigger because GRDB ValueObservation can
  // coalesce two near-simultaneous DB writes into a single emission.
  @Test(
    "two cache-rebuild triggers within the debounce window coalesce to a single rebuild"
  )
  func twoCacheRebuildTriggersWithinDebounceCoalesce() async throws {
    let fakeSleeper = self.fakeSleeper
    let fakeRepo = self.fakeRecommendationRepo
    // RecommendationEngine's cache-rebuild debounce.
    let debounce: Duration = .seconds(5)

    let userSettings = Container.shared.userSettings()
    userSettings.$recommendationDeconeMode.new(.focused)

    let (_, signals) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Signal",
      ratings: [.loved, .liked, .liked]
    )
    try await RecommendationHelpers.embedEpisodes(signals)
    let (_, candidates) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Candidate"
    )
    try await RecommendationHelpers.embedEpisodes(candidates)

    _ = try await RecommendationHelpers.startAndWaitForRecs()
    try await RecommendationScoringTestHelpers.settleRecommendationEngine()

    fakeRepo.clearAllCalls()
    let pendingAtStart = fakeSleeper.pendingCount()

    // Trigger 1: flip decone mode. The `$recommendationDeconeMode` observation
    // fires `scheduleCacheRebuild`, which arms `cacheDebounce`.
    userSettings.$recommendationDeconeMode.new(.exploratory)
    try await fakeSleeper.waitForSleepRequests(count: pendingAtStart + 1)

    // Advance 2 s — well past the legacy 400 ms debounce (which would have
    // fired and started a full pass) and well below the current 5 s debounce
    // (which must still be sleeping).
    await fakeSleeper.advanceTime(by: .seconds(2))
    for _ in 0..<5 { await Task.yield() }

    // Trigger 2: flip decone mode again, within the debounce window. Its
    // re-armed sleep replaces the first one.
    let requestedBeforeTrigger2 = fakeSleeper.requestedCount(for: debounce)
    userSettings.$recommendationDeconeMode.new(.focused)
    try await fakeSleeper.waitForRequestedSleeps(
      for: debounce,
      count: requestedBeforeTrigger2 + 1
    )

    // Drain everything so any debounce that was going to fire has fired and
    // any work it kicked off has completed.
    try await RecommendationScoringTestHelpers.settleRecommendationEngine()

    let cacheRebuildCount = fakeRepo.allCallsInOrder
      .filter { $0.methodName == "allScoringContextInputs" }
      .count

    #expect(
      cacheRebuildCount == 1,
      "Expected two triggers 2s apart to coalesce to one rebuild, got \(cacheRebuildCount)."
    )
  }

  // Pins the load-bearing half of the cpu_resource_fatal fix: a rebuild that
  // is already executing past the debounce sleep — i.e., burning CPU in
  // `scoreEpisodes` / fetching embeddings — must be cancelled when the app
  // backgrounds, and its publish must be skipped. The earlier mid-debounce
  // test only cancels work that is still sleeping; this one suspends the body
  // mid-`embeddings(for:)` via the FakeRecommendationRepo gate so the cancel
  // path is exercised on a task that has actually started running.
  @Test(
    "an in-flight recommendations rebuild cancelled at .background does not publish"
  )
  func inFlightRecommendationsRebuildCancelledAtBackgroundDoesNotPublish() async throws {
    let engine = self.engine
    let fakeRepo = self.fakeRecommendationRepo
    let sharedState = self.sharedState

    let (_, signals) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Signal",
      ratings: [.loved, .liked, .liked]
    )
    try await RecommendationHelpers.embedEpisodes(signals)
    let (_, candidates) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Candidate"
    )
    try await RecommendationHelpers.embedEpisodes(candidates)
    let candidateIDs = Set(candidates.map(\.id))

    // Arm before start() so the engine's first recommendations rebuild — the
    // one that would otherwise publish the initial non-empty recommendedEpisodePool
    // — is the one we intercept. That keeps the publish-or-not assertion
    // observable: `sharedState.recommendedEpisodePool` stays `[]` iff the cancel
    // suppressed the publish.
    fakeRepo.armEmbeddingsGate(matching: candidateIDs)
    engine.start()

    // Drive the cache + recommendations debounces until the body suspends on
    // the gated embeddings(for:) call.
    try await RecommendationHelpers.untilAdvancing(
      { fakeRepo.isEmbeddingsGateSuspended },
      {
        "Expected the recommendations rebuild to suspend on the gated embeddings read."
      }
    )

    #expect(
      sharedState.recommendedEpisodePool.isEmpty,
      "Test premise: nothing should have been published yet (body is suspended)."
    )

    // Background while the body is parked inside embeddings(for:). The fix's
    // `recommendationsDebounce.cancel()` flips the suspended task's
    // cancellation flag.
    engine.handleScenePhaseChange(to: .background)

    // Release the gate. Under the fix, the resumed body hits
    // `try Task.checkCancellation()` (in `scoreEpisodes` and again before
    // `sharedState.setRecommendedEpisodePool`) and exits through its catch.
    // Without the fix, the body publishes the stale top set.
    fakeRepo.releaseEmbeddingsGate()

    // Wait up to ~2s of real time for a publish to land. Under the bug the
    // resumed body completes its scoring math and publishes within a few ms;
    // under the fix the cancelled body returns through its catch and never
    // touches `setRecommendedEpisodePool`, so this wait times out. Sleeping on a
    // fixed delay would race the .utility body against the test's polling
    // priority — Wait.until polls at .background, ceding execution to the
    // body whenever it has work to do.
    let observedPublishWhileBackgrounded: Bool
    do {
      try await Wait.until(
        maxAttempts: 100,
        countLatePolls: true,
        delay: .milliseconds(20),
        { !sharedState.recommendedEpisodePool.isEmpty },
        { "" }
      )
      observedPublishWhileBackgrounded = true
    } catch TestError.waitUntilFailure {
      observedPublishWhileBackgrounded = false
    }

    #expect(
      !observedPublishWhileBackgrounded,
      """
      regression: an in-flight recommendations rebuild published after the \
      app backgrounded (\(sharedState.recommendedEpisodePool)). The background \
      handler must cancel the in-flight debounce task so the publish never \
      lands.
      """
    )

    // Foreground re-arms exactly one coalesced rescan via RescanGate.
    engine.handleScenePhaseChange(to: .active)
    try await RecommendationHelpers.untilAdvancing(
      { !sharedState.recommendedEpisodePool.isEmpty },
      {
        "Expected the deferred rebuild to publish recommendedEpisodePool on foreground."
      }
    )
  }

  // Sibling of the recommendations cancel test, pinning the second
  // load-bearing line in `handleScenePhaseChange(.background)`:
  // `cacheDebounce.cancel()`. The cache rebuild body, once past the debounce
  // sleep, computes a fresh ScoringContext and then writes `cache(context)` +
  // bumps `scoringRevision`. We suspend the body inside `allScoringContextInputs`
  // via the FakeRecommendationRepo gate, background, then release and confirm
  // `scoringRevision` does not bump — i.e., the cancelled body exited through
  // its catch before the cache write.
  @Test(
    "an in-flight cache rebuild cancelled at .background does not bump scoringRevision"
  )
  func inFlightCacheRebuildCancelledAtBackgroundDoesNotBumpRevision() async throws {
    let engine = self.engine
    let fakeRepo = self.fakeRecommendationRepo

    let (_, signals) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Signal",
      ratings: [.loved, .liked, .liked]
    )
    try await RecommendationHelpers.embedEpisodes(signals)
    let (_, candidates) = try await RecommendationHelpers.createPodcastWithEpisodes(
      count: 3,
      podcastTitle: "Candidate"
    )
    try await RecommendationHelpers.embedEpisodes(candidates)

    // Arm before start() so the engine's initial cache rebuild — kicked off
    // by the `scoringContextInputs` observation's bootstrap emission — is
    // the one we intercept.
    fakeRepo.armScoringContextInputsGate()
    engine.start()

    try await RecommendationHelpers.untilAdvancing(
      { fakeRepo.isScoringContextInputsGateSuspended },
      {
        """
        Expected the cache rebuild to suspend on the gated \
        allScoringContextInputs read.
        """
      }
    )

    let revBeforeBackground = engine.scoringRevision

    // Background while the body is parked inside allScoringContextInputs.
    // The fix's `cacheDebounce.cancel()` flips the suspended task's flag.
    engine.handleScenePhaseChange(to: .background)

    // Release. Under the fix the resumed body hits `try Task.checkCancellation()`
    // before `cache(context)` and exits through its catch — no cache write,
    // no `$scoringRevision.update`. Without the fix the body publishes both.
    fakeRepo.releaseScoringContextInputsGate()

    let observedRevisionBump: Bool
    do {
      try await Wait.until(
        maxAttempts: 100,
        countLatePolls: true,
        delay: .milliseconds(20),
        { engine.scoringRevision != revBeforeBackground },
        { "" }
      )
      observedRevisionBump = true
    } catch TestError.waitUntilFailure {
      observedRevisionBump = false
    }

    #expect(
      !observedRevisionBump,
      """
      regression: an in-flight cache rebuild bumped scoringRevision after the \
      app backgrounded (\(revBeforeBackground) -> \(engine.scoringRevision)). \
      The background handler must cancel the in-flight cache debounce task so \
      the cache write and revision bump never land.
      """
    )
  }
}
