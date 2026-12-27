# Sentry intake and triage

Project Starter's `ios-app` bundle manages these files; improve them there.
The bundle's [page](../../../docs/ios-app/README.md) gives the rest of its
setup. These files track every unresolved Sentry error issue and feedback
item of the app's Sentry projects in one GitHub issue, and triage each with
an analysis skill:

- `.github/workflows/sentry-intake.yml` runs `bin/sentry-intake` each morning.
  It files a tracking issue for each untracked item, labeled `sentry-issue` or
  `sentry-feedback`, the project's `sentryLabels`, and
  `sentryIntakePriority`, with a comment that makes the item's analysis a
  `fix-issue` prerequisite, and files a recurrence issue for an error whose
  tracking issues all closed.
- `bin/snissue` and `bin/snfeedback` list the unresolved items with their
  tracking issues' states and start Claude Code on the one picked, with the
  `analyze-sentry-issue` or `analyze-sentry-feedback` skill.
- The skills follow the home `track-sentry-findings` skill and use the
  helpers here.

Each command's and helper's `--help` gives its contract.

## Setup

1. Record the settings `bin/sync` names under `bundles.ios-app` in
   `.project-starter.json`, as `bin/_sentry.py` describes them, such as:

   ```json
   "sentryOrg": "example-org",
   "sentryProjects": ["app-ios", "app-server"],
   "sentryLabels": {"app-ios": ["area: ios"], "app-server": ["area: server"]},
   "sentryIntakePriority": "p2"
   ```

   The first of `sentryProjects` must be the app's own project, whatever its
   name, and every other counts as a service's. Until the app has a Sentry
   project, `"sentryProjects": []` is the only Sentry setting it needs: the
   intake has nothing to do, the triage commands have nothing to list, and the
   helpers that read a Sentry item stop, naming the setting.
   `summarize_metrickit_diagnostic.py` also reads `appBinary`, the app's
   executable name, which the release commands share.
2. Create the labels `sentry-issue`, `sentry-feedback`, the priority, and
   every label in `sentryLabels`, since `gh issue create` refuses a missing
   label.
3. Give the repository a GitHub environment named `sentry` that accepts only
   the default branch, holding a `SENTRY_AUTH_TOKEN` secret that can read and
   update the projects' issues, list the organization's projects, and read
   each project's settings: the scopes `event:read`, `event:write`,
   `org:read`, and `project:read`.
4. Link `.claude/skills` to `../.agents/skills` so Claude Code finds the
   skills, and install and authenticate the `sentry` CLI
   (<https://cli.sentry.dev>) where people triage.
5. Turn off Sentry's AI feedback spam detection, on by default, in each
   listed project, with a login that can change the project's settings:

   ```sh
   sentry api projects/ORG/PROJECT/ -X PUT --silent \
     -d '{"options": {"sentry:feedback_ai_spam_detection": false}}'
   ```

   It archives feedback it judges spam on arrival, and the intake and
   `bin/snfeedback` read only unresolved feedback, so a report it misjudged
   would go untracked. The intake still tracks what it finds, then fails,
   naming each project that has detection on. Real spam gets a tracking
   issue, which triage closes.
6. Have Sentry remove the sender's location from what the app's own project
   stores. AppTelemetry sends no IP address, but Sentry derives a city,
   region, and country from the connection each event arrives over. The rule
   replaces any advanced data scrubbing rules the project has, so first check
   that it has none, which prints `null`, or else add its rules to the file's:

   ```sh
   sentry api projects/ORG/PROJECT/ --json | jq .body.relayPiiConfig
   sentry api projects/ORG/PROJECT/ -X PUT --silent \
     --input .agents/scripts/sentry-cli/sender_location_rule.json
   ```

   Run the first command again to confirm the rule. It covers errors, crashes,
   and feedback through `$user.geo`, and a trace's spans, which keep their own
   copy, through `$span.sentry_tags`. Sentry stored no location with logs as of
   2026-12-23. Events from before the rule keep theirs.
7. Optionally write `docs/sentry-triage.md`, which the skills read for the
   project's own triage knowledge: how a release maps to a commit, what its
   attachments and logs hold and how to read them, other evidence such as a
   server's journal, tags worth distributing, known test reports and
   reporting checks that are no defect, and privacy rules beyond the shared
   ones.

## Helpers

| Helper | Reads |
| --- | --- |
| `resolve_sentry_reference.py` | The error issue or feedback item that a reference names, or the audit log's record of its deletion |
| `find_tracking_issues.py` | The GitHub issues that track Sentry items, which the intake and commands match the same way |
| `fetch_issue_bundle.py` | An error issue, representative field events, counts, and tag distributions |
| `fetch_feedback_bundle.py` | A feedback item, its event, activity, notes, and every attachment |
| `show_event.py` | An event that either fetch helper saved, of which it prints the whole stack and every breadcrumb |
| `download_event_attachments.py` | An event's attachment list, and the attachments named |
| `search_related_errors.py` | Error events across the projects in a window, or near a feedback submission |
| `summarize_metrickit_diagnostic.py` | The raw MetricKit diagnostic a MetricKit event attaches, the app's dSYM for it in the app's project, which the release commands upload, and the event's JSON, whose stacks name system frames |
| `close_sentry_issue.py` | The closeout, the one helper that changes Sentry: it resolves or archives an item and reads it back |

Each helper that saves evidence writes it to a fresh path the caller names,
and `download_event_attachments.py` also to a directory that an earlier
download completed. Keep those paths outside the repository: they hold Sentry
data, which can identify people.

## Response contracts

`sentry api <endpoint> --json` returns an envelope with an integer `status`, a
`statusText`, and a `body`. The helpers accept only a 2xx status and a body
of the expected shape, and name the endpoint, never the response, when either
is wrong. An attachment downloads without that envelope and keeps its bytes,
except one Sentry serves as JSON, such as a raw MetricKit diagnostic, which the
CLI prints again: indented, with integers beyond 2^53 rounded.
`sentry issue view`, `issue events`, `issue list`, and `explore` print their
own JSON, which the helpers check before use.

Events tagged `diagnostic-run` come from controlled probes, never the field:
the intake doesn't track them, the triage commands don't list them, and
`fetch_issue_bundle.py` leaves them out of its events, counts, and tag
distributions unless asked. An error that only probes regressed gets its
resolution back from the intake instead of an issue.

Optional evidence, such as counts, tag distributions, activities, and notes,
prints a warning when Sentry can't give it, and its file is left out: a
missing file never means zero. An empty list Sentry did give is saved and
shown as empty.

Sentry [drops events](https://docs.sentry.io/security-legal-pii/security/data-retention-periods/)
and their attachments after 30 days on its Developer plan, but keeps their
issue or feedback item until about 90 days after its last event. In between,
Sentry gives the item no `lastSeen`, counts no users, and lists no events for
it, and the fetch helpers say that its events expired and save the rest.

Only `https://sentry.io` serves the audit log, which records deletions. The CLI
sends a relative `organizations/` path to the organization's region host, which
answers 404, so `resolve_sentry_reference.py` gives the log's whole URL.

## Tests

Project Starter's `bundles/ios-app/tests` runs the intake, commands, and
helpers in a fixture adopter against fake `sentry`, `gh`, `claude`, and
`atos` commands, a fake Sentry API, and synthetic MetricKit diagnostics.
Never copy real Sentry fields, feedback, or attachment bytes, such as a
person's MetricKit diagnostic, into fixtures.
