---
name: analyze-sentry-feedback
description: >-
  Diagnose one Sentry feedback item sent from this app and record sanitized
  findings in its GitHub tracking issue through closeout. Use for a Sentry
  feedback URL, a <project>:<id> slug, or a numeric ID; to investigate
  feedback, listing unresolved items when given none; or when fix-issue meets
  its prerequisite marker.
disable-model-invocation: false
argument-hint: "[feedback-url|project:id|id] [notes]"
---

# Analyze Sentry Feedback

Diagnose what someone ran into, its most likely cause, and the best fix or
next step, and track the result in one GitHub issue. The app sends feedback
to the Sentry organization and projects that `sentryOrg` and
`sentryProjects` name under `bundles.ios-app` in `.project-starter.json`, as
a feedback issue whose one event carries the message and any attachments,
such as screenshots and log tails.

Read the `track-sentry-findings` skill first and follow it throughout. Also
read `docs/sentry-triage.md` when it exists: the project's own triage
knowledge, such as what its feedback attaches and how to read it, which
governs wherever it says more. Beyond those:

- Treat user notes as scope, constraints, or hypotheses to test, not evidence.
- Read production hosts only, never change them.

## `fix-issue` prerequisite contract

This skill may serve as a `fix-issue` prerequisite through the marker
`<!-- fix-issue-prerequisite: analyze-sentry-feedback <project>:<numeric-id> -->`,
whose argument is the slug. Beyond the authenticated user, it trusts markers
only from `github-actions[bot]`, the daily intake workflow's login:

<!-- fix-issue-trusted-marker-author: github-actions[bot] -->

A complete block from `<!-- analyze-sentry-feedback-findings:start -->`
through `<!-- analyze-sentry-feedback-findings:end -->` in the issue body is
the completion signal.

## Helpers

Run the helpers in `.agents/scripts/sentry-cli/` from the repository root.
Read their [contracts](../../scripts/sentry-cli/README.md) only when a
helper's output or failure needs explaining.

## Step 0: No reference given? List unresolved feedback

When invoked with no feedback reference, and none is obvious from the
conversation, list the unresolved feedback with `bin/snfeedback --list`
instead of asking for one, and let the user choose a row. Treat anything
typed alongside the pick as triage notes. If nothing is unresolved, say so and
stop.

## Step 1: Resolve the reference

Read the numeric ID, after the colon in a slug or a feedback URL's
`feedbackSlug=` value, with
`sentry issue view <org>/<numeric-id> --fresh --json --fields id,shortId,project,issueCategory,permalink,status,substatus`.
Stop unless its project is one of `sentryProjects` and its `issueCategory` is
`feedback`; an error issue belongs to `analyze-sentry-issue`. Tell the user
the slug and short ID in one line before fetching evidence, and echo any
notes.

If Sentry cannot find the feedback, look for its deletion:

```sh
sentry api 'https://sentry.io/api/0/organizations/<org>/audit-logs/?event=issue.delete&per_page=100' |
  jq -c '.rows[] | select(.targetObject == <numeric-id>) | {dateCreated, note}'
```

No output means that no deletion is on record, so it most likely expired, as
an item does about 90 days after its last event; an error says nothing either
way. Report which, then continue from the GitHub history alone.

Feedback that Sentry finds can still have outlived its event, which expires
sooner, after 30 days on Sentry's Developer plan. Step 3's fetch then says so
and saves what remains: the message, release, activity, and notes, without
attachments, breadcrumbs, a user ID, or errors near the report. Report the
event as expired, not the feedback as gone, and diagnose from those and the
GitHub history.

## Step 2: Find the tracking issue and history

Review the tracking history as `track-sentry-findings` describes, listing the
tracking issues with `find_tracking_issues.py --feedback <numeric-id>`. The
intake titles its placeholder `Triage Sentry feedback <shortId>`. Search
earlier issues with
`gh issue list --state all --search 'label:sentry-feedback,sentry-issue <symptom>'`.

## Step 3: Fetch the evidence

### The feedback

Fetch it and its attachments into the triage's working directory, `<dir>`,
with `fetch_feedback_bundle.py <slug> --out <dir>/bundle`, and show the user
its summary as a short private header. Its breadcrumbs show the screens and
taps just before the report, and requests only where the app records them:
`no requests recorded` says nothing of how any went. From the event's JSON,
also read the device and OS contexts and the user ID, which shows only that the
app set one, not that the person was signed in. Read the owner's notes in
`notes.json` and Sentry's activity, such as a spam flag, in `activities.json`,
in time order.

### Attachments

View each screenshot for the screen and state the message describes, and
read the logs around the submission as `docs/sentry-triage.md` describes. No
attachments at all, unless the event expired, means the person sent none and
the app had nothing to attach; say so. The app writes and uploads these files
and Sentry only carries them, so a log that is missing, empty, or ends far
from the submission reflects the app's logging or attachment behavior, where
any fix belongs; say how it limits the timeline.

### Build and known fixes

Find the release's build commit, from the event's commit tag or as
`docs/sentry-triage.md` maps a release to one, and test it against any fix
that resembles the feedback with
`git merge-base --is-ancestor <fix-commit> <build-commit>`, stating each
result: a build that contains the fix means the fix is incomplete. Look
through what has shipped since the build for a later change that already
fixes or alters what the person saw.

