"""What the ios-app bundle's Sentry triage helpers read from an event: its tags, and short digests of what it holds.

An event holds text that anyone using the app could have written, so a digest shows each value on one line, without
control characters and cut to a length, and only so many frames, breadcrumbs, and other rows. The whole event stays in
the file its helper saved.
"""

from datetime import datetime, timedelta, timezone
import re
import shlex
import sys

sys.dont_write_bytecode = True
from _sentry import oneline  # noqa: E402

# The shortest time Sentry keeps an event, on its Developer plan; other plans keep one for longer.
EVENT_RETENTION = timedelta(days=30)
STANDARD_CONTEXTS = {"app", "culture", "device", "os", "runtime", "trace"}
COMMIT_TAG = "git-commit-hash"
# The keys of the tags that Sentry adds to an event from its other fields, and to feedback, whose user.email is the
# contact address the person left and whose ai_categorization tags paraphrase the message.
DERIVED_TAG = re.compile(r"ai_categorization\..+|app\.device|associated_event_id|device(?:\..+)?|dist|environment|"
                         r"handled|has_linked_error|interface_type|level|mechanism|os(?:\..+)?|release|user(?:\..+)?")
METRICKIT = re.compile(r"mx_|MX")  # The mechanisms of what MetricKit reports, such as mx_hang_diagnostic.
METRICKIT_CRASH = "MXCrashDiagnostic"
APP_HANG = "AppHang"  # The mechanism of the hangs that the SDK's own tracker reports.
# The app's entry point: main, and the function of the Swift type marked @main, such as SampleApp.$main.
ENTRY_POINT = re.compile(r"main|(?:.*\.)?\$main(?:\(\))?")
OWN_LAUNCH_SDK = (9, 31)  # The first sentry-cocoa whose MetricKit reports carry only the failed launch's own evidence.
SDK_VERSION = re.compile(r"(\d{1,4})\.(\d{1,4})\.", re.ASCII)
# A function of the Sentry SDK, such as -[SentryClientInternal captureEvent:] or closure #1 in SentrySDK.capture.
SDK_FUNCTION = re.compile(r"(?:_*\d*[-+]\[|(?:@?[a-z0-9#]+ )+)?[Ss]entry")
EXCEPTIONS, INNERMOST, FRAMES, CONTEXTS = 3, 4, 12, 5
# An event's last breadcrumbs, or when they run past it, those up to it and after it, or when nothing tells which end is
# nearest the failure, the last and the first; and the failed requests from before the last.
BREADCRUMBS, UP_TO, AFTER, FAILED_REQUESTS = 15, 10, 5, 5
# In an iOS kernel's version, the build that only Apple's own devices run, such as App Review's or a test fleet's.
DEVELOPMENT_KERNEL = "/DEVELOPMENT_"
FAILED_STATUS = re.compile(r"[4-9][0-9]{2}", re.ASCII)
# The breadcrumb data to show first, since a long line is cut at its end.
FIRST_DATA = ("method", "status_code", "reason", "route", "url", "screen", "action", "state")
SCREEN = "ui.lifecycle"  # The category of the breadcrumbs that the SDK records as screens appear.
SCREEN_FLAGS = ("beingPresented", "is_window_rootViewController")  # What it says of every screen, usually "false".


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


def after(event, time):
    """Whether a time is known to be later than an event's, which Sentry cuts to a whole second."""
    created, when = moment(event.get("dateCreated")), moment(time)
    return created is not None and when is not None and when >= created + timedelta(seconds=1)


def sentry_start(event):
    """Return when Sentry started, in the launch that the event's state is from, which can be later than the one that
    failed.

    Despite the field's name, sentry-cocoa sets it as Sentry starts, not as the app launches, and again whenever the app
    restarts Sentry.
    """
    return mapping(mapping(event.get("contexts")).get("app")).get("app_start_time")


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


def mechanisms(event):
    """Return what raised each of an event's exceptions."""
    return [mapping(exception.get("mechanism")) for exception in entries(event, "exception")]


def from_metrickit(event):
    return any(METRICKIT.match(str(found.get("type"))) for found in mechanisms(event))


def of_failed_launch(event):
    """Whether MetricKit's event has only the state and breadcrumbs of the launch that failed, if it has any.

    Since 9.31.0, sentry-cocoa adds them only to its report of a failure in the launch that sends it. An app that sends
    a report itself, as PodHaven does with the mechanism MXCrashDiagnostic, adds those of whichever launch sends it.
    """
    version = SDK_VERSION.match(str(mapping(event.get("sdk")).get("version")))
    return (version is not None and tuple(map(int, version.groups())) >= OWN_LAUNCH_SDK
            and any(str(found.get("type")).startswith("mx_") for found in mechanisms(event)))


