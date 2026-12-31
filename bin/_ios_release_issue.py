"""Track a failed bin/testflight or bin/appstore in a GitHub issue of the app's repository, so an agent can fix what
stopped it.

A release runs inside tracking(), which opens an issue, or comments on the open one that tracks the same failure, of
either command, which a marker in its body names. The repository may be public, so an issue leaves out email addresses
and home folders and quotes no log beyond the errors that the release and bin/check-ios report.
"""

from contextlib import contextmanager
from datetime import datetime, timedelta
import hashlib
import json
import re
import subprocess
import traceback

import _app_store_connect as asc
import _ios_app as app
import _ios_release as rel
import _sentry

# What ends a release with a message that says why, as SystemExit does for settings that are missing or wrong. Any other
# exception is a crash.
EXPLAINED = (*rel.FAILURES, OSError, subprocess.CalledProcessError, SystemExit)
CHECK_RUNS = app.XCODE_OUTPUT / "check"
MARKER = "<!-- ios-app-release-failure: {} -->"
# What shows that each kind of release's issue is done. An App Store release reaches the public, so whoever fixes what
# stopped one never starts another to show it.
DONE = {"TestFlight": "`bin/testflight` releases the app again.",
        "App Store": "What failed works again, shown without an App Store release. Only the person releasing the app "
                     "runs `bin/appstore` again."}
LABELS = ("bug", "p1")
TITLE_LIMIT = 110
# The most of an error, and of a check's findings, that an issue quotes, from the end, where the problems are.
QUOTE_LIMIT = 6000
EMAIL = re.compile(r"[\w.+'-]+@[\w-]+(?:\.[\w-]+)+")
HOME = re.compile(r"/(?:Users|home)/[^/\s\"']+")
# What differs between two runs that fail alike: paths, a build's UUIDs, commits, and numbers.
VARYING = re.compile(r"\S*/\S*/\S*|\b[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\b|\b[0-9a-f]{7,40}\b|\d+")


def scrubbed(text):
    """Leave out of the text what a public repository shouldn't show."""
    for checkout in (app.ROOT, rel.STARTED_FROM):
        text = str(text).replace(f"{checkout}/", "")
    return HOME.sub("~", EMAIL.sub("<email>", text)).strip()


def quoted(text):
    """Quote the end of the text as a code block, in which GitHub notifies no one and renders nothing."""
    if len(text) > QUOTE_LIMIT:
        end = text[-QUOTE_LIMIT:]
        text = "[…]\n" + (end.partition("\n")[2] or end)
    fence = "`" * max(3, 1 + max(map(len, re.findall("`+", text)), default=0))
    return f"{fence}text\n{text}\n{fence}"


def first_sentence(error):
    return re.split(r"(?<=[.:;])\s", scrubbed(error).partition("\n")[0], maxsplit=1)[0].rstrip(".:; ")


def shortened(title):
    return title if len(title) <= TITLE_LIMIT else title[:TITLE_LIMIT].rpartition(" ")[0] + "…"


def failed_check(since):
    """The report of the newest bin/check-ios that failed since then, and its evidence folder, or None."""
    reports = []
    for path in CHECK_RUNS.glob("*/run.json"):
        try:
            report = json.loads(path.read_text())
            # A check on the second Mac is dated by its clock.
            if (report["result"] == "failed" and not report.get("stopped")
                    and datetime.fromisoformat(report["startedAt"]) >= since - timedelta(minutes=1)):
                reports.append((report["startedAt"], path.parent, report))
        except (OSError, ValueError, KeyError, TypeError):
            continue
    if not reports:
        return None
    _, folder, report = max(reports, key=lambda found: found[0])
    return report, folder


def description(command, kind, error, since, step, commit, version):
    now = datetime.now().astimezone()
    released = f"version {version}" if version else "a version it couldn't read"
    lines = [f"`{command}` failed on {now:%Y-%m-%d} at {now:%H:%M %Z}, in the {kind} release of {released} from "
             f"{commit}. Its last step was: {scrubbed(step)}", "", quoted(scrubbed(error))]
    found = failed_check(since)
    if found:
        report, folder = found
        lines += ["", "`bin/check-ios` found:", "",
                  quoted(scrubbed(report.get("detail") or report.get("error") or "It recorded no error.")), "",
                  f"Its logs and result bundles are in `{scrubbed(folder)}` of the checkout that the release started "
                  "from, until newer checks replace them."]
    return "\n".join(lines)


def file(command, kind, error, since, step, commit, version):
    """File the failure, or add it to the open issue that tracks it, and return that issue's URL."""
    problem = first_sentence(error)
    marker = MARKER.format(hashlib.sha256(VARYING.sub("#", problem).encode()).hexdigest()[:12])
    body = description(command, kind, error, since, step, commit, version)
    # Only this login's issues count, since anyone can write a marker into an issue of a public repository.
    issues = json.loads(_sentry.gh("issue", "list", "--state", "open", "--author", "@me", "--limit", "1000", "--json",
                                   "url,body"))
    tracking = next((issue["url"] for issue in issues if marker in issue["body"]), None)
    if tracking:
        _sentry.gh("issue", "comment", tracking, "--body-file", "-", body=f"It failed this way again.\n\n{body}\n")
        return tracking
    known = {label["name"] for label in json.loads(_sentry.gh("label", "list", "--limit", "1000", "--json", "name"))}
    body += (f"\n\n## Done when\n\n- What stopped the release is fixed at its cause, a flaky test included.\n"
             f"- {DONE[kind]}\n\n{marker}\n")
    return _sentry.gh("issue", "create", "--title", f"Fix the failed {kind} release: {shortened(problem)}",
                      "--body-file", "-", *(word for name in LABELS if name in known for word in ("--label", name)),
                      body=body).strip()


@contextmanager
def tracking(command, kind, version, untracked=asc.Unready):
    """File a failure of the release that runs inside, a crash with its traceback, unless only a person can settle it,
    as the untracked exceptions say. The release still fails with its own error, whatever becomes of the filing, even
    a stop. version() gives the version it releases."""
    started = datetime.now().astimezone()
    try:
        yield
    except untracked:
        raise
    except (Exception, SystemExit) as error:
        # Not a crash's repr, which can hold the data it failed on, such as the bytes of a buildSecrets file.
        why = error if isinstance(error, EXPLAINED) else \
            f"{command} crashed with {type(error).__name__} ({error}).\n{''.join(traceback.format_exception(error))}"
        try:
            url = file(command, kind, why, started, rel.STEPS[-1], rel.git("rev-parse", "--short=12", "HEAD"),
                       readable(version))
            rel.log(f"==> This failure is tracked in {url}")
        except (Exception, KeyboardInterrupt) as problem:
            rel.log(f"==> Couldn't file a GitHub issue about this failure: {str(problem) or 'stopped'}")
        finally:
            raise error


def readable(version):
    """The version, or None when what gives it, such as the settings, can't, which may be what stopped the release."""
    try:
        return version()
    except (asc.Failure, SystemExit):
        return None
