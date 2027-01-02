---
name: "lucide-icon-asset-resync"
description: "Re-syncing vendored Lucide icons must preserve filter/fingerprint/waves rawValues, which are persisted in tag.icon and smartList.icon"
type: "reference"
---

# Lucide icon asset resync

`LucideIcon` (`PodHavenKit/Sources/PodHavenData/Database/Models/LucideIcon.swift`) is a `String` enum whose rawValue is the Lucide icon id, which doubles as the namespaced asset name under `PodHaven/Assets.xcassets/LucideIcons/<rawValue>.imageset`. The icons are vendored as local SVGs (lucide-static v1.18.0 at import time), one imageset per case. That rawValue is also what gets persisted: `DatabaseValueConvertible` writes it into the non-null `tag.icon` and `smartList.icon` columns (added in migration v62).

Three vendored ids were flagged as renamed or removed on Lucide `main` after the import: `filter` (upstream's canonical name is now `funnel`), `fingerprint`, and `waves`. Nothing is broken: on 2026-12-05 lucide-static 1.88.0 still ships `filter.svg`, `fingerprint.svg`, and `waves.svg` beside `funnel.svg`.

On a re-sync from upstream Lucide, renaming any vendored asset folder and its enum case to a new canonical id would change its rawValue, and any existing `tag`/`smartList` row that stored the old id would then fail to decode. That includes these three if upstream drops them. So a re-sync must keep the old ids decodable: either keep the old names as enum aliases, or add a migration that rewrites the persisted values. Update the asset folder, the enum case, and the persistence path together; do not rename in isolation.

(Origin: maintenance note on issue #466's thread, recorded here because that thread is easy to lose.)
