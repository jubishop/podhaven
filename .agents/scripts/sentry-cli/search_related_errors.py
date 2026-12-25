#!/usr/bin/env python3
"""Search the error events of the app's Sentry projects in a time window, or those near a feedback submission.

With --period and --query it searches the error events of every project that .project-starter.json's
bundles.ios-app lists, newest first. Give alternatives for one key as a list, such as request_id:[a,b], and range
times in UTC with Z, such as 2026-11-08T20:00:00Z..2026-11-08T20:30:00Z, since sentry reads a time without a zone
as local time.

With --bundle it reads a fetch_feedback_bundle.py directory and searches the person's errors by user.id, or by the
event's release and environment, release-wide, when the event has no user ID, from 10 minutes before the submission to
1 minute after, widening the start to 30 minutes before when that finds nothing. It prints the matches nearest the
submission first. Once the feedback's event has expired, it says so and stops: the errors near it expired with it.

That search can miss MetricKit's report of a hang or crash. One is dated from the start of the period that it covers,
usually when the app failed, though Apple allows a period of up to a day. sentry-cocoa gives one from an earlier run
no user unless the app sets one, and iOS can deliver it days later. So --bundle also prints the call for a wider search:
the release, from two days before the submission, for events without a user or with this one. It covers every
environment, since a report from an earlier run has the one the app starts with, not one it learned later, as from
TestFlight.

Each match shows its time, project, issue by short ID and, in parentheses, the numeric ID that the other helpers take,
title, user ID, and release, and the value of each --tag KEY, such as a request ID that the app and its server share.
FILE must not exist yet; it receives the query, the windows searched, and the matches.
"""

import argparse
from datetime import timedelta, timezone
import json
from pathlib import Path
import re
import shlex
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "bin"))
import _sentry  # noqa: E402
from _sentry import Failure, oneline  # noqa: E402
from _sentry_events import moment, tags  # noqa: E402

FIELDS = ("project", "issue", "issue.id", "title", "timestamp", "user.id", "release", "environment")
TAG_KEY = re.compile(r"[A-Za-z0-9][A-Za-z0-9._-]*")
# A value that a search term holds as one token, such as a UUID or com.example.App@1.0+5.
SAFE = re.compile(r"[A-Za-z0-9._@+:-]{1,200}", re.ASCII)


