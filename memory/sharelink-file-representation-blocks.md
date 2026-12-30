---
name: sharelink-file-representation-blocks
description: ShareLink runs an item's FileRepresentation on demand while its sheet opens, blocking the main thread and asking up to three times; DataRepresentation isn't asked then.
type: reference
---

# ShareLink blocks on a file representation

When a `ShareLink` item's `Transferable` uses `FileRepresentation`, the share
sheet asks for the file while it opens, to work out which apps can take it, and
the main thread waits (`-[NSExtensionItem _matchingDictionaryRepresentation]` →
`-[NSExtensionURLResult wait:]`). When the file isn't ready within about 2
seconds, it asks again while the first export still runs.

In the iOS 27.3 Simulator on 2026-12-28, an export slowed to 4 seconds was asked
for three times, 2 seconds apart, and the main thread was blocked for 6.1
seconds. **Share Database** did this on a tester's large library: a hang of 6.5
to 7.3 seconds, with each export deleting the file another was still writing
([#1381](https://github.com/jubishop/podhaven/issues/1381)).

An item that uses `DataRepresentation` isn't asked for its data as the sheet
opens: the log and OPML exports, slowed the same way, opened without blocking.

So make a file that takes time first, off the main thread, and then present
`ShareSheet` with its URL, from the screen rather than a list row: a row that
has scrolled off screen by then presents nothing. Remove the file when the
sheet is dismissed, which saving and cancelling both do; nothing else will
soon.