def of_later_launch(event):
    """Whether an event's state, and its breadcrumbs from after it, are from a later launch than the one that failed, or
    None when nothing tells.

    MetricKit's report of a crash never goes to the launch that crashed. Otherwise, a launch in which Sentry started
    before the event is the one that failed. One in which it started after the event can be that one too, since an app
    can fail before it starts Sentry, or restart it.
    """
    if any(found.get("type") == METRICKIT_CRASH for found in mechanisms(event)):
        return True
    if of_failed_launch(event):
        return False
    return None if moment(sentry_start(event)) is None or after(event, sentry_start(event)) else False


def dated_before_sentry(event):
    """Whether MetricKit's event is dated from before Sentry started in the launch that failed."""
    return of_failed_launch(event) and after(event, sentry_start(event))


def from_hang_tracker(event):
    return any(found.get("type") == APP_HANG for found in mechanisms(event))


def shares_issue(event):
    """Whether the hang tracker's event has no frame in the app but its entry point, by which Sentry then groups every
    such hang of its type, whatever caused each.

    Only the exception's stack, the main thread's, counts: the SDK's own frames, on other threads, are the app's too.
    """
    own = [str(frame.get("function")) for exception in entries(event, "exception") for frame in frames(exception)
           if frame.get("inApp")]
    return from_hang_tracker(event) and bool(own) and all(map(ENTRY_POINT.fullmatch, own))


def sent_by_app(event):
    """Whether the app sent an event itself, rather than the SDK catching a crash or a hang."""
    return not (from_hang_tracker(event) or any(found.get("handled") is False for found in mechanisms(event))
                or any(thread.get("crashed") for thread in entries(event, "threads")))


def identity(event):
    """Return a line each for the tags the app set, but for the commit's, and for the IDs of the event's user and trace,
    leaving out what it doesn't have."""
    own = [f"{oneline(key, 40)}={oneline(value, 100)}" for key, value in tags(event).items()
           if value is not None and key != COMMIT_TAG and not DERIVED_TAG.fullmatch(str(key))]
    found = (("Tags", ", ".join(own), 600), ("User", mapping(event.get("user")).get("id"), 100),
             ("Trace", mapping(mapping(event.get("contexts")).get("trace")).get("trace_id"), 100))
    return [f"{name}: {oneline(value, longest)}" for name, value, longest in found if value]


def lifecycle(event):
    """Return what an app hang's breadcrumbs say of whether the app was in the foreground, in a list, or an empty one.

    The SDK's hang tracker marks every app as active in the foreground. Its breadcrumbs start with one of the category
    started, so while that is there, none is lost, and any move to the foreground since would show. With none, the app
    may still have been open: the SDK also reports a hang during launch, and an app can restart it at any time.
    """
    crumbs = entries(event, "breadcrumbs")
    states = [mapping(crumb.get("data")).get("state") for crumb in crumbs if crumb.get("category") == "app.lifecycle"]
    if states:
        return [f"last app.lifecycle breadcrumb {oneline(states[-1], 20)}"]
    if any(crumb.get("category") == "started" for crumb in crumbs):
        return ["no app.lifecycle breadcrumb since Sentry started, so launched in the background, hung before becoming "
                "active, or restarted Sentry while open"]
    return []


def state_line(event):
    """Return a line on the app's and the device's state, leaving out what Sentry doesn't have, or no line."""
    contexts = mapping(event.get("contexts"))
    app, device = mapping(contexts.get("app")), mapping(contexts.get("device"))
    started, created = moment(sentry_start(event)), moment(event.get("dateCreated"))
    parts, of_device = [], []
    if started and created:
        seconds = int((created - started).total_seconds())
        parts.append(f"Sentry started {abs(seconds)} s {'before' if seconds >= 0 else 'after'} the event")
    of_app = lifecycle(event) if from_hang_tracker(event) else [
        yes if app[key] else no for key, yes, no in (
            ("in_foreground", "foreground", "background"), ("is_active", "active", "inactive"))
        if isinstance(app.get(key), bool)]
    if DEVELOPMENT_KERNEL in str(mapping(contexts.get("os")).get("kernel_version")):
        of_device.append("development kernel, so a device inside Apple")
    if device.get("thermal_state"):
        of_device.append(f"thermal {oneline(device['thermal_state'], 20)}")
    if isinstance(device.get("low_power_mode"), bool):
        of_device.append(f"Low Power Mode {'on' if device['low_power_mode'] else 'off'}")
    if type(device.get("free_memory")) is int:
        # The SDK measures both as it captures an event, but not for the crashes and fatal hangs that the next launch
        # sends, which keep the free memory from when it started.
        stale = event.get("platform") == "cocoa" and not device.get("thermal_state")
        of_device.append(f"{oneline(device['free_memory'] // 10**6, 20)} MB free"
                         + (" when Sentry started" if stale else ""))
    parts += [f"{name}: {', '.join(values)}" for name, values in (("App", of_app), ("Device", of_device)) if values]
    # Of an earlier run, the SDK doesn't give Sentry's start, only the Low Power Mode that MetricKit recorded with the
    # failure.
    if started:
        later = of_later_launch(event)
        if later:
            parts.insert(0, "From a later launch:")
        elif later is None:
            parts.insert(0, "From after the event, perhaps a later launch:")
        elif from_metrickit(event):
            parts.insert(0, "From when the report was made:")
    return ["  ".join(parts)] if parts else []


