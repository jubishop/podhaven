#!/usr/bin/env python3
"""Fetch a Sentry error issue, its representative events, its counts, and its tag distributions, and summarize them.

REFERENCE is a Sentry issue URL, short ID, or numeric ID, of an issue in a project that .project-starter.json's
bundles.ios-app lists. DIR must be empty or not exist yet. It writes issue.json, sentry issue view's JSON with the
span tree under --spans; events.json, with a data list, and event_<id>.json for each event; counts.json and
probe_counts.json, each {"events", "users", "firstSeen", "lastSeen"}; and tags_<key>.json for each tag key, a list
of {"value", "count"}, in which a null value counts the events without the tag.

Events tagged diagnostic-run come from controlled probes, not the field, so the events, counts, and distributions
leave them out, and probe_counts.json counts them, unless --include-probes. Counts and distributions come from
sentry explore over the issue's lifetime, so they cover only the events Sentry still retains; the summary also
gives Sentry's lifetime event count, which includes probes. Sentry has no such count of users: issue.json's
userCount covers only retained events, so it falls to 0 once they expire. Distributions cover environment, release,
device, os, and user, and each --tag KEY. Evidence it can't fetch, beyond the issue and its events, prints a warning,
leaves its file out, and shows as unavailable: a missing file never means zero. Nor does a user count of 0 in
counts.json when it counts events, since then none carries a user, as in an app that sets none: the summary gives the
users as unknown, or as at least so many when only some events carry one.

The summary digests each representative event, in capped lines, so its JSON seldom needs opening: its dist and commit
tag; the other tags the app set, without those that Sentry derives, such as device and os; its user's and trace's IDs,
when it has them; the app's and the device's state; each exception's type, value, and mechanism; the exception's stack
and the crashed or else the current thread's; the contexts the app added; and its breadcrumbs.

The state is when Sentry started, whether the app was in the foreground and active, and the device's thermal state, Low
Power Mode, and free memory, less what Sentry doesn't have. It also says when the device runs a development kernel,
which only Apple's own devices do, such as App Review's or a test fleet's, so the failure there affected no
customer. Sentry can start well after the app launches, and again whenever the app restarts it. For a crash or a fatal
hang, Sentry has only the free memory from when it started, and the summary says so. The Sentry SDK's hang tracker, with
the mechanism AppHang, marks every app as active in the foreground, so its events give what their app.lifecycle
breadcrumbs tell instead. What MetricKit reported can have the state from when the report was made, or from a later
launch than the one that failed, and the summary says which, or "perhaps a later launch" when nothing tells. Otherwise
it has only the Low Power Mode, from the failure itself.

A stack is numbered from the innermost frame, and shows up to 12: the first 4, then the app's own, then the next
innermost. When the app sent the event itself, it starts after the Sentry SDK's own frames, which only captured the
event. Where that leaves out frames, a last line gives how many, how many of those are in the app, and the show_event.py
call that prints the whole stack. For what MetricKit reported, it gives a summarize_metrickit_diagnostic.py call in the
stack's place, since Sentry cuts those stacks short and marks frames without a name as the app's; when the event
attaches no raw diagnostic, print Sentry's stack with show_event.py.

When the hang tracker's stack has no frame in the app but its entry point, such as main, a line says that the issue is
shared: Sentry groups by the app's frames, so unrelated hangs join the same issue, and archiving it would hide them.
For a MetricKit hang whose only named frames in the app are its entry point, a line says that the issue isn't shared,
since Sentry groups those by their system frames.

Each context the app added has a line of its string, number, and boolean values, and of a nested value only the key.

The breadcrumbs are the last 15, after up to 5 earlier requests that failed, with how many that leaves out and the
show_event.py call that prints them all. "No requests recorded" means that none is a request, as in an app that keeps
its requests out of them, not that its requests worked. MetricKit reports a failure after the fact, so they can run past
the event. Then they are the last 10 up to it and the first 5 after it, and when all came after it, the summary says so,
and whether they are, or can be, from a later launch.

MetricKit's report of a failure is dated from the start of the period that it covers, usually when the app failed,
though Apple allows a period of up to a day. When that is before Sentry started in the launch that failed, the summary
says so and gives the first 5 breadcrumbs and the last 10, with up to 5 failed requests from between them, since the
failure can be near either end.

Sentry drops an issue's events before the issue, after 30 days on its Developer plan. When every event expired, the
summary says so and gives the rest, with the first and last release, and leaves out the distributions. It exits 1 when
only the filters, or an issue too new for that, left no event.
"""

