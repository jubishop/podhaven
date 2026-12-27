#!/usr/bin/env python3
"""Print the whole stack and the whole breadcrumbs of an event that a fetch helper saved, without asking Sentry.

EVENT is the event_<id>.json that fetch_issue_bundle.py or fetch_feedback_bundle.py wrote. Give --stack or
--breadcrumbs for one of the two; without either, it prints both.

It prints them as the digest in those helpers' summaries does, each frame and breadcrumb on one cut line, but leaves
none out: every frame of the last exception that has a stack and of the crashed or else the current thread, innermost
first, the Sentry SDK's own included, and every breadcrumb, oldest first. "(the event)" marks the event's own time among
breadcrumbs that run past it.

For what MetricKit reported, summarize the raw diagnostic with summarize_metrickit_diagnostic.py instead, when the event
attaches one: Sentry keeps at most 250 frames of its stack, and marks frames without a name as the app's.
"""

import argparse
from pathlib import Path
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "bin"))
import _sentry  # noqa: E402
from _sentry_events import breadcrumbs, read_event, stacks  # noqa: E402


def main():
    parser = argparse.ArgumentParser(prog="show_event.py", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--stack", action="store_true", help="print only the stack")
    parser.add_argument("--breadcrumbs", action="store_true", help="print only the breadcrumbs")
    parser.add_argument("event", type=Path, metavar="EVENT")
    args = parser.parse_args()
    event = read_event(args.event)
    if "entries" not in event:  # Such as an issue's JSON, which would read as an event that recorded nothing.
        raise _sentry.Failure(f"{args.event} is not an event's readable JSON")
    both = args.stack == args.breadcrumbs
    print("\n".join([*(stacks(event) if args.stack or both else []),
                     *(breadcrumbs(event) if args.breadcrumbs or both else [])]))
    return 0


if __name__ == "__main__":
    _sentry.run(main)
