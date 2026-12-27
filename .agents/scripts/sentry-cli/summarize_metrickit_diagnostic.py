#!/usr/bin/env python3
"""Summarize the raw MetricKit diagnostic that a MetricKit event attaches.

FILE is a downloaded raw diagnostic attachment: DiagnosticReport.json, the Codable form of MetricKit's
DiagnosticReport that sentry-cocoa attaches on iOS 27 and later, whose result, such as hangDiagnostic, holds a
callStackTree with every sampled frame; MXDiagnosticPayload.json, one diagnostic's jsonRepresentation(), which it
attaches on earlier iOS versions, whose callStackTree holds the same in Apple's MXCallStackTree format; or a whole
MXDiagnosticPayload, whose lists of diagnostics each hold one.

It names the thread to read first: for a hang, the main one, whose heaviest path starts in dyld, whichever one
MetricKit attributes; for a crash or a memory exception, the attributed one. It says so when none qualifies.

For each call stack, one per thread, numbered as in the event's threads, when callStackPerThread is true, it prints its
samples, the samples in the app's binary and in each other that has samples of its own, with a count of the rest, its
call tree, and every frame in the app's binary, the one that .project-starter.json's bundles.ios-app.appBinary names,
with its offset and samples. A frame's samples include its callees', and a root frame is the outermost caller.

The call tree has each branch that holds at least 10% of the call stack's samples: each frame's depth, binary, offset,
samples, and function. Where the samples divide between such branches, each is indented under the frame they share, the
one with the most samples first, so the tree starts with the heaviest path. It leaves out frames with fewer samples,
and frames between two of the same binary and samples, except the app's, and counts both. A crash's and a memory
exception's call stacks, and any without samples, have their whole heaviest path instead, frame by frame.

MetricKit roots a crash's and a memory exception's call stacks at the frame that was running instead, with each caller
nested in the frame it called, so it turns those around: a crashed thread's heaviest path then ends at the frame that
crashed, which holds the thread's own sample. It reads a diagnostic of unknown kind as rooted at the outermost caller.
"attributed" marks a stack that MetricKit flagged with threadAttributed, which need not be the main thread. Offsets are
MetricKit's offsetIntoBinaryTextSegment, in hexadecimal. It counts the frames and call stacks it cannot read and skips
them.

MetricKit sometimes gives a frame's binary, such as the app's, only by UUID. Such a frame takes the name that FILE
gives the UUID elsewhere, or else is the app's when the app's Sentry project, the first of sentryProjects, holds a
debug file for the UUID named appBinary, which the UUID's symbols line then says. A line counts the frames left with
only a UUID, shown as "(no binary)", and with --offline, or when the lookup fails, says the app's frames may be among
them. It never prints their UUIDs: an unnamed kernel's UUID identifies the device's OS build.

It finds the app's dSYM, which the release commands upload, or else an executable with only its symbol table, by the
binary's UUID in the app's Sentry project through the sentry CLI, and turns offsets into functions with atos, which
comes with Xcode; atos names a thunk that the linker merged with identical code <deduplicated_symbol>. With
--offline, or when either step fails, it prints the offsets and says why.

With --event-json, the JSON of the event that attached FILE, which fetch_issue_bundle.py saves as event_<id>.json, it
also names system frames, from Sentry's symbolicated stacks. It finds a frame there by its address, once the event's
list of binaries shows the frame's binary loaded where FILE has it. Sentry keeps at most 250 frames of a stack, so the
rest keep only offsets, and a line counts the frames it named. An event of another diagnostic, with binaries loaded
elsewhere, names none.

Only an unreadable file or a missing or wrong setting exits 1. It prints counts, binary names, offsets, and function
names, nothing that identifies a person, and none of the diagnostic's device metadata.
"""

import argparse
from collections import Counter
from dataclasses import dataclass
import json
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import uuid

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "bin"))
import _sentry  # noqa: E402
import _sentry_events  # noqa: E402
from _sentry import Failure  # noqa: E402
from _checks import bundle_settings  # noqa: E402

