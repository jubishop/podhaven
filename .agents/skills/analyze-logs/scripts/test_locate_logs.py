#!/usr/bin/env python3

"""Unit tests for locate_logs.py."""

from __future__ import annotations

import contextlib
import io
import json
import os
import plistlib
import subprocess
import sys
import tempfile
import unittest
import uuid
from pathlib import Path
from unittest.mock import patch

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.insert(0, str(SCRIPT_DIR))
sys.path.append(str(SCRIPT_DIR.parents[3] / "bin/tests"))

import locate_logs  # noqa: E402
import service_guard  # noqa: E402,F401

PHONE = ("iPhone 18 Pro", "0C1E9C5E-7C0B-4E0B-9E43-3B1D6F0E3A01")
PAD = ("iPad mini", "5D2F8A17-1B1C-4B5B-8D0E-6C7A4F9B2C02")


class FakeSimctl:
    """Stand in for subprocess.run, answering the simctl calls that list devices and find an app's container."""

    def __init__(
        self,
        booted: list[tuple[str, str]] = [],
        shut_down: list[tuple[str, str]] = [],
        containers: dict[tuple[str, ...], Path] = {},
        list_error: str = "",
    ) -> None:
        self.devices = [
            {"name": name, "udid": udid, "state": state}
            for state, devices in (("Shutdown", shut_down), ("Booted", booted))
            for name, udid in devices
        ]
        self.containers = containers
        self.list_error = list_error

    def __call__(self, command: list[str], **_: object) -> subprocess.CompletedProcess[str]:
        tool, action, arguments = command[:2], command[2], command[3:]
        assert tool == ["xcrun", "simctl"], command
        if action == "list":
            assert arguments == ["--json", "devices"], command
            runtime = "com.apple.CoreSimulator.SimRuntime.iOS-27-3"
            error, output = self.list_error, json.dumps({"devices": {runtime: self.devices}})
        else:
            assert action == "get_app_container", command
            container = self.containers.get(tuple(arguments))
            error, output = ("", f"{container}\n") if container else ("No such file or directory", "")
        return subprocess.CompletedProcess(command, 2 if error else 0, "" if error else output, error)


