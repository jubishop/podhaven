"""Validate the documented Markdown subset and the portable foundation."""

import ast
from contextlib import suppress
from datetime import datetime, timedelta, timezone
import hashlib
import html
import json
import os
from pathlib import Path
import platform
import re
import shutil
import signal
import subprocess
import sys
import tempfile
import unicodedata
from urllib.parse import unquote, urlsplit

from _knowledge import git, git_environment, matches


MARKERS = ("project-starter:begin", "project-starter:end")
# A passing application run stands for its clean tree and environment this long.
REUSE_WINDOW = timedelta(hours=12)
# How long a stopped command gets to clean up unless a caller says otherwise, as run_with_cleanup() describes. A check
# that deletes its iOS Simulators can need minutes on a loaded Mac.
CLEANUP_SECONDS = 5 * 60
# A shebang naming a ShellCheck dialect, directly or through env, with or without flags.
SHELL_SHEBANG = re.compile(rb"#![ \t]*(?:\S*/)?(?:env[ \t]+(?:-\S*[ \t]+)*)?(sh|bash|dash|ksh)(?=\s|$)")
# An environment variable name that a POSIX shell accepts.
VARIABLE_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")


def digest(data):
    return hashlib.sha256(data).hexdigest()


def managed_block(text):
    """Return the text between the Project Starter marker lines, or None without markers."""
    lines = text.splitlines(keepends=True)
    begins = [i for i, line in enumerate(lines) if MARKERS[0] in line]
    ends = [i for i, line in enumerate(lines) if MARKERS[1] in line]
    if not begins and not ends:
        return None
    if len(begins) != 1 or len(ends) != 1 or ends[0] < begins[0]:
        raise ValueError("expected one project-starter:begin line before one project-starter:end line")
    return "".join(lines[begins[0] + 1:ends[0]])


def manifest_errors(root):
    """Compare managed files and blocks with the hashes recorded by Project Starter's bin/sync."""
    path = root / ".project-starter.json"
    manifest = json.loads(path.read_text()) if path.is_file() else {}
    if "managed" not in manifest:
        return []
    overrides = manifest.get("overrides", {})
    errors = [".project-starter.json: override for " + relative + " needs a reason"
              for relative, reason in sorted(overrides.items()) if not isinstance(reason, str) or not reason.strip()]
    restore = ("; restore it with Project Starter's bin/sync or record an override with its reason"
               " in .project-starter.json")
    for kind, entries in (("file", manifest["managed"]), ("block", manifest.get("blocks", {}))):
        for relative, expected in sorted(entries.items()):
            if relative in overrides:
                continue
            file = root / relative
            try:
                content = None
                if file.is_file():
                    content = file.read_bytes() if kind == "file" else managed_block(file.read_text())
                if content is None:
                    errors.append(relative + ": managed " + kind + " is missing" + restore)
                elif digest(content if kind == "file" else content.encode()) != expected:
                    errors.append(relative + ": managed " + kind + " differs from Project Starter "
                                  + str(manifest.get("version")) + restore)
            except ValueError as error:
                errors.append(relative + ": " + str(error))
    return errors


def bundle_settings(bundle, *required):
    """Return a Project Starter bundle's settings from this repository's .project-starter.json, for its scripts.

    Exit with a message naming each required setting that is missing or null, so a script stops before using one.
    """
    see = "; see docs/foundation/engineering-policy.md#project-starter-bundles"
    try:
        manifest = json.loads((Path(__file__).resolve().parents[1] / ".project-starter.json").read_text())
    except (OSError, ValueError) as error:
        raise SystemExit("Can't read .project-starter.json: " + str(error) + see) from None
    enabled = manifest.get("bundles") if isinstance(manifest, dict) else None
    settings = enabled.get(bundle) if isinstance(enabled, dict) else None
    if not isinstance(settings, dict):
        raise SystemExit(".project-starter.json doesn't enable the " + bundle + " bundle" + see)
    missing = [key for key in required if settings.get(key) is None]
    if missing:
        raise SystemExit(".project-starter.json lacks the " + bundle + " bundle's setting" + "s" * (len(missing) > 1)
                         + " " + ", ".join(missing) + "; add " + ("them" if len(missing) > 1 else "it")
                         + " under bundles." + bundle + see)
    return settings