### Errors near the feedback

People usually write right after something goes wrong. List their errors
near the submission with
`search_related_errors.py --bundle <dir>/bundle --out <dir>/related.json`;
several distinct errors just before a report usually mean one failure with
several symptoms. Follow them into the project's other evidence, such as a
server's journal, as `docs/sentry-triage.md` describes. Read each related
issue only far enough to connect it to the feedback, and find its tracking
issue with `find_tracking_issues.py --issue <id> ...`; its own diagnosis
belongs to `analyze-sentry-issue`.

## Step 4: Trace the behavior

Decide what the feedback is: a defect, a request for something new, or
confusion about how the app is meant to work. Trace the screen and action
that the message, screenshots, and logs point to through the current
codebase, down to any server code behind it, and check the product docs
before calling intended behavior a defect. Spam, or a test report sent on
purpose, such as one `docs/sentry-triage.md` describes, is no one's report:
record that, and close its issue as `track-sentry-findings` closes a stale
build's.

## Step 5: Synthesize

Give the user one private report, which may carry the reporter's details.
Lead with what the person experienced, quoting the message verbatim and any
triage notes, then the evidence with a short timeline in PT, the verdict, and
the recommendation. Weigh the evidence roughly in this order, naming any
disagreement between sources instead of silently picking one: the triage
notes, unless the evidence flatly contradicts them; prior conclusions and
shipped fixes from Step 2; Sentry notes added after the report; the person's
errors near the report, same-user before release-wide; failed requests and
any server evidence; the logs' timeline; the screenshots; and the message
itself, which frames the experience but is often imprecise about cause.
Include:

- What kind of feedback it is, the inferred root cause, confidence, and what
  would raise confidence.
- Material alternatives and why the evidence favors or rejects them.
- A code, operational, product, or monitor/defer recommendation with the
  relevant files, functions, and regression tests.
- Open questions only when their answers could change the decision.

## Step 6: Track the findings in GitHub

Track the findings as `track-sentry-findings` describes, in this repository
with the `sentry-feedback` label. Beyond the shared labels, keep the labels
that `sentryLabels` gives the feedback's project, and those
`docs/sentry-triage.md` asks for. A request for something new, or a report of
behavior that works as designed, waits on the owner's product choice: record
it under the body's `## Open questions` heading, write any proposal as an
option, never as a decision, and close the issue only on the owner's
disposition.

Keep the exact marker `<!-- sentry-feedback:<project>:<numeric-id> -->`, by
which the intake, `bin/snfeedback`, and later runs find the issue. A new
issue uses this body shape; an intake issue keeps its own lines in place of
the first two.

```markdown
<!-- sentry-feedback:<project>:<numeric-id> -->
This issue tracks [Sentry feedback `<shortId>`](<permalink>) (`<project>:<numeric-id>`).

<!-- analyze-sentry-feedback-findings:start -->
## Findings

- **Reported behavior:** <paraphrase without names, titles, or quotes>
- **Kind:** <defect, request, or expected behavior>
<the shared findings fields>

## Sentry record

- **Feedback:** sent <PT date> from build `<release>` (commit `<commit>`), <only where the app has accounts: signed in or signed out>; <attachment kinds and counts, or "none">
- **Screen:** <the screen and its interface state, without content>
- **Related Sentry issues:** <for each, the linked short ID, sanitized title, exception, top in-app frames, and tracking issue; or "None">

<the shared resolution sections>

## Sentry closeout

- When this issue's work is done, or it closes without a fix, resolve
  [Sentry feedback `<shortId>`](<permalink>) (numeric issue ID `<numeric-id>`)
  with `.agents/scripts/sentry-cli/close_sentry_issue.py <numeric-id> --resolve`,
  which fails unless Sentry recorded the resolution. Never delete it.
- <one bullet per related Sentry issue that this work fixes and no other open
  tracking issue covers> Also close [Sentry issue `<related shortId>`](<related permalink>)
  (numeric issue ID `<related numeric-id>`) with
  `.agents/scripts/sentry-cli/close_sentry_issue.py <related numeric-id>` and
  the mode that fits: <in the app's project, the first of `sentryProjects`>
  `--commit <merge-commit-sha>` when a merged commit fixes it, `--next` when
  no commit does, <in a service's project, instead of those two> `--resolve`
  once any fix is deployed, or `--archive` when it is accepted as expected
  behavior.
<the shared closeout handoff>

What the person wrote and showed stays in Sentry.
<!-- analyze-sentry-feedback-findings:end -->
```

### Privacy

Beyond what `track-sentry-findings` keeps out of GitHub and committed files,
keep out anything that could identify a person or show what they wrote, saw,
or did:

- The message closely reworded, and Sentry's generated title, summary, or
  category tags for it.
- Anything screenshots show beyond the screen and its interface state, such
  as names, photos, and what people wrote.
- Usernames and session IDs, and the titles, people, or pages they acted on,
  including route values such as a username or ID.
- Error messages and breadcrumbs as recorded, which can quote failing values or
  what people typed.
- Location, which Sentry may add from the connection, device models, and
  anything else that singles out one of a few people's devices, such as an
  unusual OS build.
- Host addresses.

Describe the report by its screen and action, such as "a comment would not
post from a detail page", and also by route patterns, log messages and field
names, error codes, and event names.
