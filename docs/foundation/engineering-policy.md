---
status: current
---

# Engineering policy

Shared engineering rules for projects built on Project Starter. A project's
own instructions and pages take precedence over this policy and the managed
`AGENTS.md` block wherever they differ, stricter or looser, so a project can
set its own edge cases.

## Third-party dependencies

Prefer the standard library, platform APIs, and small implementations the
project can own. Add a dependency when its concrete benefits outweigh its
costs. Compare it with the smallest complete owned implementation, including
validation, edge cases, security, maintenance, upgrades, and the packages it
brings. Avoiding initial work is not enough reason on its own. Apply this
through ordinary technical judgment, not an approval step, and preserve
existing stack choices.

## Test-driven development

Regression fixes and functional changes need automated tests of the changed
behavior. Extend or replace an existing test before adding one, and add one
only for a distinct break that no other test would catch. Use red-green TDD
when practical:

1. **Red:** write or update a focused test and confirm it fails for the
   expected reason. A setup error or a run with no tests does not count.
2. **Green:** make the smallest change that passes it.
3. **Refactor** with the tests passing, then run the relevant checks.

A test that passes both before and after the change does not demonstrate it.
When testing first is impractical, say why, keep automated coverage, and
report what was verified. Documentation-only edits need document checks, not
new behavior tests.

Test through external surfaces: user-visible outcomes, public interfaces, and
interactions with external systems. Do not call private helpers, assert
internal structure or incidental call order, or add production APIs only for
tests. Put fakes at operating-system, network, storage, and service boundaries
so the project's own logic runs.

### Test cost and coverage

Use the cheapest test level that establishes the behavior. Prepare
prerequisites through fixtures or public interfaces when setup is not under
test, and keep end-to-end tests for complete journeys and behavior that
depends on the real interaction surface. Moving a slow case must keep
equivalent evidence.

Delete each test that a change makes redundant. A change may also delete one
whose break is too minor to justify its cost, if it says what would now go
unnoticed.

Measure representative runs before and after test-performance work, and
report failed or retried runs separately. Parallelize only after giving shared
files, processes, and data clear ownership and validating independence. Keep
sequential execution where interference remains, and never hide failures with
retries or weaker assertions.

## File organization

Keep each file focused on one responsibility or feature area. About 1,000
lines is a review threshold for hand-written source, tests, and styles, not a
cap. Extract a cohesive area when that improves clarity. Do not compress
formatting, create numbered fragments, or move unrelated code into a new
catch-all file to meet a count. Generated and external files are exempt.

### Markdown pages

Keep each memory, docs, or other hand-written page focused on one topic or
reader task. Split a page when it mixes independent topics or readers must
scan unrelated material, not because of its length. Move complete topics into
descriptively named pages, leave a short overview and links, and update
indexes and incoming links. Keep each rule or decision in one authoritative
place with its reasons, evidence, dates, and status, across repositories too:
for a system another repository owns, link to that repository's page rather
than restating its facts. Keep indexes and automatically loaded instructions
short and link to details. Preserve generated and tool-managed formats.

## Validation checkout isolation

Builds, static analysis, formatting, and tests discover project sources only
in the active checkout. Exclude nested worktrees, temporary copies, and
unrelated output, and include required generated inputs explicitly; Git ignore
rules alone do not establish this boundary. Keep mutable test data, services,
and build output separate between concurrent checkouts. Share only immutable
caches that the tool supports sharing.

When changing discovery or caches, verify that errors in intended files are
still reported, that an unrelated checkout's invalid files are not, and that
fresh and warm caches behave after a checkout is added, changed, or removed.

## Runtime and toolchain versions

Use the latest stable release of each runtime, compiler, build tool, and
developer tool instead of pinning a version that someone must remember to
bump. For Node, that is the newest LTS line.

- Declare the minimum supported version in the stack's usual manifest, such
  as `"engines": {"node": ">=24"}`, and write `lts/*` (or the ecosystem's
  equivalent) in version files.
- Application commands reject only versions below that minimum, before
  installing, testing, building, or starting services. Report the version
  found, the minimum, and how to select a newer one.
- CI installs the latest stable release on every run, so a new release is
  tested without anyone asking. Set `check-latest: true` beside a range such
  as `3.x`, so the runner does not reuse an older release from its tool cache.
