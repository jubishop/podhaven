// Copyright Justin Bishop, 2026

import Logging
import PodHavenKit
import WidgetKit

extension TimelineProvider {
  func recordTimelineRequest(in context: Context, log: Logger) {
    do {
      let acknowledgment = try WidgetInfo.recordExtensionTimelineRequest()
      log.debug(
        """
        getTimeline called (family=\(context.family), \
        extensionBuild=\(acknowledgment.buildNumber), \
        timelineRequestAt=\(acknowledgment.timelineRequestAt))
        """
      )
    } catch {
      log.caughtError("getTimeline: failed to persist extension acknowledgment", error)
      log.debug("getTimeline called (family=\(context.family))")
    }
  }
}