NO_BINARY = "(no binary)"
# A whole MXDiagnosticPayload's lists of diagnostics, in the order to print them, and their kinds. Without its final s,
# a list's name is iOS 27's DiagnosticReport key for one such diagnostic; only iOS 27 reports memory exceptions.
PAYLOAD_LISTS = {"crashDiagnostics": "crash", "hangDiagnostics": "hang", "cpuExceptionDiagnostics": "CPU exception",
                 "diskWriteExceptionDiagnostics": "disk write exception", "appLaunchDiagnostics": "app launch",
                 "memoryExceptionDiagnostics": "memory exception"}
# A lone diagnostic names no kind, but its metadata does: a crash's exception or termination, or another's measurement.
KIND_KEYS = (("exceptionType", "crash"), ("exceptionCode", "crash"), ("signal", "crash"),
             ("terminationReason", "crash"), ("objectiveCexceptionReason", "crash"),
             ("virtualMemoryRegionInfo", "crash"), ("hangDuration", "hang"), ("totalCPUTime", "CPU exception"),
             ("writesCaused", "disk write exception"), ("launchDuration", "app launch"))
# MetricKit roots these kinds' call stacks at the frame that was running, nesting each caller in the frame it called,
# and the other kinds' at the outermost caller.
INNERMOST_ROOTED = {"crash", "memory exception"}
MACH_O = {b"\xca\xfe\xba\xbe", b"\xfe\xed\xfa\xce", b"\xfe\xed\xfa\xcf", b"\xce\xfa\xed\xfe", b"\xcf\xfa\xed\xfe"}
BRANCH_SHARE = 10  # The percentage of a call stack's samples that a branch of its call tree must hold to show.
SAFE_ID = re.compile(r"[A-Za-z0-9_-]+", re.ASCII)
LONGEST_VALUE = 200
# The sentry CLI rounds a JSON attachment's integers beyond this, such as a kernel frame's address.
LARGEST_EXACT = 2 ** 53
CALL_BYTES = 4  # An arm64 instruction's length: a caller's return address is this far past its call.
SKIPPED_STACKS = "Skipped unreadable call stacks"
SKIPPED_FRAMES = "Skipped unreadable frames and their callees"
SKIPPED_CALLERS = "Skipped unreadable frames and their callers"
UNCOUNTED = "Counted as 0 samples, frames without a sample count"


class Unreadable(Exception):
    """A diagnostic, or the symbols for it, that this helper cannot read."""


@dataclass(frozen=True)
class App:
    binary: str
    endpoint: str  # Where the app's Sentry project lists its debug files, or "" without a project.


def app_settings():
    """Return the app's binary name and where Sentry keeps its debug files, from the bundle's settings."""
    binary = bundle_settings(_sentry.BUNDLE, "appBinary")["appBinary"]
    if not isinstance(binary, str) or not binary.strip() or "/" in binary:
        raise Failure(f".project-starter.json's bundles.{_sentry.BUNDLE}.appBinary must be the app's executable "
                      "name, such as App")
    config = _sentry.settings(allow_empty=True)
    return App(binary, f"projects/{config.org}/{config.projects[0]}/files/dsyms/" if config.projects else "")


class Frame:
    __slots__ = ("binary", "uuid", "address", "offset", "samples", "children")

    def __init__(self, raw, notes, names):
        self.uuid = debug_id(raw.get("binaryUUID"))
        name = raw.get("binaryName")
        if not (isinstance(name, str) and name):
            name = names.get(self.uuid)
        self.binary = text(name) if name else None
        self.address = count(raw.get("address"))
        self.offset = count(raw.get("offsetIntoBinaryTextSegment"))
        self.samples = count(raw.get("sampleCount"))
        if self.samples is None:
            notes[UNCOUNTED] += 1
            self.samples = 0
        self.children = []

    def bare(self):
        """Return a copy of this frame without samples or subframes."""
        twin = Frame.__new__(Frame)
        twin.binary, twin.uuid, twin.address, twin.offset = self.binary, self.uuid, self.address, self.offset
        twin.samples, twin.children = 0, []
        return twin


