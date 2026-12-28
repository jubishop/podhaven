"""Check settings that every PodHaven Xcode build configuration must share."""

from pathlib import Path
import re
import unittest

import service_guard


PROJECT = Path(__file__).resolve().parents[2] / "PodHaven.xcodeproj/project.pbxproj"


class XcodeProjectTests(unittest.TestCase):
    def test_every_configuration_shares_one_ios_deployment_target(self):
        # The system won't load an extension whose deployment target is newer than the OS.
        targets = re.findall(r"(?m)^\s*IPHONEOS_DEPLOYMENT_TARGET\s*=\s*\"?([^\";]+)\"?;", PROJECT.read_text())
        self.assertTrue(targets, "No IPHONEOS_DEPLOYMENT_TARGET found")
        self.assertEqual(len(set(targets)), 1, f"Mixed iOS deployment targets: {sorted(set(targets))}")

    def assert_project_sets(self, setting, value="YES"):
        """Require every one of the project's own configurations to set setting to value, and no target to override it."""
        text = PROJECT.read_text()
        project_list = re.search(r"buildConfigurationList = (\w+) /\* Build configuration list for PBXProject ", text)
        self.assertIsNotNone(project_list, "No project build configuration list found")
        configurations = re.search(rf"(?ms)^\s*{project_list[1]} /\*.*?buildConfigurations = \((.*?)\);", text)
        self.assertIsNotNone(configurations, "No project build configurations found")
        identifiers = re.findall(r"\b([0-9A-F]{24})\b", configurations[1])
        self.assertTrue(identifiers, "The project lists no build configurations")
        for identifier in identifiers:
            with self.subTest(configuration=identifier):
                block = re.search(rf"(?ms)^\s*{identifier} /\* (\w+) \*/ = \{{.*?^\s*name = \1;", text)
                self.assertIsNotNone(block, f"No build configuration {identifier} found")
                self.assertTrue(f"{setting} = {value};" in block[0],
                                f"The project's {block[1]} configuration must set {setting}")
        values = set(re.findall(rf"(?m)^\s*{setting}\s*=\s*\"?([^\";]+)\"?;", text))
        self.assertEqual(values, {value}, f"A target must not override the project's {setting}")

    def test_every_target_inherits_compilation_caching(self):
        # Without the compilation cache, Xcode keeps an explicit module whose inputs look older than it, as a binary
        # package's headers do after its pin changes, so the target compiles against the other pin's module and fails.
        self.assert_project_sets("COMPILATION_CACHE_ENABLE_CACHING")

    def test_every_target_bounds_the_compilation_cache(self):
        # Without a limit, Xcode lets the cache that every checkout shares grow to half the disk's free space.
        self.assert_project_sets("COMPILATION_CACHE_LIMIT_SIZE", "60G")

    def test_a_swift_warning_fails_every_target_s_build(self):
        # An incremental build compiles only what changed, so its log misses a warning in a file an earlier build
        # compiled. As an error, the warning fails each build until it is fixed.
        self.assert_project_sets("SWIFT_TREAT_WARNINGS_AS_ERRORS")


if __name__ == "__main__":
    unittest.main()
