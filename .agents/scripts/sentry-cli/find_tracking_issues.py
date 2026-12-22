#!/usr/bin/env python3
"""List the GitHub issues, open and closed, that track one or more Sentry error issues or feedback items.

It reads the repository's issues once through gh, however many items it is given: GH_REPO, or else the GitHub
repository origin names.

An issue tracks an item through a Sentry link to it or its hidden marker, <!-- sentry-issue:NUMERIC_ID --> or
<!-- sentry-feedback:PROJECT:NUMERIC_ID -->, but only when the intake's github-actions bot or the repository's
owner opened it: in a public repository anyone can open an issue that holds a marker or a link. Matches from other
authors are listed as ignored. For each tracking issue it shows its state, whether it holds the marker or only a
link, and whether its body holds the complete findings block of analyze-sentry-issue or analyze-sentry-feedback; an
error's tracking issue without the marker whose body has a "## Sentry closeout" heading counts as analyzed before
the marker. bin/sentry-intake, bin/snissue, and bin/snfeedback apply the same matching through bin/_sentry.py.

With --states, it prints one line per item instead: its numeric ID, a tab, and the state bin/snissue and
bin/snfeedback show, `#<n> intake`, `#<n> analyzed`, `#<n> closed`, or `untracked`, for its canonical issue: an
open one before a closed one, then one with the marker, then the newest.
"""

import argparse
from pathlib import Path
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "bin"))
import _sentry  # noqa: E402
from _sentry import NUMERIC_ID, Tracking  # noqa: E402


def report(tracking, kind, numeric_id):
    """Print the issues that track one item, and the untrusted ones that only claim to."""
    matches, untrusted = tracking.matches(kind, numeric_id)
    print(f"Tracking issues for Sentry {kind} {numeric_id} in {tracking.repository}:")
    if not matches:
        print("  none")
    for issue, marked in sorted(matches, key=lambda match: match[0]["number"]):
        state = issue["state"].lower()
        if issue.get("stateReason") and state == "closed":
            state += f" ({issue['stateReason'].lower().replace('_', ' ')})"
        notes = ["marker" if marked else "link only",
                 tracking.analysis(kind, numeric_id, issue.get("body") or "", marked)]
        print(f"  #{issue['number']}  {state}  {', '.join(notes)}  {_sentry.oneline(issue.get('title') or '')}")
    for issue in untrusted:
        login = (issue.get("author") or {}).get("login", "a deleted account")
        print(f"Ignored #{issue['number']}, opened by {login}, who is neither the intake bot nor {tracking.owner}.")


def main():
    parser = argparse.ArgumentParser(prog="find_tracking_issues.py", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--states", action="store_true",
                        help="print each item's numeric ID and its canonical issue's state, as the triage commands do")
    item = parser.add_mutually_exclusive_group(required=True)
    item.add_argument("--issue", nargs="+", metavar="NUMERIC_ID", help="Sentry error issues' numeric IDs")
    item.add_argument("--feedback", nargs="+", metavar="ID",
                      help="feedback items' numeric IDs or PROJECT:NUMERIC_ID slugs")
    args = parser.parse_args()
    kind, references = ("issue", args.issue) if args.issue else ("feedback", args.feedback)
    numeric_ids = [reference.rpartition(":")[2] if kind == "feedback" else reference for reference in references]
    if not all(NUMERIC_ID.fullmatch(numeric_id) for numeric_id in numeric_ids):
        parser.error("expected numeric Sentry IDs" + (" or PROJECT:NUMERIC_ID slugs" if kind == "feedback" else ""))
    config = _sentry.settings()
    name = _sentry.repository()
    tracking = Tracking(config, name, _sentry.github_issues(name))
    for numeric_id in numeric_ids:
        if args.states:
            print(f"{numeric_id}\t{tracking.state(kind, numeric_id)}")
        else:
            report(tracking, kind, numeric_id)
    return 0


if __name__ == "__main__":
    _sentry.run(main)
