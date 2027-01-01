"""Choose the UI tests that a landing check runs: those the change since the default branch could affect.

UI tests are nearly all of a full check's time, so bin/check-ios --landing runs only the ones a change selects, and
everything else a full check runs. The uiTestMap setting names the adopter's map, a JSON file among its covered files:

  {"target": "AppUITests", "folder": "ios/AppUITests", "smoke": ["LaunchTests"],
   "covers": {"LaunchTests": [], "ListTests": ["ios/App/List*"]}, "none": ["server/*"]}

covers maps every UI test class that the test plan runs to the covered files it tests most directly, as fnmatch globs in
which * also crosses folders. A changed file in folder that declares test classes selects those. Any other changed file
selects each class whose globs match it, or nothing when only a none glob does. One that nothing matches, such as a
helper the UI tests share, selects the smoke classes, and so does a change to the settings a check reads. A class that
covers leaves out, or a name that no class has, is an error, so the map can't fall behind the tests.

A selection is a sorted list of classes, or None for every test: without a map, or without a default branch to compare
with. bin/check-ios records it with a landing check's pass, and bin/pre-push-ios accepts that pass only for a push
whose own selection it holds.
"""

from fnmatch import fnmatchcase
import json
import re
import subprocess

import _ios_app as app

CLASS = re.compile(r"\bclass\s+(\w+)\s*:\s*(\w+)")
FIELDS = {"target": str, "folder": str, "smoke": list, "covers": dict, "none": list}


class MapError(ValueError):
    """The map can't choose UI tests until it is fixed."""


def fork_point(commit="HEAD", remote="origin"):
    """Return the commit where this one left the remote's default branch, or None when that isn't known here."""
    try:
        return app.git("merge-base", commit, f"refs/remotes/{remote}/HEAD").strip()
    except (OSError, subprocess.CalledProcessError):
        return None


def _names(text):
    return [name for name in text.split("\0") if name]


def _strings(value):
    return isinstance(value, list) and all(isinstance(item, str) and item for item in value)


def _changed(found, base, commit):
    """The covered files that differ between base and the commit, or the checkout when commit is None, without the
    bundle's swift-format rules, which no UI test can depend on."""
    paths = ["--", *app.pathspecs(found, formatter=False)]
    changed = _names(app.git("diff", "--name-only", "--no-renames", "-z", base, *([commit] if commit else []), *paths))
    if not commit:
        changed += _names(app.git("ls-files", "--others", "--exclude-standard", "-z", *paths))
    return sorted(set(changed))


def _read(path, commit):
    """Return the file's text, which is empty for one that isn't text, or None without the file."""
    try:
        return app.git("show", f"{commit}:{path}") if commit else (app.ROOT / path).read_text()
    except UnicodeDecodeError:
        return ""
    except (OSError, subprocess.CalledProcessError):
        return None


def _load(path, commit):
    text = _read(path, commit)
    if text is None:
        raise MapError(f"{path}, which the uiTestMap setting names, can't be read")
    try:
        chosen = json.loads(text)
    except ValueError as error:
        raise MapError(f"{path} isn't JSON: {error}") from None
    if not isinstance(chosen, dict) or set(chosen) != set(FIELDS) or not all(
            isinstance(chosen[name], kind) for name, kind in FIELDS.items()):
        raise MapError(f"{path} must hold exactly target and folder, as text, smoke and none, as lists, and covers, "
                       "as an object")
    if not (chosen["target"] and chosen["folder"] and chosen["smoke"] and _strings(chosen["smoke"])
            and _strings(chosen["none"]) and all(map(_strings, chosen["covers"].values()))):
        raise MapError(f"{path} must name a target, a folder, and at least one smoke class, and list its globs as text")
    return chosen


def _classes(folder, commit):
    """Map each Swift file in the folder to the UI test classes it declares, none for a file of helpers."""
    if commit:
        paths = _names(app.git("ls-tree", "-r", "--name-only", "-z", commit, "--", folder))
    else:
        paths = _names(app.git("ls-files", "--cached", "--others", "--exclude-standard", "-z", "--", folder))
    return {path: [name for name, parent in CLASS.findall(_read(path, commit) or "")
                   if parent == "XCTestCase" or name.endswith("Tests")]
            for path in paths if path.endswith(".swift")}


def _skipped(targets, target):
    """The classes of this target that the test plan never runs, or raise MapError when it has no such target."""
    entries = [entry for entry in targets if entry["target"]["name"] == target]
    if not entries:
        raise MapError(f"the test plan runs no target named {target}, which the UI test map names")
    skipped = entries[0].get("skippedTests", [])
    if not _strings(skipped):
        raise MapError(f"the test plan's skippedTests for {target} isn't a list of names, the only form read here")
    # A name with a slash skips one test of a class that still runs.
    return {name for name in skipped if "/" not in name}


def select(found, targets, base, commit=None):
    """Return the UI test classes that the change from base to the commit, or to the checkout, could affect, or None
    for every test. targets are the test plan's."""
    path = found["uiTestMap"]
    if not path or not base:
        return None
    chosen = _load(path, commit)
    declared = _classes(chosen["folder"], commit)
    runnable = {name for names in declared.values() for name in names} - _skipped(targets, chosen["target"])
    covers = chosen["covers"]
    problems = [f"covers leaves out {name}" for name in sorted(runnable - set(covers))]
    problems += [f"it names {name}, which isn't a class that the test plan runs from {chosen['folder']}"
                 for name in sorted({*covers, *chosen["smoke"]} - runnable)]
    if problems:
        raise MapError(f"{path} doesn't match the UI tests: " + "; ".join(problems))
    smoke, selected = set(chosen["smoke"]), set()
    if app.checked_settings(base) != app.checked_settings(commit):
        selected |= smoke
    for name in _changed(found, base, commit):
        if declared.get(name):
            selected |= set(declared[name]) & runnable
            continue
        if name.startswith(chosen["folder"].rstrip("/") + "/") and _read(name, commit) is None:
            # A deleted test file leaves nothing of its own to run, and the map and the build show who still used it.
            continue
        matched = {test for test, globs in covers.items() if any(fnmatchcase(name, glob) for glob in globs)}
        if matched:
            selected |= matched
        elif not any(fnmatchcase(name, glob) for glob in chosen["none"]):
            selected |= smoke
    return sorted(selected)


def only_testing(found, targets, selected):
    """Name what xcodebuild runs for this selection: every other target of the test plan, and the selected classes."""
    target = _load(found["uiTestMap"], None)["target"]
    others = [entry["target"]["name"] for entry in targets if entry["target"]["name"] != target]
    return [*others, *(f"{target}/{name}" for name in selected)]


def ran(found, selected, test):
    """Report whether a check of this selection ran this test, or test bundle, given by its -only-testing name."""
    if selected is None:
        return True
    target, _, name = test.partition("/")
    if target != _load(found["uiTestMap"], None)["target"]:
        return True
    return name.partition("/")[0] in selected if name else bool(selected)
