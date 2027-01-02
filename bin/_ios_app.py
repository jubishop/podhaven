"""The ios-app bundle's settings, toolchain, and records of iOS checks, which its commands share.

An adopter's .project-starter.json holds the bundle's settings under bundles.ios-app, which settings() reads and
checks. bin/check-ios records a pass for the exact covered files it tested, the files checkedPaths names at a commit
and the bundle's own .swift-format and AppTelemetry package, with the commit's CHECKED_SETTINGS and the toolchain,
which names the CHECK_SCRIPTS' content too, in the clone's Git directory, so every worktree shares the records,
one for each toolchain.
bin/check-ios --reuse and --verify and the pre-push gate read them.
Only a check's format step reads .swift-format and bin/format-swift, so a pass has a second record without them, from
which --reuse completes it for another formatter by running that step alone.
A landing check's pass, which ran only some UI tests, has a record of its own that names them, so it never stands for
a full check's.
A check that failed on tests leaves a record too, for the same files and toolchain without those two, which no test
reads, so that a check that passes them can report those tests as flaky.
"""

from datetime import datetime, timedelta, timezone
import functools
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile

from _checks import bundle_settings

BUNDLE = "ios-app"
ROOT = Path(__file__).resolve().parents[1]
# Every command that runs xcodebuild or swift writes its output here, which the bundle's .build/ line ignores.
XCODE_OUTPUT = ROOT / ".build/xcode"
FORMAT_CONFIGURATION = ".swift-format"
# The check script that only reads Swift files, so its content can change no build or test. An app's build phase may run
# it, but as a check's format step does, with the same result.
FORMATTER = "bin/format-swift"
# The bundle's AppTelemetry package files that build into the app, its production files in bundle.json, so the app's
# files include them whatever checkedPaths holds; the package's README doesn't build into it.
PACKAGE_FILES = ("Packages/AppTelemetry/Package.swift", "Packages/AppTelemetry/Sources")
# The bundle's scripts whose rules decide whether a check passes, which bundle.json lists as checked files beside
# .swift-format. They aren't covered files: a pass depends on their content, as on the Xcode version, so a sync that
# changes one makes the next check run again, while the push gate compares only files_key, which leaves them out, so
# it lets that sync's commit through.
CHECK_SCRIPTS = ("bin/check-ios", "bin/check-swift-results", FORMATTER, "bin/_ios_app.py", "bin/_ios_simulators.py",
                 "bin/_ios_tests.py", "bin/_ios_ui_tests.py")
MANIFEST = ".project-starter.json"
# Each is a Simulator that the check creates and deletes.
DESTINATIONS = ("iPhone", "iPad")
STORE = "ios-app-checks"
LIFETIME = timedelta(days=7)
# The most that a record keeps of a test's failure text, which can quote whole values that a test compared.
FAILURE_TEXT_LIMIT = 2000
# A build log's warning lines, and two that are no build diagnostics: what the App Intents extractor prints for targets
# that don't link App Intents, which result bundles don't count, and what SwiftPM prints as it empties its manifest
# cache, which all the Mac's builds share, once that is full.
WARNING = re.compile(r"(?:^|\s)warning:", re.IGNORECASE)
NOT_A_WARNING = re.compile(r"appintentsmetadataprocessor\[\d+:\d+\] warning: Metadata extraction skipped, "
                           r"no AppIntents\.framework dependency found$|"
                           r"^warning: (?:'[^']+': )?truncating MANIFEST_CACHE cache database since it reached max "
                           r"size of \d+ bytes$")