def text(value):
    """Show an untrusted value on one line, without the control characters that could rewrite the output."""
    return _sentry.oneline(value, LONGEST_VALUE)


def count(value):
    """Return a JSON number that counts something, or None."""
    return value if isinstance(value, int) and not isinstance(value, bool) and value >= 0 else None


def debug_id(value):
    """Return a binary UUID in Sentry's debug ID form, lowercase with hyphens, or None."""
    if not isinstance(value, str):
        return None
    try:
        return str(uuid.UUID(value))
    except ValueError:
        return None


def hexadecimal(offset):
    return "0x?" if offset is None else f"0x{offset:x}"


def plural(number, noun):
    return f"{number} {noun}{'' if number == 1 else 's'}"


def diagnostics(document):
    """Return the file's diagnostics with their kinds, whether it holds one diagnostic or a whole payload."""
    if not isinstance(document, dict):
        raise Unreadable("holds no MetricKit diagnostic")
    if "callStackTree" in document:
        metadata = document.get("diagnosticMetaData")
        keys = metadata if isinstance(metadata, dict) else {}
        return [(next((kind for key, kind in KIND_KEYS if key in keys), "unknown kind"), document)]
    # iOS 27's DiagnosticReport holds one diagnostic, under its result's key, such as hangDiagnostic.
    results = sorted(key for key in document if key.endswith("Diagnostic"))
    if results:
        return [(PAYLOAD_LISTS.get(key + "s", text(key.removesuffix("Diagnostic"))), document[key]) for key in results]
    lists = [key for key in PAYLOAD_LISTS if key in document]
    lists += sorted(key for key in document if key.endswith("Diagnostics") and key not in PAYLOAD_LISTS)
    found = []
    for key in lists:
        if not isinstance(document[key], list):
            raise Unreadable(f"has a {text(key)} that is not a list")
        found += [(PAYLOAD_LISTS.get(key, text(key.removesuffix("Diagnostics"))), item) for item in document[key]]
    if not found:
        raise Unreadable("holds no MetricKit diagnostic")
    return found


def binary_names(info):
    """Return the binary names that iOS 27's binaryInfo lists, by UUID in debug ID form."""
    names = {}
    for entry in info if isinstance(info, list) else []:
        name = entry.get("name") if isinstance(entry, dict) else None
        binary_uuid = debug_id(entry.get("uuid")) if isinstance(name, str) and name else None
        if binary_uuid:
            names[binary_uuid] = name
    return names


def call_stacks(diagnostic, notes, innermost):
    """Parse a diagnostic's call stack tree, without recursion, turning it around when MetricKit roots it at the
    innermost frame. Return whether it has one stack per thread, how many stacks it has, and each readable stack's
    index, whether MetricKit attributes the diagnostic to it, and its root frames, the outermost callers."""
    tree = diagnostic.get("callStackTree") if isinstance(diagnostic, dict) else None
    if not isinstance(tree, dict):
        raise Unreadable("has a diagnostic without a readable callStackTree")
    # iOS 27's CallStackTree names its lists differently and its binaries in binaryInfo, not in each frame.
    modern = "callStackThreads" in tree
    stacks = tree.get("callStackThreads" if modern else "callStacks")
    if not isinstance(stacks, list):
        raise Unreadable("has a diagnostic without a readable callStackTree")
    names = binary_names(tree.get("binaryInfo"))
    parsed = []
    for index, stack in enumerate(stacks):
        raw_roots = stack.get("rootFrames" if modern else "callStackRootFrames") if isinstance(stack, dict) else None
        if not isinstance(raw_roots, list):
            notes[SKIPPED_STACKS] += 1
            continue
        roots = []
        pending = [(raw, roots) for raw in reversed(raw_roots)]
        while pending:
            raw, siblings = pending.pop()
            subframes = raw.get("subFrames", []) if isinstance(raw, dict) else None
            if not isinstance(subframes, list):
                notes[SKIPPED_CALLERS if innermost else SKIPPED_FRAMES] += 1
                continue
            frame = Frame(raw, notes, names)
            siblings.append(frame)
            pending += [(sub, frame.children) for sub in reversed(subframes)]
        parsed.append((index, stack.get("threadAttributed") is True, turned_around(roots) if innermost else roots))
    return tree.get("callStackPerThread") is True, len(stacks), parsed


