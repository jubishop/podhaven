#!/usr/bin/env python3
"""Close a Sentry error issue or feedback item once its tracking work is done, then read it back.

ISSUE_ID is the numeric Sentry issue ID, in a project that .project-starter.json's bundles.ios-app lists. Give
exactly one mode; it fails unless Sentry recorded the closure the mode makes:

  --commit SHA       A merged commit, given as its full SHA, fixes the app's error in the app itself: resolve the issue
                     in it, so only builds that contain the fix regress it. Sentry holds back every later event, from
                     any build, until a release lists the commit. When a release already contains the commit, Sentry
                     records the first such release instead, which the issue's newest resolution activity must attribute
                     to the commit. If Sentry rejects the commit, such as one it hasn't received, the issue is resolved
                     in the next release, and it says so. Never give a service's commit: no app build contains it, but
                     the app's next release lists it, and then the failure stays hidden on every older build.
                     Never for a shared hang: see --release.
  --release VERSION  Resolve the issue in that Sentry release, so only it and later releases regress it. For a
                     stale-build recurrence, give the first release that contains the earlier fix, whether or not Sentry
                     lists the fix's commit in it. A hang that fetch_issue_bundle.py calls a shared issue takes only
                     this mode, whatever the verdict, with the release now in the App Store, or before there is one, the
                     newest its testers have: a later release, --commit, --next, or --archive would hide unrelated hangs
                     that join the issue.
  --next             The work on the app's error closes with no fix at all: resolve the issue in the next release, so no
                     event from the newest release Sentry knows regresses it.
  --archive          The error is accepted as expected behavior: archive the issue until it escalates, so the daily
                     intake ignores it. Never for a shared hang: see --release.
  --resolve          Resolve the issue plainly, so its next event regresses it: a service's error, once any fix is
                     deployed; the app's error that a service's fix ends, once that is deployed; or a feedback item
                     whose work is done, which gets no later events.

--commit and --next work only in the app's project, which sentryProjects must list first. In a service's, they could
keep a failure that comes back resolved: only the app's releases list commits, and the service's newest release can be
the one still running. The commit's repository is the GitHub repository, GH_REPO or else the one origin names, as
Sentry's GitHub integration names it.

An issue already resolved plainly with --resolve, archived until it escalates with --archive, or resolved in a release
with --next, which a later one would only loosen, gets only the readback. Otherwise every mode but --archive reopens
the issue first: until then, Sentry keeps an earlier resolution, and the link to a commit whose message named the
issue, which holds back later events as --commit does.
"""

import argparse
from pathlib import Path
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "bin"))
import _sentry  # noqa: E402
from _sentry import NUMERIC_ID, Failure  # noqa: E402

COMMIT = re.compile(r"[0-9a-f]{40}")
VERSION = re.compile(r"[^@\s/-][^\s/]*")
STATUS_CHANGES = {"set_resolved", "set_resolved_in_release", "set_resolved_in_commit", "set_resolved_by_age",
                  "set_unresolved", "set_regression", "set_ignored"}
ARCHIVED = "archived_until_escalating"
GUARDS = ("inCommit", "inRelease", "inNextRelease")  # The statusDetails of a resolution that later events may not end.


def read(config, issue_id):
    """Return the issue's project, status, substatus, resolving commit and release, each "" for none, and whether it
    is resolved plainly."""
    issue = _sentry.issue_view(config, issue_id)
    details = issue.get("statusDetails") if isinstance(issue.get("statusDetails"), dict) else {}
    commit = details.get("inCommit") if isinstance(details.get("inCommit"), dict) else {}
    release = details.get("inRelease")
    plain = issue.get("status") == "resolved" and not any(details.get(guard) for guard in GUARDS)
    return (issue["project"]["slug"], issue.get("status"), issue.get("substatus"), commit.get("id") or "",
            release if isinstance(release, str) else "", plain)


def last_commit_resolution(config, issue_id):
    """Return the commit that the issue's newest status change resolved it in, or "" when it was no such change."""
    rows = _sentry.api(f"organizations/{config.org}/issues/{issue_id}/activities/", "activity")["activity"]
    latest = next((row for row in rows if row.get("type") in STATUS_CHANGES), {})
    if latest.get("type") != "set_resolved_in_commit":
        return ""
    data = latest.get("data") if isinstance(latest.get("data"), dict) else {}
    commit = data.get("commit") if isinstance(data.get("commit"), dict) else {}
    return commit.get("id") or ""