def window(start, end):
    return "..".join(when.astimezone(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ") for when in (start, end))


def plan(bundle):
    """Return a feedback bundle's submission time, the person's search, its scope, and the wider search that also finds
    MetricKit's reports."""
    path = bundle / "events.json"
    try:
        events = json.loads(path.read_text())["data"]
        event = events[0] if events != [] else None
    except (OSError, ValueError, LookupError, TypeError):
        raise Failure(f"{path} holds no feedback event") from None
    if events == []:
        raise Failure("the feedback's event expired from Sentry, and any errors near it with it, so there is nothing "
                      "to search")
    submitted = moment(event.get("dateCreated")) if isinstance(event, dict) else None
    if submitted is None:
        raise Failure(f"the feedback event in {path} has no readable dateCreated")
    user = (event.get("user") or {}).get("id") if isinstance(event.get("user"), dict) else None
    found = tags(event)
    if user:
        terms, scope = {"user.id": str(user)}, "the same person"
    elif found.get("release"):
        terms = {key: str(found[key]) for key in ("release", "environment") if found.get(key)}
        scope = "release-wide, since the event has no user ID"
    else:
        raise Failure("the feedback event has neither a user ID nor a release to search by")
    if not all(SAFE.fullmatch(value) for value in terms.values()):
        raise Failure("the feedback event's " + "/".join(terms) + " has characters a search can't hold")
    release = str(found.get("release") or "")
    wider = ([f"release:{release}"] if SAFE.fullmatch(release) else []) + (
        [f"(!has:user.id OR user.id:{user})"] if user else [])
    return submitted, " ".join(f"{key}:{value}" for key, value in terms.items()), scope, " ".join(wider)


def main():
    parser = argparse.ArgumentParser(prog="search_related_errors.py", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--period", metavar="PERIOD", help="such as 90d, or START..END in UTC")
    parser.add_argument("--query", metavar="QUERY")
    parser.add_argument("--bundle", type=Path, metavar="DIR", help="a fetch_feedback_bundle.py directory")
    parser.add_argument("--out", required=True, type=Path, metavar="FILE")
    parser.add_argument("--limit", type=int, default=25, metavar="N", help="the most matches per search (25)")
    parser.add_argument("--tag", action="append", default=[], metavar="KEY", help="a tag to show for each match")
    args = parser.parse_args()
    if args.bundle and (args.period or args.query):
        parser.error("--bundle derives the window and query; drop --period and --query")
    if not args.bundle and not (args.period and args.query):
        parser.error("give --period and --query, or --bundle")
    if not all(TAG_KEY.fullmatch(key) for key in args.tag):
        parser.error("--tag needs a key of letters, digits, '.', '_', and '-' that starts with a letter or digit")
    if args.out.exists() or args.out.is_symlink():
        raise Failure(f"the output file must not exist yet; choose a fresh path: {args.out}")
    config = _sentry.settings()
    fields = list(dict.fromkeys([*FIELDS, *args.tag]))
    _sentry.require_auth()

    def search(period, query):
        return _sentry.explore(f"{config.org}/", f"{_sentry.project_filter(config)} {query}", period, fields,
                               sort="-timestamp", limit=args.limit)

    if args.bundle:
        submitted, query, scope, wider = plan(args.bundle)
        periods = [window(submitted - timedelta(minutes=10), submitted + timedelta(minutes=1))]
        rows = search(periods[0], query)
        if not rows:
            periods.append(window(submitted - timedelta(minutes=30), submitted + timedelta(minutes=1)))
            rows = search(periods[1], query)
    else:
        submitted, query, scope, periods = None, args.query, None, [args.period]
        rows = search(args.period, query)

    args.out.parent.mkdir(parents=True, exist_ok=True)
    args.out.write_text(json.dumps({"submitted": submitted and submitted.isoformat(), "query": query,
                                    "scope": scope, "periods": periods, "data": rows}, indent=2) + "\n")

    def offset(row):
        when = moment(row.get("timestamp"))
        return None if when is None or submitted is None else int((when - submitted).total_seconds())

    if submitted:
        print(f"Feedback sent at {submitted.isoformat()}")
        rows = sorted(rows, key=lambda row: abs(offset(row)) if offset(row) is not None else float("inf"))
    print(f"Query: {query}" + (f" ({scope})" if scope else ""))
    print(f"Window: {', then '.join(periods)}")
    print(f"Matched {len(rows)} event(s)" + (", nearest the submission first:" if submitted and rows else ""))
    for row in rows:
        seconds = offset(row)
        shown = "" if submitted is None else "?  " if seconds is None else "{}{}m{:02d}s  ".format(
            "-" if seconds < 0 else "+", *divmod(abs(seconds), 60))
        extra = "".join(f"  {key}={oneline(row.get(key) or 'none', 200)}" for key in ("user.id", "release", *args.tag))
        print(f"  {shown}{oneline(row.get('timestamp'))}  {oneline(row.get('project'))}  {oneline(row.get('issue'))} "
              f"({oneline(row.get('issue.id') or 'no numeric ID', 20)})  {oneline(row.get('title') or '', 80)}{extra}")
    if submitted:
        call = [str(Path(__file__).resolve()), "--period", window(submitted - timedelta(days=2),
                                                                  submitted + timedelta(minutes=1)),
                "--query", wider, "--out", str(args.out.with_name(f"{args.out.stem}-wider{args.out.suffix}"))]
        print("This can miss MetricKit's report of a hang or crash, which is usually dated at the failure but can be "
              "dated up to a day before it, often has no user, and can arrive days later. If the feedback describes a "
              "freeze or a crash, also run:")
        print(f"  {shlex.join(call)}")
    print(f"Output: {args.out}")
    return 0


if __name__ == "__main__":
    _sentry.run(main)
