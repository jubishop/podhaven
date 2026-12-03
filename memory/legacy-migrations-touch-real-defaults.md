---
name: legacy-migrations-touch-real-defaults
description: "Shipped migrations v26, v29, and v30 use the real UserDefaults.standard and app-group container, even in tests; an accepted exception, so v26 and v29 get no tests and v30 is tested through its file helper."
type: feedback
---

# Legacy migrations touch real defaults

Shipped migrations v26 and v29 read and write `UserDefaults.standard`, and v30
reads the real app-group container through `FileManager.default`, instead of
`Container.shared.standardDefaults()` and `fileManager()`, which later
migrations use. In tests they act on the test host's real defaults and
container. This is an accepted exception: add no test for v26 or v29, and test
v30 only through `Schema.migrateWidgetSnapshotFiles(in:)` on a
`TestFiles.uniqueURL()` directory.

**Why:** Shipped migration bodies are immutable, so they can't be rerouted
through the injected stores. A v26 or v29 test would read and write the test
host's real `UserDefaults.standard`, which every concurrently running test
shares. The exposure is small: every test database, `AppDB.inMemory()` or
`AppDB.onDisk(at:)`, copies one migrated template, so a test process runs these
migrations once, plus in each migration test that migrates through them,
rather than once per database. Decided 2026-11-08 and 2026-11-24 in
jubishop/podhaven#930.

**How to apply:** Don't report these three migrations' direct
`UserDefaults.standard` and `FileManager.default` use as a defect, and don't
add tests that run them against the real stores. Migrations after
`Schema.lastSettingsMigration` (v74) run off the main thread while launch reads
settings, so a new migration may change only the database, never defaults or
files.
