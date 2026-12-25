#!/usr/bin/env python3
"""Resolve a reference to a Sentry error issue or feedback item, or say what became of one that Sentry no longer has.

An error issue's reference is its URL, short ID, or numeric ID, and a feedback item's its URL, PROJECT:NUMERIC_ID slug,
or numeric ID, in a project that .project-starter.json's bundles.ios-app lists. It prints the item's short ID, its
numeric ID and project, as a slug for feedback, its status and substatus, and its permalink. An item of the other kind
exits 1, naming the skill that analyzes it.

When Sentry can't find the item, it looks in the audit log for the item's deletion and prints its date and note, or
that the newest 100 deletions don't name it, so it most likely expired. An audit log it can't read says nothing either
way. The log names an item only by its numeric ID, so a short ID can't be looked up there. An item that Sentry lacks
exits 0, since its tracking issue still holds its history.
"""

import argparse
from pathlib import Path
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "bin"))
import _sentry  # noqa: E402
from _sentry import NOUNS, NUMERIC_ID, SKILLS, Failure, oneline  # noqa: E402

FIELDS = "id,shortId,project,issueCategory,permalink,status,substatus"
MISSING = re.compile(r"Error: (?:Issue|Short ID) \S+ not found")  # How the sentry CLI reports an item it can't find.


def deletion(config, numeric_id):
    """Say what the organization's audit log, which only https://sentry.io serves, shows of an item's deletion."""
    try:
        rows = _sentry.api(f"https://sentry.io/api/0/organizations/{config.org}/audit-logs/"
                           "?event=issue.delete&per_page=100", "object").get("rows")
        if not isinstance(rows, list) or not all(isinstance(row, dict) for row in rows):
            raise Failure("it holds no list of rows")
    except Failure as error:
        return f"Its audit log couldn't be read, which says nothing of whether it was deleted: {error}"
    for row in rows:
        if str(row.get("targetObject")) == numeric_id:
            return f"Deleted {oneline(row.get('dateCreated'))}: {oneline(row.get('note') or 'no note', 200)}"
    return ("Its audit log's newest 100 deletions don't name it, so it most likely expired, as an item does about 90 "
            "days after its last event.")


def main():
    parser = argparse.ArgumentParser(prog="resolve_sentry_reference.py", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    item = parser.add_mutually_exclusive_group(required=True)
    item.add_argument("--issue", metavar="REFERENCE", help="an error issue")
    item.add_argument("--feedback", metavar="REFERENCE", help="a feedback item")
    args = parser.parse_args()
    kind, given = ("feedback", args.feedback) if args.issue is None else ("issue", args.issue)
    config = _sentry.settings()
    reference = (_sentry.issue_reference if kind == "issue" else _sentry.feedback_reference)(given, config)
    if reference is None:
        raise Failure(f"'{oneline(given, 200)}' names no {NOUNS[kind]} in " + ", ".join(config.projects))
    _sentry.require_auth()
    named, _, item_id = reference.rpartition(":")  # Only a slug names a project.
    try:
        issue = _sentry.issue_view(config, item_id, "--fields", FIELDS)
    except Failure as error:
        if not MISSING.search(str(error)):
            raise
        print(f"Sentry has no {NOUNS[kind]} {reference}.")
        print("  " + (deletion(config, item_id) if NUMERIC_ID.fullmatch(item_id) else
                      "Its audit log names deleted items only by numeric ID, so rerun this with the one that the "
                      "tracking issue gives."))
        return 0
    numeric_id, project = issue["id"], issue["project"]["slug"]
    found = "feedback" if issue.get("issueCategory") == "feedback" else "issue"
    if found != kind:
        raise Failure(f"Sentry item {numeric_id} is {'feedback' if found == 'feedback' else 'an error issue'}, which "
                      f"the {SKILLS[found]} skill analyzes")
    if named and named != project:
        raise Failure(f"Sentry feedback {numeric_id} is in {project}, not {named}")
    place = f"({numeric_id}) in {project}" if kind == "issue" else f"({project}:{numeric_id})"
    status = ", ".join(oneline(issue[key]) for key in ("status", "substatus") if issue.get(key))
    print(f"Sentry {kind} {oneline(issue.get('shortId'))} {place}: {status or 'unknown status'}")
    print(f"  {oneline(issue.get('permalink') or 'no permalink')}")
    return 0


if __name__ == "__main__":
    _sentry.run(main)