def turned_around(roots):
    """Turn call stacks rooted at their innermost frames into a tree rooted at their outermost callers, without
    recursion. A frame ends a stack, the path to it from a root, when it has no subframes, its callers, or more
    samples than they have together; the stack holds the difference. Stacks merge where their outer frames match."""
    turned, path = [], []
    work = [(0, frame) for frame in reversed(roots)]
    while work:
        depth, frame = work.pop()
        del path[depth:]
        path.append(frame)
        own = frame.samples - sum(caller.samples for caller in frame.children)
        if own > 0 or not frame.children:
            level = turned
            for original in reversed(path):
                key = (original.binary, original.uuid, original.offset)
                node = next((node for node in level if (node.binary, node.uuid, node.offset) == key), None)
                if node is None:
                    node = original.bare()
                    level.append(node)
                node.samples += max(own, 0)
                level = node.children
        work += [(depth + 1, caller) for caller in reversed(frame.children)]
    return turned


def walk(roots):
    """Yield every frame below the roots."""
    work = list(roots)
    while work:
        frame = work.pop()
        yield frame
        work += frame.children


def tally(roots, binary_name):
    """Count a call stack's frames and samples: by binary, and by frame in the app's binary."""
    frames = 0
    own_by_binary, stack_by_binary = Counter(), Counter()
    # (UUID, offset) -> [samples anywhere on the stack, samples in the frame itself]
    mine = {}
    binaries_on_path, mine_on_path = Counter(), Counter()
    work = [(False, frame) for frame in reversed(roots)]
    while work:
        leaving, frame = work.pop()
        binary = frame.binary or NO_BINARY
        key = (frame.uuid, frame.offset)
        if leaving:
            binaries_on_path[binary] -= 1
            if frame.binary == binary_name:
                mine_on_path[key] -= 1
            continue
        frames += 1
        own = max(frame.samples - sum(child.samples for child in frame.children), 0)
        own_by_binary[binary] += own
        # A sample counts once for a binary, or a frame, that calls into itself.
        if not binaries_on_path[binary]:
            stack_by_binary[binary] += frame.samples
        binaries_on_path[binary] += 1
        if frame.binary == binary_name:
            counts = mine.setdefault(key, [0, 0])
            if not mine_on_path[key]:
                counts[0] += frame.samples
            counts[1] += own
            mine_on_path[key] += 1
        work.append((True, frame))
        work += [(False, child) for child in reversed(frame.children)]
    return frames, own_by_binary, stack_by_binary, mine


def heaviest_path(roots):
    """Follow the frame with the most samples at each level, the first one on a tie."""
    path, level = [], roots
    while level:
        frame = max(level, key=lambda candidate: candidate.samples)
        path.append(frame)
        level = frame.children
    return path