import argparse
import json
from pathlib import Path
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "bin"))
import _sentry  # noqa: E402
from _sentry import EVENT_ID, PROBE_TAG, Failure, oneline  # noqa: E402
from _sentry_events import digest, entries, expired, tags  # noqa: E402

DEFAULT_TAGS = ("environment", "release", "device", "os", "user")
TAG_KEY = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
COUNT_FIELDS = ("count()", "count_unique(user)", "min(timestamp)", "max(timestamp)")


def write(path, data):
    path.write_text(json.dumps(data, indent=2) + "\n")


def shaped(name, rows):
    """Return explore rows as a bundle file holds them: a tag's values and counts, or the events' counts."""
    if any(type(row.get("count()")) is not int for row in rows):
        raise ValueError("expected an integer count()")
    if name.startswith("tags_"):
        key = name.removeprefix("tags_")
        if any(not isinstance(row.get(key), (str, type(None))) for row in rows):
            raise ValueError(f"expected a {key} value in each row")
        return [{"value": row.get(key) or None, "count": row["count()"]} for row in rows]
    if len(rows) > 1:
        raise ValueError("expected one aggregate row")
    row = rows[0] if rows else {"count()": 0, "count_unique(user)": 0}
    if type(row.get("count_unique(user)")) is not int:
        raise ValueError("expected an integer count_unique(user)")
    seen = [row.get("min(timestamp)"), row.get("max(timestamp)")] if row["count()"] else [None, None]
    if row["count()"] and not all(isinstance(value, str) for value in seen):
        raise ValueError("expected first and last seen timestamps")
    return {"events": row["count()"], "users": row["count_unique(user)"], "firstSeen": seen[0], "lastSeen": seen[1]}


def users(counts, distribution):
    """Return the count of users, saying what it leaves out when events carry none."""
    if counts["events"] and not counts["users"]:
        return "unknown, since no event carries one"
    without = sum(row["count"] for row in distribution or [] if row["value"] is None)
    return (f"at least {counts['users']}, with none on {without} of {counts['events']} events" if without
            else str(counts["users"]))


