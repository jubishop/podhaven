"""Keep the application tests' waits on the code under test cancellable.

A test whose wait ignores cancellation outlives its .timeLimit and runs until Xcode relaunches the test
host, failing every test running beside it. AsyncSemaphore.wait() ignores cancellation, and awaiting a
Task's value or result waits for the task even after the awaiting test is cancelled, so tests and their
helpers wait with waitUnlessCancelled() and valueUnlessCancelled(). This check flags a non-throwing
`await <name>.wait()`, and an `await <name>.value` or `await <name>.result` on a task the same function
starts and cancels at most in a defer, in a function body under TESTS, including its control-flow blocks
and the LogCapture.withSink closures that wrap test bodies. It skips other closures, such as
#expect(throws:) bodies that check how a task fails, and a Fakes folder, since those stand in for
production code, as a fake's handler does, and the test releases their waits itself."""

from pathlib import Path
import re
import unittest

import service_guard


ROOT = Path(__file__).resolve().parents[2]
TESTS = (ROOT / "PodHavenTests", ROOT / "PodHavenKit/Tests", ROOT / "PodHavenKit/Sources/PodHavenKitTesting")

WORD = re.compile(r"[@#]?[A-Za-z_][A-Za-z_0-9]*")
OPERATOR = re.compile(r"[-+*/%<>=!&|^~?.]+")
RAW_QUOTE = re.compile(r'#+"')
WAIT = re.compile(r"await\s+([A-Za-z_][A-Za-z_0-9.]*)\.wait\(\)")
VALUE = re.compile(r"await\s+([A-Za-z_][A-Za-z_0-9]*)\??\.(?:value|result)\b")

CONTROL = {"if", "else", "guard", "for", "while", "repeat", "do", "catch", "switch", "defer"}
DECLARATIONS = {"func", "init", "deinit", "subscript", "get", "set", "willSet", "didSet"}
TYPES = {"struct", "class", "enum", "extension", "actor", "protocol"}
MODIFIERS = {"private", "fileprivate", "internal", "public", "open", "package", "static", "final", "override",
             "mutating", "nonmutating", "nonisolated", "required", "convenience", "lazy"}
CONTINUES_NEXT_LINE = {"(", "[", ",", "await", "try"}
CONTINUES_PREVIOUS_LINE = {"{", "async", "throws", "rethrows", "where", "else"}
INLINE_CLOSURES = ("LogCapture.withSink",)


def skip_string(source, index):
    hashes = len(RAW_QUOTE.match(source, index)[0]) - 1 if source[index] == "#" else 0
    index += hashes
    quote = '"""' if source.startswith('"""', index) else '"'
    index += len(quote)
    close, escape = quote + "#" * hashes, "\\" + "#" * hashes
    while index < len(source) and not source.startswith(close, index):
        if source.startswith(escape + "(", index):
            index = skip_interpolation(source, index + len(escape))
        else:
            index += len(escape) + 1 if source.startswith(escape, index) else 1
    return index + len(close)


def skip_interpolation(source, index):
    depth = 0
    while index < len(source):
        if source[index] == '"' or RAW_QUOTE.match(source, index):
            index = skip_string(source, index)
            continue
        depth += {"(": 1, ")": -1}.get(source[index], 0)
        index += 1
        if depth == 0:
            break
    return index


def tokens(source):
    """List (text, offset) for each word, operator, punctuation mark, and newline outside comments and strings."""
    found = []
    index = 0
    while index < len(source):
        character = source[index]
        if source.startswith("//", index):
            index = source.find("\n", index)
            index = len(source) if index < 0 else index
        elif source.startswith("/*", index):
            depth = 0
            while index < len(source):
                depth += source.startswith("/*", index) - source.startswith("*/", index)
                index += 2 if source.startswith(("/*", "*/"), index) else 1
                if depth == 0:
                    break
        elif character == '"' or RAW_QUOTE.match(source, index):
            index = skip_string(source, index)
            found.append(('""', index))
        elif match := WORD.match(source, index) or OPERATOR.match(source, index):
            found.append((match[0], index))
            index = match.end()
        else:
            if character not in " \t\r":
                found.append((character, index))
            index += 1
    return found


def neighbor(found, index, step):
    index += step
    while 0 <= index < len(found) and found[index][0] == "\n":
        index += step
    return found[index][0] if 0 <= index < len(found) else ""