def call_tree(roots, binary_name):
    """Follow each branch that holds BRANCH_SHARE of the samples, without recursion, the one with the most first. Return
    the frames to show, each with its depth and how many times the samples divide above it, and how many frames that
    leaves out for repeating those around them and for holding too few samples."""
    total = sum(root.samples for root in roots)

    def branches(frames):
        held = [frame for frame in frames if frame.samples * 100 >= BRANCH_SHARE * total]
        return sorted(held, key=lambda frame: -frame.samples)

    def place(frame):
        return frame.binary, frame.uuid, frame.samples

    shown, followed = [], 0
    work = [(0, 0, None, root) for root in reversed(branches(roots))]
    while work:
        depth, divided, caller, frame = work.pop()
        followed += 1
        below = branches(frame.children)
        # A branch reads from its first frame, its last, and those that enter another binary or lose samples.
        repeats = (caller is not None and len(below) == 1 and frame.binary != binary_name
                   and place(caller) == place(frame) == place(below[0]))
        if not repeats:
            shown.append((depth, divided, frame))
        work += [(depth + 1, divided + (len(below) > 1), frame, callee) for callee in reversed(below)]
    return shown, followed - len(shown), sum(1 for _ in walk(roots)) - followed


def dwarf(record):
    """Report whether a Sentry debug file is a dSYM, with debug information, rather than an executable."""
    data = record.get("data") if isinstance(record.get("data"), dict) else {}
    features = data.get("features") if isinstance(data.get("features"), list) else []
    return data.get("type") == "dbg" or "debug" in features


def debug_files(app, binary_uuid):
    """List the debug files that the app's Sentry project holds for a UUID, leaving out any whose ID is unsafe to
    request."""
    if not app.endpoint:
        raise Unreadable("sentryProjects lists no Sentry project")
    try:
        records = _sentry.api(f"{app.endpoint}?debug_id={binary_uuid}", "rows")
    except Failure as error:
        raise Unreadable(str(error)) from None
    return [record for record in records if isinstance(record.get("id"), (str, int))
            and not isinstance(record["id"], bool) and SAFE_ID.fullmatch(str(record["id"]))]


def debug_file(app, records, binary_uuid, directory):
    """Download one of a UUID's debug files, a dSYM when Sentry holds one. Return its path and source."""
    if not records:
        raise Unreadable("Sentry holds no debug file for it")
    # Sentry lists the newest file first, which may be an executable with only its symbol table.
    record = min(records, key=lambda candidate: not dwarf(candidate))
    try:
        data = _sentry.sentry("api", f"{app.endpoint}?id={record['id']}", raw=True)
    except Failure as error:
        raise Unreadable(str(error)) from None
    if data[:4] not in MACH_O:
        raise Unreadable(f"Sentry's debug file {record['id']} is not a Mach-O file")
    path = directory / binary_uuid / app.binary
    path.parent.mkdir()
    path.write_bytes(data)
    kind = "a dSYM" if dwarf(record) else "an executable with only its symbol table"
    return path, f"Sentry's debug file {record['id']}, {kind}"


def symbolicate(atos, path, offsets, binary):
    """Turn offsets into functions with atos. Return the functions it placed, by offset."""
    ordered = sorted(offsets)
    asked = [hexadecimal(offset) for offset in ordered]
    result = subprocess.run([atos, "-o", str(path), "-offset"], input=("\n".join(asked) + "\n").encode(),
                            capture_output=True, check=False)
    if result.returncode != 0:
        lines = [line for line in result.stderr.decode("utf-8", "replace").splitlines() if line.strip()]
        raise Unreadable(f"atos failed with exit status {result.returncode}"
                         + (f": {text(lines[-1].strip())}" if lines else ""))
    lines = result.stdout.decode("utf-8", "replace").splitlines()
    if len(lines) != len(asked):
        raise Unreadable(f"atos answered {len(lines)} lines for {plural(len(asked), 'offset')}")
    # atos repeats an offset outside the binary, and answers one inside it that no named function covers with its
    # address, which an executable that marks where a nameless function starts follows with the distance from it.
    unplaced = re.compile(rf"0x[0-9A-Fa-f]+(?: \(in {re.escape(binary)}\)(?: \+ [0-9]+)?)?", re.ASCII)
    functions = {}
    for offset, answer in zip(ordered, lines):
        answer = answer.strip()
        if answer and not unplaced.fullmatch(answer):
            functions[offset] = text(answer.replace(f" (in {binary})", "", 1))
    return functions