- For Node, CI resolves the newest LTS from nodejs.org's release index, the
  list version managers such as fnm and nvm read, and installs that exact
  version. Do not give `actions/setup-node` `lts/*`, directly or through a
  version file: it resolves that alias from the `actions/node-versions`
  manifest, which can mark a new LTS major days after nodejs.org does, and
  `check-latest` reads the same manifest. On 2026-11-01, four days after
  nodejs.org marked v26.13.0 LTS, `lts/*` still installed 24.22.2.

  The step reads the index once per job and retries any failure, HTTP errors
  included, for about a minute, pausing 1, 2, 4, 8, 16, then 32 seconds, so a
  short nodejs.org outage doesn't fail every job and its required checks;
  `--max-time` makes a hung attempt fail and retry too. curl writes the index
  to a file because it clears a file before each retry but can't clear a pipe,
  where a retry after a partial body would hand `jq` duplicated data.

  ```yaml
  - name: Find the newest Node LTS on nodejs.org
    id: node
    shell: bash
    run: |
      index="$RUNNER_TEMP/node-index.json"
      curl -fsSL --retry 6 --retry-all-errors --retry-max-time 60 --max-time 20 \
        -o "$index" https://nodejs.org/dist/index.json
      version=$(jq -er '[.[] | select(.lts) | .version | ltrimstr("v")] |
        max_by(split(".") | map(tonumber))' "$index")
      echo "version=$version" >> "$GITHUB_OUTPUT"
  - uses: actions/setup-node@v7
    with:
      node-version: ${{ steps.node.outputs.version }}
  ```
- Workflows reference GitHub Actions by major tag, such as
  `actions/checkout@v7`, not by commit SHA, and install CI tools at their
  latest version. Move to a new major tag when one ships. A job that holds
  deployment credentials pins each third-party action it runs to a commit
  SHA, with that reason in a comment beside the pin.
- Developer machines and servers update on a schedule that verifies the
  result and rolls back on failure.
- Pin a version only to work around a known incompatibility, and record the
  issue and the condition for removing the pin next to it.

Raise the minimum when the project starts relying on a newer release.
Application dependency lockfiles stay; this applies to runtimes and tools.
Keep document and foundation checks independent of application runtimes.

## Kinds of change

