"""What the ios-app bundle's Sentry triage helpers read from an event: its tags, and short digests of what it holds.

An event holds text that anyone using the app could have written, so a digest shows each value on one line, without
control characters and cut to a length, and only so many frames, breadcrumbs, and other rows. The whole event stays in
the file its helper saved.
"""

from datetime import datetime, timedelta, timezone
import re
import sys

sys.dont_write_bytecode = True
from _sentry import oneline  # noqa: E402

# The shortest time Sentry keeps an event, on its Developer plan; other plans keep one for longer.
EVENT_RETENTION = timedelta(days=30)
STANDARD_CONTEXTS = {"app", "culture", "device", "os", "runtime", "trace"}
METRICKIT = re.compile(r"mx_|MX")  # The mechanisms of what MetricKit reports, such as mx_hang_diagnostic.
EXCEPTIONS, INNERMOST, FRAMES, CONTEXTS, BREADCRUMBS, FAILED_REQUESTS = 3, 4, 12, 15, 15, 5
FAILED_STATUS = re.compile(r"[4-9][0-9]{2}", re.ASCII)
# The breadcrumb data to show first, since a long line is cut at its end.
FIRST_DATA = ("method", "status_code", "reason", "route", "url", "screen", "action", "state")


def mapping(value):
    return value if isinstance(value, dict) else {}


def rows(value):
    return [row for row in value if isinstance(row, dict)] if isinstance(value, list) else []


def counted(number, noun):
    return f"{number} {noun}" + ("" if number == 1 else "s")


def moment(value):
    """Parse an ISO 8601 time, taking one without a zone as UTC, or return None."""
    try:
        when = datetime.fromisoformat(str(value).replace("Z", "+00:00"))
    except ValueError:
        return None
    return when if when.tzinfo else when.replace(tzinfo=timezone.utc)


def expired(item):
    """Whether an item that Sentry lists no events for has outlived them, instead of being too new for that.

    Sentry gives an item no lastSeen once its last event is gone, so then the time of its first event decides.
    """
    last = moment(item.get("lastSeen") or item.get("firstSeen"))
    return last is not None and datetime.now(timezone.utc) - last > EVENT_RETENTION


def tags(event):
    return {tag.get("key"): tag.get("value") for tag in rows(event.get("tags"))}


def entries(event, kind):
    """Return the values of an event's entries of a kind: exception, threads, or breadcrumbs."""
    return [value for entry in rows(event.get("entries")) if entry.get("type") == kind
            for value in rows(mapping(entry.get("data")).get("values"))]


def frames(holder):
    """Return an exception's or a thread's stack frames, innermost first; Sentry lists the outermost first."""
    return rows(mapping(holder.get("stacktrace")).get("frames"))[::-1]


def described(exception):
    """Return an exception's type and value, and its mechanism with the names of what raised it, such as a signal."""
    found = mapping(exception.get("mechanism"))
    parts = ["mechanism " + oneline(found.get("type") or "unknown", 60)]
    if isinstance(found.get("handled"), bool):
        parts.append("handled" if found["handled"] else "unhandled")
    named = [(key, value["name"]) for key, value in mapping(found.get("meta")).items() if mapping(value).get("name")]
    parts += [f"{oneline(key, 40)} {oneline(name, 60)}" for key, name in named[:3]]
    value = f": {oneline(exception['value'], 300)}" if exception.get("value") else ""
    return f"{oneline(exception.get('type') or 'unknown type', 100)}{value}  ({', '.join(parts)})"


def stack(title, found):
    """Return a stack's innermost frames, then the app's own up to a cap, each with its place in the whole stack."""
    own = [index for index, frame in enumerate(found) if frame.get("inApp")]
    nearest = range(min(INNERMOST, len(found)))
    outer = [index for index in own if index not in nearest]
    shown = outer[:FRAMES - len(nearest)]
    lines = [f"{title}, innermost first, {counted(len(found), 'frame')}, {len(own)} in the app (*):"]
    for index in [*nearest, *shown]:
        frame = found[index]
        binary = oneline(str(frame.get("package") or "(no binary)").rpartition("/")[2], 40)
        source = f"  {oneline(frame['filename'], 40)}:{oneline(frame.get('lineNo'), 10)}" if (
            frame.get("filename") and frame.get("lineNo")) else ""
        lines.append(f"  #{index}{'*' if frame.get('inApp') else ''}  {binary}  "
                     f"{oneline(frame.get('function') or '(no function name)', 100)}{source}")
    if len(outer) > len(shown):
        lines.append(f"  ... {len(outer) - len(shown)} more in the app")
    return lines


