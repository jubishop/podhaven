"""Check that .agents/production_paths.py names all of PodHaven's production code."""

import json
from modulefinder import ModuleFinder
from pathlib import Path
import re
import runpy
import subprocess
import tempfile
import unittest

import service_guard

ROOT = Path(__file__).resolve().parents[2]
DEFINITION = runpy.run_path(str(ROOT / ".agents/production_paths.py"))
AGENT, LEFT_OUT = set(DEFINITION["CLEANUP_AGENT"]), set(DEFINITION["LEFT_OUT"])
BUILD_PROGRAMS = set(DEFINITION.get("BUILD_PROGRAMS", ()))
# A folder of tests, or of a package's helpers for them.
TEST_CODE = re.compile(r"(?:Tests|KitTesting)/")


class ProductionPathsTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.manifest = json.loads((ROOT / ".project-starter.json").read_text())
        listing = subprocess.run(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"], cwd=ROOT,
                                 check=True, capture_output=True, text=True).stdout
        cls.files = {path for path in listing.split("\0") if (ROOT / path).is_file()}
        # A tree of the checkout's file names, uncommitted ones included, in a repository of its own.
        with tempfile.TemporaryDirectory(prefix="production paths ") as folder:
            def git(*arguments, given=""):
                return subprocess.run(["git", *arguments], cwd=folder, input=given, check=True, capture_output=True,
                                      text=True).stdout.strip()

            git("init")
            empty = git("hash-object", "-w", "--stdin")
            git("update-index", "-z", "--index-info", given="".join(f"100644 {empty}\t{path}\0" for path in cls.files))
            cls.production = DEFINITION["production_paths"](Path(folder), git("write-tree"))

    def test_each_module_the_cleanup_agent_loads_is_named_or_left_out(self):
        program = ROOT / DEFINITION["CLEANUP_AGENT"][0]
        # Python puts the program's folder first on sys.path. The finder reads every import, one in a function included,
        # but not a left-out module's own, so a Project Starter sync that adds one there can't fail this.
        finder = ModuleFinder(path=[str(program.parent)], excludes=[Path(path).stem for path in LEFT_OUT])
        finder.run_script(str(program))
        # A module built into the interpreter has no file.
        loaded = {str(Path(module.__file__).relative_to(ROOT)) for module in finder.modules.values() if module.__file__}
        self.assertEqual(loaded, AGENT, "Name each module the agent loads in production_paths.py, in CLEANUP_AGENT or, "
                         "with the reason, LEFT_OUT")
        self.assertLessEqual({Path(path).stem for path in LEFT_OUT}, set(finder.badmodules),
                             "Remove each module the agent no longer loads from production_paths.py's LEFT_OUT")

    def test_each_module_left_out_is_one_project_starter_manages(self):
        self.assertLessEqual(LEFT_OUT, set(self.manifest["managed"]))

    def test_of_the_tooling_only_the_cleanup_agent_and_build_programs_are_production_code(self):
        self.assertEqual({path for path in self.production if not path.startswith(("Config/", "PodHaven"))},
                         AGENT | BUILD_PROGRAMS)

    def test_each_script_a_build_phase_makes_app_files_with_is_production_code(self):
        project = (ROOT / "PodHaven.xcodeproj/project.pbxproj").read_text()
        # A phase that makes files names its script as an input, so Xcode runs it again when the script changes.
        scripts = set(re.findall(r'"\$\(SRCROOT\)/(bin/[^"]+)"', project))
        self.assertIn("bin/fetch-embedding-model", scripts)
        self.assertEqual(scripts - self.production, set())

    def test_all_swift_and_settings_the_app_builds_from_are_production_code(self):
        project = (ROOT / "PodHaven.xcodeproj/project.pbxproj").read_text()
        targets = set(re.findall(r"isa = PBXFileSystemSynchronizedRootGroup;.*?\bpath = (\w+);", project, re.S))
        packages = set()
        found = re.findall(r"\brelativePath = \"?([^\";]+)\"?;", project)
        while found:
            package = found.pop()
            if package not in packages:
                packages.add(package)
                # A package can build from another one that the project doesn't list.
                manifest = (ROOT / package / "Package.swift").read_text()
                found += [str((ROOT / package / path).resolve().relative_to(ROOT))
                          for path in re.findall(r'\.package\(path: "([^"]+)"', manifest)]
        self.assertIn("PodHaven", targets)
        self.assertIn("PodHavenMacros", packages)
        folders = tuple(folder + "/" for folder in (targets - {"PodHavenTests", "PodHavenUITests"}) | packages)
        built = {path for path in self.files if path.endswith(".xcconfig")
                 or path.startswith(folders) and path.endswith(".swift") and not TEST_CODE.search(path)}
        self.assertEqual(built - self.production - set(self.manifest["production"]), set())

    def test_no_test_is_production_code(self):
        self.assertEqual({path for path in self.production if TEST_CODE.search(path)}, set())


if __name__ == "__main__":
    unittest.main()