# What xcodebuild says of the result bundle when a stop interrupts a test that doesn't end, which no build prints.
UNFINISHED_BUNDLE = re.compile(r"IDEResultKit: Warning: While writing a result bundle to ")
# swift test colors its diagnostics even when its output goes to a file.
TERMINAL_ESCAPE = re.compile(r"\x1b(?:\[[0-?]*[ -/]*[@-~]|\][^\x07\x1b]*(?:\x07|\x1b\\))")
# bin/check-swift-results's exit status for a test run whose only failures came from outside its tests.
OUTSIDE = 3
# How each line begins that bin/check-swift-results quotes from an app's own log. bin/check-ios shows it but keeps it
# out of its report, since a release quotes that in a GitHub issue that may be public.
LOG_QUOTE = "  | "
LANE_NAME = re.compile(r"[a-z][a-z0-9-]*")
CONFIG_KEY = re.compile(r"[A-Za-z][A-Za-z0-9-]*(?:\.[^\s.]+)*\.[A-Za-z][A-Za-z0-9-]*")


def _strings(value, empty):
    return isinstance(value, list) and (empty or value) and all(isinstance(item, str) and item.strip()
                                                                for item in value)


def _plans(value):
    """Report whether this is a list of test plans, each an object with a name of its own and maybe the rest."""
    kinds = {"name": lambda name: isinstance(name, str) and bool(name.strip()),
             "minutes": lambda minutes: type(minutes) in (int, float) and minutes > 0,
             "alone": lambda alone: isinstance(alone, bool)}
    return (isinstance(value, list) and all(
        isinstance(plan, dict) and "name" in plan and set(plan) <= set(kinds)
        and all(kinds[key](plan[key]) for key in plan) for plan in value)
        and len({plan["name"] for plan in value}) == len(value))


# Each setting's check, and what it must hold when the check fails.
CHECKS = {
    "project": (lambda value: isinstance(value, str) and value.endswith(".xcodeproj")
                and ".." not in Path(value).parts and not Path(value).is_absolute(),
                "the Xcode project's path from the repository root, such as ios/App.xcodeproj"),
    "scheme": (lambda value: isinstance(value, str) and bool(value.strip()), "the scheme's name"),
    "testPlan": (lambda value: isinstance(value, str) and bool(value.strip()), "the scheme's test plan's name"),
    "moreTestPlans": (_plans, "a list of the scheme's further test plans, such as [{\"name\": \"Timing\", \"minutes\": "
                              "30, \"alone\": true}], each with a name of its own and, if it needs them, minutes and "
                              "alone, or []"),
    "destinations": (lambda value: _strings(value, False) and set(value) <= set(DESTINATIONS)
                     and len(set(value)) == len(value),
                     "a list of " + ", ".join(DESTINATIONS) + ", each at most once"),
    "packageTests": (lambda value: _strings(value, True), "a list of Swift package folders, or []"),
    "lintRoots": (lambda value: _strings(value, False), "a list of folders that hold Swift files"),
    "checkedPaths": (lambda value: _strings(value, False), "a list of Git pathspecs, such as [\"ios\"]"),
    "uiTestMap": (lambda value: isinstance(value, str) and ".." not in Path(value).parts
                  and not Path(value).is_absolute(),
                  "the path from the repository root of the map a landing check chooses UI tests by, or \"\""),
    "testHostConfig": (lambda value: isinstance(value, str) and bool(CONFIG_KEY.fullmatch(value)),
                       "a Git config key, such as app.testHost"),
    "testLane": (lambda value: isinstance(value, str) and bool(LANE_NAME.fullmatch(value)),
                 "a lane name of lowercase letters, digits, and hyphens, such as app"),
}


# The settings that decide what a check checks, so a pass covers them; the rest, such as the second Mac's lane and
# the bundle's Sentry settings, don't change its result.
CHECKED_SETTINGS = ("project", "scheme", "testPlan", "moreTestPlans", "destinations", "packageTests", "lintRoots",
                    "checkedPaths")


# What each setting that an adopter may leave unset holds then, those that bundle.json marks as optional.
DEFAULTS = {"moreTestPlans": []}


def _value(named, name):
    """Return a setting's value among these settings, or its default when it is missing or null."""
    return DEFAULTS.get(name) if named.get(name) is None else named[name]


