# The OS Unified Log

The unified log isn't rate-limited, as the file logs are, but carries only each entry's message, without metadata or call site.

- `scripts/unified_log.py show --around TIME --system` prints past entries around a time, or in a window that `--after TIME` and `--before TIME` give.
- `scripts/unified_log.py stream --system` prints entries as they come, until you stop it.

Omit `--system` to leave out Apple's frameworks. Both read a My Mac build's entries. Add `--simulator UDID` to read a Simulator's, or `--simulator` alone when only one is booted. Narrow them with `--min-level`, `--process PodHavenWidget`, or `--where 'category == "AppLauncher"'`.

Only a `stream` running as the app logs gets `Debug` entries, most of PodHaven's: `show`, like a `log collect` archive, never has them, and has `Info` entries only until the memory buffer rolls. So for a past failure, triage the file log, then `show` the same window for its OS events; to see PodHaven's debug entries among them, `stream` while the user reproduces.

- Subsystems share no prefix: each is a `LogSubsystem` type's name, such as `App`, `Feed`, or `Play`, `PodHaven` for the file log writer's own notices, or `PodHavenShare` for the share extension.
- Messages are public, never `<private>`.
