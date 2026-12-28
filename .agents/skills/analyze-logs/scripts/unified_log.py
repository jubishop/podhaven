#!/usr/bin/env python3

"""Show or stream PodHaven's entries in the macOS unified log."""

from __future__ import annotations

import argparse
import os
import shlex
import sys
from datetime import datetime

from locate_logs import SimctlError, booted_simulators
from log_summary import PACIFIC, TIME_FORMATS_HELP, parse_time_arg

PROCESSES = ("PodHaven", "PodHavenWidget", "PodHavenShare", "PodHavenIntents")
OS_TYPES = ("debug", "info", "default", "error", "fault")
OS_TYPE_FOR_LEVEL = {
    "trace": "debug",
    "debug": "debug",
    "info": "info",
    "notice": "default",
    "warning": "error",
    "error": "error",
    "critical": "fault",
}
STYLES = ("compact", "ndjson", "json", "default", "syslog")


def parse_args() -> argparse.Namespace:
    common = argparse.ArgumentParser(add_help=False)
    common.add_argument(
        "--simulator",
        nargs="?",
        const="booted",
        metavar="UDID",
        help="Read this Simulator's log through simctl instead of this Mac's, which holds the My Mac build's. "
        "The UDID is needed only when several Simulators are booted.",
    )
    common.add_argument(
        "--process",
        action="append",
        choices=PROCESSES,
        help="Process to include. Repeatable; default is the app and all its extensions.",
    )
    common.add_argument(
        "--min-level",
        choices=tuple(OS_TYPE_FOR_LEVEL),
        help="Only include entries at or above this swift-log level. The unified log keeps fewer levels: "
        "trace and debug are Debug, info is Info, notice is Default, warning and error are Error, "
        "and critical is Fault, so error also includes warnings.",
    )
    common.add_argument(
        "--system",
        action="store_true",
        help="Include the com.apple framework subsystems logged in these processes, excluded by default. "
        "The exclusion is best-effort: other framework subsystems, such as IOSurface, still appear.",
    )
    common.add_argument(
        "--where",
        action="append",
        default=[],
        metavar="PREDICATE",
        help="Extra predicate clause, ANDed in, such as 'category == \"AppLauncher\"'. Repeatable; "
        "see `log help predicates`.",
    )
    common.add_argument(
        "--style",
        choices=STYLES,
        default="compact",
        help="log's output style; ndjson suits jq. Default: compact.",
    )

    parser = argparse.ArgumentParser(
        description="Show or stream PodHaven's entries in the macOS unified log, with debug and info "
        "entries included, printing the log command to stderr before running it.",
        epilog=TIME_FORMATS_HELP,
    )
    commands = parser.add_subparsers(dest="command", required=True)
    show = commands.add_parser(
        "show",
        parents=[common],
        help="Show a past window of the log store.",
        epilog=TIME_FORMATS_HELP,
    )
    show.add_argument("--around", type=parse_time_arg, help="Show entries within --window-ms of this time.")
    show.add_argument(
        "--window-ms",
        type=int,
        default=30_000,
        help="Window size in milliseconds on each side of --around. Default: 30000.",
    )
    show.add_argument("--after", type=parse_time_arg, help="Show entries from this time.")
    show.add_argument("--before", type=parse_time_arg, help="Show entries up to this time. Default: now.")
    commands.add_parser("stream", parents=[common], help="Stream live entries until interrupted.")

    args = parser.parse_args()
    if args.command == "show":
        if args.around is not None and (args.after is not None or args.before is not None):
            show.error("--around excludes --after and --before")
        if args.around is None and args.after is None:
            show.error("needs --around or --after")
    return args


def predicate(args: argparse.Namespace) -> str:
    processes = args.process or PROCESSES
    clauses = [" OR ".join(f'process == "{name}"' for name in processes)]
    if len(processes) > 1:
        clauses[0] = f"({clauses[0]})"
    clauses.append('eventType == "logEvent"')
    if not args.system:
        clauses.append('NOT subsystem BEGINSWITH "com.apple"')
    if args.min_level is not None:
        types = OS_TYPES[OS_TYPES.index(OS_TYPE_FOR_LEVEL[args.min_level]) :]
        clauses.append("(" + " OR ".join(f"messageType == {name}" for name in types) + ")")
    clauses.extend(f"({clause})" for clause in args.where)
    return " AND ".join(clauses)


def log_time(timestamp_ms: int, round_up: bool) -> str:
    seconds, remainder = divmod(timestamp_ms, 1000)
    if round_up and remainder:
        seconds += 1
    return datetime.fromtimestamp(seconds, PACIFIC).strftime("%Y-%m-%d %H:%M:%S%z")


def only_booted_simulator() -> str:
    """Return the booted Simulator's UDID, or stop, since simctl's own `booted` picks any one of several."""
    try:
        simulators = booted_simulators()
    except SimctlError as error:
        sys.exit(f"simctl couldn't list the Simulators: {error}")
    if not simulators:
        sys.exit("No Simulator is booted.")
    if len(simulators) > 1:
        names = "\n".join(f"  {simulator}" for simulator in simulators)
        sys.exit(f"Several Simulators are booted. Name one with --simulator UDID:\n{names}")
    return simulators[0].udid


def main() -> None:
    args = parse_args()
    log = ["/usr/bin/log"]
    if args.simulator is not None:
        udid = only_booted_simulator() if args.simulator == "booted" else args.simulator
        log = ["xcrun", "simctl", "spawn", udid, "log"]
    command = [*log, args.command, "--info", "--debug", "--style", args.style, "--predicate", predicate(args)]
    if args.command == "show":
        if args.around is not None:
            start, end = args.around - args.window_ms, args.around + args.window_ms
        else:
            start, end = args.after, args.before
        command += ["--start", log_time(start, round_up=False)]
        if end is not None:
            command += ["--end", log_time(end, round_up=True)]
    print(shlex.join(command), file=sys.stderr, flush=True)
    os.execvp(command[0], command)


if __name__ == "__main__":
    main()