def settings(*names):
    """Return the bundle's settings, exiting with a message unless each named one is well formed, and present if it has
    no default."""
    found = bundle_settings(BUNDLE, *(name for name in names if name not in DEFAULTS))
    found = {**found, **{name: _value(found, name) for name in DEFAULTS}}
    wrong = [f"{name} must be {CHECKS[name][1]}" for name in names if not CHECKS[name][0](found[name])]
    if wrong:
        raise SystemExit(f".project-starter.json's bundles.{BUNDLE} settings are wrong: " + "; ".join(wrong))
    return found


@functools.cache
def repository_variables():
    """Name the variables that tie Git to one repository, such as GIT_DIR, or none without Git."""
    try:
        listing = subprocess.run(["git", "rev-parse", "--local-env-vars"], check=True, capture_output=True,
                                 text=True).stdout
    except (OSError, subprocess.CalledProcessError):
        return frozenset()
    return frozenset(listing.split())


def environment():
    """This process's environment for Xcode tools, without Git's repository variables and SDKROOT.

    Git exports GIT_DIR to hooks in a linked worktree, which would send SwiftPM's package checkouts to this
    repository, and a macOS SDKROOT from a shell profile makes clang warn while linking Simulator test bundles.
    """
    return {key: value for key, value in os.environ.items()
            if key not in repository_variables() and key != "SDKROOT"}


def git(*args, env=None, root=ROOT):
    return subprocess.run(["git", *args], cwd=root, env=env or environment(), check=True, capture_output=True,
                          text=True).stdout


def warned(builds):
    """Name the file that marks a folder of builds as one whose build printed a warning."""
    return builds.with_name(builds.name + ".warned")


def package_versions(found):
    """Identify the versions of the packages the builds use, by the content of the tracked files that set them: each
    packageTests package's Package.resolved, the project's, and AppTelemetry's Package.swift, whose exact pin a project
    that tracks no Package.resolved still builds with."""
    names = [*(str(Path(package) / "Package.resolved") for package in found["packageTests"]),
             f"{found['project']}/project.xcworkspace/xcshareddata/swiftpm/Package.resolved", PACKAGE_FILES[0]]
    digest = hashlib.sha256()
    for name in git("--literal-pathspecs", "ls-files", "-z", "--", *names).split("\0"):
        path = ROOT / name
        digest.update(f"{name}\0".encode() + (path.read_bytes() if path.is_file() else b"") + b"\0")
    return digest.hexdigest()


def prepare_builds(builds, found):
    """Start the folder builds over unless the next build can build on what it holds, and record the package versions
    that build uses. bin/check-ios calls this before each build. A script of the adopter's own that builds in one of the
    check's folders must too, or the check deletes what it built.

    It can't once a build there printed a warning, however that run ended, since a build that keeps its output wouldn't
    print the warning again. Nor can it when the last build used other package versions, or recorded none: its modules
    fail to load against the headers that a package update replaces."""
    versions, record = package_versions(found), builds.with_name(builds.name + ".packages")
    if warned(builds).exists():
        reason = "a build there printed a warning"
    elif builds.exists() and (not record.exists() or record.read_text() != versions):
        reason = "nothing shows that its last build used these package versions"
    else:
        reason = None
    if reason:
        print(f"Building {builds.relative_to(ROOT)} from scratch, since {reason}.", flush=True)
        if builds.exists():
            shutil.rmtree(builds)
        warned(builds).unlink(missing_ok=True)
    builds.parent.mkdir(parents=True, exist_ok=True)
    record.write_text(versions)


def run_text(*command):
    """Return a command's output with its whitespace collapsed, or None when it can't run or fails."""
    try:
        result = subprocess.run(command, cwd=ROOT, env=environment(), capture_output=True, text=True)
    except OSError:
        return None
    return " ".join(result.stdout.split()) or None if result.returncode == 0 else None


def scripts_digest(names=CHECK_SCRIPTS):
    """Identify the content of these scripts in this checkout, the ones a check here runs, naming a missing one."""
    parts = []
    for name in names:
        try:
            parts.append(hashlib.sha256((ROOT / name).read_bytes()).hexdigest())
        except OSError:
            parts.append(f"no {name}")
    return hashlib.sha256("\n".join(parts).encode()).hexdigest()[:12]