def stack(title, found, skip_sdk):
    """Return a stack's innermost frames, the app's own, and the next innermost ones, up to a cap, in stack order.

    With skip_sdk, it starts after the SDK's own frames. They share the app's binary, but Sentry doesn't count them as
    the app's.
    """
    start = 0
    while skip_sdk and start < len(found) and not found[start].get("inApp") and SDK_FUNCTION.match(
            str(found[start].get("function"))):
        start += 1
    own = [index for index, frame in enumerate(found) if frame.get("inApp")]
    rest = range(start, len(found))
    # Each frame once, in order of preference.
    shown = sorted([*dict.fromkeys([*rest[:INNERMOST], *own, *rest])][:FRAMES])
    lines = [f"{title}, innermost first, {counted(len(found), 'frame')}, {len(own)} in the app (*)"
             + (f", after {start} of the Sentry SDK's own:" if start else ":")]
    for index in shown:
        frame = found[index]
        binary = oneline(str(frame.get("package") or "(no binary)").rpartition("/")[2], 40)
        source = f"  {oneline(frame['filename'], 40)}:{oneline(frame.get('lineNo'), 10)}" if (
            frame.get("filename") and frame.get("lineNo")) else ""
        lines.append(f"  #{index}{'*' if frame.get('inApp') else ''}  {binary}  "
                     f"{oneline(frame.get('function') or '(no function name)', 100)}{source}")
    more = len(set(own).difference(shown))
    if more:
        lines.append(f"  ... {more} more in the app")
    return lines


def stacks(event, saved):
    """Return the stack of the last exception that has one, and the crashed or else the current thread's, or for
    MetricKit's event, the call that summarizes them, given the file that holds the event."""
    if from_metrickit(event):
        return ["Stack: download the raw MetricKit diagnostic the event attaches, then run "
                f"summarize_metrickit_diagnostic.py --event-json {shlex.quote(str(saved))} FILE"]
    # The app's own capture starts in the SDK, whose frames say nothing. A crash or hang there is at them.
    skip_sdk = sent_by_app(event)
    raised = next((found for found in map(frames, reversed(entries(event, "exception"))) if found), [])
    lines = stack("Exception's stack", raised, skip_sdk) if raised else []
    threads = entries(event, "threads")
    for state in ("crashed", "current"):
        thread = next((thread for thread in threads if thread.get(state) and frames(thread)), None)
        if thread is not None:
            name = f" ({oneline(thread['name'], 60)})" if thread.get("name") else ""
            title = f"{state.capitalize()} thread {oneline(thread.get('id'), 20)}'s stack{name}"
            lines += ([f"{title}: the exception's"] if frames(thread) == raised
                      else stack(title, frames(thread), skip_sdk))
            break
    return lines or ["Stack: none recorded"]


def is_request(crumb):
    return "http" in (crumb.get("category"), crumb.get("type"))


def failed_request(crumb):
    """Whether a breadcrumb records an HTTP request that failed: by its status or, without a response, its level."""
    if not is_request(crumb):
        return False
    status = str(mapping(crumb.get("data")).get("status_code"))
    return bool(FAILED_STATUS.fullmatch(status)) or crumb.get("level") in ("error", "fatal")


def noise(crumb, key, value):
    """Whether a breadcrumb's value says nothing of a failure, as what the SDK records of every screen's window, which
    would push the screen's title past the cut."""
    return crumb.get("category") == SCREEN and (
        key.startswith("window") or (key in SCREEN_FLAGS and str(value).lower() == "false"))


def breadcrumb(crumb):
    data = {key: value for key, value in mapping(crumb.get("data")).items() if not noise(crumb, key, value)}
    keys = [key for key in FIRST_DATA if key in data] + [key for key in data if key not in FIRST_DATA]
    level = "failed request" if failed_request(crumb) else crumb.get("level")
    values = " ".join(f"{oneline(key, 40)}={oneline(data[key], 100)}" for key in keys if data[key] is not None)
    parts = [oneline(str(crumb.get("timestamp") or "no time")[:19]),
             oneline(crumb.get("category") or crumb.get("type") or "no category", 40),
             oneline(level, 20) if level and level != "info" else "", oneline(crumb.get("message") or "", 100),
             oneline(values, 160)]
    return "  ".join(part for part in parts if part)