def tracked_files(root):
    result = subprocess.run(["git", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
                            cwd=root, check=True, capture_output=True)
    return sorted({root / os.fsdecode(p) for p in result.stdout.split(b"\0") if p and (root / os.fsdecode(p)).is_file()})


def scalar(raw):
    raw = raw.strip()
    if raw.startswith('"'):
        value, end = json.JSONDecoder().raw_decode(raw)
        tail = raw[end:].strip()
        if not isinstance(value, str) or (tail and not tail.startswith("#")):
            raise ValueError("expected a one-line string")
        return value
    if raw.startswith("'"):
        match = re.fullmatch(r"'((?:[^']|'')*)'\s*(?:#.*)?", raw)
        if not match:
            raise ValueError("invalid single-quoted string")
        return match[1].replace("''", "'")
    value = re.split(r"\s+#", raw, maxsplit=1)[0].rstrip()
    if (not value or value[0] in "[]{}>|&*!%@`#" or ": " in value or
            value.lower() in {"null", "~", "true", "false"}):
        raise ValueError("expected plain text or a quoted one-line string; nested and multiline YAML are unsupported")
    return value


def metadata(text):
    match = re.match(r"\A---\r?\n(.*?)\r?\n---(?:\r?\n|$)", text, re.S)
    if not match:
        raise ValueError("missing frontmatter")
    fields = {}
    for line in match[1].splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        entry = re.fullmatch(r"([a-z_]+):\s*(.*)", line)
        if not entry:
            raise ValueError("unsupported frontmatter line: " + line)
        key, raw = entry.groups()
        if key in fields:
            raise ValueError("duplicate frontmatter field: " + key)
        fields[key] = scalar(raw)
    return fields


def prose(text):
    text = re.sub(r"\A---\r?\n.*?\r?\n---(?:\r?\n|$)", "", text, count=1, flags=re.S)
    lines = []
    fence = None
    for line in text.splitlines():
        marker = re.match(r"^ {0,3}(`{3,}|~{3,})(.*)$", line)
        if fence:
            if marker and marker[1][0] == fence[0] and len(marker[1]) >= len(fence) and not marker[2].strip():
                fence = None
            lines.append("")
        elif marker:
            fence = marker[1]
            lines.append("")
        elif line.startswith("    ") or line.startswith("\t"):
            lines.append("")
        else:
            lines.append(line)
    return "\n".join(lines)


def anchors(text):
    body = prose(text)
    result = set(re.findall(r"<(?:a|[a-z][a-z0-9]*)\b[^>]*\b(?:id|name)=[\"']([^\"']+)[\"']", body, re.I))
    used = set()
    lines = body.splitlines()
    for i, line in enumerate(lines):
        match = re.match(r"^ {0,3}#{1,6}\s+(.+?)(?:\s+#+)?\s*$", line)
        title = match[1] if match else None
        if not title and i and re.fullmatch(r" {0,3}(?:=+|-+)\s*", line) and lines[i - 1].strip():
            title = lines[i - 1].strip()
        if not title:
            continue
        title = re.sub(r"!?\[([^\]]+)\]\([^)]*\)", r"\1", title)
        title = html.unescape(re.sub(r"<[^>]+>", "", title)).lower()
        slug = "".join(c for c in title if c in " -_" or unicodedata.category(c)[0] in "LMN")
        slug = slug.replace(" ", "-")
        candidate, suffix = slug, 0
        while candidate in used:
            suffix += 1
            candidate = slug + "-" + str(suffix)
        used.add(candidate)
        result.add(candidate)
    return result


def destination(raw):
    raw = raw.strip()
    if raw.startswith("<"):
        end = raw.find(">")
        if end < 0:
            raise ValueError("unterminated angle-bracket link")
        target, tail = raw[1:end], raw[end + 1:].strip()
    else:
        pieces = raw.split(maxsplit=1)
        if not pieces:
            return ""
        target, tail = pieces[0], pieces[1] if len(pieces) == 2 else ""
    if tail and not ((tail[0], tail[-1]) in {( '"', '"'), ("'", "'"), ("(", ")")}):
        raise ValueError("unsupported link destination; put paths with spaces in <angle brackets>")
    return re.sub(r"\\([\\()\[\] ])", r"\1", target)


def link_targets(text):
    body = re.sub(r"(`+).*?\1", "", prose(text))
    targets = []
    # Parse nested parentheses in inline destinations, rather than stopping at
    # the first ')' in a legitimate filename.
    for match in re.finditer(r"(?<!\\)\]\(", body):
        start = position = match.end()
        depth, angle, quote = 1, False, None
        while position < len(body):
            char = body[position]
            if char == "\\":
                position += 2
                continue
            if quote:
                if char == quote:
                    quote = None
            elif angle:
                if char == ">":
                    angle = False
            elif char == "<":
                angle = True
            elif char in "\"'" and position > start and body[position - 1].isspace():
                quote = char
            elif char == "(":
                depth += 1
            elif char == ")":
                depth -= 1
                if not depth:
                    targets.append(destination(body[start:position]))
                    break
            position += 1
        else:
            raise ValueError("unterminated Markdown link destination")
    definitions = {}
    for match in re.finditer(r"(?m)^ {0,3}\[([^\]]+)\]:\s*(.+)$", body):
        label = " ".join(match[1].lower().split())
        definitions[label] = destination(match[2])
        targets.append(definitions[label])
    for match in re.finditer(r"\[([^\]]+)\]\[([^\]]*)\]", body):
        label = " ".join((match[2] or match[1]).lower().split())
        if label not in definitions:
            raise ValueError("undefined reference link: " + label)
    return targets


def local_target(page, target):
    parsed = urlsplit(target)
    if parsed.scheme or parsed.netloc:
        return None, ""
    return ((page.parent / unquote(parsed.path)).resolve() if parsed.path else page.resolve(), unquote(parsed.fragment))


def validate(root, areas=("memory", "docs"), options=None):
    config = options if options is not None else json.loads((root / ".config/knowledge.json").read_text())
    exclusions = config.get("checks", {}).get("exclude", [])
    files = tracked_files(root)
    markdown = [p for p in files if p.suffix == ".md" and not matches(p.relative_to(root).as_posix(), exclusions)]
    errors, active, archived, parsed_links = [], {area: set() for area in areas}, set(), {}
    # README pages need no frontmatter, but the area's index must reach each outside an archive, such as a bundle's.
    indexes = {area: set() for area in areas}
    for page in markdown:
        relative = page.relative_to(root)
        text = page.read_text()
        area = relative.parts[0]
        if area in active and page.name == "README.md" and len(relative.parts) > 2 and "archive" not in relative.parts:
            indexes[area].add(page.resolve())
        elif area in active and page.name != "README.md":
            try:
                fields = metadata(text)
                in_archive = len(relative.parts) > 1 and relative.parts[1] == "archive"
                if area == "memory":
                    if set(fields) - {"name", "description", "type", "status"}:
                        raise ValueError("unsupported memory fields")
                    if fields.get("name") != page.stem or not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", page.stem):
                        raise ValueError("memory name must match its kebab-case filename")
                    if not fields.get("description", "").strip():
                        raise ValueError("memory description must not be empty")
                    if fields.get("type") not in {"user", "feedback", "project", "reference"}:
                        raise ValueError("invalid memory type")
                    if fields["type"] == "project":
                        expected = "resolved" if in_archive else "active"
                        if fields.get("status") != expected:
                            raise ValueError("project memory status must be " + expected)
                    elif "status" in fields:
                        raise ValueError("only project memories have status")
                else:
                    if set(fields) != {"status"}:
                        raise ValueError("document frontmatter must contain only status")
                    allowed = {"superseded", "archived"} if in_archive else {"draft", "current"}
                    if fields["status"] not in allowed:
                        raise ValueError("document status must be " + "/".join(sorted(allowed)) + " in this location")
                if not re.search(r"(?m)^#\s+\S", prose(text)):
                    raise ValueError("ordinary pages need a top-level title")
                (archived if in_archive else active[area]).add(page.resolve())
            except ValueError as error:
                errors.append(str(relative) + ": " + str(error))
        try:
            parsed_links[page.resolve()] = link_targets(text)
            for target in parsed_links[page.resolve()]:
                resolved, fragment = local_target(page, target)
                if resolved is None:
                    continue
                if not resolved.exists():
                    errors.append(str(relative) + ": missing link destination " + target)
                elif fragment and resolved.suffix == ".md" and fragment not in anchors(resolved.read_text()):
                    errors.append(str(relative) + ": missing heading anchor " + target)
        except ValueError as error:
            errors.append(str(relative) + ": " + str(error))
    for area, expected in active.items():
        start = (root / area / "README.md").resolve()
        visited, covered, todo = set(), set(), [start]
        if not start.is_file():
            errors.append(area + "/README.md: missing knowledge index")
        while todo:
            page = todo.pop()
            if page in visited:
                continue
            visited.add(page)
            for target in parsed_links.get(page, []):
                resolved, _ = local_target(page, target)
                if resolved is None or not resolved.is_relative_to((root / area).resolve()):
                    continue
                if resolved in archived:
                    errors.append(str(page.relative_to(root)) + ": archived page in active index: " + str(resolved.relative_to(root)))
                elif resolved.name == "README.md" and "archive" not in resolved.relative_to(root / area).parts:
                    todo.append(resolved)
                else:
                    covered.add(resolved)
        for page in sorted((expected - covered) | (indexes[area] - visited)):
            errors.append(str(page.relative_to(root)) + ": active page missing from " + area + "/README.md or a linked README index")
    return errors


# Skill frontmatter spellings that no supported runtime reads, each with the spelling Claude Code reads.
UNREAD_SKILL_FIELDS = {"user_invocable": "user-invocable", "disable_model_invocation": "disable-model-invocation",
                       "argument_hint": "argument-hint", "allowed_tools": "allowed-tools", "argument": "argument-hint"}
# The Agent Skills limit on a description, in characters.
DESCRIPTION_LIMIT = 1024
# An agents/openai.yaml policy that keeps Codex from starting a skill on its own. Each line inside the block matches
# only one way, so a block that lacks the setting fails in linear time.
IMPLICIT_OFF = re.compile(r"^policy:[ \t]*(?:#.*)?\n(?:(?:[ \t#].*)?\n)*?"
                          r"[ \t]+allow_implicit_invocation:[ \t]*false[ \t]*(?:#.*)?$", re.M)


def frontmatter_entries(text):
    """Return each top-level key of a SKILL.md's frontmatter, mapped to its value's lines: the rest of the key's
    line, then the blank, indented, and sequence lines under it."""
    lines = text.splitlines()
    if not lines or lines[0].rstrip() != "---":
        raise ValueError("missing frontmatter")
    end = next((i for i, line in enumerate(lines[1:], 1) if line.rstrip() == "---"), None)
    if end is None:
        raise ValueError("frontmatter has no closing --- line")
    entries, key = {}, None
    for line in lines[1:end]:
        if line.startswith("#"):
            continue
        if key and (not line.strip() or line[0] in " \t" or re.match(r"-(?:\s|$)", line)):
            entries[key].append(line)
            continue
        entry = re.fullmatch(r"([^\s#][^:]*?)[ \t]*:(?:[ \t]+(.*)|[ \t]*)", line) if line.strip() else None
        if line.strip() and not entry:
            raise ValueError("unsupported frontmatter line: " + line)
        if entry:
            key = entry[1]
            if key in entries:
                raise ValueError("duplicate frontmatter field: " + key)
            entries[key] = [entry[2] or ""]
    return entries


def block_scalar(header, lines):
    """Return a | or > block scalar's value as YAML reads it, from its header, such as >-, and its lines."""
    style, chomp = header[0], "".join(c for c in header if c in "+-")
    digits = "".join(c for c in header if c.isdigit())
    content = [line for line in lines if line.strip()]
    indent = int(digits) if digits else len(content[0]) - len(content[0].lstrip(" ")) if content else 0
    result, empty, started, spaced = "", 0, False, False
    # Folding keeps the line breaks around a more-indented line, and turns any other single one into a space.
    for line in lines:
        if not line.strip():
            empty += 1
            continue
        if len(line) - len(line.lstrip(" ")) < indent:
            raise ValueError("block value has a line indented less than its first")
        text = line[indent:]
        if style == "|" or text[0] in " \t" or spaced:
            result += "\n" * (empty + 1 if started else empty)
        else:
            result += " " if started and not empty else "\n" * empty
        spaced = style == ">" and text[0] in " \t"
        result += text
        started, empty = True, 0
    if chomp == "+":
        return result + "\n" * (empty + 1 if started else empty)
    return result + "\n" if started and not chomp else result


def frontmatter_string(field, lines):
    """Return a frontmatter field's string as YAML reads it, from a plain, quoted, or block value, or None when the
    value is empty or null."""
    first = lines[0].strip()
    header = re.fullmatch(r"([|>](?:[1-9]?[+-]?|[+-][1-9]))(?:[ \t]+#.*)?", first)
    if header:
        return block_scalar(header[1], lines[1:])
    # A flow value's lines fold together: one line break becomes a space, and each empty line a line break.
    value, empty = "", 0
    for line in (first, *(line.strip() for line in lines[1:])):
        if not line:
            empty += 1 if value else 0
            continue
        value += ("\n" * empty if empty else " ") if value else ""
        value, empty = value + line, 0
    if value.startswith('"'):
        try:
            decoded, end = json.JSONDecoder(strict=False).raw_decode(value)
        except json.JSONDecodeError:
            raise ValueError(field + " has an invalid double-quoted string") from None
        if re.fullmatch(r"\s*(?:#.*)?", value[end:]):
            return decoded
        raise ValueError(field + " has text after its closing quote")
    if value.startswith("'"):
        match = re.fullmatch(r"'((?:[^']|'')*)'\s*(?:#.*)?", value, re.S)
        if not match:
            raise ValueError(field + " has an invalid single-quoted string")
        return match[1].replace("''", "'")
    value = re.split(r"(?:^|\s)#", value, maxsplit=1)[0].rstrip()
    if re.search(r":(?:\s|$)", value) or re.match(r"[][{}>|&*!%@`,]|[-?:](?:\s|$)", value):
        raise ValueError(field + " is not a plain YAML string; quote it or fold it with >-")
    return None if value in ("", "~", "null", "Null", "NULL") else value


def skill_problems(page):
    """Return how a skill's SKILL.md breaks the frontmatter rules that Agent Skills runtimes read."""
    try:
        entries = frontmatter_entries(page.read_text())
        name, description = (frontmatter_string(field, entries[field]) if field in entries else None
                             for field in ("name", "description"))
    except ValueError as error:
        return [str(error)]
    problems = [] if name == page.parent.name else ["name must be " + page.parent.name + ", its folder's name"]
    description = description or ""
    if not description.strip():
        problems.append("description must not be empty")
    elif len(description) > DESCRIPTION_LIMIT:
        problems.append("description is {:,} characters; the Agent Skills limit is {:,}".format(
            len(description), DESCRIPTION_LIMIT))
    flag = entries.get("disable-model-invocation", [""])
    explicit = re.sub(r"\s+#.*", "", flag[0]).strip()
    if explicit not in ("true", "false") or any(line.strip() for line in flag[1:]):
        problems.append("disable-model-invocation must be true or false")
    else:
        codex = page.parent / "agents/openai.yaml"
        implicit_off = codex.is_file() and bool(IMPLICIT_OFF.search(codex.read_text()))
        if explicit == "true" and not implicit_off:
            problems.append("disable-model-invocation is true, so agents/openai.yaml must set "
                            "policy.allow_implicit_invocation: false; Codex ignores the frontmatter field")
        elif explicit == "false" and implicit_off:
            problems.append("agents/openai.yaml sets policy.allow_implicit_invocation: false, so "
                            "disable-model-invocation must be true")
    problems += [wrong + " is a spelling no runtime reads; use " + right
                 for wrong, right in UNREAD_SKILL_FIELDS.items() if wrong in entries]
    return problems


def skill_errors(root):
    """Check each .agents/skills/<name>/SKILL.md against the frontmatter rules that Agent Skills runtimes read.

    A skill folder that Git tracks as a symlink, into another repository, is that repository's to check.
    """
    pages = [p for p in tracked_files(root) if p.relative_to(root).parts[:2] == (".agents", "skills")
             and len(p.relative_to(root).parts) == 4 and p.name == "SKILL.md"]
    return [page.relative_to(root).as_posix() + ": " + problem for page in pages for problem in skill_problems(page)]


def event_base():
    """Return the revision a GitHub Actions pull request or push run starts from, or None for any other run.

    That is the pull request's base branch, or the commit a push replaced. A push that creates its branch has none.
    """
    if os.environ.get("GITHUB_ACTIONS") != "true":
        return None
    name = os.environ.get("GITHUB_EVENT_NAME")
    if name == "pull_request" and os.environ.get("GITHUB_BASE_REF"):
        return "refs/remotes/origin/" + os.environ["GITHUB_BASE_REF"]
    if name == "push":
        before = json.loads(Path(os.environ["GITHUB_EVENT_PATH"]).read_text()).get("before") or ""
        return before if before.strip("0") else None
    return None


def change_base(root):
    """Return where this checkout's own changes start, or None when its history can't tell.

    In a GitHub Actions pull request or push run, that is the fork point from its event's base. Otherwise it is
    the fork point from origin's default branch, or the empty tree before anything is fetched or pushed.
    A clone without that history, such as one whose push rewrote what it replaced, gets None rather than the
    empty tree, so content already on the default branch never fails the check. A shallow GitHub Actions
    checkout that can't reach its event's base fails instead, since it would check nothing committed.
    """
    if not git("rev-parse", "--verify", "--quiet", "HEAD^{commit}", root=root, optional=True):
        return None
    shallow = git("rev-parse", "--is-shallow-repository", root=root) == "true"
    event = event_base()
    if event:
        commit = git("rev-parse", "--verify", "--quiet", event + "^{commit}", root=root, optional=True)
        base = commit and git("merge-base", "HEAD", commit, root=root, optional=True)
        if base:
            return base
        if shallow:
            raise RuntimeError("This shallow checkout can't reach " + event + ", where this run's commits start, so "
                               "the whitespace check would read none of them. Give actions/checkout fetch-depth: 0, "
                               "as docs/foundation/engineering-policy.md#hosted-ci describes.")
    default = git("rev-parse", "--verify", "--quiet", "refs/remotes/origin/HEAD^{commit}", root=root, optional=True)
    if default:
        return git("merge-base", "HEAD", default, root=root, optional=True) or None
    if shallow or git("for-each-ref", "--count=1", "--format=%(refname)", "refs/remotes", root=root):
        return None
    return git("hash-object", "-t", "tree", os.devnull, root=root)


def hosted_partial_clone(root):
    """Return whether this is a GitHub Actions checkout that leaves objects on its server, as a sparse checkout does."""
    if os.environ.get("GITHUB_ACTIONS") != "true":
        return False
    promisors = git("config", "--type=bool", "--get-regexp", r"^remote\..*\.promisor$", root=root, optional=True)
    return bool(git("config", "--get", "extensions.partialClone", root=root, optional=True)
                or any(line.endswith(" true") for line in promisors.splitlines()))


def base_blobs(root, base):
    """Return the changed paths that the sparse checkout leaves out, and base's blobs of the other changed paths that
    the whitespace check reads but this clone lacks, without fetching anything. With no base, the changes are the
    working tree's against the index.

    The checkout's own patterns decide what it leaves out, so a path stays out after a step writes a file there, and
    whatever its content. The check skips deletions, which add no lines, but when the run adds a file, Git's rename
    detection reads each deleted file's base to look for a pair, so whitespace a run only moves still passes.
    """
    environment = git_environment() | {"GIT_NO_LAZY_FETCH": "1"}

    def fields(*args, paths=()):
        result = subprocess.run(["git", *args], cwd=root, env=environment, capture_output=True,
                                input=b"".join(os.fsencode(path) + b"\0" for path in paths))
        if result.returncode:
            raise RuntimeError(os.fsdecode(result.stderr).strip() or "Git command failed")
        return [os.fsdecode(field) for field in result.stdout.split(b"\0")[:-1]]

    # Unlike git diff, the diff-* commands read no blob to rule out a file whose stat information alone is stale.
    listed = fields(*(("diff-index", base) if base else ("diff-files",)), "-z", "--no-renames", "--no-abbrev")
    # Each change is ":<base mode> <mode> <base object> <object> <status>", then its path.
    changes = {path: header[1:].split()[:3] for header, path in zip(listed[0::2], listed[1::2])}
    excluded = set()
    if git("config", "--type=bool", "--get", "core.sparseCheckout", root=root, optional=True) == "true":
        # check-rules prints each path that the patterns, cone or not, keep, and reads no objects.
        excluded = changes.keys() - set(fields("sparse-checkout", "check-rules", "-z", paths=changes))
    checked = [modes for path, modes in changes.items() if path not in excluded]
    adds = any(base_mode == "000000" for base_mode, _, _ in checked)
    names = sorted({name for base_mode, mode, name in checked
                    if base_mode not in ("000000", "160000") and (mode != "000000" or adds)})
    if not names:
        return sorted(excluded), []
    # List the objects the clone has rather than ask for each name: Git 2.43, Ubuntu 24.04's, ends a batch check at
    # the first object a partial clone lacks, even with lazy fetching off, where newer Git reports it missing.
    present = subprocess.run(["git", "cat-file", "--batch-all-objects", "--unordered", "--batch-check=%(objectname)"],
                             cwd=root, env=environment, check=True, capture_output=True, text=True).stdout.split()
    return sorted(excluded), sorted(set(names).difference(present))


def untracked_files(root):
    """Return the untracked files that no ignore rule covers, as paths from root, outside GitHub Actions.

    In a GitHub Actions job they are its own steps' artifacts, not the change. Git lists an embedded repository as
    its folder, which holds none of this repository's file content.
    """
    if os.environ.get("GITHUB_ACTIONS") == "true":
        return []
    listed = subprocess.run(["git", "ls-files", "-z", "--others", "--exclude-standard"], cwd=root,
                            env=git_environment(), check=True, capture_output=True).stdout
    return [path for path in listed.split(b"\0")[:-1] if not path.endswith(b"/")]


def check_whitespace(root):
    """Run Git's whitespace check on staged changes, and on the working tree since the change base, untracked files
    included."""
    base = change_base(root)
    environment, excluded = git_environment(), []
    if hosted_partial_clone(root):
        # The check's step holds no credentials, so it reads only what the checkout has, and skips what it left out.
        environment |= {"GIT_NO_LAZY_FETCH": "1"}
        excluded, missing = base_blobs(root, base)
        if missing:
            files = "1 changed file" if len(missing) == 1 else str(len(missing)) + " changed files"
            raise RuntimeError("This partial clone lacks the base version of " + files + " that the whitespace check "
                               "reads, and the check fetches nothing, since its step has no credentials. Run "
                               "bin/check --fetch-base with the job's token in a step before it, as "
                               "docs/foundation/engineering-policy.md#hosted-ci describes.")
    paths = ["--", *(":(top,literal,exclude)" + path for path in excluded)] if excluded else []
    untracked = untracked_files(root)
    with tempfile.TemporaryDirectory(prefix="project-starter-index-") as temporary:
        working = environment
        if untracked:
            # A copy of the index that marks each untracked file as intent-to-add puts it in the one diff below, so
            # rename detection pairs it as it will once committed, and the user's index is never written.
            index = Path(git("rev-parse", "--path-format=absolute", "--git-path", "index", root=root))
            working = environment | {"GIT_INDEX_FILE": str(Path(temporary) / "index")}
            if index.exists():
                shutil.copyfile(index, working["GIT_INDEX_FILE"])
            # --sparse reaches files outside a sparse checkout's patterns too.
            subprocess.run(["git", "add", "--intent-to-add", "--sparse", "--pathspec-from-file=-",
                            "--pathspec-file-nul"], cwd=root, env=working | {"GIT_LITERAL_PATHSPECS": "1"},
                           input=b"".join(path + b"\0" for path in untracked), check=True)
        # Comparing the base with the working tree covers commits since it, and a fix counts once it's made. A
        # deletion adds no lines, so Git reads a deleted file's base only for rename detection, when the run adds a
        # file.
        subprocess.run(["git", "diff", "--check", "--diff-filter=d", *([base] if base else []), *paths], cwd=root,
                       env=working, check=True)
    subprocess.run(["git", "diff", "--cached", "--check"], cwd=root, env=environment, check=True)


def fetch_base(root):
    """Fetch from origin the base blobs the whitespace check reads in a GitHub Actions partial clone, if any.

    GH_TOKEN, when set, reaches only this fetch, through a credential helper that reads it from the environment.
    """
    base = change_base(root) if hosted_partial_clone(root) else None
    missing = base_blobs(root, base)[1] if base else []
    if not missing:
        print("The whitespace check has every base file it reads; nothing to fetch.", flush=True)
        return
    environment = git_environment() | {"GIT_NO_LAZY_FETCH": "1", "GIT_TERMINAL_PROMPT": "0"}
    if os.environ.get("GH_TOKEN"):
        count = int(os.environ.get("GIT_CONFIG_COUNT") or 0)
        # The empty value drops any configured helpers, so none asks elsewhere or stores the token.
        helpers = ("", '!f() { test "$1" = get && printf "username=x-access-token\\npassword=%s\\n" "$GH_TOKEN"; }; f')
        for index, helper in enumerate(helpers, count):
            environment |= {"GIT_CONFIG_KEY_%d" % index: "credential.helper", "GIT_CONFIG_VALUE_%d" % index: helper}
        environment["GIT_CONFIG_COUNT"] = str(count + len(helpers))
    files = "1 changed file" if len(missing) == 1 else str(len(missing)) + " changed files"
    # These are the options Git's own lazy fetch uses, so only the named blobs arrive.
    fetched = subprocess.run(["git", "-c", "fetch.negotiationAlgorithm=noop", "fetch", "--quiet", "--no-tags",
                              "--no-write-fetch-head", "--recurse-submodules=no", "--filter=blob:none", "--stdin",
                              "origin"], cwd=root, env=environment, text=True,
                             input="".join(blob + "\n" for blob in missing))
    if fetched.returncode:
        raise RuntimeError("Could not fetch the base version of " + files + " from origin. A private repository "
                           "needs the job's token in this step, as GH_TOKEN: ${{ github.token }}; see "
                           "docs/foundation/engineering-policy.md#hosted-ci.")
    print("Fetched the base version of " + files + " for the whitespace check.", flush=True)


def application_variables(config):
    """Return the environment variables that the project's application checks read, as checks.applicationEnvironment
    in .config/knowledge.json lists them."""
    names = config.get("checks", {}).get("applicationEnvironment", [])
    if not isinstance(names, list) or not all(isinstance(name, str) and VARIABLE_NAME.fullmatch(name) for name in names):
        raise ValueError(".config/knowledge.json: checks.applicationEnvironment must list environment variable names,"
                         ' such as ["NODE_ENV"]')
    return names


def environment(root, variables=()):
    """Fingerprint what besides the tree can change application results, including the listed variables' values."""
    # platform.platform() differs between Python releases on the same machine.
    facts = {"platform": " ".join((platform.system(), platform.release(), platform.machine()))}
    if variables:
        # Unset differs from empty. Only the fingerprint's digest is recorded, so a listed secret stays out of it.
        facts["variables"] = {name: os.environ.get(name) for name in variables}
    for tool in ("python3", "node"):
        if shutil.which(tool):
            result = subprocess.run([tool, "--version"], text=True, capture_output=True)
            facts[tool] = (result.stdout + result.stderr).strip()
    venv = root / ".venv"
    if venv.is_dir():
        configuration = venv / "pyvenv.cfg"
        facts["venv"] = configuration.read_text() if configuration.is_file() else ""
        # Distribution folders name each installed package and its version.
        facts["packages"] = sorted(path.name for path in venv.glob("lib/*/site-packages/*.*-info"))
    lock = root / "node_modules/.package-lock.json"
    if lock.is_file():
        facts["node_modules"] = digest(lock.read_bytes())
    return digest(json.dumps(facts, sort_keys=True).encode())


def clean_tree(root):
    """Return the tree of a checkout with no uncommitted or untracked changes, or None."""
    if git("status", "--porcelain", "--untracked-files=all", root=root):
        return None
    return git("rev-parse", "--verify", "--quiet", "HEAD^{tree}", root=root, optional=True) or None


def pass_record(root, tree):
    folder = Path(git("rev-parse", "--path-format=absolute", "--git-common-dir", root=root)) / "project-starter/check-passes"
    return folder / (tree + ".json")


def reusable_pass(root, tree, fingerprint):
    """Return a recent passing application run for this tree and environment, or None."""
    try:
        record = json.loads(pass_record(root, tree).read_text())
        passed = datetime.fromisoformat(record["passed_at"])
    except (OSError, ValueError, KeyError, TypeError):
        return None
    if record.get("environment") != fingerprint or datetime.now(timezone.utc) - passed > REUSE_WINDOW:
        return None
    return record


def record_pass(root, tree, fingerprint):
    path = pass_record(root, tree)
    path.parent.mkdir(parents=True, exist_ok=True)
    # Expired records can never be reused, so they don't accumulate.
    expired = datetime.now().timestamp() - REUSE_WINDOW.total_seconds()
    for old in path.parent.glob("*.json"):
        if old.stat().st_mtime < expired:
            old.unlink(missing_ok=True)
    temporary = path.with_name("." + path.name + "." + str(os.getpid()))
    temporary.write_text(json.dumps({"tree": tree, "commit": git("rev-parse", "HEAD", root=root),
                                     "passed_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
                                     "environment": fingerprint}) + "\n")
    temporary.replace(path)


def run_with_cleanup(command, cleanup_seconds=CLEANUP_SECONDS, **options):
    """Run a command, failing as subprocess.run(check=True) does, but when something stops this process, stop the
    command too and give it time to clean up.

    The first SIGINT, SIGTERM, or SIGHUP is the stop. Later ones are ignored, since one stop can send several: a closed
    terminal's SIGHUP reaches both a release and its gate, which the release then sends a SIGTERM. The stop raises what
    the caller's handler for it does, or else SystemExit with a shell's status for the signal. A signal that the caller
    ignores, as nohup makes it ignore SIGHUP, stays ignored, as does one that its handler has ignored from then on.

    Ctrl-C reaches the command as well as this process, and another signal can cut a cleanup short, as SIGTERM does in
    a Python command that handles only Ctrl-C. So the command gets cleanup_seconds before it is sent a SIGTERM, then as
    long again before a SIGKILL. Any other stop may reach only this process, so the command is sent a SIGTERM at once,
    and a SIGKILL after cleanup_seconds. So is one that a stop catches starting, which waits until it has started.
    After a closed terminal, whose SIGHUP reaches both, the command therefore gets two signals, so one with something to
    clean up takes the first as its stop and ignores later ones.

    A command that itself waits so for another, as bin/check --full does for bin/check-application, needs more
    cleanup_seconds than it gives that one. Otherwise the SIGKILL comes before it has ended the other, which runs on.
    """
    handlers = {number: handler for number in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP)
                if (handler := signal.getsignal(number)) not in (signal.SIG_IGN, None)}
    # The stop's signal, whether it reached the command too, and whether the command has started.
    stopped, reached, started = None, False, False

    def stop(number, frame):
        nonlocal stopped, reached
        if stopped:
            return
        stopped, reached = number, started and number == signal.SIGINT
        if started:
            act(frame)

    def act(frame):
        nonlocal stopped
        if not callable(handlers[stopped]):
            raise SystemExit(128 + stopped)
        handlers[stopped](stopped, frame)
        # A handler that raised nothing stopped nothing.
        stopped = None

    try:
        for number in handlers:
            signal.signal(number, stop)
        with subprocess.Popen(command, **options) as process:
            try:
                started = True
                if stopped:
                    act(None)
                status = process.wait()
            except BaseException:
                ends = [process.terminate, process.kill]
                if not reached:
                    # Something else may have ended the wait, and no later stop may end the cleanup.
                    stopped = signal.SIGTERM
                    ends.pop(0)()
                with suppress(OSError):
                    print("Waiting for " + Path(command[0]).name + " to clean up.", file=sys.stderr, flush=True)
                for end in ends:
                    try:
                        process.wait(cleanup_seconds)
                        break
                    except subprocess.TimeoutExpired:
                        end()
                raise
    finally:
        for number, handler in handlers.items():
            # The caller's handler may have had later stops ignored, so that they can't cut its own cleanup short.
            if signal.getsignal(number) is stop:
                signal.signal(number, handler)
    if status:
        raise subprocess.CalledProcessError(status, command)


