#!/usr/bin/env python3
"""Close a Sentry error issue or feedback item once its tracking work is done, then read it back.

ISSUE_ID is the numeric Sentry issue ID, in a project that .project-starter.json's bundles.ios-app lists. Give
exactly one mode; it fails unless Sentry recorded the closure the mode makes:

  --commit SHA       A merged commit, given as its full SHA, fixes the error: resolve the issue in it, so only builds
                     that contain the fix regress it. An already resolved issue is reopened first, since Sentry
                     ignores the request otherwise. When a release already contains the commit, Sentry records the
                     first such release instead, which the issue's newest resolution activity must attribute to the
                     commit. If Sentry rejects the commit, such as one it hasn't received, the issue is resolved in
                     the next release, and it says so.
  --release VERSION  Resolve the issue in that Sentry release, so only later releases regress it. An already
                     resolved issue is reopened first, as for --commit.
  --next             The work closes without a fix commit, such as a stale-build recurrence: resolve the issue in the
                     next release.
  --archive          The error is accepted as expected behavior: archive the issue until it escalates, so the daily
                     intake ignores it.
  --resolve          Resolve the issue plainly, guarding no release: a feedback item whose work is done, since a
                     feedback submission gets no later events.

An issue already resolved plainly with --resolve, or archived until it escalates with --archive, gets only the
readback. The commit's repository is the GitHub repository, GH_REPO or else the one origin names, as Sentry's
GitHub integration names it.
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


def read(config, issue_id):
    """Return the issue's status, substatus, resolving commit, and resolving release, the last two "" for none."""
    issue = _sentry.issue_view(config, issue_id)
    details = issue.get("statusDetails") if isinstance(issue.get("statusDetails"), dict) else {}
    commit = details.get("inCommit") if isinstance(details.get("inCommit"), dict) else {}
    release = details.get("inRelease")
    return (issue.get("status"), issue.get("substatus"), commit.get("id") or "",
            release if isinstance(release, str) else "")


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
    status, substatus, _, _ = read(config, issue_id)
    if args.archive and (status, substatus) == ("ignored", ARCHIVED):
        print(f"Sentry issue {issue_id} was already archived until it escalates.")
        return 0
    if args.resolve and status == "resolved":
        print(f"Sentry issue {issue_id} was already resolved.")
        return 0
    if status == "resolved" and (args.commit or args.release):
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

    status, substatus, commit, release = read(config, issue_id)
    expected_commit = args.commit if args.commit and not rejected else ""
    first_release = ""
    if expected_commit and status == "resolved" and commit != expected_commit and release:
        if last_commit_resolution(config, issue_id) == expected_commit:
            first_release = release
    if (status != ("ignored" if args.archive else "resolved") or (args.archive and substatus != ARCHIVED)
            or (expected_commit and commit != expected_commit and not first_release)
            or (args.release and release != args.release)):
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