def name_binaries(frames, offline, app):
    """Name the binaries of frames that give only a UUID: by another frame that names it, or as the app's when
    Sentry holds a debug file for it named appBinary. Return the debug files listed for the UUIDs found to be the
    app's, and a line for each reason that frames stay unnamed, which never names their UUIDs."""
    known = {frame.uuid: frame.binary for frame in frames if frame.binary and frame.uuid}
    unnamed = Counter()
    for frame in frames:
        if not frame.binary and frame.uuid:
            frame.binary = known.get(frame.uuid)
            if not frame.binary:
                unnamed[frame.uuid] += 1
    listed, left = {}, Counter()
    for binary_uuid, times in sorted(unnamed.items()):
        try:
            if offline:
                raise Unreadable("not looked up with --offline")
            records = [record for record in debug_files(app, binary_uuid) if record.get("objectName") == app.binary]
        except Unreadable as reason:
            hidden = re.sub(re.escape(binary_uuid), "UUID", str(reason), flags=re.IGNORECASE)
            left[f"unmatched, {hidden}; {app.binary}'s frames may be among them"] += times
            continue
        if records:
            listed[binary_uuid] = records
        else:
            left[f"in binaries Sentry holds no {app.binary} debug file for"] += times
    for frame in frames:
        if not frame.binary and frame.uuid in listed:
            frame.binary = app.binary
    return listed, [f"Frames that name only a binary UUID: {times}, {reason}" for reason, times in left.items()]


def symbols(stacks, offline, app):
    """Name the binaries of frames that give only a UUID, and look up the functions of the app's frames. Return
    the functions by (UUID, offset), and status lines."""
    frames = list(walk(root for roots in stacks for root in roots))
    listed, unnamed = name_binaries(frames, offline, app)
    offsets = {}
    for frame in frames:
        if frame.binary == app.binary and frame.uuid and frame.offset is not None:
            offsets.setdefault(frame.uuid, set()).add(frame.offset)
    if not offsets:
        return {}, [f"Symbols: no {app.binary} frame has both a binary UUID and an offset.", *unnamed]
    found, status = {}, []
    atos = shutil.which("atos")
    with tempfile.TemporaryDirectory(prefix="metrickit-symbols-") as scratch:
        for binary_uuid, wanted in sorted(offsets.items()):
            prefix = f"Symbols for {app.binary} {binary_uuid}"
            if binary_uuid in listed:
                prefix += ", named by Sentry's debug files since MetricKit named no binary"
            try:
                if offline:
                    raise Unreadable("not looked up with --offline")
                if not atos:
                    raise Unreadable("atos is not on PATH; it comes with Xcode")
                records = listed.get(binary_uuid) or debug_files(app, binary_uuid)
                path, source = debug_file(app, records, binary_uuid, Path(scratch))
                functions = symbolicate(atos, path, wanted, app.binary)
            except Unreadable as reason:
                status.append(f"{prefix}: unavailable, {reason}; showing offsets only")
                continue
            found.update(((binary_uuid, offset), function) for offset, function in functions.items())
            status.append(f"{prefix}: {source}; atos placed {len(functions)} of {plural(len(wanted), 'offset')}")
    return found, status + unnamed


def sentry_address(value):
    """Return an address that Sentry gives in hexadecimal, or None."""
    try:
        return int(value, 16)
    except (TypeError, ValueError):
        return None


def read_event(path):
    """Return where an event's binaries were loaded, by UUID, and the functions in its stacks, by address."""
    event = _sentry_events.read_event(path)
    loaded, functions = {}, {}
    for entry in _sentry_events.rows(event.get("entries")):
        if entry.get("type") == "debugmeta":
            for image in _sentry_events.rows(_sentry_events.mapping(entry.get("data")).get("images")):
                loaded[debug_id(image.get("debug_id"))] = sentry_address(image.get("image_addr"))
    for holder in _sentry_events.entries(event, "exception") + _sentry_events.entries(event, "threads"):
        for frame in _sentry_events.frames(holder):
            if frame.get("function"):
                functions.setdefault(sentry_address(frame.get("instructionAddr")), text(frame["function"]))
    return loaded, functions


