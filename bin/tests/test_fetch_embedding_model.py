"""Run bin/fetch-embedding-model with a home folder of its own and a fake curl that serves a small archive."""

import hashlib
import os
from pathlib import Path
import sys
import tempfile
import time
import unittest
import zipfile

import hang_guard
import service_guard


SCRIPT = Path(__file__).resolve().parents[2] / "bin/fetch-embedding-model"
FAKE_CURL = """#!/bin/sh
echo "$*" >> "$FETCH_TEST/curl-calls"
while [ $# -gt 0 ]; do
  if [ "$1" = --output ]; then cp "$FETCH_TEST/served.zip" "$2"; exit; fi
  shift
done
exit 1
"""


class FetchEmbeddingModelTests(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix="fetch-embedding-model-test-")
        self.addCleanup(temporary.cleanup)
        self.directory = Path(temporary.name)
        self.cache = self.directory / "home/.cache/podhaven/embedding-model"
        self.app = self.directory / "PodHaven.app"
        self.app.mkdir()
        fakes = self.directory / "fakes"
        fakes.mkdir()
        (fakes / "curl").write_text(FAKE_CURL)
        (fakes / "curl").chmod(0o755)
        self.env = dict(os.environ, HOME=str(self.directory / "home"), FETCH_TEST=str(self.directory),
                        PATH=f"{fakes}{os.pathsep}{os.environ['PATH']}")
        self.serve(b"weights")
        self.script = self.directory / "fetch-embedding-model"
        self.pin()

    def serve(self, weights):
        with zipfile.ZipFile(self.directory / "served.zip", "w") as archive:
            archive.writestr("BGESmall/model.aimodel/main.mlirb", weights)
            archive.writestr("BGESmall/LICENSE", "MIT License")

    def pin(self):
        """Copy the script with its pinned checksum changed to the served archive's."""
        source = SCRIPT.read_text()
        pinned = source.split('SHA256 = "')[1].split('"')[0]
        served = hashlib.sha256((self.directory / "served.zip").read_bytes()).hexdigest()
        self.script.write_text(source.replace(pinned, served))

    def fetch(self, *arguments):
        return hang_guard.run([sys.executable, str(self.script), *(arguments or [str(self.app)])], env=self.env,
                              text=True, capture_output=True)

    def downloads(self):
        calls = self.directory / "curl-calls"
        return len(calls.read_text().splitlines()) if calls.exists() else 0

    def test_a_second_build_reuses_the_download(self):
        for _ in range(2):
            result = self.fetch()
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual((self.app / "BGESmall/model.aimodel/main.mlirb").read_bytes(), b"weights")
            self.assertEqual((self.app / "BGESmall/LICENSE").read_text(), "MIT License")
        self.assertEqual(self.downloads(), 1)

    def test_a_download_with_another_checksum_never_reaches_the_app(self):
        self.serve(b"changed weights")
        result = self.fetch()
        self.assertEqual(result.returncode, 1)
        self.assertIn("error: Could not fetch the embedding model", result.stderr)
        self.assertEqual(list(self.app.iterdir()), [])
        self.assertEqual(list(self.cache.iterdir()), [])

    def test_a_stalled_download_ends(self):
        self.fetch()
        call = (self.directory / "curl-calls").read_text()
        for limit in ("--connect-timeout ", "--speed-limit ", "--speed-time "):
            self.assertIn(limit, call)

    def test_a_damaged_cached_download_is_fetched_again(self):
        self.fetch()
        [archive] = self.cache.iterdir()
        archive.write_bytes(b"damaged")
        result = self.fetch()
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(self.downloads(), 2)

    def test_a_new_model_replaces_the_old_one_in_the_app(self):
        self.fetch()
        (self.app / "BGESmall/old").touch()
        self.serve(b"new weights")
        self.pin()
        self.fetch()
        self.assertEqual((self.app / "BGESmall/model.aimodel/main.mlirb").read_bytes(), b"new weights")
        self.assertFalse((self.app / "BGESmall/old").exists())

    def test_downloads_unused_for_a_month_are_removed(self):
        self.cache.mkdir(parents=True)
        old, recent = self.cache / "old.zip", self.cache / "recent.zip"
        for path, days in ((old, 31), (recent, 29)):
            path.touch()
            os.utime(path, (time.time() - days * 86400,) * 2)
        self.fetch()
        self.assertFalse(old.exists())
        self.assertTrue(recent.exists())

    def test_it_needs_one_folder(self):
        self.assertEqual(self.fetch("--unknown").returncode, 2)
        self.assertEqual(self.fetch("--help").returncode, 0)
        self.assertEqual(self.downloads(), 0)


if __name__ == "__main__":
    unittest.main()
