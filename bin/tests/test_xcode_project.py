"""Check that PodHaven's build settings live in Config/*.xcconfig, that every target shares those it must, and that the
extensions get the app's code from PodHavenKit."""

from pathlib import Path
import re
import unittest

import service_guard


ROOT = Path(__file__).resolve().parents[2]
PROJECT = ROOT / "PodHaven.xcodeproj/project.pbxproj"
CONFIG = ROOT / "Config"
# The files of the app that an extension compiles too, by the extension. Anything else they share is in PodHavenKit.
SHARED_FILES = {
    # App Intents reads an intent's metadata from each target that offers it, and these run the app's playback, which
    # PodHavenKit doesn't hold.
    "PodHavenWidget": {f"Widget/Intents/{name}Intent.swift"
                       for name in ("FinishEpisode", "PlayEpisode", "PlayPause", "SkipBackward", "SkipForward")},
}


class XcodeProjectTests(unittest.TestCase):
    def test_the_project_file_holds_no_build_settings(self):
        # Xcode writes a setting changed in its editor there, where it overrides the configuration files.
        blocks = re.findall(r"buildSettings = \{(.*?)\};", PROJECT.read_text(), re.S)
        self.assertTrue(blocks, "No build configurations found")
        self.assertEqual([block.strip() for block in blocks if block.strip()], [],
                         "Move these settings to a file in Config")

    def test_extensions_compile_only_the_app_files_that_cannot_be_in_the_package(self):
        project = PROJECT.read_text()
        app = re.search(r"isa = PBXFileSystemSynchronizedRootGroup;\s*exceptions = \(([^)]*)\);\s*path = PodHaven;", project)
        self.assertIsNotNone(app, "No synchronized PodHaven folder found")
        shared = {}
        for identifier in re.findall(r"\b[0-9A-F]{24}\b", app[1]):
            files, target = re.search(rf"^\t\t{identifier} /\*.*?\*/ = \{{\n\t\t\tisa = \w+;\n\t\t\tmembershipExceptions = "
                                      r"\((.*?)\);\n\t\t\ttarget = \w+ /\* (\w+) \*/;", project, re.M | re.S).groups()
            if target != "PodHaven":
                shared[target] = {name.strip().strip('"') for name in files.split(",") if name.strip()}
        self.assertEqual(shared, SHARED_FILES, "Put code an extension shares with the app in PodHavenKit, or give the "
                         "reason it can't be there in SHARED_FILES")

    def test_no_test_bundle_gets_a_second_copy_of_factory_or_sentry(self):
        # A second copy has containers of its own, without the registered fakes, so tests resolve production types.
        # Xcode shares the FactoryKit product as a framework, but FactoryTesting brings in its target's objects too, and
        # the app's test bundle gets the product through PodHavenKitTesting.
        self.assertNotIn("FactoryTesting", PROJECT.read_text())
        self.assertNotIn("FactoryTesting", (ROOT / "PodHavenKit/Package.swift").read_text())
        names = self.products("PodHavenTests")
        self.assertIn("PodHavenKitTesting", names)
        self.assertFalse(names & {"AppTelemetry", "FactoryKit", "GRDB", "PodHavenData", "PodHavenKit", "Sentry"}, names)

    def test_no_extension_links_the_database_the_feed_parser_or_sentry(self):
        # An extension links everything in a library it imports, and a widget or share sheet has little memory and time.
        extensions = re.findall(r'/\* (\w+) \*/ = \{\s*isa = PBXNativeTarget;[^}]*?productType = '
                                r'"com\.apple\.product-type\.app-extension";', PROJECT.read_text())
        self.assertEqual(len(extensions), 3, extensions)
        for extension in extensions:
            self.assertFalse(self.products(extension) & {"AppTelemetry", "GRDB", "PodHavenData", "Sentry", "XMLCoder"},
                             extension)
        kit = re.search(r'\.target\(\s*name: "PodHavenKit",\s*dependencies: \[(.*?)\n      \]',
                        (ROOT / "PodHavenKit/Package.swift").read_text(), re.S)
        self.assertIsNotNone(kit, "No PodHavenKit target found")
        self.assertNotRegex(kit[1], "AppTelemetry|GRDB|Sentry|XMLCoder")

    def products(self, target):
        """Return the names of the package products that target links."""
        found = re.search(rf"/\* {target} \*/ = \{{\s*isa = PBXNativeTarget;[^}}]*?packageProductDependencies = \((.*?)\);",
                          PROJECT.read_text(), re.S)
        self.assertIsNotNone(found, f"No {target} target that links packages found")
        return set(re.findall(r"/\* (\w+) \*/", found[1]))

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