def toolchain(formatter=True):
    """Name what a pass depends on besides its files: the selected Xcode and the check scripts' content; or None when
    Xcode's version can't be read. Without the formatter, this is for a pass of steps that don't check the format."""
    xcode = run_text("xcodebuild", "-version")
    scripts = (scripts_digest() if formatter else
               f"{scripts_digest([name for name in CHECK_SCRIPTS if name != FORMATTER])} without {FORMATTER}")
    return f"{xcode}; check scripts {scripts}" if xcode else None


def app_pathspecs(found):
    """The app's files, which release notes read: checkedPaths and the bundle's package that builds into the app."""
    return [*found["checkedPaths"], *PACKAGE_FILES]


def pathspecs(found, formatter=True):
    """The covered files, those a pass covers: the app's files and, unless the pass is of steps that don't check the
    format, the bundle's swift-format rules."""
    return [*app_pathspecs(found), *([FORMAT_CONFIGURATION] if formatter else [])]


def _bundle_file(path):
    return path == FORMAT_CONFIGURATION or any(path == name or path.startswith(name + "/") for name in PACKAGE_FILES)


def checked_settings(commit=None):
    """Return the settings a check reads, as this commit, or the checkout, has them, or None without any."""
    try:
        text = git("show", f"{commit}:{MANIFEST}") if commit else (ROOT / MANIFEST).read_text()
        named = json.loads(text)["bundles"][BUNDLE]
        return {name: _value(named, name) for name in CHECKED_SETTINGS}
    except (OSError, ValueError, KeyError, TypeError, AttributeError, subprocess.CalledProcessError):
        return None


def files_key(found, commit, formatter=True):
    """Identify a commit's covered files, as pathspecs() names them, and the settings a check reads, or None without
    settings or a file that checkedPaths names, since the bundle's own files alone hold no app to check.

    git ls-tree takes no pathspec magic, such as an exclude, so the commit's tree is read into a temporary index.
    """
    with tempfile.TemporaryDirectory(prefix="ios-app-key-") as folder:
        env = {**environment(), "GIT_INDEX_FILE": os.path.join(folder, "index")}
        try:
            git("read-tree", commit, env=env)
            listing = git("ls-files", "--stage", "-z", "--", *pathspecs(found, formatter), env=env)
        except (OSError, subprocess.CalledProcessError):
            return None
    named = checked_settings(commit)
    if named is None or all(_bundle_file(entry.partition("\t")[2]) for entry in listing.split("\0") if entry):
        return None
    return hashlib.sha256((json.dumps(named, sort_keys=True) + "\n" + listing).encode()).hexdigest()


def working_key(found, formatter=True):
    """Return HEAD's key when the checkout's covered files and settings match HEAD exactly, or None."""
    try:
        if git("status", "--porcelain", "--untracked-files=all", "--", *pathspecs(found, formatter), MANIFEST):
            return None
    except (OSError, subprocess.CalledProcessError):
        return None
    return files_key(found, "HEAD", formatter)


def store():
    return Path(git("rev-parse", "--path-format=absolute", "--git-common-dir").strip()) / STORE


def record_name(key, tools, kind=""):
    """Name the record of a pass, or of another kind, such as a landing check's pass, for these files and this
    toolchain, which a check with another toolchain leaves alone, so worktrees on different check scripts, such as one
    from before a sync, keep their own records."""
    return f"{key}-{hashlib.sha256(tools.encode()).hexdigest()[:16]}{kind and '-' + kind}.json"


def passed(key, tools, now=None, ui_tests=None):
    """Return the recorded pass for these files and this toolchain within LIFETIME, or None.

    Only a full check's pass counts, unless ui_tests names the UI test classes that a landing needs, which a landing
    check's pass that ran them all covers too."""
    found = _recorded(key, tools, now)
    if found or ui_tests is None:
        return found
    found = _recorded(key, tools, now, "landing")
    ran = found.get("uiTests") if found else None
    return found if isinstance(ran, list) and set(ui_tests) <= set(ran) else None


