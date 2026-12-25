#!/usr/bin/env python3
"""List a Sentry event's attachments, and download the ones named, or all of them.

FILE is a fetched bundle's issue.json, which names the event's project, one that .project-starter.json's
bundles.ios-app lists. Downloading needs --dir, a new directory or one that an earlier download completed, so a later
call can add more of the event's attachments to it. A download never replaces a file: when DIR holds one it would write,
it fails before it downloads any. Each attachment keeps its name when that is a safe file name, and otherwise takes a
safe one prefixed with its attachment ID, as does a second attachment of the same name. A download that fails or is
interrupted leaves DIR/.incomplete, so analyze only a directory without it, and retry into a fresh one.

The sentry CLI prints a JSON attachment again, indented, so its size differs from the one listed, and rounds its
integers beyond 2^53, such as a kernel frame's address in a MetricKit diagnostic. Any other attachment keeps its bytes.
"""

import argparse
import json
import os
from pathlib import Path, PurePosixPath
import re
import sys

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "bin"))
import _sentry  # noqa: E402
from _sentry import EVENT_ID, Failure  # noqa: E402

UNSAFE = re.compile(r"[^A-Za-z0-9._-]+")


def attachments(config, project, event_id):
    return _sentry.api(f"projects/{config.org}/{project}/events/{event_id}/attachments/", "attachments")


def file_names(rows):
    """Return each attachment's ID and the safe file name it downloads to."""
    names, used = [], set()
    for row in rows:
        attachment_id, original = str(row["id"]), row["name"]
        if not EVENT_ID.fullmatch(attachment_id):
            raise Failure(f"Sentry returned an unsafe attachment ID: {_sentry.oneline(attachment_id, 80)}")
        name = UNSAFE.sub("_", PurePosixPath(original.replace("\\", "/")).name).lstrip(".") or "attachment"
        if name != original or name in used:
            name = f"{attachment_id}-{name}"
        used.add(name)
        names.append((attachment_id, name))
    return names


def download(config, project, event_id, rows, directory):
    """Download attachments into a directory, new or completed by an earlier download, which keeps .incomplete until
    every one is written."""
    names = file_names(rows)
    if directory.is_symlink() or (directory.exists() and not directory.is_dir()):
        raise Failure(f"the attachment directory must be a directory, not a link or a file: {directory}")
    directory.mkdir(parents=True, exist_ok=True)
    directory = directory.resolve()
    marker = directory / ".incomplete"
    try:
        # Only one download at a time can create it.
        with marker.open("x") as stream:
            stream.write(f"Incomplete attachment download for event {event_id}; retry into a fresh directory.\n")
    except FileExistsError:
        raise Failure("another download into the attachment directory failed or still runs; choose a fresh directory: "
                      f"{directory}") from None
    held = [name for _, name in names if os.path.lexists(directory / name)]
    if held:
        marker.unlink()
        raise Failure(f"the attachment directory already holds {', '.join(held)}, and a download replaces no file; "
                      f"name only other attachments, or choose a fresh directory: {directory}")
    for attachment_id, name in names:
        target = (directory / name).resolve()
        if target.parent != directory:
            raise Failure(f"attachment {attachment_id}'s file name escapes {directory}")
        target.write_bytes(_sentry.sentry(
            "api", f"projects/{config.org}/{project}/events/{event_id}/attachments/{attachment_id}/?download=1",
            raw=True))
        print(f"Downloaded {name}")
    marker.unlink()
    print(f"Completed the attachment download into {directory}")


def main():
    parser = argparse.ArgumentParser(prog="download_event_attachments.py", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--event", required=True, metavar="EVENT_ID")
    parser.add_argument("--issue-json", required=True, type=Path, metavar="FILE")
    parser.add_argument("--dir", type=Path, metavar="DIR",
                        help="the directory to download into, which a later call for the event may add to")
    which = parser.add_mutually_exclusive_group()
    which.add_argument("--name", action="append", default=[], metavar="NAME",
                       help="an attachment to download; repeat --name for more")
    which.add_argument("--all", action="store_true", help="download every attachment")
    args = parser.parse_args()
    if not EVENT_ID.fullmatch(args.event):
        parser.error("unsafe event ID")
    if (args.all or args.name) and args.dir is None:
        parser.error("--dir is required to download attachments")
    config = _sentry.settings()
    try:
        issue = json.loads(args.issue_json.read_text())
        project = issue["project"]["slug"]
    except (OSError, ValueError, TypeError, KeyError):
        raise Failure(f"{args.issue_json} is no readable issue.json") from None
    if project not in config.projects:
        raise Failure(f"{args.issue_json} names project {project}, which sentryProjects doesn't list")
    _sentry.require_auth()
    rows = attachments(config, project, args.event)
    print(f"Event {args.event}: {len(rows)} attachment(s)")
    for row in rows:
        size = f"{row['size']} bytes" if isinstance(row.get("size"), int) else "unknown size"
        print(f"  - {_sentry.oneline(row['id'])}  {_sentry.oneline(row['name'])}  ({size})")
    if not (args.all or args.name):
        return 0
    selected = rows if args.all else [row for row in rows if row["name"] in args.name]
    for name in sorted(set(args.name) - {row["name"] for row in selected}):
        print(f"Warning: no attachment is named {_sentry.oneline(name)}", file=sys.stderr)
    if not selected:
        raise Failure("no attachment matches to download")
    download(config, project, args.event, selected, args.dir)
    return 0


if __name__ == "__main__":
    _sentry.run(main)
