// Copyright Justin Bishop, 2027

import OrderedCollections
public import PodHavenData
import Tagged

extension Create {
  // An import under way, with this many feeds in each state.
  @MainActor public static func opmlFile(waiting: Int, finished: Int, failed: Int) -> OPMLFile {
    let opmlFile = OPMLFile(title: "Synthetic Import", skippedCount: 0)
    opmlFile.waiting = outlines(waiting, status: .waiting)
    opmlFile.finished = outlines(finished, status: .finished)
    opmlFile.failed = outlines(failed, status: .failed)
    return opmlFile
  }

  @MainActor private static func outlines(
    _ count: Int,
    status: OPMLOutline.Status
  ) -> OrderedSet<OPMLOutline> {
    OrderedSet(
      (0..<count)
        .map { index in
          OPMLOutline(
            status: status,
            feedURL: FeedURL(SyntheticFeed.url(index)),
            text: SyntheticFeed.title(index)
          )
        }
    )
  }
}
