"""Shared code for the ios-app bundle's Sentry intake, triage commands, and triage helpers.

Its settings live under bundles.ios-app in .project-starter.json:

- sentryOrg: the Sentry organization's slug.
- sentryProjects: the slugs of the Sentry projects the app and its services report to. The first must be the app's own,
  whatever its name: releases upload their debug files to it, and close_sentry_issue.py closes an issue in any other
  as a service's. An empty list, until the project has one, needs no other Sentry setting and leaves the intake
  nothing to do and the triage commands nothing to list.
- sentryLabels: for each of those projects, the labels its intake issues get beyond sentry-issue or
  sentry-feedback and the priority, such as {"app-ios": ["area: ios"]}; {} gives none.
- sentryIntakePriority: the priority label every intake issue starts at, such as p2.

The triage commands and helpers read Sentry through the installed sentry CLI, which holds the user's
authentication; bin/sentry-intake, which runs in GitHub Actions, reads it over HTTP with SENTRY_AUTH_TOKEN. The
GitHub repository is GH_REPO, or else the one origin names. See .agents/scripts/sentry-cli/README.md.
"""

from dataclasses import dataclass
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from urllib.parse import unquote

sys.dont_write_bytecode = True
ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "bin"))
from _checks import bundle_settings  # noqa: E402

BUNDLE = "ios-app"
LOOKBACK = "90d"  # About how long Sentry keeps an item after its last event. The events themselves can expire sooner.
PROBE_TAG = "diagnostic-run"  # Marks events from controlled probes, which are never evidence of field failures.
QUERIES = {"feedback": "issue.category:feedback is:unresolved",
           "issue": f"is:unresolved !issue.category:feedback !has:{PROBE_TAG}"}
LABELS = {"feedback": "sentry-feedback", "issue": "sentry-issue"}
SKILLS = {"feedback": "analyze-sentry-feedback", "issue": "analyze-sentry-issue"}
SLUG = re.compile(r"[a-z0-9][a-z0-9_-]*")
NUMERIC_ID = re.compile(r"[0-9]+")
EVENT_ID = re.compile(r"[A-Za-z0-9_-]+")
REPOSITORY = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
GITHUB_REMOTE = re.compile(r"(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)"
                           r"([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+?)(?:\.git)?/?")
CLOSEOUT = re.compile(r"(?m)^## Sentry closeout[ \t]*$")
FILER = {"__typename": "Bot", "login": "github-actions"}  # The intake workflow's GITHUB_TOKEN, as GraphQL names it.
ISSUES_QUERY = """query($owner: String!, $name: String!, $endCursor: String) {
  repository(owner: $owner, name: $name) {
    issues(first: 100, after: $endCursor) {
      nodes { number title state stateReason body author { __typename login } labels(first: 100) { nodes { name } } }
      pageInfo { hasNextPage endCursor }
    }
  }
}"""


class Failure(RuntimeError):
    """A failure that a command reports in one line before it exits 1. A failed sentry CLI command keeps its exit
    status and what it printed in status and output, out of the message."""

    status, output = None, b""


@dataclass(frozen=True)
class Settings:
    org: str
    projects: tuple
    labels: dict
    priority: str


def settings(intake=False, allow_empty=False):
    """Return the bundle's Sentry settings, which the intake needs all of and the other commands only in part.

    An empty sentryProjects, as a project without Sentry records, needs no other setting. A caller that then has
    nothing to do passes allow_empty and gets settings without an org or priority; any other fails, since it reads
    the listed projects' Sentry items.
    """
    where = ".project-starter.json's bundles." + BUNDLE + "."
    if bundle_settings(BUNDLE).get("sentryProjects") == []:
        if not allow_empty:
            raise Failure(where + "sentryProjects must list a Sentry project for this command")
        return Settings(None, (), {}, None)
    names = ("sentryOrg", "sentryProjects") + (("sentryLabels", "sentryIntakePriority") if intake else ())
    raw = bundle_settings(BUNDLE, *names)
    org, projects, labels, priority = (raw.get(name) for name in (
        "sentryOrg", "sentryProjects", "sentryLabels", "sentryIntakePriority"))
    if not isinstance(org, str) or not SLUG.fullmatch(org):
        raise Failure(where + "sentryOrg must be a Sentry organization's slug")
    if (not isinstance(projects, list) or len(set(projects)) != len(projects)
            or not all(isinstance(project, str) and SLUG.fullmatch(project) for project in projects)):
        raise Failure(where + "sentryProjects must list distinct Sentry project slugs")
    labels = {} if labels is None and not intake else labels
    if (not isinstance(labels, dict) or not set(labels) <= set(projects)
            or not all(isinstance(names, list) and all(isinstance(name, str) and name.strip() for name in names)
                       for names in labels.values())):
        raise Failure(where + "sentryLabels must map projects in sentryProjects to lists of label names")
    if intake and (not isinstance(priority, str) or not priority.strip()):
        raise Failure(where + "sentryIntakePriority must name a label, such as p2")
    return Settings(org, tuple(projects), {project: tuple(names) for project, names in labels.items()}, priority)


