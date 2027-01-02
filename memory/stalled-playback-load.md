---
name: "stalled-playback-load"
description: "Investigation notes for feedback podhaven:7514288031, where playback stayed in loading after selecting an episode. Use when a future report says an episode load sat on the loading indicator, especially around PlayManager.performLoad, Queue.unshift, or DB writer access."
type: "project"
status: "active"
---

# Stalled playback load

## Incident

Sentry feedback `podhaven:7514288031` on build `1.0+507`
(`e6a396c5`) reported that loading `THIS WEEK IN AI` stalled with the
loading indicator.

The attached app log showed `PlayManager.performLoad(_:)`, `setStatus(.loading)`,
and `clearOnDeck()` for the incoming episode, but did not show
`configureAudioSession`, `PodAVPlayer.load`, `loadAsset`, or
`performLoadAsset`. That means the old log does not support a cache/network
asset-loading stall; the load probably did not reach player-item loading.

There was an outgoing episode and it was expected to be restored to the queue.
However, no `Queue._unshift` log appeared after the load began. Since
`Queue._unshift` logs inside the `appDB.db.write` transaction, the best
hypothesis is that `queue.unshift(outgoing.id)` was waiting before entering
the GRDB writer transaction, not spending time in the simple queue SQL itself.

The later `Repo.updateDuration` log for the same incoming episode does not
disprove writer contention: `Repo.updateDuration` logs before its own
`appDB.db.write`, not after the write completes.

## Instrumentation added

`PodHavenKit/Sources/PodHavenData/Play/PlayManager.swift` logs incoming/outgoing
episode details and before/after timing for each awaited phase in `performLoad`,
including the outgoing queue restore.

GRDB writer contention on `Queue.unshift(_:)` is visible through the generic
write lifecycle logs in `AppDB.Writer.write` (#371): `db write requested`,
`db write acquired: <label> after <wait>` (the wait duration follows `after`),
and `db write completed` (which prints `total=`, `wait=`, and `transaction=`).
Inside the transaction, `Queue._unshift` still logs `queue: unshifting`.

On the next recurrence:

- `performLoad: restoring outgoing episode to queue` without a nearby
  `db write requested: …Queue.swift:unshift` means the stall is before calling
  Queue.
- `db write requested: …unshift` with a large duration after `after` on
  `db write acquired` means waiting for GRDB writer access, or, just after
  launch, for the pending migrations that every write waits for.
- `db write acquired` without `db write completed` means the work is inside the
  transaction (including `_unshift`).
- `performLoad: loading player item` means the stall reached cache/network asset
  loading.

**Why:** The original log showed `performLoad` and `setStatus(.loading)` but never reached player-item loading or `Queue._unshift`, so the stall is likely before asset fetch — probably waiting on a GRDB writer, not network/cache.

**How to apply:** On the next stalled-load report, use the phase timing logs in `PlayManager.performLoad` plus the `AppDB.Writer.write` lifecycle lines for `Queue.unshift` to see whether the stall is before Queue, waiting on the writer, inside `_unshift`, or at player-item load.
