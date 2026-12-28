#!/usr/bin/env python3

from __future__ import annotations

import argparse
import json
import plistlib
import subprocess
from dataclasses import asdict, dataclass
from datetime import UTC, datetime
from pathlib import Path

DEV_APP_BUNDLE = "com.artisanalsoftware.PodHaven.dev"
PROD_APP_BUNDLE = "com.artisanalsoftware.PodHaven"
DEV_APP_GROUP = "group.podhaven.shared.dev"
PROD_APP_GROUP = "group.podhaven.shared"


@dataclass(frozen=True)
class LogCandidate:
    label: str
    path: Path | None
    exists: bool
    size_bytes: int | None
    modified_utc: str | None
    notes: str


@dataclass(frozen=True)
class Simulator:
    name: str
    udid: str

    def __str__(self) -> str:
        return f"{self.name} ({self.udid})"


class SimctlError(Exception):
    pass


def _simctl(*arguments: str) -> str:
    try:
        completed = subprocess.run(["xcrun", "simctl", *arguments], capture_output=True, text=True)
    except FileNotFoundError as error:
        raise SimctlError(str(error)) from error
    output = completed.stdout.strip()
    if completed.returncode or not output:
        raise SimctlError(" ".join(completed.stderr.split()) or f"simctl {arguments[0]} printed nothing")
    return output


def booted_simulators() -> list[Simulator]:
    listing = json.loads(_simctl("list", "--json", "devices"))
    return [
        Simulator(name=device["name"], udid=device["udid"])
        for devices in listing["devices"].values()
        for device in devices
        if device["state"] == "Booted"
    ]


def _my_mac_containers(bundle_id: str) -> tuple[list[Path], int]:
    """Return the app's containers, which macOS names by UUID, and how many others can't be read."""
    matches: list[Path] = []
    unreadable = 0
    for container in (Path.home() / "Library/Containers").iterdir():
        try:
            with (container / ".com.apple.containermanagerd.metadata.plist").open("rb") as stream:
                metadata = plistlib.load(stream)
        except (FileNotFoundError, NotADirectoryError):
            continue
        except (OSError, plistlib.InvalidFileException):
            unreadable += 1
            continue
        if metadata.get("MCMMetadataIdentifier") == bundle_id:
            matches.append(container)
    return matches, unreadable


def _stat_candidate(label: str, path: Path, notes: str) -> LogCandidate:
    if path.exists():
        stat = path.stat()
        return LogCandidate(
            label=label,
            path=path,
            exists=True,
            size_bytes=stat.st_size,
            modified_utc=datetime.fromtimestamp(stat.st_mtime, tz=UTC).isoformat(),
            notes=notes,
        )
    return _missing_candidate(label, notes, path)


def _missing_candidate(label: str, notes: str, path: Path | None = None) -> LogCandidate:
    return LogCandidate(
        label=label,
        path=path,
        exists=False,
        size_bytes=None,
        modified_utc=None,
        notes=notes,
    )


def _simulator_candidates(
    *, bundle: str, container: str, log: str, notes: str, label_suffix: str = ""
) -> list[LogCandidate]:
    """Return the log of each booted Simulator, since simctl's own `booted` picks any one of several."""
    try:
        simulators = booted_simulators()
    except SimctlError as error:
        return [_missing_candidate("simulator", f"simctl couldn't list the Simulators: {error}")]
    if not simulators:
        return [_missing_candidate("simulator", "No Simulator is booted.")]

    candidates: list[LogCandidate] = []
    for simulator in simulators:
        label = f"simulator {simulator}{label_suffix}"
        try:
            root = Path(_simctl("get_app_container", simulator.udid, bundle, container))
        except SimctlError as error:
            candidates.append(
                _missing_candidate(
                    label, f"simctl found no container for {bundle}, as when it isn't installed: {error}"
                )
            )
        else:
            candidates.append(_stat_candidate(label, root / log, notes))
    return candidates


def app_log_candidates(*, variant: str) -> list[LogCandidate]:
    if variant not in {"dev", "release"}:
        raise ValueError(f"variant must be dev or release, got {variant!r}")

    if variant == "dev":
        bundle = DEV_APP_BUNDLE
        subdir = "PodHavenDev"
    else:
        bundle = PROD_APP_BUNDLE
        subdir = None

    rel = f"Documents/{subdir}/log.ndjson" if subdir else "Documents/log.ndjson"

    candidates = _simulator_candidates(
        bundle=bundle,
        container="data",
        log=rel,
        notes="Settings → Debug → Share Logs saves it to ~/Desktop on this Mac.",
    )

    mac_label = "my mac (Designed for iPhone)"
    mac_containers, unreadable = _my_mac_containers(bundle)
    for container in mac_containers:
        candidates.append(
            _stat_candidate(
                mac_label,
                container / "Data" / rel,
                "Settings → Debug → Share Logs saves a copy; or copy from this host path.",
            )
        )
    if not mac_containers:
        notes = f"The My Mac app has no container for {bundle}, so it has no log here."
        if unreadable:
            notes = f"No container found for {bundle}, but {unreadable} here couldn't be read."
        candidates.append(_missing_candidate(mac_label, notes))

    return candidates


def widget_log_candidates(*, variant: str) -> list[LogCandidate]:
    if variant not in {"dev", "release"}:
        raise ValueError(f"variant must be dev or release, got {variant!r}")

    group = DEV_APP_GROUP if variant == "dev" else PROD_APP_GROUP
    bundle = DEV_APP_BUNDLE if variant == "dev" else PROD_APP_BUNDLE
    notes = "Widget process; separate from app log.ndjson."
    candidates = _simulator_candidates(
        bundle=bundle,
        container=group,
        log="widget-log.ndjson",
        notes=notes,
        label_suffix=" app group",
    )

    candidates.append(
        _stat_candidate(
            "my mac app group",
            Path.home() / "Library/Group Containers" / group / "widget-log.ndjson",
            notes,
        )
    )

    return candidates


def format_candidates(candidates: list[LogCandidate]) -> str:
    lines = [
        "Reference: where PodHaven NDJSON logs may live on this Mac host.",
        "Do not pick a path automatically — ask the user which run they reproduced and",
        "have them provide or confirm the path before analyzing.",
        "",
        "All Development/.dev builds on the same destination share one rolling file.",
        "Worktrees do not get separate log files.",
        "",
    ]
    for candidate in candidates:
        status = "missing"
        if candidate.exists:
            status = f"{candidate.size_bytes or 0:,} bytes, mtime {candidate.modified_utc}"
        lines.append(f"- {candidate.label}: {candidate.path or 'no path'}")
        lines.append(f"  {status}. {candidate.notes}")
    return "\n".join(lines)


def parse_args() -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="List known PodHaven NDJSON log paths (reference only; does not choose a file)."
    )
    parser.add_argument(
        "--widget",
        action="store_true",
        help="List widget-log.ndjson instead of log.ndjson.",
    )
    parser.add_argument(
        "--variant",
        choices=("dev", "release"),
        default="dev",
        help="Development (.dev) or production bundle paths. Default: dev.",
    )
    parser.add_argument("--json", action="store_true", help="Emit JSON.")
    return parser.parse_args()


def main() -> int:
    args = parse_args()
    candidates = (
        widget_log_candidates(variant=args.variant)
        if args.widget
        else app_log_candidates(variant=args.variant)
    )

    if args.json:
        print(json.dumps({"candidates": [asdict(c) for c in candidates]}, indent=2, default=str))
        return 0

    print(format_candidates(candidates))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