def application_checks(root, application, reuse, variables=()):
    """Run bin/check-application, or reuse its recent pass on the same clean tree and environment, which includes
    the values of the variables it reads.

    GitHub Actions neither reuses nor records a pass: a CI result comes from running the checks on its revision,
    and a self-hosted runner's checkout keeps .git, with any records in it, between jobs.
    """
    tree = None if os.environ.get("GITHUB_ACTIONS") == "true" else clean_tree(root)
    fingerprint = environment(root, variables) if tree else None
    record = reusable_pass(root, tree, fingerprint) if tree and reuse else None
    if record:
        passed = datetime.fromisoformat(record["passed_at"]).astimezone().strftime("%Y-%m-%d %H:%M")
        print("Reused the application checks that passed at " + passed + " on commit " + record["commit"][:12] +
              " for this clean tree and environment; bin/check --full --no-reuse runs them again.", flush=True)
        return
    run_with_cleanup([str(application)], cwd=root)
    # Record only a run whose checkout stayed clean at the same tree.
    if tree and clean_tree(root) == tree:
        try:
            record_pass(root, tree, fingerprint)
        except OSError as error:
            print("Could not record the passing application checks for reuse: " + str(error), file=sys.stderr)


USAGE = "Usage: bin/check [--documents-only | --full [--no-reuse] | --fetch-base]"
# What -h or --help prints after the usage.
SUMMARY = """\
Check this checkout's documents, then its Python syntax, shell scripts, and Git
whitespace. --documents-only runs only the document checks. --full then runs
bin/check-application, when present, reusing its recent pass on the same clean
tree and environment unless --no-reuse is given. --fetch-base checks nothing:
it fetches the base files the whitespace check reads in a GitHub Actions
partial clone. See docs/foundation/engineering-policy.md#checks."""