def system_functions(trees, event, app):
    """Look up the functions of the frames outside the app's binary in an event's stacks. Return them by (UUID,
    offset), and a status line. Each tree is one diagnostic's root frames."""
    loaded, functions = event
    found, system, elsewhere = {}, [], False
    for roots in trees:
        frames = list(walk(roots))
        system += [(frame.uuid, frame.offset) for frame in frames if frame.binary != app.binary]
        placed = [frame for frame in frames
                  if None not in (frame.uuid, loaded.get(frame.uuid), frame.address, frame.offset)
                  and frame.address <= LARGEST_EXACT]
        # MetricKit can count a caller's offset to the byte before its return address, and sentry-cocoa takes a
        # binary's place from one of its frames, so the two can differ by a byte.
        if any(abs(frame.address - frame.offset - loaded[frame.uuid]) > 1 for frame in placed):
            elsewhere = True
            continue
        for frame in placed:
            function = functions.get(frame.address - CALL_BYTES) or functions.get(frame.address)
            if function and frame.binary != app.binary:
                found[frame.uuid, frame.offset] = function
    named = sum(key in found for key in system)
    why = ("its binaries were loaded at other addresses, so it isn't this diagnostic's event" if elsewhere
           else "it gives no function for one")
    return found, "System frames named from the event's stack: " + (
        f"{named} of {len(system)}; Sentry keeps at most 250 frames of a stack" if named
        else f"none of {len(system)}, since {why}")


def read_first(kind, noun, stacks):
    """Return a line naming the call stack to read first, or none for a kind without such a rule."""
    if kind == "hang":
        found = [index for index, _, roots in stacks if roots and heaviest_path(roots)[0].binary == "dyld"]
        why = "the main one, whose heaviest path starts in dyld"
        missing = "none has a heaviest path that starts in dyld, as the main one's does"
    elif kind in INNERMOST_ROOTED:
        found = [index for index, attributed, roots in stacks if attributed and roots]
        why = f"which MetricKit attributes the {kind} to; its heaviest path ends at the frame that was running"
        missing = f"MetricKit attributes the {kind} to none with frames"
    else:
        return []
    return [f"  Read first: {noun} {found[0]}, {why}" if found else f"  Read first: no {noun}, since {missing}"]


def without_frames(noun, stacks):
    """Return a line listing the call stacks without a frame, or none when each has one."""
    empty = [f"{index}{' (attributed)' if attributed else ''}" for index, attributed, roots in stacks if not roots]
    return [f"  Without frames: {noun}{'' if len(empty) == 1 else 's'} {', '.join(empty)}"] if empty else []