`~/AGENTS.md`'s Kinds of change says how text, development code, and
production code reach the default branch. Here, text needs
`bin/check --documents-only`, which the [pre-push hook](#pre-push-hook)
enforces, and a Project Starter sync takes the route [hosted CI](#hosted-ci)
describes. A project may set its own rule instead, for example to require a
pull request for a document that defines what its application may do, or to
allow direct pushes of production code.

## Checks

| Command | Runs |
| --- | --- |
| `bin/check --documents-only` | Managed-file hashes, document metadata, index coverage, local links, heading anchors, and the frontmatter fields Agent Skills runtimes read in each `.agents/skills/<name>/SKILL.md`. |
| `bin/check` | The documents-only checks, plus Python syntax, ShellCheck, and Git whitespace checks. ShellCheck lints `.envrc` and each `bin/` script whose shebang names `sh`, `bash`, `dash`, or `ksh`, in that dialect. |
| `bin/check --full` | The `bin/check` checks, then the project's executable `bin/check-application`, when present. |
| `bin/check --fetch-base` | No checks; in a GitHub Actions partial clone, it fetches what the whitespace checks read, as [hosted CI](#hosted-ci) describes. |

Put application typechecking, lint, tests, and builds in
`bin/check-application`. Only `--full` runs it, after the foundation checks
pass. Keep both routine modes free of application tools and package-manager
startup; they should finish well under a second on a small repository.

When Ctrl-C, a SIGTERM, or a closed terminal stops `bin/check --full`, it
waits up to 5 minutes for `bin/check-application` to clean up, such as to
delete a Simulator. Ctrl-C's SIGINT and a closed terminal's SIGHUP reach
both, and after any stop but Ctrl-C, `bin/check` sends
`bin/check-application` a SIGTERM too. By default, a SIGHUP or SIGTERM ends a
script at once, with no cleanup, and can leave the command it was running. So
a script that has something to clean up takes the first SIGINT, SIGTERM, or
SIGHUP as its stop and ignores later ones, which would cut the cleanup short.
It keeps ignoring a signal it was started with ignored, as `nohup` sets
SIGHUP. A shell script starts its last or only command with `exec`, so that
the command gets the signal.

A project's `.shellcheckrc` configures ShellCheck, such as
`external-sources=true` to follow the files its scripts source.

The whitespace checks read the checkout's own changes: staged changes, and
the working tree compared with where the branch left `origin`'s default
branch, so they catch errors already committed on the branch. Outside GitHub
Actions, the working tree includes untracked files that no ignore rule
covers, so a new file fails before it is added; in a GitHub Actions job,
untracked files are its own steps' output, which they skip. Before anything
is fetched or pushed, every commit counts. In [hosted CI](#hosted-ci), a pull
request's commits count from where it left its base branch, and a push's from
the commit it replaced. Content already on the default branch never fails
them. A clone without that history checks only uncommitted changes. Exempt a
file whose format needs such whitespace with `-whitespace` in
`.gitattributes`.

Choose checks by the change and its stage:

- Discussion, planning, and read-only work: none.
- Text: `bin/check --documents-only`, once per batch. The document checks
  read every tracked Markdown file, so a broken link or missing index entry
  that skips them fails the next unrelated change. A change of another kind
  that touches Markdown runs them too; every `bin/check` mode includes them.
- Project Starter syncs: none, unless one changes a bundle's
  [production or checked files](#project-starter-bundles).
- Development code: the checks that exercise it, such as the changed tests or
  the tool's own tests. Changes to tests as a whole, CI, hooks, or the checks
  themselves run `bin/check --full` locally.
- Edits to production code: the relevant application checks, run directly.
- Material uncertainty about what a change affects: `bin/check --full` locally.
- Merge or release of production code: a successful `bin/check --full` for the
  delivered code, from an enforced CI gate or, without one, run locally. A
  pending, skipped, or failed CI run does not count.

Batch edits before checking, and reuse a passing result until its inputs
change. Report focused and full results separately.

`bin/check --full` reuses a passing `bin/check-application` run on its own: when
the checkout has no uncommitted or untracked changes, and that run passed in
the last 12 hours for the same tree and environment (the platform, `python3`
and `node` versions, the packages in `.venv` and `node_modules`, and the
values of the variables below), it says which commit passed and skips the
application checks. A reused result counts as a successful `bin/check --full`
for that tree. Worktrees of a repository share the record, and
`bin/check --full --no-reuse` runs the application checks regardless. In
GitHub Actions, `bin/check --full` neither reuses nor records a pass, so a CI
result always comes from running the checks on its revision, even on a
self-hosted runner whose checkout keeps `.git` between jobs.

List in `checks.applicationEnvironment` in `.config/knowledge.json` each
environment variable that changes which application checks run or what runs
them, such as `["NVR_PYTHON"]` for a variable naming the Python that runs a
host's tests. A pass then stands only for runs where each listed variable has
the same value, or is unset as it was. The record keeps a digest, never the
values. Never list the whole environment or a variable that changes on every
run, such as a temporary path, since no pass would match.

### Pre-push hook

The managed `pre-push` hook enforces the document checks for text and the
manifest. When a push changes a Markdown file or `.project-starter.json`, it
runs `bin/check --documents-only` on each pushed revision in a disposable
clone, so uncommitted edits neither hide nor cause a failure, and Git refuses
the push when the check fails or cannot run. A new branch counts as changing
them when one of its commits that no remote-tracking branch holds does. Other
pushes skip it; their kind of change already runs `bin/check`.

Put a project's own pre-push checks in an executable
`bin/pre-push-application`. Once the document checks pass, the hook runs it
from the checkout root with Git's arguments, standard input, and
environment, and its failure refuses the push. When Ctrl-C or a closed
terminal stops the push, the hook gives that script 7 minutes to clean up. A
Python one runs `bin/check --full` with `run_with_cleanup()` from
`bin/_checks.py` and a limit of 6, `CLEANUP_SECONDS + 60`, since `bin/check`
gives `bin/check-application` 5: each must outlast the one it runs, or it
leaves that running. Git passes no stop on to its hook, so a SIGTERM to
`git push` alone leaves the hook and its checks running; send it to the
push's process group instead.

Never push past it with `git push --no-verify` to deliver pages that fail.
Bypass it only when the hook itself is broken, after
`bin/check --documents-only` passes on the pushed revision, and repair the
hook with `bin/doctor`.

### Hosted CI

CI runs `bin/check --full` for pull requests and pushes to the default
branch. Its triggers set `paths-ignore: ['**.md']`, so a change to Markdown
alone starts no hosted run; the local `bin/check --documents-only` that
[text](#kinds-of-change) passes before it is pushed checks it instead, and the
[pre-push hook](#pre-push-hook) enforces it. When
Markdown affects behavior, such as pages the application serves or tests
read, use a `paths` filter instead: `'**'`, then `'!**.md'`, then those
pages. A workflow skipped by a path filter reports no status, so do not make
it a required check.

Give `actions/checkout` `fetch-depth: 0` in each job that runs `bin/check` or
`bin/check --full`, so the [whitespace checks](#checks) can reach the commits
the run adds. In a pull request or push run, a checkout too shallow to reach
them fails those checks instead of passing without reading them.

A job whose checkout is a partial clone, which any `sparse-checkout` or
`filter` makes, leaves the files it didn't check out on GitHub, including the
base's version of the files the run changes. `bin/check` fetches none of
them, since `persist-credentials: false` leaves its step no token. Give such
a job a step that runs before the one that runs `bin/check`, under the same
conditions:

```yaml
- name: Fetch the base files the whitespace check reads
  env:
    GH_TOKEN: ${{ github.token }}
  run: bin/check --fetch-base
```

It fetches from `origin` only the base's version of each file the run
changes, leaving out paths the sparse checkout's patterns exclude, even one
where an earlier step writes a file, such as a `.env` for tests. A file the
run deletes adds no lines, so it fetches that file's base only when the run
also adds a file, for Git's rename detection to compare. It hands the token
to that one fetch without writing it to the checkout's config. The whitespace
checks then skip the excluded paths. Without the step, they fail with this
fix instead of asking for credentials. Outside such a checkout,
`bin/check --fetch-base` fetches nothing.

When hosted CI is unavailable rather than failed, as the `fix-ci` skill's
Unavailable hosted CI section defines, follow that skill. The local
equivalent of a job that runs `bin/check --full` is `bin/check --full` on the
exact revision being delivered, and its pass satisfies the merge or release
gate under [checks](#checks).

`.project-starter.json` records the hashes of managed files. Change those
files through Project Starter releases, or record an override with its reason;
checks skip overridden files. Exclude generated or externally owned docs with
deliberate `checks.exclude` patterns in `.config/knowledge.json`, never to
bypass failures in hand-written pages.

A Project Starter sync writes text and development code that Project
Starter's release checks already exercised, so unless it changes a bundle's
[production or checked files](#project-starter-bundles), it goes directly to
the default branch without further checks; the
[pre-push hook](#pre-push-hook) still checks the manifest and pages it
changes. With no manual follow-up, commit only the
synced files, with `[skip ci]` in the message, such as at the end of its
subject, so GitHub Actions starts no push workflows. End the message with any
`syncCommitTrailers` the project records, which `bin/sync` prints after the
sync, in its final trailer paragraph;
[deployment decisions](#deployment-decisions) says which projects record
them. Push from a checkout with no other unpushed commits. Never bypass
enforced branch protection.

## Deployment decisions

Documentation, agent instructions, comments, and other nonfunctional changes
need no deployment or release, nor does a Project Starter sync with no manual
follow-up and no [production files](#project-starter-bundles). Assess every
change since the last successful release, and when skipping, record the
reason and the last deployed revision. Deploy when behavior, dependencies,
assets, migrations, configuration, or operations change, when uncertain, or
when asked. A project that deploys on push documents its supported skip
mechanism and a manual override for edits a path filter cannot classify.

Where the deployment reads skip trailers from every commit since the last
deployment, as the `vps-service` bundle's does, assess only your own commit or
pull request, and record only the reason. Trailers on a pull request's last
commit must hold for all of it, since a squash merge may keep only those.
Without them, a Project Starter sync commit or a home guidance review's audit
commit can make the next push deploy. When a project starts deciding this way,
record them, mapping each name to a one-line value, as `syncCommitTrailers` in
`.project-starter.json` for sync commits, and in `~/bin/guidance-review`'s
`ADOPTER_SETTINGS` for audit commits, as `~/docs/guidance-review.md`
describes.

## Project Starter bundles

A project may enable Project Starter bundles, sets of managed files that
projects of one kind share, such as iOS apps. Enable one with Project
Starter's `bin/sync --bundle <name>` and remove one with
`--remove-bundle <name>`. `.project-starter.json` maps each enabled bundle
under `bundles` to its settings, such as an app's scheme, which its scripts
read through `bundle_settings` in `bin/_checks.py` and name when one is
missing. Settings are tracked, so keep secrets out of them; a setting may
name an untracked file that holds them. A bundle may also add lines to the
managed `.gitignore` block, under a comment naming it; when sync names lines
it adds, remove the project's own lines that they cover. It may also share
rules for agents, in a managed block of the `AGENTS.md` that its settings
place; add the project's own rules after the block, with each deliberate
exception and its reason. Link each page a
bundle syncs under `docs/`, such as `vps-service`'s
`docs/vps-service/README.md`, from `docs/README.md` or a README index it
links, as `bin/check` requires, and remove the link with the bundle. Improve
a bundle's files and lines in Project Starter, as with every managed file.

The manifest lists under `production` the bundle files that run in
production or ship inside the application. They are production code: when
`bin/sync` lists any under `production`, deliver that sync as the project
delivers production code, with `bin/check --full` and its deployment rules,
never as a `[skip ci]` commit with `syncCommitTrailers`.

It lists under `checked` the bundle files that run nowhere in production but
decide whether the project's checks pass, and whose change makes those checks
run again rather than reuse an earlier pass, such as `ios-app`'s
`.swift-format` and check scripts. When `bin/sync` lists any under `checked`,
commit the synced files without `[skip ci]`, ending the message with
`syncCommitTrailers`, run `bin/check --full`, commit any fix it needs, push,
and confirm CI; deliver a fix to production code, such as reformatted Swift
files, with the sync's commit as the project delivers production code.