def main():
    root = Path(__file__).resolve().parents[1]
    if sys.argv[1:] in (["-h"], ["--help"]):
        print(USAGE + "\n\n" + SUMMARY)
        return 0
    try:
        if sys.argv[1:] not in ([], ["--documents-only"], ["--full"], ["--full", "--no-reuse"], ["--fetch-base"]):
            raise ValueError(USAGE)
        if sys.argv[1:] == ["--fetch-base"]:
            fetch_base(root)
            return 0
        config = json.loads((root / ".config/knowledge.json").read_text())
        errors = manifest_errors(root) + validate(root, options=config) + skill_errors(root)
        if errors:
            print("\n".join(errors), file=sys.stderr)
            return 1
        print("Document metadata, skill frontmatter, index coverage, and local links passed.", flush=True)
        if sys.argv[1:] == ["--documents-only"]:
            return 0
        if not shutil.which("shellcheck"):
            raise RuntimeError("ShellCheck is required for bin/check. Install it with your package manager.")
        shell_files = {}
        for path in tracked_files(root):
            shell = SHELL_SHEBANG.match(path.read_bytes()) if path.is_relative_to(root / "bin") else None
            if path == root / ".envrc":
                shell_files.setdefault("bash", []).append(path)
            elif shell:
                shell_files.setdefault(shell[1].decode(), []).append(path)
            elif (path.is_relative_to(root / "bin") or path.is_relative_to(root / "tests")) and (path.suffix == ".py" or path.read_bytes().startswith(b"#!/usr/bin/env python3")):
                ast.parse(path.read_text(), filename=str(path))
        for shell, paths in sorted(shell_files.items()):
            subprocess.run(["shellcheck", "--shell=" + shell, *map(str, paths)], cwd=root, check=True)
        check_whitespace(root)
        if sys.argv[1:2] != ["--full"]:
            print("Fast foundation checks passed. Use bin/check --full for application validation.", flush=True)
            return 0
        application = root / "bin/check-application"
        if not application.exists():
            print("Full foundation checks passed; no bin/check-application is present.", flush=True)
            return 0
        if not os.access(application, os.X_OK):
            raise RuntimeError("bin/check-application must be executable")
        application_checks(root, application, reuse="--no-reuse" not in sys.argv,
                           variables=application_variables(config))
        print("Full foundation and application checks passed.", flush=True)
        return 0
    except (OSError, ValueError, RuntimeError, SyntaxError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)
        return 1