def repository():
    """Return the GitHub repository as owner/name: GH_REPO, or else the one origin names."""
    named = os.environ.get("GH_REPO")
    if named:
        if not REPOSITORY.fullmatch(named):
            raise Failure("GH_REPO must name a repository as owner/name")
        return named
    result = subprocess.run(["git", "remote", "get-url", "origin"], cwd=ROOT, capture_output=True, text=True)
    match = GITHUB_REMOTE.fullmatch(result.stdout.strip()) if result.returncode == 0 else None
    if match is None:
        raise Failure("origin names no GitHub repository; set GH_REPO to owner/name")
    return match[1]


def oneline(value, longest=None):
    """Return a value as one line without control characters, which untrusted text could use to rewrite output."""
    text = re.sub(r"\s+", " ", re.sub(r"[\x00-\x1f\x7f-\x9f]", " ", str(value))).strip()
    return text[:longest - 3] + "..." if longest and len(text) > longest else text


# The sentry CLI

NOT_AUTHENTICATED = 10  # The CLI's exit status without a usable login, as sentry 4.9.0 gives it.
COLOR = re.compile(r"\x1b\[[0-9;]*m")  # The CLI colors its errors, captured ones too, when FORCE_COLOR asks.


def cli_error(stderr):
    """Return the line that says why a sentry CLI command failed: the first that starts with Error:, or else the last.
    That leaves out the hint the CLI can end with, which asks for feedback to its makers and hides the error."""
    lines = [line for line in COLOR.sub("", stderr.decode(errors="replace")).splitlines()
             if line.strip() and "sentry cli feedback" not in line]
    return oneline(next((line for line in lines if line.startswith("Error:")), lines[-1] if lines else ""), 300)


def cli():
    """Return the sentry CLI to run: SENTRY_BIN or the one on PATH."""
    binary = os.environ.get("SENTRY_BIN") or shutil.which("sentry")
    if not binary:
        raise Failure("the sentry CLI is required on PATH: install it from https://cli.sentry.dev, "
                      "then run sentry auth login")
    return binary


def sentry(*args, raw=False):
    """Run the sentry CLI and return its output; a failure names the command."""
    binary = cli()
    try:
        result = subprocess.run([binary, *args], stdin=subprocess.DEVNULL, capture_output=True, timeout=300)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise Failure("sentry " + " ".join(args[:2]) + " failed: " + str(error)) from None
    if result.returncode:
        why = cli_error(result.stderr)
        failure = Failure("sentry " + " ".join(args[:2]) + " failed" + (": " + why if why else ""))
        failure.status, failure.output = result.returncode, result.stdout
        raise failure
    return result.stdout if raw else result.stdout.decode()


def sentry_json(*args):
    try:
        return json.loads(sentry(*args))
    except ValueError:
        raise Failure("sentry " + " ".join(args[:2]) + " returned invalid JSON") from None


def require_auth():
    """Fail unless the sentry CLI has a login, asking for one only when the CLI says that it has none."""
    try:
        sentry("auth", "status")
    except Failure as error:
        if error.status != NOT_AUTHENTICATED or "Error: Not authenticated." not in str(error):
            raise
        raise Failure("Sentry authentication is required: run sentry auth login, or set SENTRY_AUTH_TOKEN "
                      f"({error})") from None