def stacks(event):
    """Return the stack of the last exception that has one, and the crashed or else the current thread's."""
    exceptions = entries(event, "exception")
    if any(METRICKIT.match(str(mapping(exception.get("mechanism")).get("type"))) for exception in exceptions):
        return ["Stack: summarize the raw MetricKit diagnostic the event attaches with "
                "summarize_metrickit_diagnostic.py"]
    raised = next((found for found in map(frames, reversed(exceptions)) if found), [])
    lines = stack("Exception's stack", raised) if raised else []
    threads = entries(event, "threads")
    for state in ("crashed", "current"):
        thread = next((thread for thread in threads if thread.get(state) and frames(thread)), None)
        if thread is not None:
            name = f" ({oneline(thread['name'], 60)})" if thread.get("name") else ""
            title = f"{state.capitalize()} thread {oneline(thread.get('id'), 20)}'s stack{name}"
            lines += [f"{title}: the exception's"] if frames(thread) == raised else stack(title, frames(thread))
            break
    return lines or ["Stack: none recorded"]


def failed_request(crumb):
    """Whether a breadcrumb records an HTTP request that failed: by its status or, without a response, its level."""
    if crumb.get("category") != "http" and crumb.get("type") != "http":
        return False
    status = str(mapping(crumb.get("data")).get("status_code"))
    return bool(FAILED_STATUS.fullmatch(status)) or crumb.get("level") in ("error", "fatal")


def breadcrumb(crumb):
    data = mapping(crumb.get("data"))
    keys = [key for key in FIRST_DATA if key in data] + [key for key in data if key not in FIRST_DATA]
    level = "failed request" if failed_request(crumb) else crumb.get("level")
    values = " ".join(f"{oneline(key, 40)}={oneline(data[key], 100)}" for key in keys if data[key] is not None)
    parts = [oneline(str(crumb.get("timestamp") or "no time")[:19]),
             oneline(crumb.get("category") or crumb.get("type") or "no category", 40),
             oneline(level, 20) if level and level != "info" else "", oneline(crumb.get("message") or "", 100),
             oneline(values, 160)]
    return "  ".join(part for part in parts if part)


def breadcrumbs(event):
    """Return an event's last breadcrumbs, oldest first, after the latest failed requests from before them."""
    crumbs = entries(event, "breadcrumbs")
    if not crumbs:
        return ["Breadcrumbs: none recorded"]
    earlier = [crumb for crumb in crumbs[:-BREADCRUMBS] if failed_request(crumb)][-FAILED_REQUESTS:]
    title = f"Breadcrumbs: {len(crumbs)}, {counted(sum(map(failed_request, crumbs)), 'failed request')}"
    if len(crumbs) > BREADCRUMBS:
        title += f"; the last {BREADCRUMBS}"
        title += f", after {counted(len(earlier), 'earlier failed request')}" if earlier else ""
    return [title, *("  " + breadcrumb(crumb) for crumb in earlier + crumbs[-BREADCRUMBS:])]


def digest(event):
    """Return an error event's build, exceptions, stacks, app-specific contexts, and breadcrumbs, in capped lines."""
    found = tags(event)
    lines = [f"Dist: {oneline(event.get('dist') or found.get('dist') or 'unknown', 60)}  "
             f"Commit: {oneline(found.get('git-commit-hash') or 'unknown', 60)}"]
    exceptions = entries(event, "exception")
    lines += ["Exception: " + described(exception) for exception in exceptions[-EXCEPTIONS:]]
    if len(exceptions) > EXCEPTIONS:
        lines.append(f"Exceptions: {len(exceptions) - EXCEPTIONS} more")
    lines += stacks(event)
    contexts = [name for name in mapping(event.get("contexts")) if name not in STANDARD_CONTEXTS]
    if contexts:
        more = f", and {len(contexts) - CONTEXTS} more" if len(contexts) > CONTEXTS else ""
        lines.append("App contexts: " + ", ".join(oneline(name, 60) for name in contexts[:CONTEXTS]) + more)
    return lines + breadcrumbs(event)
