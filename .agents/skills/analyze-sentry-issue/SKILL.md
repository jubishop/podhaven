---
name: analyze-sentry-issue
description: >-
  Diagnose one of this app's Sentry error issues and record sanitized findings
  in its GitHub tracking issue through closeout. Use for a Sentry issue URL, a
  short ID, or a numeric ID; to find what caused a Sentry error, listing
  unresolved issues when given none; or when fix-issue meets its prerequisite
  marker.
disable-model-invocation: false
argument-hint: "[issue-url|short-id|id] [notes]"
---

# Analyze Sentry Issue

Diagnose what failed, who it affects, its most likely cause, and the best fix
or mitigation, and track the result in one GitHub issue. The app reports to
the Sentry organization and projects that `sentryOrg` and `sentryProjects`
name under `bundles.ios-app` in `.project-starter.json`. Use
`analyze-sentry-feedback` for Sentry feedback.

Read the `track-sentry-findings` skill first and follow it throughout: it
holds the rules this skill shares with the other Sentry analysis skills, the
tracking review Step 2 runs, and the GitHub tracking Step 6 hands off to.
Also read `docs/sentry-triage.md` when it exists: the project's own triage
knowledge, which governs wherever it says more. Beyond those:

- Treat user notes as scope, constraints, or hypotheses to test, not evidence.
- Read production hosts only, never change them.

## `fix-issue` prerequisite contract

This skill may serve as a `fix-issue` prerequisite through the marker
`<!-- fix-issue-prerequisite: analyze-sentry-issue <numeric-id> -->`, whose
argument is the numeric Sentry issue ID. Beyond the authenticated user, it
trusts markers only from `github-actions[bot]`, the daily intake workflow's
login:

<!-- fix-issue-trusted-marker-author: github-actions[bot] -->

A complete block from `<!-- analyze-sentry-issue-findings:start -->` through
`<!-- analyze-sentry-issue-findings:end -->` in the issue body is the
completion signal.

## Helpers

Run the helpers in `.agents/scripts/sentry-cli/` from the repository root.
Read their [contracts](../../scripts/sentry-cli/README.md) only when a
helper's output or failure needs explaining.

## Step 0: No reference given? List unresolved issues

When invoked with no issue reference, and none is obvious from the
conversation, list the unresolved issues with `bin/snissue --list` instead of
asking for one, and let the user choose a row. Treat anything typed alongside
the pick as triage notes. If nothing is unresolved, say so and stop.

## Step 1: Resolve the reference

Resolve the reference, the short ID or numeric ID given or the numeric ID in a
URL's path, to the numeric ID, short ID, project, permalink, status, and
substatus with
`sentry issue view <org>/<reference> --fresh --json --fields id,shortId,project,issueCategory,permalink,status,substatus`.
Stop unless the project is one of `sentryProjects`. Tell the user the short ID
and numeric ID in one line before fetching evidence, and echo any notes.

If Sentry cannot find the issue, look for its deletion:

```sh
sentry api 'https://sentry.io/api/0/organizations/<org>/audit-logs/?event=issue.delete&per_page=100' |
  jq -c '.rows[] | select(.targetObject == <numeric-id>) | {dateCreated, note}'
```

No output means that no deletion is on record, so it most likely expired, as
an item does about 90 days after its last event; an error says nothing either
way. Report which, then continue from the GitHub history alone.

An issue that Sentry finds can still have outlived its events, which expire
sooner, after 30 days on Sentry's Developer plan. Step 3's fetch then says so
and saves what remains: the title and exception, lifetime event count, first
and last release, and activity. Report the events as expired and the user
count as unknown, not the issue as gone, and diagnose from those and the
GitHub history.

## Step 2: Find the tracking issue and history

Review the tracking history as `track-sentry-findings` describes, listing the
tracking issues with `find_tracking_issues.py --issue <numeric-id>`. The
intake titles its placeholder `Triage Sentry issue <shortId>` or
`Triage recurrence of Sentry issue <shortId>`. Search for the same failure
under other IDs with
`gh issue list --state all --search 'label:sentry-issue,sentry-feedback <terms>'`.

## Step 3: Fetch the evidence

Fetch the issue into the triage's working directory, `<dir>`, with
`fetch_issue_bundle.py <reference> --out <dir>/issue`. Apply an
`--event-query` only when the user scoped the investigation, and never treat
an empty filtered result as a representative sample.

Events tagged `diagnostic-run` come from controlled probes, so they are never
evidence of field failures or impact. Judge impact from the helper's field
events, counts, and distributions, not from Sentry's own totals and pages,
which include probes, and distribute any other tag the diagnosis depends on
with `--tag`.

The summary digests each event's build, app and device state, exceptions,
stacks, app-specific contexts, and breadcrumbs, so open an event's JSON only
for what that leaves out. Fetch enough events, with `--events`, to explain
meaningful variation across time, build, device, OS, or other dominant
clusters, and judge from the distributions and events whether the issue is
isolated, recurring, or regressing. When a linked trace could change the
diagnosis, fetch its span context with `--spans` and analyze only the relevant
path; otherwise don't imply that the full trace was analyzed. List an event's
attachments with `download_event_attachments.py` before downloading any, and
download only those that can affect the diagnosis.