def _recorded(key, tools, now, kind=""):
    if not key or not tools:
        return None
    try:
        return _read(store() / record_name(key, tools, kind), tools, "passedAt", now)
    except subprocess.CalledProcessError:
        return None


def _read(path, tools, dated, now=None):
    """Return the record at this path, dated by this field, or None unless it is within LIFETIME."""
    try:
        found = json.loads(path.read_text())
        age = (now or datetime.now(timezone.utc)) - datetime.fromisoformat(found[dated])
    except (OSError, ValueError, KeyError, TypeError):
        return None
    if found.get("toolchain") != tools or not timedelta(0) <= age <= LIFETIME:
        return None
    return found


def record(key, tools, evidence, host=None, reruns=(), now=None, ui_tests=None):
    """Record a pass for these files, with what it ran again, as the run's report lists it, and, for a landing check,
    the UI test classes it ran."""
    now = now or datetime.now(timezone.utc)
    _write(record_name(key, tools, "" if ui_tests is None else "landing"),
           {**_entry(key, tools, evidence, host), "passedAt": now.isoformat(timespec="seconds"), "reruns": list(reruns),
            "uiTests": ui_tests}, now)


def record_failure(key, tools, tests, evidence, host=None):
    """Record a check of these files that failed on these tests, as the run's report lists them. Each such check has a
    record of its own, named for its evidence folder."""
    now = datetime.now(timezone.utc)
    tests = [{**test, "text": test["text"][:FAILURE_TEXT_LIMIT]} for test in tests]
    _write(record_name(key, tools, f"failed-{Path(evidence).name}"),
           {**_entry(key, tools, evidence, host), "failedAt": now.isoformat(timespec="seconds"), "tests": tests}, now)


def take_failures(key, tools, ran):
    """Return each check of these files with this toolchain that failed on tests within LIFETIME, oldest first, with
    only those of its tests that ran() says a pass ran, and drop these from its record, so that one pass reports
    them."""
    taken = []
    for path in store().glob(record_name(key, tools, "failed-*")):
        found = _read(path, tools, "failedAt")
        tests = found["tests"] if found else []
        passed_since = [test for test in tests if ran(test)]
        left = [test for test in tests if test not in passed_since]
        if not passed_since:
            continue
        if left:
            _replace(path, {**found, "tests": left})
        else:
            path.unlink(missing_ok=True)
        taken.append({**found, "tests": passed_since})
    return sorted(taken, key=lambda found: found["failedAt"])


def _entry(key, tools, evidence, host):
    return {"key": key, "toolchain": tools, "commit": git("rev-parse", "HEAD").strip(), "checkout": str(ROOT),
            "evidence": str(evidence), "host": host}


def _write(name, entry, now):
    """Write a record under this name, and remove those older than LIFETIME."""
    directory = store()
    directory.mkdir(parents=True, exist_ok=True)
    for old in directory.glob("*.json"):
        try:
            if now - datetime.fromtimestamp(old.stat().st_mtime, timezone.utc) > LIFETIME:
                old.unlink()
        except OSError:
            pass
    _replace(directory / name, entry)


def _replace(path, entry):
    with tempfile.NamedTemporaryFile("w", dir=path.parent, suffix=".tmp", delete=False) as stream:
        json.dump(entry, stream)
        stream.write("\n")
    os.replace(stream.name, path)


def warning_lines(text):
    """Return a log's warning lines, leaving out terminal escapes and the notices that NOT_A_WARNING matches."""
    lines = (TERMINAL_ESCAPE.sub("", line).rstrip() for line in text.splitlines())
    return [line for line in lines if WARNING.search(line) and not NOT_A_WARNING.search(line)]


def build_warning_lines(text):
    """Return a log's warning lines that a build printed, for which its folder must start over."""
    return [line for line in warning_lines(text) if not UNFINISHED_BUNDLE.search(line)]
