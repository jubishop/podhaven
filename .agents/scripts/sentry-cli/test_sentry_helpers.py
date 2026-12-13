#!/usr/bin/env python3

from __future__ import annotations

import importlib.util
import json
import os
import subprocess
import sys
import tempfile
import unittest
from datetime import datetime, timedelta, timezone
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
REPO_ROOT = SCRIPT_DIR.parents[2]
sys.path.append(str(REPO_ROOT / "bin/tests"))

import service_guard  # noqa: E402


class SentryHelperTests(unittest.TestCase):
    def setUp(self) -> None:
        self.temporary = tempfile.TemporaryDirectory()
        self.root = Path(self.temporary.name)
        self.call_log = self.root / "calls.jsonl"
        self.fake_sentry = self.root / "sentry"
        self.fake_sentry.write_text(
            """#!/usr/bin/env python3
import json
import os
import sys

args = sys.argv[1:]
with open(os.environ["FAKE_SENTRY_CALL_LOG"], "a") as stream:
    stream.write(json.dumps(args) + "\\n")


def option(name):
    return args[args.index(name) + 1] if name in args else ""


def fake_events():
    if "FAKE_SENTRY_EVENTS" in os.environ:
        return json.loads(os.environ["FAKE_SENTRY_EVENTS"])
    event = {"id": os.environ.get("FAKE_SENTRY_EVENT_ID", "event-1"),
             "timestamp": "2025-01-03T03:04:05Z", "tags": {}}
    if os.environ.get("FAKE_SENTRY_FEEDBACK_DETAILS") == "1":
        event["tags"] = {"release": "example-release", "environment": "testFlight",
                         "git-commit-hash": "abc123", "log-session-id": "session-1",
                         "device": "iPhone18,1", "os": "iOS 27.0.1"}
        event["user"] = "user-1"
    return [event]


def matches(event, query):
    for term in query.split():
        negated = term.startswith("!")
        key, _, value = term.lstrip("!").partition(":")
        if key == "issue.id":
            continue
        found = value in event["tags"] if key == "has" else event["tags"].get(key) == value
        if found == negated:
            return False
    return True


def tag_value(event, key):
    if key == "user":
        return "id:" + event["user"] if event.get("user") else None
    return event["tags"].get(key)

if args[:2] == ["auth", "status"]:
    raise SystemExit(int(os.environ.get("FAKE_SENTRY_AUTH_EXIT", "0")))

if args[:2] == ["issue", "view"]:
    project = os.environ.get("FAKE_SENTRY_PROJECT", "podhaven")
    print(json.dumps({
        "id": "123",
        "shortId": "PODHAVEN-ABC",
        "title": "Example failure",
        "status": "unresolved",
        "level": "error",
        "count": "3",
        "userCount": 2,
        "firstSeen": "2025-01-02T03:04:05Z",
        "lastSeen": "2025-01-03T03:04:05Z",
        "org": "artisanal-software",
        "project": {"slug": project},
        **({"metadata": {"message": "First line\\nSecond line", "name": "Example Reporter",
                         "contact_email": "reporter@example.com"}}
           if os.environ.get("FAKE_SENTRY_FEEDBACK_DETAILS") == "1" else {}),
    }))
    raise SystemExit(0)

if args[:2] == ["issue", "events"]:
    if os.environ.get("FAKE_SENTRY_EMPTY_EVENTS") == "1":
        print('{"data": []}')
    else:
        print(json.dumps({"data": [{
            "id": event["id"],
            "dateCreated": event["timestamp"],
            "title": "Example failure",
            "entries": [{"type": "exception", "data": {"values": [{"type": "ExampleError", "value": "failed"}]}}],
            "tags": [{"key": key, "value": value} for key, value in event["tags"].items()],
            **({"user": {"id": event["user"]}} if event.get("user") else {}),
        } for event in fake_events() if matches(event, option("--query"))]}))
    raise SystemExit(0)

if args and args[0] == "explore" and option("--query").startswith("issue.id:"):
    fields = [args[index + 1] for index, arg in enumerate(args) if arg == "--field"]
    if os.environ.get("FAKE_SENTRY_EXPLORE_MATCH") in fields:
        mode = os.environ.get("FAKE_SENTRY_EXPLORE_MODE")
        if mode == "exit":
            print("synthetic CLI failure", file=sys.stderr)
            raise SystemExit(1)
        print({"json": "not json", "type": json.dumps({"data": "unexpected"}),
               "row": json.dumps({"data": [{field: "unexpected" for field in fields}]}),
               "column": json.dumps({"data": [{"count()": 1}]}),
               "empty": json.dumps({"data": []})}[mode])
        raise SystemExit(0)
    columns = [field for field in fields if "(" not in field]
    groups = {}
    for event in fake_events():
        if matches(event, option("--query")):
            groups.setdefault(tuple(tag_value(event, column) for column in columns), []).append(event)
    if not columns:
        groups = {(): groups.get((), [])}
    rows = []
    for key, members in groups.items():
        times = sorted(member["timestamp"] for member in members) or ["1970-01-01T00:00:00+00:00"]
        aggregates = {"count()": len(members), "min(timestamp)": times[0], "max(timestamp)": times[-1],
                      "count_unique(user)": len({member["user"] for member in members if member.get("user")})}
        rows.append({**dict(zip(columns, key)),
                     **{field: aggregates[field] for field in fields if field not in columns}})
    print(json.dumps({"data": sorted(rows, key=lambda row: -row.get("count()", 0)), "hasMore": False}))
    raise SystemExit(0)

if args and args[0] == "api":
    endpoint = args[1]
    if "/attachments/attachment-1/" in endpoint:
        if os.environ.get("FAKE_SENTRY_DOWNLOAD_EXIT") == "1":
            raise SystemExit(1)
        sys.stdout.buffer.write(bytes.fromhex(os.environ["FAKE_SENTRY_RAW_HEX"]))
        raise SystemExit(0)
    if "/attachments/attachment-2/" in endpoint:
        print("escape")
        raise SystemExit(0)
    if endpoint.endswith("/attachments/"):
        body = [
            {"id": "attachment-1", "name": "log.ndjson", "size": 4},
            {"id": "attachment-2", "name": "../../escape.txt", "size": 6},
        ]
    elif "/events/?" in endpoint:
        body = [{"id": os.environ.get("FAKE_SENTRY_EVENT_ID", "event-1"),
                 "tags": [{"key": "release", "value": "example-release"}],
                 "contexts": {"feedback": {"message": "Example feedback"}}}]
    elif endpoint.endswith("/activities/"):
        body = {"activity": [{"id": "activity-1", "type": "set_unresolved"}]}
        if os.environ.get("FAKE_SENTRY_FEEDBACK_DETAILS") == "1":
            body = {"activity": [
                {"id": "activity-2", "type": "set_resolved", "dateCreated": "2025-01-04T00:00:00Z",
                 "user": {"name": "Example Developer"}},
                {"id": "note-1", "type": "note", "dateCreated": "2025-01-03T04:00:00Z",
                 "user": {"name": "Example Developer"}, "data": {"text": "Turned out\\nto be X"}},
            ]}
    elif endpoint.endswith("/notes/"):
        body = [{"id": "note-1", "text": "Example note"}]
        if os.environ.get("FAKE_SENTRY_FEEDBACK_DETAILS") == "1":
            body = [{"id": "note-1", "type": "note", "dateCreated": "2025-01-03T04:00:00Z",
                     "user": {"name": "Example Developer"}, "data": {"text": "Turned out\\nto be X"}}]
    else:
        raise SystemExit(f"unsupported fake API endpoint: {endpoint}")
    response = {"status": 200, "statusText": "OK", "body": body}
    if os.environ.get("FAKE_SENTRY_API_MATCH", "unlikely") in endpoint:
        mode = os.environ.get("FAKE_SENTRY_API_MODE")
        if mode == "empty":
            response["body"] = {"activity": []} if "/activities/" in endpoint else []
        elif mode == "http":
            response = {"status": 403, "statusText": "Forbidden", "body": {"detail": "denied"}}
        elif mode == "json":
            print("not json")
            raise SystemExit(0)
        elif mode == "type":
            response["body"] = "unexpected"
        elif mode == "row":
            response["body"] = ["unexpected"]
        elif mode == "fields":
            response["body"] = [{}]
        elif mode == "bare":
            response = body
        elif mode == "status":
            response["status"] = "200"
        elif mode == "missing_body":
            del response["body"]
        elif mode == "exit":
            print("synthetic CLI failure", file=sys.stderr)
            print(json.dumps(response))
            raise SystemExit(1)
    print(json.dumps(response))
    raise SystemExit(0)

if args and args[0] == "explore" and "errors" in args:
    if "FAKE_SENTRY_ERROR_ROWS" in os.environ:
        from datetime import datetime
        start, end = (datetime.fromisoformat(bound)
                      for bound in args[args.index("--period") + 1].split(".."))
        rows = [row for row in json.loads(os.environ["FAKE_SENTRY_ERROR_ROWS"])
                if start <= datetime.fromisoformat(row["timestamp"]) <= end]
        print(json.dumps({"data": rows}))
        raise SystemExit(0)
    print(json.dumps({"data": [{"issue": "PODHAVEN-ABC", "title": "Example failure",
                                "timestamp": "2025-01-03T03:04:05Z", "user.id": "user-1"}]}))
    raise SystemExit(0)

if args and args[0] == "explore":
    print('{"data": [{"severity": "error", "message": "failed", "count()": 1}], "hasMore": false}')
    raise SystemExit(0)

if args[:2] == ["log", "list"]:
    print('{"data": [{"timestamp": "2025-01-03T03:04:05Z", "severity": "error", "message": "failed"}], "hasMore": false}')
    raise SystemExit(0)

print(f"unsupported fake sentry command: {args}", file=sys.stderr)
raise SystemExit(2)
"""
        )
        self.fake_sentry.chmod(0o755)

    def tearDown(self) -> None:
        self.temporary.cleanup()

    def run_script(
        self,
        name: str,
        *arguments: str,
        extra_environment: dict[str, str] | None = None,
    ) -> subprocess.CompletedProcess[str]:
        environment = os.environ.copy()
        environment.update(
            {
                "SENTRY_BIN": str(self.fake_sentry),
                "FAKE_SENTRY_CALL_LOG": str(self.call_log),
                "FAKE_SENTRY_RAW_HEX": b' {"message":"one"}\r\n{"message":"two"}\n'.hex(),
            }
        )
        if extra_environment:
            environment.update(extra_environment)
        return subprocess.run(
            ["bash", str(SCRIPT_DIR / name), *arguments],
            cwd=REPO_ROOT,
            env=environment,
            capture_output=True,
            text=True,
            check=False,
        )

    def calls(self) -> list[list[str]]:
        return [json.loads(line) for line in self.call_log.read_text().splitlines()]

    def write_issue_json(self, project: str = "podhaven") -> Path:
        path = self.root / "issue.json"
        path.write_text(
            json.dumps(
                {
                    "org": "artisanal-software",
                    "project": {"slug": project},
                }
            )
        )
        return path

    FIELD_EVENT = {
        "id": "field-1", "timestamp": "2025-01-02T03:04:05+00:00", "user": "user-1",
        "tags": {"environment": "testFlight", "release": "example@1.7.1+596",
                 "device": "iPhone17,1", "os": "iOS 27.2.1"},
    }
    PROBE_EVENT = {
        "id": "probe-1", "timestamp": "2025-01-03T03:04:05+00:00", "user": "probe-user",
        "tags": {"environment": "diagnostics-issue-715", "release": "example.sirismoke@1.8+1",
                 "device": "arm64", "os": "macOS 27.0", "diagnostic-run": "run-1"},
    }

    def fetch_issue(
        self, *arguments: str, events: list[dict] | None = None
    ) -> tuple[subprocess.CompletedProcess[str], Path]:
        output = self.root / "issue-output"
        result = self.run_script(
            "fetch_issue_bundle.sh", "PODHAVEN-ABC", "--out", str(output), *arguments,
            extra_environment={"FAKE_SENTRY_EVENTS": json.dumps(
                [self.FIELD_EVENT, self.PROBE_EVENT] if events is None else events)})
        return result, output

    def test_issue_fetch_uses_recorded_lifetime_and_writes_an_event(self) -> None:
        result, output = self.fetch_issue("--events", "2", events=[self.FIELD_EVENT])

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((output / "event_field-1.json").is_file())
        self.assertIn("ExampleError: failed", result.stdout)
        self.assertIn("  Probe events left out: 0\n", result.stdout)
        sentry_calls = [call for call in self.calls()
                        if call[:2] == ["issue", "events"] or call[:1] == ["explore"]]
        self.assertGreater(len(sentry_calls), 1)
        for call in sentry_calls:
            self.assertEqual(call[call.index("--period") + 1], ">=2025-01-02T03:04:05Z")

    def test_issue_fetch_leaves_probe_events_out_of_its_evidence(self) -> None:
        result, output = self.fetch_issue()

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sorted(path.name for path in output.glob("event_*.json")),
                         ["event_field-1.json"])
        for key, value in (("environment", "testFlight"), ("release", "example@1.7.1+596"),
                           ("device", "iPhone17,1"), ("os", "iOS 27.2.1"), ("user", "id:user-1")):
            self.assertEqual(json.loads((output / f"tags_{key}.json").read_text()),
                             [{"value": value, "count": 1}])
            self.assertIn(f"{key}: {value} (1)", result.stdout)
        self.assertEqual(json.loads((output / "counts.json").read_text()),
                         {"events": 1, "users": 1, "firstSeen": "2025-01-02T03:04:05+00:00",
                          "lastSeen": "2025-01-02T03:04:05+00:00"})
        self.assertEqual(json.loads((output / "probe_counts.json").read_text())["events"], 1)
        self.assertIn("  Field events Sentry retains: 1  Users: 1\n"
                      "    First seen: 2025-01-02T03:04:05+00:00  Last seen: 2025-01-02T03:04:05+00:00\n"
                      "  Sentry's lifetime events, probes included: 3  Users: 2\n", result.stdout)
        self.assertIn("  Probe events left out: 1 tagged diagnostic-run\n", result.stdout)
        for probe_value in ("probe-1", "probe-user", "diagnostics-issue-715", "sirismoke",
                            "arm64", "macOS", "2025-01-03T03:04:05+00:00"):
            self.assertNotIn(probe_value, result.stdout)

    def test_issue_fetch_combines_the_probe_filter_with_an_event_query(self) -> None:
        result, output = self.fetch_issue(
            "--event-query", "environment:testFlight",
            events=[self.FIELD_EVENT, self.PROBE_EVENT,
                    {**self.PROBE_EVENT, "id": "probe-2", "tags": {**self.PROBE_EVENT["tags"],
                                                                  "environment": "testFlight"}}])

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sorted(path.name for path in output.glob("event_*.json")),
                         ["event_field-1.json"])
        event_call = next(call for call in self.calls() if call[:2] == ["issue", "events"])
        self.assertEqual(event_call[event_call.index("--query") + 1],
                         "!has:diagnostic-run environment:testFlight")
        self.assertIn("  Probe events left out: 2 tagged diagnostic-run", result.stdout)

    def test_issue_fetch_includes_probe_events_on_request(self) -> None:
        result, output = self.fetch_issue("--include-probes")

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(sorted(path.name for path in output.glob("event_*.json")),
                         ["event_field-1.json", "event_probe-1.json"])
        self.assertEqual(json.loads((output / "counts.json").read_text())["events"], 2)
        self.assertEqual(len(json.loads((output / "tags_environment.json").read_text())), 2)
        self.assertFalse((output / "probe_counts.json").exists())
        self.assertIn("  Events Sentry retains, probes included: 2  Users: 2\n", result.stdout)
        self.assertIn("  Sentry's lifetime events: 3  Users: 2\n", result.stdout)
        self.assertNotIn("left out", result.stdout)

    def test_issue_fetch_adds_requested_tag_distributions(self) -> None:
        option_key = "siri-unsupported-options"
        events = [{**self.FIELD_EVENT, "tags": {**self.FIELD_EVENT["tags"], option_key: "artistName",
                                                "siri-outcome": "unsupported"}},
                  {**self.PROBE_EVENT, "tags": {**self.PROBE_EVENT["tags"], option_key: "sortOrder=1",
                                                "siri-outcome": "unsupported"}}]
        for arguments, expected in (
            ((), [{"value": "artistName", "count": 1}]),
            (("--include-probes",), [{"value": "artistName", "count": 1},
                                     {"value": "sortOrder=1", "count": 1}]),
        ):
            with self.subTest(arguments=arguments):
                self.call_log.unlink(missing_ok=True)
                output = self.root / f"tag-output{len(arguments)}"
                result = self.run_script(
                    "fetch_issue_bundle.sh", "PODHAVEN-ABC", "--out", str(output), *arguments,
                    "--tag", option_key, "--tag", "siri-outcome", "--tag", "release",
                    extra_environment={"FAKE_SENTRY_EVENTS": json.dumps(events)})

                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertCountEqual(json.loads((output / f"tags_{option_key}.json").read_text()), expected)
                self.assertEqual(json.loads((output / "tags_siri-outcome.json").read_text()),
                                 [{"value": "unsupported", "count": len(expected)}])
                distribution = result.stdout.split("Tag distribution", 1)[1]
                self.assertEqual([line.split(":")[0].strip() for line in distribution.splitlines()[1:]],
                                 ["environment", "release", "device", "os", "user", option_key,
                                  "siri-outcome"])
                self.assertIn(f"  {option_key}: artistName (1)", distribution)
                self.assertEqual("sortOrder=1" in result.stdout, bool(arguments))
                fields = [call[call.index("--field") + 1] for call in self.calls()
                          if call[:1] == ["explore"] and "--field" in call]
                self.assertEqual(fields.count("release"), 1)

    def test_issue_fetch_rejects_an_unsafe_tag_key_before_any_request(self) -> None:
        for tag in (("../escape",), ("-x",), ("a/b",), ("",), ("tag key",), ()):
            with self.subTest(tag=tag):
                self.call_log.unlink(missing_ok=True)
                output = self.root / "issue-output"
                result = self.run_script("fetch_issue_bundle.sh", "PODHAVEN-ABC", "--out", str(output),
                                         "--tag", *tag)

                self.assertEqual(result.returncode, 1)
                self.assertIn("--tag", result.stderr)
                self.assertFalse(self.call_log.exists())
                self.assertFalse(output.exists())

    def test_issue_fetch_reports_lifetime_totals_beyond_retained_events(self) -> None:
        result, _ = self.fetch_issue(
            events=[{**self.FIELD_EVENT, "timestamp": "2025-01-03T00:00:00+00:00"}])

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("  Field events Sentry retains: 1  Users: 1\n"
                      "    First seen: 2025-01-03T00:00:00+00:00  Last seen: 2025-01-03T00:00:00+00:00\n"
                      "  Sentry's lifetime events: 3  Users: 2\n"
                      "    First seen: 2025-01-02T03:04:05Z  Last seen: 2025-01-03T03:04:05Z\n"
                      "  Probe events left out: 0\n", result.stdout)

    def test_issue_fetch_names_the_probe_events_it_left_out_when_none_remain(self) -> None:
        result, _ = self.fetch_issue(events=[self.PROBE_EVENT])

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("No representative events", result.stderr)
        self.assertIn("left out the issue's 1 probe event(s) tagged diagnostic-run", result.stderr)
        self.assertIn("--include-probes", result.stderr)

    def test_issue_fetch_marks_failed_field_evidence_unavailable(self) -> None:
        for field, filename, line in (
            ("environment", "tags_environment.json", "  environment: unavailable\n"),
            ("count_unique(user)", "counts.json", "  Field events Sentry retains: unavailable\n"
             "  Sentry's lifetime events, which may include probes: 3  Users: 2\n"),
        ):
            for mode in ("exit", "json", "type", "row", "column"):
                with self.subTest(field=field, mode=mode):
                    output = self.root / f"field-{filename}-{mode}"
                    result = self.run_script(
                        "fetch_issue_bundle.sh", "123", "--out", str(output),
                        extra_environment={"FAKE_SENTRY_EXPLORE_MATCH": field,
                                           "FAKE_SENTRY_EXPLORE_MODE": mode})
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn("unavailable", result.stderr)
                    self.assertIn(line, result.stdout)
                    self.assertNotIn("Traceback", result.stderr)
                    self.assertFalse((output / filename).exists())

    def test_issue_fetch_saves_empty_field_evidence_as_empty(self) -> None:
        output = self.root / "issue-output"
        result = self.run_script(
            "fetch_issue_bundle.sh", "123", "--out", str(output),
            extra_environment={"FAKE_SENTRY_EXPLORE_MATCH": "environment",
                               "FAKE_SENTRY_EXPLORE_MODE": "empty"})

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads((output / "tags_environment.json").read_text()), [])
        self.assertIn("  environment: none\n", result.stdout)
        self.assertNotIn("unavailable", result.stdout + result.stderr)

    def test_issue_fetch_rejects_an_empty_event_result(self) -> None:
        result = self.run_script(
            "fetch_issue_bundle.sh",
            "PODHAVEN-ABC",
            "--out",
            str(self.root / "issue-output"),
            extra_environment={"FAKE_SENTRY_EMPTY_EVENTS": "1"},
        )

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("No representative events", result.stderr)

    def test_issue_fetch_rejects_a_non_podhaven_issue(self) -> None:
        result = self.run_script(
            "fetch_issue_bundle.sh",
            "OTHER-ABC",
            "--out",
            str(self.root / "issue-output"),
            extra_environment={"FAKE_SENTRY_PROJECT": "other"},
        )

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("not a PodHaven issue", result.stderr)
        self.assertFalse(any(call[:2] == ["issue", "events"] for call in self.calls()))

    def test_issue_fetch_rejects_a_nonempty_output_directory(self) -> None:
        output = self.root / "issue-output"
        output.mkdir()
        (output / "stale.json").write_text("{}")

        result = self.run_script(
            "fetch_issue_bundle.sh",
            "PODHAVEN-ABC",
            "--out",
            str(output),
        )

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("must be empty", result.stderr)

    def test_issue_fetch_rejects_an_unsafe_event_id(self) -> None:
        result = self.run_script(
            "fetch_issue_bundle.sh",
            "PODHAVEN-ABC",
            "--out",
            str(self.root / "issue-output"),
            extra_environment={"FAKE_SENTRY_EVENT_ID": "../../escape"},
        )

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("unsafe event ID", result.stderr)
        self.assertFalse((self.root / "escape.json").exists())

    def test_issue_fetch_passes_optional_span_depth(self) -> None:
        result = self.run_script(
            "fetch_issue_bundle.sh",
            "PODHAVEN-ABC",
            "--out",
            str(self.root / "issue-output"),
            "--spans",
            "all",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        view_call = next(call for call in self.calls() if call[:2] == ["issue", "view"])
        span_index = view_call.index("--spans")
        self.assertEqual(view_call[span_index + 1], "all")

    def test_attachment_command_lists_only_by_default(self) -> None:
        result = self.run_script(
            "download_event_attachments.sh",
            "--event",
            "event-1",
            "--issue-json",
            str(self.write_issue_json()),
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        api_calls = [call for call in self.calls() if call and call[0] == "api"]
        self.assertEqual(len(api_calls), 1)
        self.assertIn("log.ndjson", result.stdout)
        self.assertIn("2 attachment(s)", result.stdout)

    def test_attachment_command_downloads_only_explicit_names(self) -> None:
        output = self.root / "attachments"
        result = self.run_script(
            "download_event_attachments.sh",
            "--event",
            "event-1",
            "--issue-json",
            str(self.write_issue_json()),
            "--dir",
            str(output),
            "--name",
            "log.ndjson",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((output / "log.ndjson").read_bytes(),
                         b' {"message":"one"}\r\n{"message":"two"}\n')
        self.assertEqual([path.name for path in output.iterdir()], ["log.ndjson"])

    def test_attachment_command_contains_hostile_filenames(self) -> None:
        output = self.root / "attachments"
        result = self.run_script(
            "download_event_attachments.sh",
            "--event",
            "event-1",
            "--issue-json",
            str(self.write_issue_json()),
            "--dir",
            str(output),
            "--all",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue(output.is_dir(), result.stdout + result.stderr)
        self.assertFalse((self.root / "escape.txt").exists())
        self.assertEqual(
            sorted(path.name for path in output.iterdir()),
            ["attachment-2-escape.txt", "log.ndjson"],
        )

    def test_feedback_fetch_preserves_native_and_fallback_events(self) -> None:
        for fallback in (False, True):
            with self.subTest(fallback=fallback):
                output = self.root / f"feedback-{fallback}"
                result = self.run_script(
                    "fetch_feedback_bundle.sh", "podhaven:123", "--out", str(output),
                    extra_environment={"FAKE_SENTRY_EMPTY_EVENTS": str(int(fallback))},
                )
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIn("Attachments: log.ndjson, ../../escape.txt", result.stdout)
                self.assertIn("Event: event-1", result.stdout)
                event = json.loads((output / "event_event-1.json").read_text())
                self.assertEqual(event["id"], "event-1")
                if fallback:
                    self.assertEqual(event["contexts"]["feedback"]["message"], "Example feedback")
                    self.assertIn("Release: example-release", result.stdout)
                self.assertEqual(json.loads((output / "activities.json").read_text()),
                                 {"activity": [{"id": "activity-1", "type": "set_unresolved"}]})
                self.assertEqual(json.loads((output / "notes.json").read_text()),
                                 [{"id": "note-1", "text": "Example note"}])

    def test_feedback_fetch_downloads_every_attachment(self) -> None:
        output = self.root / "feedback"
        result = self.run_script("fetch_feedback_bundle.sh", "podhaven:123", "--out", str(output))

        self.assertEqual(result.returncode, 0, result.stderr)
        attachments = output / "attachments"
        self.assertIn(f"Attachments: log.ndjson, ../../escape.txt -> {attachments}\n",
                      result.stdout)
        self.assertEqual(sorted(path.name for path in attachments.iterdir()),
                         ["attachment-2-escape.txt", "log.ndjson"])
        self.assertEqual((attachments / "log.ndjson").read_bytes(),
                         b' {"message":"one"}\r\n{"message":"two"}\n')
        self.assertFalse((self.root / "escape.txt").exists())

    def test_feedback_fetch_fails_when_an_attachment_download_fails(self) -> None:
        output = self.root / "feedback"
        result = self.run_script(
            "fetch_feedback_bundle.sh", "podhaven:123", "--out", str(output),
            extra_environment={"FAKE_SENTRY_DOWNLOAD_EXIT": "1"})

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("fetch again into a fresh --out", result.stderr)
        self.assertTrue((output / "attachments" / ".incomplete").exists())
        self.assertNotIn("Message:", result.stdout)

    def test_feedback_fetch_summarizes_triage_facts(self) -> None:
        result = self.run_script(
            "fetch_feedback_bundle.sh", "podhaven:123", "--out", str(self.root / "feedback"),
            extra_environment={"FAKE_SENTRY_FEEDBACK_DETAILS": "1"},
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        for line in (
            "  Reporter: Example Reporter <reporter@example.com>",
            "  Release: example-release  Env: testFlight",
            "  Commit: abc123  Log session: session-1",
            "  Device: iPhone18,1  OS: iOS 27.0.1",
            "  User ID: user-1",
            "> First line\n> Second line",
            "Activity:\n"
            "  2025-01-03T04:00:00Z  Example Developer: note: Turned out\n    to be X\n"
            "  2025-01-04T00:00:00Z  Example Developer: set_resolved\n",
        ):
            self.assertIn(line, result.stdout)

    def test_feedback_fetch_marks_missing_triage_facts(self) -> None:
        result = self.run_script(
            "fetch_feedback_bundle.sh", "podhaven:123", "--out", str(self.root / "feedback"))
        self.assertEqual(result.returncode, 0, result.stderr)
        for line in ("  Reporter: anonymous", "  Commit: unknown  Log session: unknown",
                     "  User ID: unknown", "  unknown  Sentry: set_unresolved"):
            self.assertIn(line, result.stdout)

        result = self.run_script(
            "fetch_feedback_bundle.sh", "podhaven:123", "--out", str(self.root / "unavailable"),
            extra_environment={"FAKE_SENTRY_API_MATCH": "/issues/123/",
                               "FAKE_SENTRY_API_MODE": "exit"})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("Activity: unavailable", result.stdout)

    def test_required_api_responses_fail_clearly(self) -> None:
        cases = (
            ("http", "HTTP 403"), ("json", "invalid JSON"),
            ("type", "expected"), ("row", "expected"),
            ("fields", "expected"), ("bare", "envelope"),
            ("status", "status"), ("missing_body", "body"), ("exit", "CLI"),
        )
        for target in ("attachments", "events"):
            for mode, diagnostic in cases:
                with self.subTest(target=target, mode=mode):
                    output = self.root / f"bad-{target}-{mode}"
                    environment = {"FAKE_SENTRY_API_MATCH": f"/{target}/",
                                   "FAKE_SENTRY_API_MODE": mode, "FAKE_SENTRY_EMPTY_EVENTS": "1"}
                    if target == "attachments":
                        result = self.run_script(
                            "download_event_attachments.sh", "--event", "event-1",
                            "--issue-json", str(self.write_issue_json()),
                            "--dir", str(output), "--all", extra_environment=environment)
                    else:
                        result = self.run_script(
                            "fetch_feedback_bundle.sh", "podhaven:123", "--out", str(output),
                            extra_environment=environment)
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn(diagnostic, result.stderr)
                    self.assertNotIn("Traceback", result.stderr)
                    self.assertNotIn("0 attachment(s)", result.stdout)
                    self.assertFalse((output / "log.ndjson").exists())
                    self.assertFalse((output / "event_event-1.json").exists())

    def test_optional_evidence_failure_is_unavailable_not_empty(self) -> None:
        for target, script, filename in (
            ("activities", "fetch_feedback_bundle.sh", "activities.json"),
            ("notes", "fetch_feedback_bundle.sh", "notes.json"),
        ):
            for mode in ("http", "json", "type", "row", "exit"):
                with self.subTest(target=target, mode=mode):
                    output = self.root / f"optional-{filename}-{mode}"
                    result = self.run_script(
                        script, "123", "--out", str(output),
                        extra_environment={"FAKE_SENTRY_API_MATCH": f"/{target}/",
                                           "FAKE_SENTRY_API_MODE": mode})
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIn("unavailable", result.stderr)
                    self.assertIn("unavailable", result.stdout)
                    self.assertNotIn("Traceback", result.stderr)
                    self.assertFalse((output / filename).exists())

    def test_empty_api_lists_are_successful_evidence(self) -> None:
        for script, target, filename, expected in (
            ("fetch_feedback_bundle.sh", "activities", "activities.json", {"activity": []}),
            ("fetch_feedback_bundle.sh", "notes", "notes.json", []),
            ("fetch_feedback_bundle.sh", "attachments", "attachments.json", []),
        ):
            with self.subTest(target=target):
                output = self.root / filename
                result = self.run_script(
                    script, "123", "--out", str(output),
                    extra_environment={"FAKE_SENTRY_API_MATCH": f"/{target}/",
                                       "FAKE_SENTRY_API_MODE": "empty"})
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertEqual(json.loads((output / filename).read_text()), expected)
                self.assertNotIn("unavailable", result.stdout + result.stderr)
                if target == "attachments":
                    self.assertIn("Attachments: none\n", result.stdout)
                    self.assertFalse((output / "attachments").exists())

        result = self.run_script(
            "download_event_attachments.sh", "--event", "event-1",
            "--issue-json", str(self.write_issue_json()),
            extra_environment={"FAKE_SENTRY_API_MATCH": "/attachments/", "FAKE_SENTRY_API_MODE": "empty"})
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("0 attachment(s)", result.stdout)

    def test_feedback_fallback_rejects_no_events(self) -> None:
        result = self.run_script(
            "fetch_feedback_bundle.sh", "123", "--out", str(self.root / "feedback"),
            extra_environment={"FAKE_SENTRY_EMPTY_EVENTS": "1", "FAKE_SENTRY_API_MATCH": "/events/",
                               "FAKE_SENTRY_API_MODE": "empty"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("No representative events", result.stderr)
        self.assertNotIn("Traceback", result.stderr)

    def test_authentication_failure_stops_before_requests(self) -> None:
        result = self.run_script(
            "fetch_issue_bundle.sh", "123", "--out", str(self.root / "issue"),
            extra_environment={"FAKE_SENTRY_AUTH_EXIT": "1"})
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("auth required", result.stderr)
        self.assertEqual(self.calls(), [["auth", "status"]])

    def test_structured_log_fetch_requires_an_explicit_output(self) -> None:
        output = self.root / "logs"
        result = self.run_script(
            "fetch_sentry_logs.sh",
            "6h",
            "--out",
            str(output),
            "--query",
            "severity:[warn,error]",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertTrue((output / "detail.json").is_file())
        self.assertTrue((output / "summary.json").is_file())

    def test_structured_log_fetch_rejects_a_missing_output(self) -> None:
        result = self.run_script("fetch_sentry_logs.sh", "6h")

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--out DIR", result.stderr)

    def test_missing_cli_stops_without_a_download_fallback(self) -> None:
        environment = os.environ.copy()
        environment.pop("SENTRY_BIN", None)
        environment["PATH"] = "/usr/bin:/bin"
        result = subprocess.run(
            [
                "bash",
                str(SCRIPT_DIR / "fetch_issue_bundle.sh"),
                "PODHAVEN-ABC",
                "--out",
                str(self.root / "issue-output"),
            ],
            cwd=REPO_ROOT,
            env=environment,
            capture_output=True,
            text=True,
            check=False,
        )

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("sentry CLI is required", result.stderr)
        self.assertNotIn("npx", result.stderr)

    def test_related_error_search_saves_and_summarizes_matching_events(self) -> None:
        output = self.root / "search.json"
        result = self.run_script(
            "search_related_errors.sh", "--period", "90d", "--query", "user.id:user-1",
            "--out", str(output), "--limit", "3",
        )

        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(output.read_text())["data"][0]["issue"], "PODHAVEN-ABC")
        self.assertIn("Matched 1 events", result.stdout)
        self.assertIn("PODHAVEN-ABC  Example failure  user.id=user-1", result.stdout)
        explore = next(call for call in self.calls() if call[:1] == ["explore"])
        self.assertEqual(explore[1:4], ["artisanal-software/podhaven", "--dataset", "errors"])
        for option, value in (("--query", "user.id:user-1"), ("--period", "90d"), ("--limit", "3")):
            self.assertEqual(explore[explore.index(option) + 1], value)
        self.assertIn("--sort=-timestamp", explore)

    def test_related_error_search_requires_a_period_before_requests(self) -> None:
        result = self.run_script("search_related_errors.sh", "--query", "user.id:user-1")

        self.assertNotEqual(result.returncode, 0)
        self.assertIn("Usage: search_related_errors.sh", result.stderr)
        self.assertFalse(self.call_log.exists())

    def search_feedback_bundle(
        self, offsets: dict[str, int], user: bool = True
    ) -> tuple[subprocess.CompletedProcess[str], list[tuple[str, str]], Path]:
        bundle = self.root / "bundle"
        bundle.mkdir()
        event = {"id": "event-1", "dateCreated": "2025-01-03T03:04:05Z",
                 "tags": [{"key": "release", "value": "example-release"},
                          {"key": "environment", "value": "testFlight"}],
                 **({"user": {"id": "user-1"}} if user else {})}
        (bundle / "events.json").write_text(json.dumps({"data": [event]}))
        submitted = datetime(2025, 1, 3, 3, 4, 5, tzinfo=timezone.utc)
        rows = [{"issue": issue, "title": f"{issue} failure",
                 "timestamp": (submitted + timedelta(seconds=seconds)).isoformat()}
                for issue, seconds in offsets.items()]
        result = self.run_script(
            "search_related_errors.sh", "--bundle", str(bundle),
            extra_environment={"FAKE_SENTRY_ERROR_ROWS": json.dumps(rows)})
        self.assertEqual(result.returncode, 0, result.stderr)
        searches = [(call[call.index("--period") + 1], call[call.index("--query") + 1])
                    for call in self.calls() if call[:1] == ["explore"]]
        return result, searches, bundle

    def test_related_error_bundle_search_lists_the_nearest_errors_in_the_narrow_window(self) -> None:
        result, searches, bundle = self.search_feedback_bundle(
            {"A": -30, "B": 40, "C": -180, "D": -540, "E": -300, "F": -420, "G": -1200})

        self.assertEqual(searches, [("2025-01-03T02:54:05Z..2025-01-03T03:05:05Z", "user.id:user-1")])
        self.assertIn("same-user", result.stdout)
        lines = [line.split() for line in result.stdout.splitlines() if line.startswith("  ")]
        self.assertEqual([(line[0], line[2]) for line in lines[:5]],
                         [("-0m30s", "A"), ("+0m40s", "B"), ("-3m00s", "C"), ("-5m00s", "E"),
                          ("-7m00s", "F")])
        self.assertIn("1 more", result.stdout)
        self.assertNotIn("D failure", result.stdout)
        self.assertEqual(len(json.loads((bundle / "related.json").read_text())["data"]), 6)

    def test_related_error_bundle_search_widens_the_start_when_the_narrow_window_is_empty(self) -> None:
        result, searches, _ = self.search_feedback_bundle({"G": -1200})

        self.assertEqual([period for period, _ in searches],
                         ["2025-01-03T02:54:05Z..2025-01-03T03:05:05Z",
                          "2025-01-03T02:34:05Z..2025-01-03T03:05:05Z"])
        self.assertIn("-20m00s", result.stdout)
        self.assertIn("G failure", result.stdout)

    def test_related_error_bundle_search_names_the_windows_when_nothing_matches(self) -> None:
        result, searches, _ = self.search_feedback_bundle({"H": -2400})

        self.assertEqual(len(searches), 2)
        self.assertIn("Matched 0 events", result.stdout)
        self.assertIn("2025-01-03T02:34:05Z..2025-01-03T03:05:05Z", result.stdout)
        self.assertNotIn("H failure", result.stdout)

    def test_related_error_bundle_search_falls_back_to_the_release_without_a_user_id(self) -> None:
        result, searches, _ = self.search_feedback_bundle({"A": -30}, user=False)

        self.assertEqual([query for _, query in searches],
                         ["release:example-release environment:testFlight"])
        self.assertIn("release-wide", result.stdout)
        self.assertIn("A failure", result.stdout)

    def test_related_error_bundle_search_rejects_an_explicit_window_or_query(self) -> None:
        for option, value in (("--period", "90d"), ("--query", "user.id:user-1")):
            with self.subTest(option=option):
                result = self.run_script(
                    "search_related_errors.sh", "--bundle", str(self.root), option, value)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("--bundle", result.stderr)
                self.assertFalse(self.call_log.exists())

    def test_structured_log_window_is_a_total_duration(self) -> None:
        spec = importlib.util.spec_from_file_location(
            "filter_sentry_logs",
            SCRIPT_DIR / "filter_sentry_logs.py",
        )
        if spec is None or spec.loader is None:
            self.fail("Could not load filter_sentry_logs.py")
        module = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(module)
        center = 1_000_000
        rows = [
            {"timestamp_precise": str((center - 600_000) * 1_000_000)},
            {"timestamp_precise": str((center + 600_000) * 1_000_000)},
            {"timestamp_precise": str((center + 600_001) * 1_000_000)},
        ]

        filtered = module.filter_rows(rows, center, 1_200_000)

        self.assertEqual(filtered, rows[:2])


if __name__ == "__main__":
    unittest.main()