def continues_across(previous, following):
    """Whether a line break between these tokens continues one statement, as after an infix operator."""
    if previous in CONTINUES_NEXT_LINE or following in CONTINUES_PREVIOUS_LINE:
        return True
    return bool(OPERATOR.fullmatch(previous) and previous not in ("!", "?")
                or OPERATOR.fullmatch(following) and following != "!")


def statement_before(found, brace):
    """Return the words and marks that lead up to the brace at found[brace], or None inside parentheses."""
    head = []
    depth = 0
    for index in range(brace - 1, -1, -1):
        text = found[index][0]
        if text in (")", "]"):
            depth += 1
        elif text in ("(", "["):
            if depth == 0:
                return None
            depth -= 1
        elif depth == 0:
            if text in ("{", "}", ";"):
                break
            if text == "\n":
                if not continues_across(neighbor(found, index, -1), neighbor(found, index, 1)):
                    break
            else:
                head.append(text)
    return head[::-1]


def scope(head):
    """Classify a brace by the statement it ends as 'body', 'control', 'type', or 'closure'."""
    if head is None:
        return "closure"
    words = [word for word in head if not word.startswith("@") and word not in MODIFIERS]
    if (words[:1] in (["case"], ["default"]) or words[1:2] == [":"]) and ":" in words:
        words = words[words.index(":") + 1:]
    first = words[0] if words else ""
    if first == "defer":
        return "defer"
    if first in CONTROL:
        return "control"
    if first in DECLARATIONS or "func" in words or first in ("var", "let") and "=" not in words:
        return "body"
    if first in TYPES:
        return "type"
    if any("".join(head).endswith(call) for call in INLINE_CLOSURES):
        return "control"
    return "closure"


def follows_try(found, index):
    before = neighbor(found, index, -1)
    return before == "try" or before in ("?", "!") and neighbor(found, index - 1, -1) == "try"


def walk(found):
    """Yield each token's index with the kinds of the braces around it, innermost last."""
    scopes = []
    for index, (text, _) in enumerate(found):
        if text == "{":
            scopes.append(scope(statement_before(found, index)))
        elif text == "}" and scopes:
            scopes.pop()
        yield index, scopes


def enclosing(scopes):
    return next((kind for kind in reversed(scopes) if kind not in ("control", "defer")), None)


def uncancellable_waits(source):
    """Yield the line and receiver of each non-throwing wait() in a function body, outside other closures."""
    found = tokens(source)
    for index, scopes in walk(found):
        text, offset = found[index]
        if text == "await" and (match := WAIT.match(source, offset)) and not follows_try(found, index):
            if enclosing(scopes) == "body":
                yield source.count("\n", 0, offset) + 1, match[1]


def following(found, index, count):
    return [text for text, _ in found[index + 1:index + 1 + 2 * count] if text != "\n"][:count]


def unbounded_task_values(source):
    """Yield the line and name of each await on a task's value or result in a function body, outside other
    closures, when that function starts the task, as `let name = Task` or `let name: Task` declares it, and
    cancels it only in a defer, which runs after the await returns."""
    found = tokens(source)
    functions = []
    for index, scopes in walk(found):
        text, offset = found[index]
        if text == "{" and scopes[-1] == "body":
            functions.append({"depth": len(scopes), "tasks": set(), "cancelled": set(), "awaits": []})
        elif text == "}" and functions and len(scopes) < functions[-1]["depth"]:
            function = functions.pop()
            yield from ((line, name) for line, name in function["awaits"]
                        if name in function["tasks"] and name not in function["cancelled"])
        if not functions:
            continue
        function = functions[-1]
        if text in ("let", "var"):
            name, binding, kind = (following(found, index, 3) + ["", "", ""])[:3]
            if binding in ("=", ":") and kind == "Task":
                function["tasks"].add(name)
        elif text == "cancel" and following(found, index, 2) == ["(", ")"] and "defer" not in scopes:
            if neighbor(found, index, -1) in (".", "?."):
                function["cancelled"].add(neighbor(found, index - 1, -1))
        elif text == "await" and (match := VALUE.match(source, offset)) and enclosing(scopes) == "body":
            function["awaits"].append((source.count("\n", 0, offset) + 1, match[1]))


def application_test_files():
    return [path for folder in TESTS for path in sorted(folder.rglob("*.swift"))
            if "Fakes" not in path.relative_to(folder).parts]