def main():
    parser = argparse.ArgumentParser(prog="fetch_issue_bundle.py", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("reference", metavar="REFERENCE")
    parser.add_argument("--out", required=True, type=Path, metavar="DIR")
    parser.add_argument("--events", type=int, default=3, metavar="N", help="representative events to fetch (3)")
    parser.add_argument("--event-query", default="", metavar="QUERY", help="a search that narrows the events")
    parser.add_argument("--spans", metavar="DEPTH", help="include the linked trace's span tree, as sentry issue view")
    parser.add_argument("--tag", action="append", default=[], metavar="KEY", help="another tag to distribute")
    parser.add_argument("--include-probes", action="store_true", help="keep the diagnostic-run probe events")
    args = parser.parse_args()
    if not 1 <= args.events <= 100:
        parser.error("--events takes 1 to 100")
    if not all(TAG_KEY.fullmatch(key) for key in args.tag):
        parser.error("--tag needs a key of letters, digits, '.', '_', and '-' that starts with a letter or digit")
    config = _sentry.settings()
    reference = _sentry.issue_reference(args.reference, config)
    if reference is None:
        raise Failure(f"'{oneline(args.reference, 200)}' names no error issue in " + ", ".join(config.projects))
    out = args.out
    if out.is_symlink() or (out.exists() and (not out.is_dir() or any(out.iterdir()))):
        raise Failure(f"the output directory must be empty or not exist yet: {out}")
    _sentry.require_auth()
    out.mkdir(parents=True, exist_ok=True)

    issue = _sentry.issue_view(config, reference, *(["--spans", args.spans] if args.spans else []))
    write(out / "issue.json", issue)
    issue_id, project, first_seen = issue["id"], issue["project"]["slug"], issue.get("firstSeen")
    if not isinstance(first_seen, str) or not first_seen:
        raise Failure(f"{issue.get('shortId') or issue_id} has no firstSeen time")

    def evidence(name, query, fields, **options):
        try:
            data = shaped(name, _sentry.explore(f"{config.org}/{project}", query, f">={first_seen}", fields,
                                                **options))
        except (Failure, ValueError) as error:
            print(f"Warning: {name} unavailable ({error}); no file was saved.", file=sys.stderr)
            return None
        write(out / f"{name}.json", data)
        return data

    scope = f"issue.id:{issue_id}" + ("" if args.include_probes else f" !has:{PROBE_TAG}")
    probes = None if args.include_probes else evidence("probe_counts", f"issue.id:{issue_id} has:{PROBE_TAG}",
                                                       COUNT_FIELDS)
    counts = evidence("counts", scope, COUNT_FIELDS)

    event_query = " ".join(part for part in ("" if args.include_probes else f"!has:{PROBE_TAG}", args.event_query)
                           if part)
    response = _sentry.sentry_json("issue", "events", f"{config.org}/{issue_id}", "--full", "--fresh", "--json",
                                   "--limit", str(args.events), "--period", f">={first_seen}",
                                   *(["--query", event_query] if event_query else []))
    events = response.get("data") if isinstance(response, dict) else None
    if not isinstance(events, list) or not all(
            isinstance(event, dict) and EVENT_ID.fullmatch(str(event.get("id") or "")) for event in events):
        raise Failure("Sentry returned unexpected events")
    write(out / "events.json", response)
    saved = {event["id"]: out / f"event_{event['id']}.json" for event in events}
    for event in events:
        write(saved[event["id"]], event)
    if not events:
        left_out = (probes or {}).get("events")
        # The counts ignore --event-query, so they tell a search that matched nothing from an issue with no events left.
        if left_out or (counts["events"] if counts else args.event_query):
            raise Failure("no representative events matched the issue and the requested filters"
                          + (f"; it left out the issue's {left_out} probe event(s) tagged {PROBE_TAG}, which"
                             " --include-probes keeps" if left_out else ""))
        if not expired(issue):
            raise Failure(f"Sentry lists no event for {oneline(issue.get('shortId') or issue_id)}, which is too recent"
                          " to have expired")

    keys = list(dict.fromkeys([*DEFAULT_TAGS, *args.tag])) if events else []
    distributions = {key: evidence(f"tags_{key}", scope, (key, "count()"), sort="-count()", limit=100) for key in keys}

    label = "Events Sentry retains, probes included" if args.include_probes else "Field events Sentry retains"
    lifetime = "Sentry's lifetime events" + ("" if args.include_probes or (probes and not probes["events"])
                                             else ", probes included" if probes else ", which may include probes")
    print(f"Issue {oneline(issue.get('shortId'))} ({issue_id}) — {oneline(issue.get('title') or '', 160)}")
    print(f"  Project: {project}  Status: {issue.get('status')}  Level: {issue.get('level')}")
    if counts is None:
        print(f"  {label}: unavailable")
    else:
        print(f"  {label}: {counts['events']}  Users: {users(counts, distributions.get('user'))}")
        print(f"    First seen: {counts['firstSeen'] or 'none'}  Last seen: {counts['lastSeen'] or 'none'}")
    print(f"  {lifetime}: {issue.get('count')}")
    print(f"    First seen: {first_seen}  Last seen: {issue.get('lastSeen') or 'unknown'}")
    if not args.include_probes:
        print("  Probe events left out: " + ("unavailable" if probes is None else str(probes["events"])))
    if not events:
        first, last = (oneline((issue.get(key) or {}).get("version") or "unknown", 100)
                       for key in ("firstRelease", "lastRelease"))
        print(f"  Releases: first {first}, last {last}")
    print(f"  Output: {out}")
    print()
    if not events:
        print("Representative events: none, since every event expired from Sentry, with its stacks, breadcrumbs, tags,"
              " and attachments")
        return 0
    print("Representative events:")
    for event in events:
        top = next(iter(entries(event, "exception")), {})
        release = tags(event).get("release")
        print(f"  - {event['id']}  {event.get('dateCreated')}  "
              f"{oneline(top.get('type') or event.get('title') or '', 160)}"
              + (f": {oneline(top['value'], 80)}" if top.get("value") else "")
              + (f"  release={oneline(release, 100)}" if release else ""))
        print("\n".join("    " + line for line in digest(event, saved[event["id"]])))
    print()
    print("Tag distribution (" + ("events, probes included" if args.include_probes else "field events") + "):")
    for key, values in distributions.items():
        shown = "unavailable" if values is None else ", ".join(
            f"{'(not set)' if row['value'] is None else oneline(row['value'], 200)} ({row['count']})"
            for row in values[:5]) or "none"
        print(f"  {key}: {shown}")
    return 0


if __name__ == "__main__":
    _sentry.run(main)
