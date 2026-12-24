#!/usr/bin/env python3

"""Unit tests for locate_logs.py."""

from __future__ import annotations

import contextlib
import io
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
import service_guard  # noqa: E402


class TestSimulatorLookup(unittest.TestCase):
    def test_widget_log_uses_specific_app_group_container(self) -> None:
        with tempfile.TemporaryDirectory() as tmp:
            completed = subprocess.CompletedProcess(
                args=[],
                returncode=0,
                stdout=f"{tmp}\n",
                stderr="",
            )
            with patch.object(locate_logs.subprocess, "run", return_value=completed) as run_mock:
                candidates = locate_logs.widget_log_candidates(variant="dev")

        self.assertEqual(
            run_mock.call_args.args[0],
            [
                "xcrun",
                "simctl",
                "get_app_container",
                "booted",
                locate_logs.DEV_APP_BUNDLE,
                locate_logs.DEV_APP_GROUP,
            ],
        )
        self.assertEqual(candidates[0].path, Path(tmp) / "widget-log.ndjson")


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
        self.make_container("com.artisanalsoftware.PodHaven.debug")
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