def summarize(label, roots, functions, binary_name, whole):
    """Print a call stack's counts and frames, with its whole heaviest path in place of its call tree if asked."""
    frames, own_by_binary, stack_by_binary, mine = tally(roots, binary_name)
    print(f"  {label}: {plural(sum(root.samples for root in roots), 'sample')}, {plural(frames, 'frame')}")
    print("    Samples by binary, in its own frames and anywhere on the stack:")
    # Binaries that only call others, mostly system frameworks, say little, and the frames below name the main ones.
    shown = [binary for binary in stack_by_binary if own_by_binary[binary] or binary == binary_name]
    for binary in sorted(shown, key=lambda name: (-own_by_binary[name], -stack_by_binary[name], name)):
        print(f"      {binary}  {own_by_binary[binary]} own, {stack_by_binary[binary]} on the stack")
    idle = len(stack_by_binary) - len(shown)
    if idle:
        print(f"      {idle} more {'binary' if idle == 1 else 'binaries'} on the stack, with no samples of "
              f"{'its' if idle == 1 else 'their'} own")
    if whole:
        path = heaviest_path(roots)
        print(f"    Heaviest path, outermost first, {plural(len(path), 'frame')}:")
        rows, notes = [(depth, 0, frame) for depth, frame in enumerate(path)], []
    else:
        print(f"    Call tree, outermost first, each branch with {BRANCH_SHARE}% of the samples or more:")
        rows, repeated, light = call_tree(roots, binary_name)
        notes = [f"{plural(number, 'frame')} {why}" for number, why in (
            (repeated, "with the binary and samples of those around it"),
            (light, f"with under {BRANCH_SHARE}% of the samples")) if number]
    for depth, divided, frame in rows:
        function = functions.get((frame.uuid, frame.offset))
        print(f"      {'  ' * divided}{depth:>3}  {frame.binary or NO_BINARY}  {hexadecimal(frame.offset)}  "
              f"{frame.samples}" + (f"  {function}" if function else ""))
    if notes:
        print(f"      Left out: {', and '.join(notes)}")
    if not mine:
        print(f"    {binary_name} frames: none")
        return
    print(f"    {binary_name} frames, {plural(len(mine), 'offset')}, most samples on the stack first:")
    for key, (on_stack, own) in sorted(mine.items(), key=lambda item: (-item[1][0], -item[1][1], item[0][1] or 0)):
        function = functions.get(key)
        print(f"      {hexadecimal(key[1])}  {on_stack} on the stack, {own} own"
              + (f"  {function}" if function else ""))


def main():
    parser = argparse.ArgumentParser(prog="summarize_metrickit_diagnostic.py", description=__doc__,
                                     formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--offline", action="store_true", help="show offsets without looking up the app's dSYM")
    parser.add_argument("--event-json", type=Path, metavar="EVENT", help="the event's JSON, to name system frames")
    parser.add_argument("file", type=Path, metavar="FILE")
    args = parser.parse_args()
    if not args.file.is_file():
        parser.error(f"no such diagnostic: {args.file}")
    if args.event_json and not args.event_json.is_file():
        parser.error(f"no such event: {args.event_json}")
    app = app_settings()
    event = read_event(args.event_json) if args.event_json else None
    try:
        document = json.loads(args.file.read_bytes())
    except (ValueError, RecursionError):  # Bytes that are not JSON, or nesting deeper than Python parses.
        raise Failure(f"{args.file} is not readable JSON") from None
    except OSError as error:
        raise Failure(f"can't read {args.file}: {error.strerror}") from None
    parsed = []
    try:
        for kind, diagnostic in diagnostics(document):
            notes = Counter()
            parsed.append((kind, notes, *call_stacks(diagnostic, notes, kind in INNERMOST_ROOTED)))
    except Unreadable as reason:
        raise Failure(f"{args.file} {reason}") from None

    print(f"{text(args.file.name)}: {plural(len(parsed), 'diagnostic')}")
    functions, status = symbols([roots for *_, stacks in parsed for *_, roots in stacks], args.offline, app)
    if event:
        trees = [[root for *_, roots in stacks for root in roots] for *_, stacks in parsed]
        found, line = system_functions(trees, event, app)
        functions = {**found, **functions}
        status.append(line)
    for line in status:
        print(line)
    for number, (kind, notes, per_thread, size, stacks) in enumerate(parsed, start=1):
        shape, noun = ("one per thread", "thread") if per_thread else ("all threads together", "call stack")
        print(f"Diagnostic {number} of {len(parsed)}, {kind}: {plural(size, 'call stack')}, {shape}")
        for line in read_first(kind, noun, stacks) + without_frames(noun, stacks):
            print(line)
        for note, times in sorted(notes.items()):
            print(f"  {note}: {times}")
        for index, attributed, roots in stacks:
            if roots:
                # Sentry numbers a MetricKit event's threads the same way.
                label = f"{noun.capitalize()} {index}" + (", attributed" if attributed else "")
                whole = kind in INNERMOST_ROOTED or not any(root.samples for root in roots)
                summarize(label, roots, functions, app.binary, whole)
    return 0


if __name__ == "__main__":
    _sentry.run(main)