class SemaphoreWaitTests(unittest.TestCase):
    def test_tests_wait_cancellably_for_signals(self):
        found = [f"{path.relative_to(ROOT)}:{line}: await {name}.wait()"
                 for path in application_test_files() for line, name in uncancellable_waits(path.read_text())]
        self.assertFalse(found, "A test can't be cancelled while it waits on AsyncSemaphore.wait(), so its time "
                         "limit can't end it. Use try await <name>.waitUnlessCancelled() instead, in a suite with "
                         "a .timeLimit:\n" + "\n".join(found))

    def test_flags_waits_in_test_bodies_and_helpers(self):
        source = """\
@Suite("of things", .container, .timeLimit(.minutes(5)))
struct ThingTests {
  @Test("waits")
  func waits() async throws {
    await started.wait()
    if ready { await second.started.wait() }
    let logs = try await LogCapture.withSink { sink in
      await entered.wait()
    }
  }

  private func helper(
    _ value: Int
  ) async
    throws
  {
    switch value {
    case 1:
      for _ in 0..<2 {
        await looped.wait()
      }
    default: await other.wait()
    }
  }
}
"""
        self.assertEqual([name for _, name in uncancellable_waits(source)],
                         ["started", "second.started", "entered", "looped", "other"])

    def test_skips_closures_throwing_waits_and_text(self):
        source = """\
struct ThingTests {
  @Test func skips() async throws {
    await loader.respond(to: url) { _ in
      if true { await release.wait() }
      return value
    }
    fake.handler = { await gate.wait() }
    let task = Task {
      await start.wait()
    }
    await withTaskGroup(of: Void.self) { group in await group.wait() }
    try await latch.wait()
    await waiter.wait(forFrameCount: 30)
    // await commented.wait()
    let text = "\\(value["key"]) \\" await quoted.wait() {"
    let raw = #"\\" await raw.wait() {"#
    try? await latch.wait()
    try await done.waitUnlessCancelled()
  }
}
"""
        self.assertEqual(list(uncancellable_waits(source)), [])


class TaskValueTests(unittest.TestCase):
    def test_tests_await_task_values_cancellably(self):
        found = [f"{path.relative_to(ROOT)}:{line}: await on task {name}"
                 for path in application_test_files() for line, name in unbounded_task_values(path.read_text())]
        self.assertFalse(found, "Cancelling a test doesn't end its await on a task's value or result, so its time "
                         "limit can't end it. Use try await <name>.valueUnlessCancelled() instead, in a suite "
                         "with a .timeLimit:\n" + "\n".join(found))

    def test_flags_values_of_tasks_the_function_starts(self):
        source = """\
struct ThingTests {
  @Test func awaits() async throws {
    let seek = Task { await player.seek() }
    defer { seek.cancel() }
    let load = Task.immediate {
      try await player.load()
    }
    let pending: Task<Bool, any Error>?
    pending = Task(priority: .high) { true }
    await seek.value
    #expect(try await load.value)
    if let pending { _ = try? await pending.value }
    try await pending?.value
    _ = await load.result
    let logs = try await LogCapture.withSink { sink in
      let restore = Task { await player.restore() }
      return await restore.value
    }
  }

  private func helper() async throws -> Int {
    let task = Task { 1 }
    return try await task.value
  }
}
"""
        self.assertEqual([name for _, name in unbounded_task_values(source)],
                         ["seek", "load", "pending", "pending", "load", "restore", "task"])

    def test_skips_cancelled_tasks_closures_other_values_and_text(self):
        source = """\
struct ThingTests {
  @Test func skips() async throws {
    let waiter = Task { try await latch.wait() }
    waiter.cancel()
    await waiter.value
    let stopping = Task { await player.stop() }
    if cancelled { stopping?.cancel() }
    await stopping.value
    let loading = Task { try await player.load() }
    await #expect(throws: CancellationError.self) { try await loading.value }
    let done = Task { true }
    #expect(try await done.valueUnlessCancelled())
    try await done?.valueUnlessCancelled()
    #expect(await counter.value == 2)
    let outer = Task {
      let inner = Task { 1 }
      return await inner.value
    }
    // await done.value
    let text = "await done.value"
    try await Wait.until({ await counter.value == 2 }, { "" })
    _ = outer
  }

  func other() async {
    await done.value
  }
}
"""
        self.assertEqual(list(unbounded_task_values(source)), [])


if __name__ == "__main__":
    unittest.main()
