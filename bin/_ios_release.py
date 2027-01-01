"""What the ios-app bundle's release commands, bin/testflight, bin/refresh-testflight, bin/appstore, and bin/version,
share.

The bundle's settings in .project-starter.json name the app: its Xcode project, scheme, and binary, its bundle ID,
the file that sets its MARKETING_VERSION, the release gate command, the release tags' prefix, its TestFlight group,
whether it goes to the App Store, an optional local file of build-time secrets, the trailers its version commits carry,
and its Sentry organization and project. A release runs from a clean origin/main and holds one lock for every checkout
of the clone, since two releases would pick the same build number from the tags. Build numbers count up from the newest
<tagPrefix><version>b<build> tag. App Store versions have zero or one dot, such as 1 or 1.1, and TestFlight versions
two, such as 1.1.1. A version change commits the version file alone, runs the release gate, and pushes straight to
main. A release runs from a temporary worktree, as _ios_release_worktree.py describes. Each archive and its logs go in
the .build/xcode/releases/<tag>/ of the checkout it started from, which keeps the newest RELEASES_KEPT. A release of an
app with a server first requires production to have the server changes of the released commit.
"""

from contextlib import contextmanager, nullcontext
from dataclasses import dataclass
from datetime import datetime
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import runpy
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import time
from urllib.parse import quote

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import _app_store_connect as asc  # noqa: E402
import _checks  # noqa: E402
import _ios_app as app  # noqa: E402
import _ios_stops as stops  # noqa: E402
import _sentry  # noqa: E402

ROOT = app.ROOT
BRANCH = "main"
# The checkout that a release started from, which tells a release command that it runs from the worktree made for it. It
# is taken out of the environment, so that nothing the release runs, such as its gate, reads it.
STARTED_FROM_VARIABLE = "IOS_APP_RELEASE_STARTED_FROM"
STARTED_FROM = Path(os.environ.pop(STARTED_FROM_VARIABLE, ROOT))
RELEASES = STARTED_FROM / app.XCODE_OUTPUT.relative_to(ROOT) / "releases"
NO_HOOKS = ("-c", "core.hooksPath=/dev/null")
RELEASES_KEPT = 3
# The folders an export works in, how many it makes, and within how many seconds of its logs' folder it makes those its
# logs don't name, which took at most 0.21 in 102 exports up to Xcode 27.3.
EXPORT_FOLDERS, EXPORT_FOLDERS_MADE, EXPORT_FOLDERS_SECONDS = "XcodeDistPipeline.*", 2, 1
LOCK = "ios-app-release.lock"
UPLOAD_RECEIPT = "ios-app-upload.json"
# The bundle that deploys an app's server, and the command that a repository deploying its server another way adds.
SERVER_BUNDLE = "vps-service"
SERVER_CHECK = "bin/undeployed-change"
SERVER_CHECK_SECONDS = 5 * 60
# App Store Connect accepts What to Test and What's New text of up to 4,000 characters.
NOTES_LIMIT = 4000
TIMEOUT_VARIABLE = "IOS_APP_PROCESSING_TIMEOUT_SECONDS"
DEFAULT_TIMEOUT_SECONDS = 2 * 60 * 60
# How often a release polls App Store Connect while it waits. Tests shorten it.
POLL_SECONDS = float(os.environ.get("IOS_APP_RELEASE_POLL_SECONDS", 30))
FAILURES = (asc.Failure, _sentry.Failure)
# How long a stopped tool gets to clean up: more than a gate of bin/check --full gives its bin/check-application.
TOOL_STOP_SECONDS = _checks.CLEANUP_SECONDS + 60
VERSION_SETTING = re.compile(r'(?m)^([ \t]*MARKETING_VERSION[ \t]*=[ \t]*)("?)([^";\s]*)("?)([ \t]*;?[ \t]*)$')
VERSION = re.compile(r"(?:0|[1-9]\d*)(?:\.(?:0|[1-9]\d*)){0,2}")
STORE_VERSION = re.compile(r"(?:0|[1-9]\d*)(?:\.(?:0|[1-9]\d*))?")
VERSION_SUBJECT = "🔧 chore(ios): Set the app version to "
BUNDLE_ID = re.compile(r"[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+")
TAG_PREFIX = re.compile(r"[A-Za-z](?:[A-Za-z0-9._-]*[A-Za-z_-])?")
TRAILER = re.compile(r"[A-Za-z0-9][A-Za-z0-9-]*")
SECRET_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
# What Xcode doesn't take whole in a build setting: it expands $, trims whitespace or splits a list of flags at it, so
# the log would show only parts of the value, and joins the next line after a final backslash.
ALTERED = re.compile(r"[$\s]|\\$")
# What xcodebuild's output can add to or drop from a build setting's value: shell quoting, and an xcconfig's $().
QUOTING = rb"""(?:[\\'"]|\$\(\))*"""
# App Store Connect rejects text with emoji, so notes drop pictographs and the characters that join or modify them.
EMOJI = re.compile("[\u200d\u20e3\ufe0f\u2194-\u2199\u21a9\u21aa\u231a\u231b\u2328\u23cf\u23e9-\u23f3\u23f8-\u23fa"
                   "\u24c2\u25aa\u25ab\u25b6\u25c0\u25fb-\u25fe\u2600-\u27bf\u2934\u2935\u2b05-\u2b07\u2b1b\u2b1c"
                   "\u2b50\u2b55\u3030\u303d\u3297\u3299\U0001f000-\U0001faff]")


