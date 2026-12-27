#!/usr/bin/env python3
"""Fetch a Sentry feedback item, its event, activity, notes, and attachments, and summarize them.

REFERENCE is a Sentry feedback URL, a PROJECT:NUMERIC_ID slug, or a numeric ID, of feedback in a project that
.project-starter.json's bundles.ios-app lists. DIR must not exist yet. It writes issue.json, sentry issue view's
JSON; events.json, with a data list, and event_<id>.json for the event; activities.json, an object with an activity
list; notes.json; attachments.json, the event's attachment list; and attachments/, every attachment, downloaded as
download_event_attachments.py does.

The summary gives the submission time, release, environment, commit, device, and OS; the other tags the app set, without
those that Sentry derives; the event's user and trace IDs, when it has them; whether the person left contact details,
without them; the event ID; the attachments; the activity and note counts; the event's last 15 breadcrumbs, after up to
5 earlier requests that failed, each cut to one short line, with how many that leaves out and the show_event.py call
that prints them all; and the person's message, quoted line by line. A user ID says only that the app set one, not that
the person was signed in. Keep both IDs out of GitHub. "No requests recorded" means that no breadcrumb is a request, as
in an app that keeps its requests out of them, not that its requests worked.
The message is the issue's metadata.message, or else the event's feedback context, or else unavailable, never Sentry's
title, summary, or AI categories, which only paraphrase it. Activities and notes are optional evidence: one it can't
fetch prints a warning, leaves its file out, and shows as unavailable.

Sentry drops the event before the item, after 30 days on its Developer plan. Then events.json's list is empty,
attachments.json and attachments/ are left out, and the summary says that the event expired and gives the rest, with the
release that Sentry still keeps for the item. An item too new for that whose event Sentry doesn't list exits 1.
"""

import argparse
import json
from pathlib import Path
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "bin"))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import _sentry  # noqa: E402
from _sentry import EVENT_ID, Failure, oneline  # noqa: E402
from _sentry_events import breadcrumbs, expired, identity, mapping, tags  # noqa: E402
from download_event_attachments import attachments, download  # noqa: E402


def write(path, data):
    path.write_text(json.dumps(data, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(prog="fetch_feedback_bundle.py", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("reference", metavar="REFERENCE")
    parser.add_argument("--out", required=True, type=Path, metavar="DIR")
    args = parser.parse_args()
    config = _sentry.settings()
    reference = _sentry.feedback_reference(args.reference, config)
    if reference is None:
        raise Failure(f"'{oneline(args.reference, 200)}' names no feedback in " + ", ".join(config.projects))
    _sentry.require_auth()
    out = _sentry.fresh_directory(args.out)

    issue_id = reference.rpartition(":")[2]
    issue = _sentry.issue_view(config, issue_id)
    project = issue["project"]["slug"]
    if issue.get("issueCategory") != "feedback" or reference not in (issue_id, f"{project}:{issue_id}"):
        raise Failure(f"Sentry issue {issue_id} is not {project} feedback; analyze an error with fetch_issue_bundle.py")
    write(out / "issue.json", issue)

    response = _sentry.sentry_json("issue", "events", f"{config.org}/{issue_id}", "--full", "--json", "--limit", "1")
    events = response.get("data") if isinstance(response, dict) else None
    if not isinstance(events, list):
        raise Failure("Sentry returned unexpected events")
    if not events:  # The CLI can list no events for feedback that the API still serves.
        events = _sentry.api(f"organizations/{config.org}/issues/{issue_id}/events/?full=true&limit=1", "events")
        response = {"data": events}
    if not events and not expired(issue):
        raise Failure(f"Sentry lists no event for feedback {project}:{issue_id}, which is too recent to have expired")
    if not all(isinstance(event, dict) and EVENT_ID.fullmatch(str(event.get("id") or "")) for event in events):
        raise Failure("Sentry returned an unsafe event ID")
    write(out / "events.json", response)
    for event in events:
        write(out / f"event_{event['id']}.json", event)
    event = events[0] if events else {}

    optional = {}
    for name, endpoint, kind in (("activities", "activities", "activity"), ("notes", "notes", "rows")):
        try:
            optional[name] = _sentry.api(f"organizations/{config.org}/issues/{issue_id}/{endpoint}/", kind)
            write(out / f"{name}.json", optional[name])
        except Failure as error:
            print(f"Warning: {name} unavailable ({error}); no file was saved.", file=sys.stderr)
    rows = attachments(config, project, event["id"]) if event else []
    if event:
        write(out / "attachments.json", rows)
    if rows:
        download(config, project, event["id"], rows, out / "attachments")

    metadata = issue.get("metadata") if isinstance(issue.get("metadata"), dict) else {}
    contexts = event.get("contexts") if isinstance(event.get("contexts"), dict) else {}
    form = contexts.get("feedback") if isinstance(contexts.get("feedback"), dict) else {}
    message = metadata.get("message") or form.get("message")
    contact = "left" if metadata.get("contact_email") or form.get("contact_email") else "none"
    found = tags(event)

    def tag(*keys):
        return next((oneline(found[key], 100) for key in keys if found.get(key)), "unknown")

    print(f"Feedback {project}:{issue_id} — {oneline(issue.get('shortId'))}")
    print(f"  Submitted: {event.get('dateCreated') or issue.get('firstSeen')}")
    if event:
        print(f"  Release: {tag('release')}  Environment: {tag('environment')}  Commit: {tag('git-commit-hash')}")
        print(f"  Device: {tag('device.model', 'device')}  OS: {tag('os')}")
        for line in identity(event):
            print("  " + line)
        user = "" if mapping(event.get("user")).get("id") else "User ID: none  "
        print(f"  {user}Contact details: {contact}")
        print(f"  Event: {event['id']}")
        print(f"  Attachments: {', '.join(oneline(row['name'], 100) for row in rows) or 'none'}")
    else:
        print(f"  Release: {oneline((issue.get('firstRelease') or {}).get('version') or 'unknown', 100)}")
        print("  Event: expired from Sentry, with its attachments, breadcrumbs, user ID, tags, and contexts")
        print(f"  Contact details: {contact}")
    print(f"  Activities: {len(optional['activities']['activity']) if 'activities' in optional else 'unavailable'}")
    print(f"  Notes: {len(optional['notes']) if 'notes' in optional else 'unavailable'}")
    print(f"  Output: {out}")
    if event:
        print("\n".join("  " + line for line in breadcrumbs(event, out / f"event_{event['id']}.json")))
    print()
    if not message:
        print("Message: unavailable")
        return 0
    print("Message:")
    # Control characters could rewrite the terminal, so each line loses them.
    print("\n".join(f"> {oneline(line)}" if line.strip() else ">" for line in str(message).splitlines()))
    return 0


if __name__ == "__main__":
    _sentry.run(main)
