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
gives Sentry's lifetime totals, which include probes. Distributions cover environment, release, device, os, and
user, and each --tag KEY. Evidence it can't fetch, beyond the issue and its events, prints a warning, leaves its
file out, and shows as unavailable: a missing file never means zero.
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
    for event in events:
        write(out / f"event_{event['id']}.json", event)
    if not events:
        left_out = (probes or {}).get("events")
        raise Failure("no representative events matched the issue and the requested filters"
                      + (f"; it left out the issue's {left_out} probe event(s) tagged {PROBE_TAG}, which"
                         " --include-probes keeps" if left_out else ""))

    keys = list(dict.fromkeys([*DEFAULT_TAGS, *args.tag]))
    tags = {key: evidence(f"tags_{key}", scope, (key, "count()"), sort="-count()", limit=100) for key in keys}

    label = "Events Sentry retains, probes included" if args.include_probes else "Field events Sentry retains"
    lifetime = "Sentry's lifetime events" + ("" if args.include_probes or (probes and not probes["events"])
                                             else ", probes included" if probes else ", which may include probes")
    print(f"Issue {oneline(issue.get('shortId'))} ({issue_id}) — {oneline(issue.get('title') or '', 160)}")
    print(f"  Project: {project}  Status: {issue.get('status')}  Level: {issue.get('level')}")
    if counts is None:
        print(f"  {label}: unavailable")
    else:
        print(f"  {label}: {counts['events']}  Users: {counts['users']}")
        print(f"    First seen: {counts['firstSeen'] or 'none'}  Last seen: {counts['lastSeen'] or 'none'}")
    print(f"  {lifetime}: {issue.get('count')}  Users: {issue.get('userCount')}")
    print(f"    First seen: {first_seen}  Last seen: {issue.get('lastSeen')}")
    if not args.include_probes:
        print("  Probe events left out: " + ("unavailable" if probes is None else str(probes["events"])))
    print(f"  Output: {out}")
    print()
    print("Representative events:")
    for event in events:
        exceptions = [((entry.get("data") or {}).get("values") or [{}]) for entry in event.get("entries") or []
                      if isinstance(entry, dict) and entry.get("type") == "exception"]
        top = exceptions[0][0] if exceptions and isinstance(exceptions[0][0], dict) else {}
        event_tags = {tag.get("key"): tag.get("value") for tag in event.get("tags") or [] if isinstance(tag, dict)}
        release = f"  release={oneline(event_tags['release'])}" if event_tags.get("release") else ""
        print(f"  - {event['id']}  {event.get('dateCreated')}  {oneline(top.get('type') or event.get('title') or '')}"
              f": {oneline(top.get('value') or '', 80)}{release}")
    print()
    print("Tag distribution (" + ("events, probes included" if args.include_probes else "field events") + "):")
    for key, values in tags.items():
        shown = "unavailable" if values is None else ", ".join(
            f"{'(not set)' if row['value'] is None else oneline(row['value'])} ({row['count']})"
            for row in values[:5]) or "none"
        print(f"  {key}: {shown}")
    return 0


if __name__ == "__main__":
    _sentry.run(main)