def main():
    parser = argparse.ArgumentParser(prog="close_sentry_issue.py", description=__doc__.split("\n\n")[0],
                                     epilog=__doc__.split("\n\n", 1)[1],
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("issue_id", metavar="ISSUE_ID")
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--commit", metavar="SHA")
    mode.add_argument("--release", metavar="VERSION")
    for name in ("next", "archive", "resolve"):
        mode.add_argument("--" + name, action="store_true")
    args = parser.parse_args()
    if not NUMERIC_ID.fullmatch(args.issue_id):
        parser.error("give the numeric Sentry issue ID")
    if args.commit is not None and not COMMIT.fullmatch(args.commit):
        parser.error("--commit needs the full 40-character lowercase commit SHA")
    if args.release is not None and not VERSION.fullmatch(args.release):
        parser.error("--release needs a version without spaces or slashes that starts with neither @ nor -")

    config = _sentry.settings()
    repository = _sentry.repository() if args.commit else None
    _sentry.require_auth()
    issue_id, target = args.issue_id, f"{config.org}/{args.issue_id}"
    project, status, substatus, commit, release, plain = read(config, issue_id)
    if (args.commit or args.next) and project != config.projects[0]:
        raise Failure(f"{'--commit' if args.commit else '--next'} fits only the app's project, {config.projects[0]}, "
                      f"the first of sentryProjects: in {project}, it could keep a failure that comes back resolved. "
                      f"Close Sentry issue {issue_id} with --resolve once any fix is deployed, or with --archive to "
                      "accept the error as expected behavior.")
    if args.archive and (status, substatus) == ("ignored", ARCHIVED):
        print(f"Sentry issue {issue_id} was already archived until it escalates.")
        return 0
    if args.resolve and plain:
        print(f"Sentry issue {issue_id} was already resolved.")
        return 0
    if args.next and status == "resolved" and not plain and not commit:
        print(f"Sentry issue {issue_id} was already resolved in "
              + (f"release {release}." if release else "the next release."))
        return 0
    # Even an unresolved issue, which doesn't show whether a commit named it.
    if not args.archive:
        _sentry.sentry("issue", "unresolve", target)

    rejected = False
    if args.commit:
        try:
            _sentry.sentry("issue", "resolve", target, "--in", f"@commit:{repository}@{args.commit}")
        except Failure:
            print(f"Sentry rejected commit {args.commit}; resolving in the next release instead.", file=sys.stderr)
            rejected = True
            _sentry.sentry("issue", "resolve", target, "--in", "@next")
    elif args.release:
        _sentry.sentry("issue", "resolve", target, "--in", args.release)
    elif args.next:
        _sentry.sentry("issue", "resolve", target, "--in", "@next")
    elif args.archive:
        _sentry.sentry("issue", "archive", target, "--until", "auto")
    else:
        _sentry.sentry("issue", "resolve", target)

    _, status, substatus, commit, release, plain = read(config, issue_id)
    expected_commit = args.commit if args.commit and not rejected else ""
    first_release = ""
    if expected_commit and status == "resolved" and commit != expected_commit and release:
        if last_commit_resolution(config, issue_id) == expected_commit:
            first_release = release
    if (status != ("ignored" if args.archive else "resolved") or (args.archive and substatus != ARCHIVED)
            or (expected_commit and commit != expected_commit and not first_release)
            or (args.release and release != args.release) or (args.resolve and not plain)
            or ((args.next or rejected) and (plain or commit))):
        raise Failure(f"Sentry did not record the closure: issue {issue_id} reads status {status}"
                      + (f" ({substatus})" if substatus else "") + (f" in commit {commit}" if commit else "")
                      + (f" in release {release}" if release else "") + ".")
    if rejected:
        print(f"Sentry issue {issue_id} is resolved in the next release, because Sentry rejected commit {args.commit}.")
    elif first_release:
        print(f"Sentry issue {issue_id} is resolved in release {first_release}, the first release that contains "
              f"commit {args.commit}.")
    elif args.commit:
        print(f"Sentry issue {issue_id} is resolved in commit {args.commit}.")
    elif args.release:
        print(f"Sentry issue {issue_id} is resolved in release {args.release}.")
    elif args.next:
        print(f"Sentry issue {issue_id} is resolved in the next release.")
    elif args.archive:
        print(f"Sentry issue {issue_id} is archived until it escalates.")
    else:
        print(f"Sentry issue {issue_id} is resolved.")
    return 0


if __name__ == "__main__":
    _sentry.run(main)