class TestSimulatorLogs(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.home = Path(tmp.name)
        (self.home / "Library/Containers").mkdir(parents=True)
        home = patch.dict(os.environ, HOME=tmp.name)
        home.start()
        self.addCleanup(home.stop)

    def output(self, simctl: FakeSimctl, *args: str) -> str:
        stdout = io.StringIO()
        with (
            patch.object(sys, "argv", ["locate_logs.py", *args]),
            patch.object(locate_logs.subprocess, "run", simctl),
            contextlib.redirect_stdout(stdout),
        ):
            self.assertEqual(locate_logs.main(), 0)
        return stdout.getvalue()

    def make_log(self, udid: str, container: str, log: str) -> tuple[Path, Path]:
        root = self.home / udid / container
        path = root / log
        path.parent.mkdir(parents=True)
        path.write_text("{}\n")
        return root, path

    def test_says_when_none_is_booted(self) -> None:
        for args in ((), ("--widget",)):
            with self.subTest(args=args):
                output = self.output(FakeSimctl(shut_down=[PHONE]), *args)
                self.assertIn("No Simulator is booted.", output)
                self.assertNotIn(PHONE[1], output)
                self.assertIn("- my mac", output)

    def test_says_when_simctl_fails_instead_of_that_none_is_booted(self) -> None:
        output = self.output(FakeSimctl(list_error="Connection interrupted"))

        self.assertNotIn("No Simulator is booted.", output)
        self.assertIn("simctl couldn't list the Simulators: Connection interrupted", output)
        self.assertIn("- my mac", output)

    def test_lists_the_app_and_widget_logs_of_one(self) -> None:
        bundle, group = locate_logs.DEV_APP_BUNDLE, locate_logs.DEV_APP_GROUP
        data, app_log = self.make_log(PHONE[1], "data", "Documents/PodHavenDev/log.ndjson")
        shared, widget_log = self.make_log(PHONE[1], "group", "widget-log.ndjson")
        simctl = FakeSimctl(
            booted=[PHONE],
            shut_down=[PAD],
            containers={(PHONE[1], bundle, "data"): data, (PHONE[1], bundle, group): shared},
        )
        name, udid = PHONE

        self.assertIn(f"- simulator {name} ({udid}): {app_log}\n  3 bytes", self.output(simctl))
        self.assertIn(
            f"- simulator {name} ({udid}) app group: {widget_log}\n  3 bytes",
            self.output(simctl, "--widget"),
        )

    def test_lists_the_log_of_each_of_several(self) -> None:
        bundle, group = locate_logs.DEV_APP_BUNDLE, locate_logs.DEV_APP_GROUP
        containers, logs = {}, {(): [], ("--widget",): []}
        for name, udid in (PHONE, PAD):
            data, app_log = self.make_log(udid, "data", "Documents/PodHavenDev/log.ndjson")
            shared, widget_log = self.make_log(udid, "group", "widget-log.ndjson")
            containers |= {(udid, bundle, "data"): data, (udid, bundle, group): shared}
            logs[()].append(f"- simulator {name} ({udid}): {app_log}")
            logs[("--widget",)].append(f"- simulator {name} ({udid}) app group: {widget_log}")

        for args, lines in logs.items():
            with self.subTest(args=args):
                output = self.output(FakeSimctl(booted=[PHONE, PAD], containers=containers), *args)
                self.assertEqual(output.count("- simulator"), 2)
                for line in lines:
                    self.assertIn(line, output)

    def test_still_lists_one_whose_app_has_no_container(self) -> None:
        bundle = locate_logs.DEV_APP_BUNDLE
        data, app_log = self.make_log(PAD[1], "data", "Documents/PodHavenDev/log.ndjson")

        output = self.output(
            FakeSimctl(booted=[PHONE, PAD], containers={(PAD[1], bundle, "data"): data})
        )

        self.assertIn(f"- simulator {PHONE[0]} ({PHONE[1]}): no path\n  missing", output)
        self.assertIn(f"- simulator {PAD[0]} ({PAD[1]}): {app_log}", output)


class TestMyMacAppLog(unittest.TestCase):
    def setUp(self) -> None:
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.containers = Path(tmp.name) / "Library/Containers"
        self.containers.mkdir(parents=True)
        no_simctl = patch.object(locate_logs.subprocess, "run", side_effect=FileNotFoundError)
        for patcher in (patch.dict(os.environ, HOME=tmp.name), no_simctl):
            patcher.start()
            self.addCleanup(patcher.stop)

    def make_container(self, identifier: str) -> Path:
        container = self.containers / str(uuid.uuid4()).upper()
        container.mkdir()
        metadata = container / ".com.apple.containermanagerd.metadata.plist"
        metadata.write_bytes(plistlib.dumps({"MCMMetadataIdentifier": identifier}))
        return container

    def output(self, variant: str) -> str:
        stdout = io.StringIO()
        argv = ["locate_logs.py", "--variant", variant]
        with patch.object(sys, "argv", argv), contextlib.redirect_stdout(stdout):
            self.assertEqual(locate_logs.main(), 0)
        return stdout.getvalue()

    def test_lists_the_log_in_the_variants_uuid_named_container(self) -> None:
        logs = {
            "dev": self.make_container("com.artisanalsoftware.PodHaven.dev")
            / "Data/Documents/PodHavenDev/log.ndjson",
            "release": self.make_container("com.artisanalsoftware.PodHaven")
            / "Data/Documents/log.ndjson",
        }
        self.make_container("com.artisanalsoftware.PodHaven.dev.PodHavenWidget")
        for log in logs.values():
            log.parent.mkdir(parents=True)
            log.write_text("{}\n")

        for variant, log in logs.items():
            with self.subTest(variant=variant):
                output = self.output(variant)
                self.assertIn(f"- my mac (Designed for iPhone): {log}\n  3 bytes", output)
                self.assertEqual(output.count("my mac"), 1)

    def test_says_the_app_has_no_container_instead_of_giving_a_path(self) -> None:
        self.make_container("com.artisanalsoftware.PodHaven.PodHavenShare")
        (self.containers / "com.apple.Notes").mkdir()

        for variant in ("dev", "release"):
            with self.subTest(variant=variant):
                output = self.output(variant)
                self.assertIn("The My Mac app has no container", output)
                self.assertNotIn(str(self.containers), output)

    def test_says_when_containers_it_cannot_read_may_hide_the_apps(self) -> None:
        container = self.make_container("com.artisanalsoftware.PodHaven.dev")
        (container / ".com.apple.containermanagerd.metadata.plist").chmod(0)

        output = self.output("dev")

        self.assertNotIn("The My Mac app has no container", output)
        self.assertIn("but 1 here couldn't be read", output)


if __name__ == "__main__":
    unittest.main()