def payload(response, kind):
    """Return the body of a sentry api --json response once it holds a 2xx status and a body of the kind's shape.

    Kinds: object, activity (an object with an activity list), and the lists events, attachments, tags, and rows.
    """
    if not isinstance(response, dict) or type(response.get("status")) is not int or "body" not in response:
        raise ValueError("expected a response envelope with an integer status and a body")
    if not 200 <= response["status"] < 300:
        raise ValueError(f"Sentry API returned HTTP {response['status']}")
    body = response["body"]
    if kind == "object":
        if not isinstance(body, dict):
            raise ValueError("expected an object")
        return body
    rows = body["activity"] if kind == "activity" and isinstance(body, dict) and "activity" in body else body
    if kind == "activity" and rows is body:
        raise ValueError("expected an object with an activity list")
    if not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows):
        raise ValueError(f"expected a list of objects for {kind}")
    for row in rows:
        if kind == "tags":
            # Events without the tag, such as the user tag while an app sets no user ID, count under a null value.
            if not isinstance(row.get("value"), (str, type(None))) or type(row.get("count")) is not int:
                raise ValueError("expected tag values (strings or null) and counts (integers)")
        elif kind == "attachments":
            if (not isinstance(row.get("id"), (str, int)) or isinstance(row["id"], bool) or not str(row["id"])
                    or not isinstance(row.get("name"), str)):
                raise ValueError("expected attachment IDs and names")
        elif kind == "events":
            if not isinstance(row.get("id"), str) or not EVENT_ID.fullmatch(row["id"]):
                raise ValueError("expected safe event IDs")
    return body


def not_found(output):
    """Whether sentry api --json printed Sentry's 404."""
    try:
        response = json.loads(output)
    except ValueError:
        return False
    return isinstance(response, dict) and response.get("status") == 404


def api(endpoint, kind, missing=False):
    """Return a sentry api response's validated body; a failure names the endpoint, never the response. With missing,
    a 404 returns None instead; the CLI exits nonzero for one, after printing the response."""
    try:
        response = sentry_json("api", endpoint, "--json")
    except Failure as error:
        if missing and not_found(error.output):
            return None
        raise
    try:
        return payload(response, kind)
    except ValueError as error:
        raise Failure(endpoint + ": " + str(error)) from None


def explore(target, query, period, fields, sort=None, limit=None):
    """Return the rows of a sentry explore query on the errors dataset."""
    args = ["explore", target, "--dataset", "errors", "--query", query, "--period", period, "--fresh", "--json"]
    for field in fields:
        args += ["--field", field]
    args += ["--sort=" + sort] if sort else []
    args += ["--limit", str(limit)] if limit else []
    response = sentry_json(*args)
    rows = response.get("data") if isinstance(response, dict) else None
    if not isinstance(rows, list) or any(not isinstance(row, dict) for row in rows):
        raise Failure("sentry explore returned no list of rows")
    return rows


def project_filter(config):
    """Return a search filter for the configured projects, for an organization-wide query."""
    return "project:[" + ",".join(config.projects) + "]"


def issue_reference(text, config):
    """Return an error issue's numeric ID or upper-case short ID from a reference, or None."""
    text = text.strip()
    if NUMERIC_ID.fullmatch(text):
        return text
    prefixes = "|".join(re.escape(project.upper()) for project in config.projects)
    if prefixes and re.fullmatch(rf"(?:{prefixes})-[A-Z0-9]+", text.upper()):
        return text.upper()
    match = re.fullmatch(r"(?i)https?://(?:[a-z0-9-]+\.)?sentry\.io/(?:organizations/[a-z0-9-]+/)?issues/"
                         r"([0-9]+)(?:[/?#].*)?", text)
    return match[1] if match else None


def feedback_reference(text, config):
    """Return a feedback item's project:numeric-id slug, or its bare numeric ID, from a reference, or None."""
    text = text.strip()
    if NUMERIC_ID.fullmatch(text):
        return text
    if re.match(r"(?i)https?://", text):
        found = re.search(r"(?i)[?&]feedbackSlug=([^&#]+)", text)
        if found is None:  # An issue URL, which names the feedback by its numeric ID.
            return issue_reference(text, config)
        text = unquote(found[1])
    project, _, numeric_id = text.lower().partition(":")
    return f"{project}:{numeric_id}" if project in config.projects and NUMERIC_ID.fullmatch(numeric_id) else None