A MetricKit event, with the mechanism `mx_hang_diagnostic`,
`mx_cpu_exception`, `mx_disk_write_exception`, `MXCrashDiagnostic`, or
`mx_memory_exception`, attaches iOS's raw diagnostic, such as
`DiagnosticReport.json` or `MXDiagnosticPayload.json`, which keeps the whole
call tree that Sentry cuts to 250 frames. Download it and summarize it with
`summarize_metrickit_diagnostic.py`, which symbolicates the app's frames from
its dSYM in Sentry. For a hang, read the main thread first, the one whose
heaviest path starts in `dyld`, whichever thread MetricKit attributes; for a
crash or memory exception, read the attributed thread first, whose heaviest
path ends at the frame that was running. When the summary shows offsets
alone, record the reason it gives, and never guess a function from an offset;
when the event has no raw diagnostic, record that and read the stack in its
JSON. One from an earlier run carries no user unless the app sets one, as the
project's Sentry docs then say. Without one, its issue's user count, often 0,
says nothing of how many people it reached.

In an app that sets AppTelemetry's `crashText: .drop`, a crash has no exception
reason, user info, or bad address, and MetricKit's report of one no raw
diagnostic, by design. A stack address of zero, a hang's included, then shows
only that no loaded code was at the real address, not that code called a null
pointer. The package's
[crash text decision](../../../Packages/AppTelemetry/README.md#decisions) gives
the rest.

Follow the failure into the project's other evidence, such as its logs,
attachments, or a server's journal, as `docs/sentry-triage.md` describes.

## Step 4: Trace the failure

Trace the failure through the current codebase: the implicated data flow,
assumptions, nearby callers, recent history, similar patterns, and existing
tests. If an event does not match the current tree, explain the drift from
stable symbol names and history.

For a recurrence, or a failure that resembles a known fix, find each event's
build commit, from its commit tag or as `docs/sentry-triage.md` maps a
release to one, and test it against the earlier fix with
`git merge-base --is-ancestor <fix-commit> <build-commit>`, stating each
result: an event from a build that contains the fix means the fix is
incomplete.

## Step 5: Synthesize

Lead with what failed and who it affects, then the direct observations from
representative events, other evidence, and the code, the prior analysis from
Step 2, and for a recurrence, the stale-build or incomplete-fix verdict.
Include:

- The inferred root cause, confidence, and what would raise confidence.
- Material alternatives and why the evidence favors or rejects them.
- A code, operational, or monitor/defer recommendation with the relevant files,
  functions, and regression tests.
- Open questions only when their answers could change the decision.

If evidence sources disagree or correlation fails, say so directly.

## Step 6: Track the findings in GitHub

Track the findings as `track-sentry-findings` describes, in this repository
with the `sentry-issue` label. Beyond the shared labels, keep the labels that
`sentryLabels` gives the issue's project, and those `docs/sentry-triage.md`
asks for. Keep the exact marker `<!-- sentry-issue:<numeric-id> -->`, by
which the intake, `bin/snissue`, and later runs find the issue, and use this
body shape:

```markdown
<!-- sentry-issue:<numeric-id> -->
This issue tracks [Sentry issue `<shortId>`](<permalink>) (numeric issue ID `<numeric-id>`) in `<project>`.

<!-- analyze-sentry-issue-findings:start -->
## Findings

- **Observed vs. expected:** <sanitized behavior>
- **Affected scope:** <builds, environments, user and device counts, frequency>
<the shared findings fields>

## Sentry record

- **Title:** <sanitized Sentry issue title>
- **Exception:** <type and mechanism>
- **Top in-app frames:** <symbolicated function names>
- **Seen:** <first and last seen in PT; field event and user counts>
- **Builds:** <releases and their commits; environments>
- **OS:** <affected versions, or "Not applicable" for a server>

<the shared resolution sections>

## Sentry closeout

- When this issue's work is done, or it closes without a fix, close
  [Sentry issue `<shortId>`](<permalink>) (numeric issue ID `<numeric-id>`)
  with `.agents/scripts/sentry-cli/close_sentry_issue.py <numeric-id>` and the
  mode that fits, which fails unless Sentry recorded the closure:
  - <only in the app's project, the first of `sentryProjects`>
    `--commit <merge-commit-sha>` when a merged commit fixes it.
  - <only in the app's project> `--next` when it closes without a fix commit,
    such as a stale-build recurrence.
  - <in a service's project, instead of those two> `--resolve` once any fix is
    deployed, so its next failure reopens it.
  - `--archive` when the error is accepted as expected behavior.
<the shared closeout handoff>
<!-- analyze-sentry-issue-findings:end -->
```

### Privacy

Beyond what `track-sentry-findings` keeps out of GitHub and committed files,
keep out anything that could identify a person or show what they did:

- Usernames, and the titles, people, or pages they acted on, including route
  values such as a username or ID.
- Error messages and breadcrumbs as recorded, which can quote failing values or
  what people typed.
- Device models and anything else that singles out one of a few people's
  devices, such as an unusual model or OS build.
- Host addresses.

Describe the failure also by route patterns such as `/people/:username`,
error codes, and event and field names.
