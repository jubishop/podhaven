"""Check that PodHaven's build settings live in Config/*.xcconfig, and that every target shares those it must."""

from pathlib import Path
import re
import unittest

import service_guard


ROOT = Path(__file__).resolve().parents[2]
PROJECT = ROOT / "PodHaven.xcodeproj/project.pbxproj"
CONFIG = ROOT / "Config"


class XcodeProjectTests(unittest.TestCase):
    def test_the_project_file_holds_no_build_settings(self):
        # Xcode writes a setting changed in its editor there, where it overrides the configuration files.
        blocks = re.findall(r"buildSettings = \{(.*?)\};", PROJECT.read_text(), re.S)
        self.assertTrue(blocks, "No build configurations found")
        self.assertEqual([block.strip() for block in blocks if block.strip()], [],
                         "Move these settings to a file in Config")

    def assert_every_target_shares(self, setting, value=".+"):
        """Require Base.xcconfig, which both variants include, to set setting to value, and no other file to set it."""
        found = {}
        for path in CONFIG.glob("*.xcconfig"):
            for match in re.findall(rf"(?m)^\s*{setting}(?:\[[^\]]*\])*\s*=\s*(.*?)\s*$", path.read_text()):
                found.setdefault(path.name, []).append(match)
        self.assertEqual(list(found), ["Base.xcconfig"], f"Only Base.xcconfig may set {setting}")
        self.assertEqual(len(found["Base.xcconfig"]), 1, f"Base.xcconfig must set {setting} once")
        self.assertRegex(found["Base.xcconfig"][0], rf"\A{value}\Z")

    def test_every_target_shares_one_ios_deployment_target(self):
        # The system won't load an extension whose deployment target is newer than the OS.
        self.assert_every_target_shares("IPHONEOS_DEPLOYMENT_TARGET")

    def test_every_target_inherits_compilation_caching(self):
        # Without the compilation cache, Xcode keeps an explicit module whose inputs look older than it, as a binary
        # package's headers do after its pin changes, so the target compiles against the other pin's module and fails.
        self.assert_every_target_shares("COMPILATION_CACHE_ENABLE_CACHING", "YES")

    def test_every_target_bounds_the_compilation_cache(self):
        # Without a limit, Xcode lets the cache that every checkout shares grow to half the disk's free space.
        self.assert_every_target_shares("COMPILATION_CACHE_LIMIT_SIZE", "60G")

    def test_a_swift_warning_fails_every_target_s_build(self):
        # An incremental build compiles only what changed, so its log misses a warning in a file an earlier build
        # compiled. As an error, the warning fails each build until it is fixed.
        self.assert_every_target_shares("SWIFT_TREAT_WARNINGS_AS_ERRORS", "YES")


if __name__ == "__main__":
    unittest.main()