def issue_view(config, reference, *extra):
    """Return sentry issue view's JSON for one issue of the configured projects."""
    issue = sentry_json("issue", "view", f"{config.org}/{reference}", "--fresh", "--json", *extra)
    project = (issue.get("project") or {}).get("slug") if isinstance(issue, dict) else None
    if not isinstance(issue, dict) or not NUMERIC_ID.fullmatch(str(issue.get("id") or "")):
        raise Failure(f"Sentry returned an unreadable issue for {reference}")
    if project not in config.projects:
        raise Failure(f"Sentry issue {reference} belongs to {project}, which sentryProjects doesn't list")
    return issue


def fresh_directory(path, what="output directory"):
    """Create a directory that must not exist yet, so evidence from two fetches never mixes."""
    path = Path(path)
    if path.exists() or path.is_symlink():
        raise Failure(f"the {what} must not exist yet; choose a fresh path: {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.mkdir()
    return path


# GitHub tracking issues


def gh(*args, body=None):
    try:
        result = subprocess.run(["gh", *args], input=body, stdin=None if body is not None else subprocess.DEVNULL,
                                capture_output=True, text=True, timeout=120)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise Failure("gh " + " ".join(args[:2]) + " failed: " + str(error)) from None
    if result.returncode:
        raise Failure("gh " + " ".join(args[:2]) + " failed: " + oneline(result.stderr.strip()[-500:]))
    return result.stdout


def graphql_nodes(repository_name, query, path, **variables):
    """Return every node of a paginated GraphQL connection in one repository, under path from the repository."""
    owner, _, name = repository_name.partition("/")
    args = ["api", "graphql", "--paginate", "--slurp", "-f", f"owner={owner}", "-f", f"name={name}",
            "-f", f"query={query}"]
    for key, value in variables.items():
        args += ["-F", f"{key}={value}"]
    try:
        nodes = []
        for page in json.loads(gh(*args)):
            connection = page["data"]["repository"]
            for key in path:
                connection = connection[key]
            nodes += connection["nodes"]
    except (ValueError, TypeError, KeyError):
        raise Failure("gh returned an unexpected GraphQL response") from None
    return nodes


def github_issues(repository_name):
    """Return every issue of a repository, open and closed, with its body, author, and labels."""
    found = graphql_nodes(repository_name, ISSUES_QUERY, ("issues",))
    if any(not isinstance(issue, dict) or not isinstance(issue.get("number"), int)
           or issue.get("state") not in ("OPEN", "CLOSED") for issue in found):
        raise Failure("gh returned an unexpected issue list")
    return found


class Tracking:
    """Decide which GitHub issues track a Sentry item, so the intake, the commands, and the skills agree.

    An issue tracks an item through its hidden marker or a Sentry link to it, but only when the intake's
    github-actions bot or the repository's owner opened it: anyone can copy a marker or link into a public
    repository's issue.
    """

    def __init__(self, config, repository_name, found):
        self.config, self.repository, self.found = config, repository_name, found
        self.owner = repository_name.partition("/")[0]

    def patterns(self, kind, numeric_id):
        """Return an item's marker and link patterns and the name of its findings block."""
        org = re.escape(self.config.org)
        link = rf"(?:{org}\.sentry\.io|sentry\.io/organizations/{org})/issues/{numeric_id}(?!\d)"
        if kind == "issue":
            return (re.compile(re.escape(f"<!-- sentry-issue:{numeric_id} -->")), re.compile(link, re.IGNORECASE),
                    "analyze-sentry-issue-findings")
        projects = "|".join(map(re.escape, self.config.projects)) or "(?!)"
        return (re.compile(rf"<!-- sentry-feedback:(?:{projects}):{numeric_id} -->"),
                re.compile(rf"{link}|feedbackSlug=(?:{projects})(?:%3A|:){numeric_id}(?!\d)", re.IGNORECASE),
                "analyze-sentry-feedback-findings")

    def trusted(self, author):
        if not isinstance(author, dict):  # A deleted account has no author.
            return False
        kind, login = author.get("__typename"), author.get("login")
        return ({"__typename": kind, "login": login} == FILER
                or (kind == "User" and isinstance(login, str) and login.lower() == self.owner.lower()))

    def analysis(self, kind, numeric_id, body, marked):
        """Say whether a body holds the complete findings block, or an error's closeout from before the marker."""
        block = self.patterns(kind, numeric_id)[2]
        start, end = body.find(f"<!-- {block}:start -->"), body.find(f"<!-- {block}:end -->")
        if 0 <= start < end:
            return "analyzed"
        if kind == "issue" and not marked and CLOSEOUT.search(body):
            return "analyzed before the marker"
        return "not analyzed"

    def matches(self, kind, numeric_id):
        """Return the trusted issues that track an item, each with whether it holds the marker, and the others."""
        marker, link, _ = self.patterns(kind, numeric_id)
        tracking, untrusted = [], []
        for issue in self.found:
            body = issue.get("body") or ""
            marked = bool(marker.search(body))
            if marked or link.search(body):
                if self.trusted(issue.get("author")):
                    tracking.append((issue, marked))
                else:
                    untrusted.append(issue)
        return tracking, untrusted

    @staticmethod
    def canonical(tracking):
        """Return the canonical match: open before closed, then with the marker, then the newest."""
        return min(tracking, key=lambda match: (match[0]["state"] != "OPEN", not match[1], -match[0]["number"]))

    def state(self, kind, numeric_id):
        """Return an item's canonical issue as the triage commands show it, or untracked."""
        tracking, _ = self.matches(kind, numeric_id)
        if not tracking:
            return "untracked"
        issue, marked = self.canonical(tracking)
        if issue["state"] != "OPEN":
            shown = "closed"
        elif self.analysis(kind, numeric_id, issue.get("body") or "", marked) == "not analyzed":
            shown = "intake"
        else:
            shown = "analyzed"
        return f"#{issue['number']} {shown}"


# bin/snissue and bin/snfeedback

NOUNS = {"feedback": "feedback item", "issue": "error issue"}
FIELDS = {"feedback": "id,shortId,title,metadata,project.slug",
          "issue": "id,shortId,title,level,count,userCount,project.slug"}
COLORS = {"cyan": "\033[1;36m", "magenta": "\033[35m", "dim": "\033[90m", "normal": "\033[0m"}


def unresolved(config, kind):
    """Return every unresolved item of a kind in the configured projects, newest first, refusing a partial list."""
    if not config.projects:  # An org/ target would list every project in the organization.
        return []
    response = sentry_json("issue", "list", config.org + "/" + ",".join(config.projects), "--query", QUERIES[kind],
                           "--period", LOOKBACK, "--limit", "1000", "--sort", "new", "--fresh", "--json",
                           "--fields", FIELDS[kind])
    rows = response.get("data") if isinstance(response, dict) else None
    if not isinstance(rows, list) or not all(
            isinstance(row, dict) and NUMERIC_ID.fullmatch(str(row.get("id"))) and isinstance(row.get("project"), dict)
            and row["project"].get("slug") in config.projects for row in rows):
        raise Failure("Sentry returned an unexpected list of " + NOUNS[kind] + "s")
    if response.get("hasMore"):
        raise Failure(f"Sentry has more than 1000 unresolved {NOUNS[kind]}s; refusing to show a partial list")
    return sorted(rows, key=lambda row: int(row["id"]), reverse=True)


def triage_rows(config, kind, plain):
    """Return (reference, display) rows for each unresolved item, with its tracking issue's state."""
    rows = unresolved(config, kind)
    if not rows:
        return []
    name = repository()
    tracking = Tracking(config, name, github_issues(name))
    colors = dict.fromkeys(COLORS, "") if plain else COLORS
    cyan, magenta, dim, normal = (colors[key] for key in ("cyan", "magenta", "dim", "normal"))
    result = []
    for row in rows:
        state = tracking.state(kind, row["id"])
        state = state.replace("#", name + "#", 1) if plain else state
        short_id = oneline(row.get("shortId") or "?")
        if kind == "issue":
            # Of an issue with events, 0 users says only that none carries a user, or that the events expired.
            no_users = row.get("userCount") == 0 and str(row.get("count")) != "0"
            details = "; ".join(oneline(row.get(key, "?")) + suffix for key, suffix in (
                ("level", ""), ("count", " events"), *([] if no_users else [("userCount", " users")])))
            display = (f"{cyan}{short_id}{normal}  {row['id']} — {oneline(row.get('title') or '(no title)', 140)}"
                       f"  {dim}({details}; GitHub: {state}){normal}")
            result.append((row["id"], display))
            continue
        slug = row["project"]["slug"] + ":" + row["id"]
        metadata = row.get("metadata") if isinstance(row.get("metadata"), dict) else {}
        message = oneline(metadata.get("message") or row.get("title") or "(no message)", 140)
        contact = "" if plain else oneline(metadata.get("contact_email") or "no contact") + "; "
        display = (f"{cyan}{short_id}{normal}  {magenta}{slug}{normal} — \"{message}\""
                   f"  {dim}({contact}GitHub: {state}){normal}")
        result.append((slug, display))
    return result


def choose(kind, rows):
    """Let the user pick a row, with fzf when it is installed, and return its reference, or None."""
    header = "Newest first; activity within " + LOOKBACK
    if shutil.which("fzf"):
        picked = subprocess.run(["fzf", "--ansi", "--delimiter=\t", "--with-nth=2..", "--height=80%",
                                 "--layout=reverse", "--border", "--prompt=" + kind.capitalize() + "> ",
                                 "--header=" + header], input="\n".join("\t".join(row) for row in rows),
                                stdout=subprocess.PIPE, text=True)
        if picked.returncode or not picked.stdout.strip():
            return None
        reference = picked.stdout.split("\t", 1)[0].strip()
        return reference if reference in {row[0] for row in rows} else None
    print(f"Select an unresolved Sentry {NOUNS[kind]} ({header.lower()}):")
    for index, (_, display) in enumerate(rows, 1):
        print(f"{index}. {display}")
    try:
        answer = input("Enter a number: ").strip()
    except EOFError:
        return None
    if not answer.isdigit() or not 1 <= int(answer) <= len(rows):
        raise Failure(f"'{oneline(answer, 40)}' is not a number from 1 to {len(rows)}")
    return rows[int(answer) - 1][0]


def triage(kind, usage, argv):
    """Run bin/snissue or bin/snfeedback: list the unresolved items, or analyze one with the kind's skill."""
    if argv in (["-h"], ["--help"]):
        print(usage.strip())
        return 0
    if len(argv) > 1 or (argv and argv[0].startswith("-") and argv[0] != "--list"):
        print(usage.strip(), file=sys.stderr)
        return 2
    config = settings(allow_empty=argv in ([], ["--list"]))
    if argv == ["--list"]:
        rows = triage_rows(config, kind, plain=True)
        print("\n".join(display for _, display in rows) if rows else f"No unresolved Sentry {NOUNS[kind]}s.")
        return 0
    if argv:
        reference = (issue_reference if kind == "issue" else feedback_reference)(argv[0], config)
        if reference is None:
            raise Failure(f"'{oneline(argv[0], 200)}' names no {NOUNS[kind]} in " + ", ".join(config.projects))
    else:
        rows = triage_rows(config, kind, plain=False)
        if not rows:
            print(f"No unresolved Sentry {NOUNS[kind]}s.")
            return 0
        reference = choose(kind, rows)
        if reference is None:
            print(f"No {NOUNS[kind]} selected.")
            return 1
    if not shutil.which("claude"):
        raise Failure("claude is required to analyze Sentry " + NOUNS[kind] + "s")
    os.chdir(ROOT)
    os.execvp("claude", ["claude", "--dangerously-skip-permissions", f"/{SKILLS[kind]} {reference}"])


def run(main):
    """Run a command's main, reporting a Failure or an interrupted run in one line."""
    try:
        sys.exit(main())
    except Failure as error:
        print(f"Error: {error}", file=sys.stderr)
        sys.exit(1)
    except KeyboardInterrupt:
        sys.exit(130)