def _relative_path(value):
    return isinstance(value, str) and bool(value.strip()) and not Path(value).is_absolute() \
        and ".." not in Path(value).parts


# Each release setting's check, and what it must hold when the check fails.
CHECKS = {
    "bundleId": (lambda value: isinstance(value, str) and bool(BUNDLE_ID.fullmatch(value)),
                 "the app's bundle ID, such as com.example.App"),
    "versionFile": (_relative_path, "the path from the repository root of the file that sets MARKETING_VERSION"),
    "releaseGate": (lambda value: app._strings(value, False), 'a command as a list, such as ["bin/check-ios", '
                                                             '"--reuse"]'),
    "appBinary": (lambda value: isinstance(value, str) and bool(value.strip()) and "/" not in value,
                  "the app's executable name, such as App"),
    "tagPrefix": (lambda value: isinstance(value, str) and bool(TAG_PREFIX.fullmatch(value)),
                  "a tag prefix that starts with a letter and ends with a letter, _, or -, such as v or ios-v"),
    "testflightGroup": (lambda value: isinstance(value, str) and bool(value.strip()),
                        "the name of the app's TestFlight group"),
    "appStore": (lambda value: isinstance(value, bool), "true or false"),
    "buildSecrets": (lambda value: isinstance(value, str), 'a local file\'s path, or "" for none'),
    "versionTrailers": (lambda value: isinstance(value, dict) and all(
        isinstance(key, str) and TRAILER.fullmatch(key) and isinstance(text, str) and text.strip()
        and "\n" not in text for key, text in value.items()), 'trailer names mapped to one-line values, or {}'),
}


@dataclass(frozen=True)
class Settings:
    project: str
    scheme: str
    app_paths: tuple
    bundle_id: str
    version_file: str
    gate: tuple
    binary: str
    tag_prefix: str
    group: str
    app_store: bool
    secrets: str
    trailers: dict
    sentry_org: str
    sentry_project: str


def settings(sentry=True):
    """Return the release settings, exiting with a message naming each wrong one."""
    found = app.settings("project", "scheme", "checkedPaths")
    raw = app.bundle_settings(app.BUNDLE, *CHECKS)
    wrong = [f"{name} must be {CHECKS[name][1]}" for name in CHECKS if not CHECKS[name][0](raw[name])]
    if wrong:
        raise SystemExit(f".project-starter.json's bundles.{app.BUNDLE} settings are wrong: " + "; ".join(wrong))
    org = project = ""
    if sentry:
        found_sentry = _sentry.settings(allow_empty=True)
        if not found_sentry.projects:
            raise asc.Failure("A release uploads its debug files to Sentry, so sentryProjects must list the app's "
                              "Sentry project first.")
        org, project = found_sentry.org, found_sentry.projects[0]
    return Settings(found["project"], found["scheme"], tuple(app.app_pathspecs(found)), raw["bundleId"],
                    raw["versionFile"], tuple(raw["releaseGate"]), raw["appBinary"], raw["tagPrefix"],
                    raw["testflightGroup"], raw["appStore"], raw["buildSecrets"], dict(raw["versionTrailers"]), org,
                    project)


# The last step that log announced, for the issue that tracks a failed release.
STEPS = ["starting"]


def log(line):
    if line.startswith("==> "):
        STEPS.append(line.removeprefix("==> ").partition("\n")[0])
    print(line, flush=True)


def git(*args, check=True, root=ROOT):
    """Run Git in the checkout, or another one, and return its output, failing with its message."""
    result = subprocess.run(["git", *args], cwd=root, env=app.environment(), capture_output=True, text=True)
    if check and result.returncode:
        raise asc.Failure(f"git {' '.join(args[:2])} failed: " + (result.stderr.strip() or result.stdout.strip()))
    return result.stdout.strip() if check else result


def common_dir():
    return Path(git("rev-parse", "--path-format=absolute", "--git-common-dir"))


def run_tool(command, failure, env=None, output=None):
    """Run a tool with its output in the terminal or a file, failing with failure's message. A stop ends the tool too,
    and waits for it, so a gate can clean up."""
    try:
        with open(output, "w") if output else nullcontext() as stream:
            _checks.run_with_cleanup(command, TOOL_STOP_SECONDS, cwd=ROOT, env=env or app.environment(), stdout=stream,
                                     stderr=subprocess.STDOUT if output else None)
    except OSError as error:
        raise asc.Failure(f"{failure}: {error}") from None
    except subprocess.CalledProcessError as error:
        raise asc.Failure(f"{failure} (status {error.returncode})" + (f"; see {output}" if output else ".")) from None


def signed_in(*command):
    """Return None when a CLI isn't installed, else whether its sign-in check passes."""
    try:
        return subprocess.run(command, cwd=ROOT, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL).returncode == 0
    except FileNotFoundError:
        return None


def require_github():
    found = signed_in("gh", "auth", "status", "--hostname", "github.com")
    why = "a release creates a GitHub release for its tag."
    if found is None:
        raise asc.Unready(f"gh is not installed, and {why} Install it with brew install gh, then run gh auth login.")
    if not found:
        raise asc.Unready(f"gh is not signed in to github.com, and {why} Run gh auth login.")


def require_sentry():
    os.environ["SENTRY_NO_CACHE"] = "1"  # The CLI's cache could answer from before this release's uploads.
    try:
        _sentry.require_auth()
    except _sentry.Failure as error:
        raise asc.Failure("A release uploads its debug files and lists its commits in Sentry, which needs the sentry "
                          f"CLI: {error}") from None


