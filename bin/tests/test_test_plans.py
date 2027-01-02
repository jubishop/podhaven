"""Check that each test plan runs the suites it is for, and that bin/check-ios runs every plan."""

import json
from pathlib import Path
import re
import unittest

import service_guard

ROOT = Path(__file__).resolve().parents[2]
TESTS = ROOT / "PodHavenTests"
KIT_TESTS = ROOT / "PodHavenKit/Tests/PodHavenKitTests"
# Tests open in-memory DatabaseQueues, so the package's suites in these files, which use the database types directly,
# also run on the DatabasePool that production opens.
DATABASE_SUITES = ("**/*RepoTests.swift", "TagsTests.swift", "DatabaseTests/RepoFreshnessCadenceTests.swift",
                   "QueueTests.swift", "ObservatoryTests/*.swift")
# By the folder of their target. Their budgets must not count other tests' work.
TIMING_SUITES = {TESTS: {"OPMLLargeImportTests"}, KIT_TESTS: {"SiriLargeCatalogTests"}}
SUITE = re.compile(r"^@Suite\b.*\n(?:@\w+ |final )*(?:actor|class|enum|struct) (\w+)", re.M)


def targets(plan):
    return {target["target"]["name"]: target
            for target in json.loads((ROOT / f"{plan}.xctestplan").read_text())["testTargets"]}


def variables(plan):
    options = json.loads((ROOT / f"{plan}.xctestplan").read_text())["defaultOptions"]
    return {entry["key"]: entry["value"] for entry in options["environmentVariableEntries"]}


class TestPlanTests(unittest.TestCase):
    def assert_names(self, suites, expected):
        # Xcode ignores a plain list of names here, as an older plan format has, without a word.
        self.assertEqual(suites, {"suites": [{"name": suite} for suite in sorted(expected)]})

    def test_the_database_plan_runs_every_database_suite_on_a_pool(self):
        suites = set()
        for pattern in DATABASE_SUITES:
            paths = sorted(KIT_TESTS.glob(pattern))
            self.assertTrue(paths, f"No test file matches {pattern}")
            for path in paths:
                text = path.read_text()
                found = SUITE.findall(text)
                self.assertEqual(len(found), len(re.findall(r"^@Suite\b", text, re.M)),
                                 f"Put each top-level @Suite in {path.name} on one line, just above its type")
                suites.update(found)
        database = targets("PodHavenDatabase")
        self.assertEqual(set(database), {KIT_TESTS.name})
        self.assert_names(database[KIT_TESTS.name]["selectedTests"], suites)
        self.assertEqual(variables("PodHavenDatabase").get("PODHAVEN_TEST_DATABASE"), "pool")

    def test_the_timing_plan_runs_exactly_the_suites_the_main_plan_skips(self):
        main, timing = targets("PodHaven"), targets("PodHavenTiming")
        self.assertEqual(set(timing), {folder.name for folder in TIMING_SUITES})
        for folder, suites in TIMING_SUITES.items():
            self.assert_names(main[folder.name]["skippedTests"], suites)
            self.assert_names(timing[folder.name]["selectedTests"], suites)
            for suite in suites:
                declarations = [path for path in folder.rglob("*.swift")
                                if re.search(rf"\b(?:struct|class|actor|enum) {suite}\b", path.read_text())]
                self.assertEqual(len(declarations), 1, suite)

    def test_the_main_plan_runs_every_test_target(self):
        self.assertEqual(set(targets("PodHaven")), {"PodHavenTests", "PodHavenKitTests", "PodHavenUITests"})

    def test_the_project_lists_each_package_whose_tests_a_plan_runs(self):
        # Xcode drops a plan's package tests, without a word when it builds every test, unless the package is also in
        # the project's files. A package dependency alone doesn't count.
        project = (ROOT / "PodHaven.xcodeproj/project.pbxproj").read_text()
        for path in ROOT.glob("*.xctestplan"):
            for name, target in targets(path.stem).items():
                folder = target["target"]["containerPath"].removeprefix("container:")
                if folder != "PodHaven.xcodeproj":
                    self.assertRegex(project, rf"isa = PBXFileReference; lastKnownFileType = wrapper; path = {folder};",
                                     f"{name} in {path.name}")

    def test_check_ios_runs_every_plan_and_the_timing_plan_alone(self):
        plans = {path.stem for path in ROOT.glob("*.xctestplan")}
        settings = json.loads((ROOT / ".project-starter.json").read_text())["bundles"]["ios-app"]
        further = {plan["name"]: plan for plan in settings["moreTestPlans"]}
        self.assertEqual(plans, {settings["testPlan"], *further})
        self.assertTrue(further["PodHavenTiming"]["alone"])
        self.assertLessEqual({f"{plan}.xctestplan" for plan in plans}, set(settings["checkedPaths"]))

    def test_no_plan_has_its_tests_run_on_clones_of_the_simulator(self):
        # With "parallelizable": true, xcodebuild boots clones, though it runs every Swift Testing test in one process.
        # Without the key, those tests still run in parallel, on one Simulator.
        for path in ROOT.glob("*.xctestplan"):
            for name, target in targets(path.stem).items():
                self.assertNotIn("parallelizable", target, f"{name} in {path.name}")


if __name__ == "__main__":
    unittest.main()