def breadcrumbs(event):
    """Return an event's last breadcrumbs, oldest first, after the latest failed requests from before them.

    MetricKit reports a failure after the fact, so its event's breadcrumbs can run on past the failure, or all come
    from a later launch. Then return those around the event's time, or when that is from before Sentry started in the
    launch that failed, the first and the last, since the failure can be near either end.
    """
    crumbs = entries(event, "breadcrumbs")
    if not crumbs:
        return ["Breadcrumbs: none recorded"]
    # An app can keep its requests out of the breadcrumbs, so a count of 0 would read as if they had worked.
    title = f"Breadcrumbs: {len(crumbs)}, " + (counted(sum(map(failed_request, crumbs)), "failed request")
                                               if any(map(is_request, crumbs)) else "no requests recorded")
    if dated_before_sentry(event):
        title += ", from the launch that failed, up to when the report was made"
        if len(crumbs) > BREADCRUMBS:
            first, between, last = crumbs[:AFTER], crumbs[AFTER:-UP_TO], crumbs[-UP_TO:]
            failed = list(filter(failed_request, between))[-FAILED_REQUESTS:]
            title += f"; the first {AFTER} and the last {UP_TO}"
            title += f", with {counted(len(failed), 'failed request')} from between them" if failed else ""
            title += f", leaving out {len(between) - len(failed)}" if len(between) > len(failed) else ""
            crumbs = [*first, *failed, *last]
        return [title, *("  " + breadcrumb(crumb) for crumb in crumbs)]

    later = [crumb for crumb in crumbs if after(event, crumb.get("timestamp"))]
    before = [crumb for crumb in crumbs if not after(event, crumb.get("timestamp"))]
    most = UP_TO if later else BREADCRUMBS
    last, first = before[-most:], later[:AFTER]
    earlier = [crumb for crumb in before[:-most] if failed_request(crumb)][-FAILED_REQUESTS:]
    failures = f", after {counted(len(earlier), 'earlier failed request')}" if earlier else ""
    left_out = len(before) - len(earlier) - len(last), len(later) - len(first)
    if later and before:
        title += f"; the last {len(last)} up to the event{failures}, then the first {len(first)} after it"
        title += f", leaving out {left_out[0]} before and {left_out[1]} after" if any(left_out) else ""
        first = [{"timestamp": event["dateCreated"], "category": "(the event)"}, *first]
    elif later:
        title += ", all after the event"
        launch = of_later_launch(event)
        title += ", from a later launch" if launch else ", perhaps from a later launch" if launch is None else ""
        title += f"; the first {len(first)}, leaving out {left_out[1]}" if left_out[1] else ""
    elif len(crumbs) > len(last):
        title += f"; the last {len(last)}{failures}"
    return [title, *("  " + breadcrumb(crumb) for crumb in [*earlier, *last, *first])]


def app_contexts(event):
    """Return a line for each context the app added, with its string, number, and boolean values, and a nested value's
    key alone."""
    found = [(name, value) for name, value in mapping(event.get("contexts")).items() if name not in STANDARD_CONTEXTS]
    lines = ["App contexts:"] if found else []
    for name, value in found[:CONTEXTS]:
        # Sentry adds the type.
        values = [oneline(key, 40) + (f"={oneline(item, 100)}" if isinstance(item, (str, int, float)) else "")
                  for key, item in mapping(value).items() if key != "type" and item is not None]
        lines.append(f"  {oneline(name, 60)}" + (f": {oneline(', '.join(values), 600)}" if values else ""))
    if len(found) > CONTEXTS:
        lines.append(f"  ... {len(found) - CONTEXTS} more")
    return lines


def digest(event, saved):
    """Return an error event's build, tags, user, trace, state, exceptions, stacks, app-specific contexts, and
    breadcrumbs, in capped lines, given the file that holds the event."""
    found = tags(event)
    lines = [f"Dist: {oneline(event.get('dist') or found.get('dist') or 'unknown', 60)}  "
             f"Commit: {oneline(found.get(COMMIT_TAG) or 'unknown', 60)}", *identity(event)]
    if dated_before_sentry(event):
        lines.append("Time: from before Sentry started. The failure came before that, such as early in the launch, or "
                     "later if the report covers a longer period; the event can't tell which")
    lines += state_line(event)
    exceptions = entries(event, "exception")
    lines += ["Exception: " + described(exception) for exception in exceptions[-EXCEPTIONS:]]
    if len(exceptions) > EXCEPTIONS:
        lines.append(f"Exceptions: {len(exceptions) - EXCEPTIONS} more")
    if shares_issue(event):
        lines.append("Shared issue: the stack's only frames in the app are its entry point, by which Sentry groups "
                     "unrelated hangs too, so never archive it")
    return lines + stacks(event, saved) + app_contexts(event) + breadcrumbs(event)