@contextmanager
def release_lock(holder, path=None):
    """Hold the release lock of every checkout of this clone, or the one at path, or fail at once naming its holder. It
    yields the lock's open file, which a command given it holds the lock with too."""
    path = path or common_dir() / LOCK
    with open(path, "a+") as stream:
        try:
            fcntl.flock(stream, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            stream.seek(0)
            raise asc.Unready(f"Another release command holds {path}: {stream.read().strip() or 'unknown holder'}. "
                              "Wait for it to finish, then retry.") from None
        stream.truncate(0)
        stream.write(f"pid {os.getpid()} since {datetime.now().astimezone():%Y-%m-%d %H:%M:%S %Z}: {holder}\n")
        stream.flush()
        try:
            yield stream
        finally:
            stream.truncate(0)


def waiting():
    value = os.environ.get(TIMEOUT_VARIABLE, str(DEFAULT_TIMEOUT_SECONDS))
    if not re.fullmatch(r"[1-9]\d*", value):
        raise asc.Failure(f"{TIMEOUT_VARIABLE} must be a positive whole number of seconds.")
    return asc.Waiting(time.sleep, log, int(value), POLL_SECONDS)


# Versions and tags


def version_key(version):
    return asc.version_key(version)


def read_version(found, text=None):
    """Return the one MARKETING_VERSION that the version file sets, in every configuration that sets it."""
    if text is None:
        try:
            text = (ROOT / found.version_file).read_text()
        except OSError as error:
            raise asc.Failure(f"Can't read the version file, {found.version_file}: {error.strerror}") from None
    values = {match[3] for match in VERSION_SETTING.finditer(text)}
    if len(values) != 1 or not VERSION.fullmatch(next(iter(values))):
        raise asc.Failure(f"{found.version_file} must set MARKETING_VERSION to one version, such as 1.0, in every "
                          "configuration that sets it.")
    return values.pop()


def with_version(text, version):
    return VERSION_SETTING.sub(lambda match: match[1] + match[2] + version + match[4] + match[5], text)


def testflight_version(version):
    """An App Store version's first TestFlight version adds .1: 1.0 becomes 1.0.1, and 2 becomes 2.0.1."""
    parts = version.split(".")
    return version if len(parts) == 3 else ".".join((parts + ["0"])[:2] + ["1"])


def next_patch(version):
    major, minor, patch = version_key(version)
    return f"{major}.{minor}.{patch + 1}"


def next_minor(version):
    major, minor, _ = version_key(version)
    return f"{major}.{minor + 1}"


@dataclass(frozen=True)
class Tag:
    name: str
    version: str
    build: int

    @property
    def testflight(self):
        return self.version.count(".") == 2


def release_tags(found, names=None):
    """The release tags, ordered by build number."""
    pattern = re.compile(re.escape(found.tag_prefix) + r"(" + VERSION.pattern + r")b([1-9]\d*)")
    names = git("tag", "--list", found.tag_prefix + "*b*").split() if names is None else names
    matches = (pattern.fullmatch(name.strip()) for name in names)
    return sorted((Tag(match[0], match[1], int(match[2])) for match in matches if match), key=lambda tag: tag.build)


def next_store_version(version, tags):
    """The version bin/appstore releases by default from this one: the next minor version, unless this is an App Store
    version that no release tag has, which that would skip."""
    unreleased = STORE_VERSION.fullmatch(version) and all(tag.version != version for tag in tags)
    return version if unreleased else next_minor(version)


def next_build(tags):
    return (tags[-1].build if tags else 0) + 1


def tag_for_build(found, tags, build, what):
    matching = [tag for tag in tags if tag.build == build]
    if len(matching) != 1:
        raise asc.Failure(f"Expected one {found.tag_prefix}*b{build} tag for build {build}, {what}, but found "
                          f"{len(matching)}. Fetch the tags with git fetch --tags, or pass --notes.")
    return matching[0]


def tag_notes(name):
    return git("tag", "--list", "--format=%(contents)", name)


def fetch():
    git("fetch", "--quiet", "origin", f"+refs/heads/{BRANCH}:refs/remotes/origin/{BRANCH}", "--tags")


def require_clean():
    changes = git("status", "--porcelain", "--untracked-files=all")
    if changes:
        raise asc.Unready(f"Commit or remove these changes first:\n{changes}")


def pending_version_commit(found):
    """Whether HEAD is a version change on top of origin/main that a failed gate or push left unpushed."""
    head, main = git("rev-parse", "HEAD"), git("rev-parse", f"origin/{BRANCH}")
    return (head != main and git("rev-parse", "HEAD^") == main
            and git("diff", "--name-only", "HEAD^", "HEAD") == found.version_file
            and git("log", "-1", "--format=%s", "HEAD").startswith(VERSION_SUBJECT))


def require_main(found):
    """Require HEAD to be origin/main, or a version change on top of it that is still to be pushed."""
    head, main = git("rev-parse", "HEAD"), git("rev-parse", f"origin/{BRANCH}")
    if head != main and not pending_version_commit(found):
        raise asc.Unready(f"HEAD {head[:12]} is not origin/{BRANCH} {main[:12]}. Check out {BRANCH} and pull it "
                          "first.")
    return head != main


def deployed_since(decision, repository, commit):
    """Whether production runs a later commit than this one, as when a release distributes an older upload."""
    try:
        deployed = decision["last_deployed_revision"](repository)
    except (OSError, ValueError, LookupError, TypeError, AttributeError, subprocess.SubprocessError):
        return False
    return isinstance(deployed, str) and not git("merge-base", "--is-ancestor", commit, deployed,
                                                 check=False).returncode


def server_gap(revision):
    """Return why production lacks a server change that this revision has, or None when it lacks none or the app has no
    server. Any doubt counts as a change it lacks. Fetch origin/main first, since a repository's own check compares that
    with production, and call this from the checkout's root, where the bundle's decision runs Git."""
    own = ROOT / SERVER_CHECK
    bundled = SERVER_BUNDLE in json.loads((ROOT / app.MANIFEST).read_text())["bundles"]
    if not bundled and not own.exists():
        return None
    commit = git("rev-parse", "--verify", f"{revision}^{{commit}}")
    log(f"==> Checking that production has the server changes in {commit[:12]}")
    if bundled:
        decision = runpy.run_path(str(ROOT / "bin/deployment-decision"))
        found = _checks.bundle_settings(SERVER_BUNDLE, "repository", "service")
        gap = decision["undeployed_change"](commit, found["repository"], decision["trailer_prefix"](found["service"]))
        return None if gap is None or deployed_since(decision, found["repository"], commit) else gap
    try:
        result = subprocess.run([str(own)], cwd=ROOT, env=app.environment(), stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=SERVER_CHECK_SECONDS)
    except (OSError, subprocess.TimeoutExpired) as error:
        return f"{SERVER_CHECK} can't say what production lacks: {error}"
    if result.returncode:
        why = result.stderr.strip() or f"it exited with status {result.returncode}"
        return f"{SERVER_CHECK} can't say what production lacks: {why}"
    return result.stdout.strip() or None


def require_deployed(revision):
    """Refuse to release this revision while production lacks a server change that it has."""
    gap = server_gap(revision)
    if gap:
        raise asc.Failure("Production must have every server change in a release first, since an app ahead of its "
                          f"server can lose what it sends, but {gap}.")


GATED = set()


def run_gate(found):
    """Run the release gate on the clean commit, in the terminal, once per commit in a run."""
    head = git("rev-parse", "HEAD")
    if head in GATED:
        return
    command = list(found.gate)
    if "/" in command[0] and not Path(command[0]).is_absolute():
        command[0] = str(ROOT / command[0])
    log(f"==> Running the release gate, {shlex.join(found.gate)}")
    run_tool(command, f"The release gate, {shlex.join(found.gate)}, failed. Fix it on {BRANCH} before releasing")
    GATED.add(head)


def version_message(found, version, why):
    paragraphs = [VERSION_SUBJECT + version, why]
    if found.trailers:
        paragraphs.append("\n".join(f"{key}: {value}" for key, value in found.trailers.items()))
    return "\n\n".join(paragraphs)


def push_version(found):
    """Check the version change with the release gate, then push it straight to main."""
    run_gate(found)
    log(f"==> Pushing the version change to {BRANCH}")
    try:
        run_tool(["git", "push", "origin", f"HEAD:refs/heads/{BRANCH}"], "Could not push the version change")
    except asc.Failure as error:
        raise asc.Failure(f"{error} It stays committed here; run the command again to push it, after rebasing it "
                          f"onto origin/{BRANCH} if {BRANCH} moved.") from None


def change_version(found, version, why):
    """Commit the version file alone with this version, then gate and push the commit."""
    log(f"==> Changing the version to {version}")
    path = ROOT / found.version_file
    path.write_text(with_version(path.read_text(), version))
    # A hook would index the knowledge of a worktree that is about to go.
    hooks = NO_HOOKS if STARTED_FROM != ROOT else ()
    git(*hooks, "commit", "--quiet", "--message", version_message(found, version, why), "--", found.version_file)
    push_version(found)


# Notes


def clean_notes(text):
    lines = (re.sub(r"[ \t]+", " ", line).strip() for line in EMOJI.sub("", text).splitlines())
    return re.sub(r"\n{3,}", "\n\n", "\n".join(lines)).strip()


def checked_notes(notes, source):
    if not notes or len(notes) > NOTES_LIMIT:
        raise asc.Failure(f"{source} must have 1 to {NOTES_LIMIT} characters without emoji; "
                          + (f"they have {len(notes)}." if notes else "they are empty."))
    return notes


def ask(question):
    """Ask a question in a terminal, or return None without one."""
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        return None
    try:
        return input(question)
    except EOFError:
        return ""


def app_commits(found, revisions):
    """The commits in a range that change the app's files, leaving out version changes."""
    listing = git("log", "--format=commit %H", "--name-only", revisions, "--", *found.app_paths)
    changes = []
    for line in listing.splitlines():
        if re.fullmatch(r"commit [0-9a-f]{40,64}", line):
            changes.append((line.split()[1], []))
        elif line:
            changes[-1][1].append(line)
    commits = []
    for commit, names in changes:
        if names == [found.version_file]:
            patch = git("show", "--format=", "--unified=0", "--no-color", "--no-textconv", commit, "--",
                        found.version_file)
            changed = [line[1:] for line in patch.splitlines() if line[:1] in "+-" and line[:3] not in ("+++", "---")]
            if all(VERSION_SETTING.fullmatch(line) for line in changed):
                continue
        commits.append(commit)
    return commits


PROMPTS = {
    "testflight": ('You write TestFlight "What to Test" notes for {app}, an iPhone app. The input is the commit '
                   "messages for app changes since the build testers already have. Write one or two short, casual "
                   "sentences in plain everyday words that tell testers what changed that they might notice. "
                   "{exclusions} If nothing would be noticeable, say the build has behind-the-scenes stability "
                   "improvements. Use no emoji or Markdown. Reply with only the notes.",
                   "Behind-the-scenes changes only; nothing new to test."),
    "appstore": ('You write the App Store "What\'s New" text for {app}, an iPhone app. The input is the commit '
                 "messages for app changes since the version people already have. Write at most five short bullets, "
                 'each on its own line starting with "• ", in plain everyday words that tell people what is new or '
                 "fixed. Group related changes and lead with the most noticeable. {exclusions} If nothing would be "
                 "noticeable, write one bullet about stability improvements. Use no emoji. Reply with only the "
                 "bullets.", "• Behind-the-scenes stability and performance improvements."),
}
EXCLUSIONS = ("Leave out code names, file and type names, issue or pull request numbers, and purely internal work "
              "such as logging, diagnostics, telemetry, tests, tooling, documentation, and refactors.")


def edit(notes):
    with tempfile.TemporaryDirectory(prefix="ios-app-notes-") as folder:
        path = Path(folder) / "notes.txt"
        path.write_text(notes + "\n")
        editor = shlex.split(os.environ.get("VISUAL") or os.environ.get("EDITOR") or "vi")
        if subprocess.run([*editor, str(path)]).returncode:
            raise asc.Failure("The editor failed. Run the command again, or pass --notes.")
        return path.read_text()


def draft_notes(found, audience, name, base, end):
    """Draft notes with llm from the app changes in base..end and, in a terminal, use, edit, or decline them."""
    if git("merge-base", "--is-ancestor", base, end, check=False).returncode:
        raise asc.Failure(f"{base} is not an ancestor of {end}. Pass --notes.")
    commits = app_commits(found, f"{base}..{end}")
    prompt, unchanged = PROMPTS[audience]
    notes = unchanged
    if commits:
        messages = git("show", "--no-patch", "--format=%B%x1e", *commits)
        try:
            drafted = subprocess.run(["llm", "-s", prompt.format(app=name, exclusions=EXCLUSIONS)], input=messages,
                                     cwd=ROOT, capture_output=True, text=True)
        except FileNotFoundError:
            raise asc.Failure("llm is not installed. Install it with pipx install llm, or pass --notes.") from None
        notes = clean_notes(drafted.stdout)
        if drafted.returncode or not notes:
            raise asc.Failure("llm could not draft the notes. Pass --notes.")
    log(f"==> Notes for the changes since {base}:\n\n{notes}\n")
    while True:
        answer = ask("Use these notes? [Y/e/n] ")
        choice = (answer or "").strip().lower()
        if choice in ("", "y", "yes"):
            if len(notes) <= NOTES_LIMIT:
                return notes
            if answer is None:
                raise asc.Failure(f"The drafted notes have {len(notes)} characters, more than App Store Connect's "
                                  f"{NOTES_LIMIT}. Edit them in a terminal, or pass --notes.")
            log(f"Notes must have at most {NOTES_LIMIT} characters; edit them or stop.")
        elif choice in ("e", "edit"):
            notes = clean_notes(edit(notes))
            if not notes:
                raise asc.Unready("Stopped: the edited notes were empty. Run the command again, or pass --notes.")
            log(f"==> Edited notes:\n\n{notes}\n")
        else:
            raise asc.Unready("Stopped without the drafted notes. Run the command again to draft new ones, or pass "
                              "--notes.")


# Archive, Sentry, and upload


def build_secrets(found):
    """Return the build-time secrets by name, failing when their file is missing, malformed, or would reach Git.

    The file holds NAME=value lines, as a .env file does; it must be outside the repository or ignored by Git, so a
    secret never reaches a commit."""
    if not found.secrets:
        return {}
    source = Path(found.secrets).expanduser()
    source = source if source.is_absolute() else STARTED_FROM / source
    if not source.is_file():
        raise asc.Failure(f"The buildSecrets file, {source}, doesn't exist; add it before releasing.")
    inside = source.resolve().is_relative_to(STARTED_FROM.resolve())
    if inside and (git("ls-files", "--error-unmatch", "--", str(source), check=False, root=STARTED_FROM).returncode == 0
                   or git("check-ignore", "--quiet", "--", str(source), check=False, root=STARTED_FROM).returncode):
        raise asc.Failure(f"The buildSecrets file, {source}, must be ignored by Git and untracked, so a secret never "
                          "reaches a commit.")
    secrets = {}
    for number, raw in enumerate(source.read_text().splitlines(), 1):
        line = raw.strip()
        if not line or line.startswith("#"):
            continue
        name, equals, value = line.removeprefix("export ").partition("=")
        name, value = name.strip(), value.strip()
        if len(value) > 1 and value[0] == value[-1] and value[0] in "'\"":
            value = value[1:-1]
        if not equals or not SECRET_NAME.fullmatch(name) or ALTERED.search(value):
            raise asc.Failure(f"Line {number} of {source} must be NAME=value, with no $, whitespace, or final "
                              "backslash in the value.")
        secrets[name] = value
    return secrets


def write_xcconfig(secrets, path):
    """Write the build-time secrets as an xcconfig that only this user can read."""
    # Xcode reads // as a comment's start and drops a final semicolon, so an empty substitution splits or follows them.
    lines = [f"{name} = " + re.sub(r"/(?=/)|;$", r"\g<0>$()", value) for name, value in secrets.items()]
    descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(descriptor, "w") as stream:
        stream.write("\n".join(lines) + "\n")


def secret_filter(secrets):
    """Return a function that replaces each secret's value, however quoted, in a line of a log with the secret's
    name, such as <APP_KEY>."""
    plain = {name: re.sub(rb"""[\\'"]""", b"", value.encode()) for name, value in secrets.items()}
    # The longest first, since one value can start with another.
    names = sorted((name for name in plain if plain[name]), key=lambda name: len(plain[name]), reverse=True)
    if not names:
        return lambda line: line
    values = re.compile(b"|".join(b"(" + QUOTING.join(re.escape(bytes([byte])) for byte in plain[name]) + b")"
                                  for name in names))
    return lambda line: values.sub(lambda match: f"<{names[match.lastindex - 1]}>".encode(), line)


def xcodebuild(label, log_path, arguments, secrets, env=None):
    """Run xcodebuild with its output in a log that shows each secret's name in place of its value, since xcodebuild
    prints every setting an -xcconfig file holds."""
    log(f"==> {label}; the log is {log_path}")
    # Found on this process's PATH, since the upload's PATH puts Apple's tools first.
    command = shutil.which("xcodebuild", path=app.environment().get("PATH")) or "xcodebuild"
    without_secrets = secret_filter(secrets)
    try:
        with stops.held(), open(log_path, "wb", buffering=0) as stream, subprocess.Popen(
                [command, "-hideShellScriptEnvironment", *arguments], cwd=ROOT, env=env or app.environment(),
                stdout=subprocess.PIPE, stderr=subprocess.STDOUT) as process:
            try:
                with stops.released():
                    for line in process.stdout:
                        stream.write(without_secrets(line))
                    # Not left to the end of its with block, where stops wait for as long as xcodebuild runs on.
                    process.wait()
            except BaseException:
                # Interrupted rather than killed, xcodebuild first stops the compilers that write its derived data.
                process.send_signal(signal.SIGINT)
                try:
                    process.communicate(timeout=10)
                except subprocess.TimeoutExpired:
                    process.kill()
                raise
    except OSError as error:
        raise asc.Failure(f"{label} failed: {error}") from None
    if process.returncode:
        errors = [line for line in Path(log_path).read_text(errors="replace").splitlines()
                  if re.search(r"error:|\*\* .+ FAILED \*\*", line)][-20:]
        raise asc.Failure("\n".join([f"{label} failed with status {process.returncode}. See {log_path}.", *errors]))


def app_bundle(found, archive):
    return archive / "Products/Applications" / f"{found.binary}.app"


def check_archive(found, archive, tag):
    """Confirm that the archive holds the app's binary at this version and build, and return its team."""
    try:
        details = plistlib.loads((archive / "Info.plist").read_bytes()).get("ApplicationProperties") or {}
    except (OSError, ValueError) as error:
        raise asc.Failure(f"Can't read the archive's Info.plist: {error}") from None
    binary = app_bundle(found, archive) / found.binary
    if not binary.is_file():
        raise asc.Failure(f"The archive has no {binary.relative_to(archive)}; check the appBinary setting.")
    shipped = (details.get("CFBundleShortVersionString"), details.get("CFBundleVersion"))
    if shipped != (tag.version, str(tag.build)):
        raise asc.Failure(f"The archive is version {shipped[0]} ({shipped[1]}), not {tag.version} ({tag.build}); "
                          "check that the versionFile setting names the file the project reads MARKETING_VERSION "
                          "from.")
    if not details.get("Team"):
        raise asc.Failure("The archive names no signing team.")
    return details["Team"]


def binaries(found, archive):
    bundle = app_bundle(found, archive)
    plug_ins = bundle / "PlugIns"
    extensions = sorted(plug_ins.glob("*.appex")) if plug_ins.is_dir() else []
    return [bundle / found.binary, *(extension / extension.stem for extension in extensions)]


def upload_debug_files(found, archive, folder, tag):
    """Upload the archive's debug files to Sentry, then require a DWARF file in Sentry for the app's binary and every
    extension's, since without them crash frames lack files, lines, and local function names."""
    output = folder / "sentry-upload.log"
    log(f"==> Uploading the debug files to Sentry; the log is {output}")
    run_tool([_sentry.cli(), "debug-files", "upload", str(archive), "--wait"],
             "Uploading the debug files to Sentry failed",
             env={**app.environment(), "SENTRY_ORG": found.sentry_org, "SENTRY_PROJECT": found.sentry_project,
                  "SENTRY_NO_CACHE": "1"}, output=output)
    log("==> Checking that Sentry has the archive's debug files")
    paths = binaries(found, archive)
    listing = subprocess.run(["dwarfdump", "--uuid", *map(str, paths)], cwd=ROOT, capture_output=True, text=True)
    if listing.returncode:
        raise asc.Failure(f"dwarfdump failed: {listing.stderr.strip()}")
    found_ids = [(match[1].lower(), match[2]) for match in re.finditer(r"(?m)^UUID: (\S+) \(\S+\) (.+)$",
                                                                       listing.stdout)]
    for path in paths:
        if not any(listed == str(path) for _, listed in found_ids):
            raise asc.Failure(f"dwarfdump found no UUID in {path}.")
    for debug_id, path in found_ids:
        files = _sentry.api(f"projects/{found.sentry_org}/{found.sentry_project}/files/dsyms/?query={debug_id}", "rows")
        if not any(item.get("debugId") == debug_id and (item.get("data") or {}).get("type") == "dbg"
                   and "debug" in ((item.get("data") or {}).get("features") or []) for item in files):
            raise asc.Failure(f"Sentry lists no DWARF debug file for {Path(path).name}'s UUID {debug_id}, so "
                              f"{tag.name} was not uploaded. See {output}, then run the release again.")


def export_options(folder, team):
    path = folder / "ExportOptions.plist"
    path.write_bytes(plistlib.dumps({
        "method": "app-store-connect", "destination": "upload", "signingStyle": "automatic", "teamID": team,
        "manageAppVersionAndBuildNumber": False, "uploadSymbols": True, "testFlightInternalTestingOnly": False}))
    return path


def export_folders(folder):
    """Find the folders that this release's export worked in and left, and none of another release's. Xcode makes them
    in the user's temporary folder, whatever TMPDIR says."""
    logs = next(folder.glob("*.xcdistributionlogs"), None)
    if not logs:
        raise OSError(f"Xcode put no logs of its export in {folder}")
    written = "".join(path.read_text(errors="replace") for path in logs.iterdir())
    temporary = subprocess.run(["getconf", "DARWIN_USER_TEMP_DIR"], capture_output=True, text=True).stdout.strip()
    found = list(Path(temporary).glob(EXPORT_FOLDERS)) if temporary else []
    # The logs name the folder the app was packaged in, if that began. Only its time ties another to this export.
    named = [path for path in found if path.name in written]
    beside = [path for path in found if path not in named
              and 0 <= path.stat().st_birthtime - logs.stat().st_birthtime <= EXPORT_FOLDERS_SECONDS]
    # More than one export makes means that another began at the same moment, and any of these may be its.
    return named + (beside if len(named + beside) <= EXPORT_FOLDERS_MADE else [])


def clear_export(folder, succeeded):
    """Remove the folders that the export worked in, or move a failed one's in with the release's output. A failure here
    only leaves them behind."""
    try:
        for path in export_folders(folder):
            if succeeded:
                shutil.rmtree(path)
            else:
                shutil.move(path, folder)
    except OSError as error:
        log(f"Could not clear the temporary folders of the export: {error}")


def upload_receipt():
    return common_dir() / UPLOAD_RECEIPT


def uploaded(tag):
    """Whether this clone recorded the tag's upload."""
    try:
        return json.loads(upload_receipt().read_text()).get("tag") == tag.name
    except (OSError, ValueError, AttributeError):
        return False


def archive_and_upload(found, credentials, tag, commit, notes):
    """Archive the Release app at this build number, confirm Sentry has its debug files, and upload it, refusing to
    upload when what it archived may not be the commit, as after a build that changes its own files."""
    folder = RELEASES / tag.name
    shutil.rmtree(folder, ignore_errors=True)
    folder.mkdir(parents=True)
    archive = folder / f"{found.binary}.xcarchive"
    signing = ["-allowProvisioningUpdates", "-authenticationKeyPath", str(credentials.key_path),
               "-authenticationKeyID", credentials.key_id, "-authenticationKeyIssuerID", credentials.issuer_id]
    # Under .build/, which Git ignores.
    derived, xcconfig, secrets = folder / "DerivedData", folder / "secrets.xcconfig", build_secrets(found)
    with stops.held():
        try:
            with stops.released():
                if secrets:
                    write_xcconfig(secrets, xcconfig)
                xcodebuild("Archiving", folder / "archive.log", [
                    "archive", "-project", found.project, "-scheme", found.scheme, "-configuration", "Release",
                    "-destination", "generic/platform=iOS", "-archivePath", str(archive), "-derivedDataPath",
                    str(derived), "-skipMacroValidation", *signing, *(["-xcconfig", str(xcconfig)] if secrets else []),
                    f"CURRENT_PROJECT_VERSION={tag.build}"], secrets)
        finally:
            # The build system records every setting in its derived data, which nothing after the archive reads.
            xcconfig.unlink(missing_ok=True)
            shutil.rmtree(derived, ignore_errors=True)
    problems = [] if git("rev-parse", "HEAD") == commit else [f"HEAD moved from {commit[:12]}"]
    changed = git("status", "--porcelain", "--untracked-files=all")
    problems += [f"these files changed:\n{changed}"] if changed else []
    if problems:
        raise asc.Failure(f"The build of {tag.name} changed the files it was made from, so nothing was uploaded: "
                          + "; ".join(problems))
    team = check_archive(found, archive, tag)
    upload_debug_files(found, archive, folder, tag)
    # Apple's rsync starts its helper through PATH and needs Apple's, not a newer one from Homebrew.
    environment = app.environment()
    environment["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin:" + environment.get("PATH", "")
    succeeded = False
    with stops.held():
        try:
            with stops.released():
                xcodebuild("Uploading", folder / "upload.log", [
                    "-exportArchive", "-archivePath", str(archive), "-exportOptionsPlist",
                    str(export_options(folder, team)), "-exportPath", str(folder / "export"),
                    # Undocumented. Without it, Xcode puts the logs in the user's temporary folder.
                    f"-IDEDistributionLogDirectory={folder}", *signing], secrets, environment)
            succeeded = True
            with tempfile.NamedTemporaryFile("w", dir=upload_receipt().parent, delete=False) as stream:
                json.dump({"tag": tag.name, "commit": commit, "notes": notes}, stream)
            os.replace(stream.name, upload_receipt())
        finally:
            clear_export(folder, succeeded)
    prune_releases(found)


def prune_releases(found):
    """Remove all but the newest RELEASES_KEPT releases' folders. The build is already uploaded, so a failure here
    only leaves more output behind."""
    try:
        old = release_tags(found, [path.name for path in RELEASES.iterdir() if path.is_dir()])[:-RELEASES_KEPT]
        for tag in old:
            shutil.rmtree(RELEASES / tag.name)
        if old:
            log(f"==> Removed the output of {', '.join(tag.name for tag in old)}; "
                f"{RELEASES.relative_to(STARTED_FROM)} keeps the newest {RELEASES_KEPT} releases.")
    except OSError as error:
        log(f"Could not remove older release output from {RELEASES}: {error}")


def tag_upload(tag, commit, notes):
    """Tag the uploaded commit, with the notes verbatim as the tag's message."""
    git("tag", "--annotate", "--cleanup=verbatim", "--message", notes, tag.name, commit)


def sentry_release(found, tag):
    return f"{found.bundle_id}@{tag.version}+{tag.build}"


def release_has_commits(found, tag):
    """Whether the tag's Sentry release lists commits. Sentry creates a release on its first event, so one can exist
    without them."""
    release = _sentry.api(f"organizations/{found.sentry_org}/releases/{quote(sentry_release(found, tag), safe='')}/",
                          "object", missing=True)
    return release is not None and type(release.get("commitCount")) is int and release["commitCount"] > 0


def list_commits(found, tag, tags, retry):
    """List the tag's commits on its Sentry release, the release name the app reports, so that an issue resolved in a
    commit regresses only in builds that contain it. They start after the newest earlier tag whose release lists
    commits, so this release also lists those of a build whose listing failed, such as one then distributed with
    bin/testflight --distribute-only or left for a fresh build; when no earlier release lists any, they start after
    the previous tag. Sentry reads the range up to HEAD, which is the tag's commit."""
    earlier = [each for each in tags if each.build < tag.build]
    start = earlier[-1] if earlier else None
    name = f"{found.sentry_org}/{sentry_release(found, tag)}"
    try:
        if start and not release_has_commits(found, start):
            log(f"==> Sentry release {sentry_release(found, start)} lists no commits; looking for the newest earlier "
                "release that does")
            start = next((each for each in reversed(earlier[:-1]) if release_has_commits(found, each)), start)
        log(f"==> Listing {'the commits since ' + start.name if start else 'the recent commits'} on Sentry release "
            f"{sentry_release(found, tag)}")
        _sentry.sentry("release", "create", name, "--project", found.sentry_project)
        _sentry.sentry("release", "set-commits", name, *(["--from", start.name] if start else ["--local"]))
    except _sentry.Failure as error:
        raise asc.Failure(f"{error}\n{tag.name} is uploaded and tagged. {retry}") from None


def publish(tag):
    """Push the tag if origin lacks it, then create its GitHub release with the tag's message, unless one exists."""
    local = git("rev-parse", f"refs/tags/{tag.name}")
    remote = git("ls-remote", "--tags", "origin", f"refs/tags/{tag.name}").split()
    if remote[:1] != [local]:
        log(f"==> Pushing {tag.name} to origin")
        run_tool(["git", "push", "origin", f"refs/tags/{tag.name}"], f"Could not push {tag.name} to origin")
    if subprocess.run(["gh", "release", "view", tag.name], cwd=ROOT, stdin=subprocess.DEVNULL,
                      stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL).returncode:
        log(f"==> Creating the {tag.name} GitHub release")
        run_tool(["gh", "release", "create", tag.name, "--verify-tag", "--title", tag.name, "--notes",
                  tag_notes(tag.name)], f"Could not create the {tag.name} GitHub release")


def resume_upload(found, tags, commit):
    """Tag an upload of this commit that the receipt records but a failure left untagged, and return its tag."""
    try:
        receipt = json.loads(upload_receipt().read_text())
        name, notes = receipt["tag"], receipt["notes"]
    except (OSError, ValueError, KeyError, TypeError):
        return None
    found_tags = release_tags(found, [name]) if isinstance(name, str) else []
    if receipt.get("commit") != commit or not found_tags or any(tag.name == name for tag in tags):
        return None
    log(f"==> This commit was uploaded as {name} before the release stopped; tagging it")
    tag_upload(found_tags[0], commit, notes)
    return found_tags[0]


def require_uploaded(tag):
    """Require that this clone uploaded the tag's build or that origin has the tag, which only an upload pushes."""
    if uploaded(tag):
        return
    remote = git("ls-remote", "--tags", "origin", f"refs/tags/{tag.name}").split()
    if remote[:1] != [git("rev-parse", f"refs/tags/{tag.name}")]:
        raise asc.Failure(f"No upload of {tag.name} is confirmed: this clone has no upload receipt for it, and "
                          "origin lacks the tag.")


def run(main):
    """Run a release command's main, reporting a failure in its message and exiting 1. A SIGTERM or a closed terminal
    stops it as Ctrl-C does, so either way the archive's secrets are removed and a gate deletes its Simulators."""
    stops.catch()
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        print("error: stopped before the command finished.", file=sys.stderr)
        sys.exit(130)
    except (*FAILURES, OSError, subprocess.CalledProcessError) as error:
        print(f"error: {error}", file=sys.stderr)
        sys.exit(1)
