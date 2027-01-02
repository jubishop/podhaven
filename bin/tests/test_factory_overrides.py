"""Keep the application tests' Factory overrides from being shadowed by the test container.

Factory resolves a factory's .test context before a .register override, and register() clears only the
cached instance, so registering over a factory that one of CONTAINERS gives a .test context changes nothing
the code under test resolves, and a test that counts on it can't fail. This check flags such a .register call
under TESTS unless the same chain first clears the factory's contexts, as reset(), reset(.all), and
reset(.context) do."""

from pathlib import Path
import re
import unittest

import service_guard


ROOT = Path(__file__).resolve().parents[2]
TESTS = (ROOT / "PodHavenTests", ROOT / "PodHavenKit/Tests")
# The app tests' and the package tests' containers, and the fakes that both register.
CONTAINERS = (ROOT / "PodHavenTests/Extensions/Container.swift",
              ROOT / "PodHavenKit/Tests/PodHavenKitTests/Container.swift",
              ROOT / "PodHavenKit/Sources/PodHavenKitTesting/Extensions/Container.swift")

LITERAL = re.compile(r'(//[^\n]*|/\*[\s\S]*?\*/)|(#*"""[\s\S]*?"""#*|#*"(?:\\.|[^"\\\n])*"#*)')
IDENTIFIER = re.compile(r"[A-Za-z_]\w*")
STATEMENT = re.compile(r"^[ \t]*([A-Za-z_]\w*)", re.MULTILINE)
KEYED_FACTORY = re.compile(r'_\s*=\s*Factory<[^\n]*?>\(\s*self\s*,\s*key:\s*"(\w+)"\s*\)')
MEMBER = re.compile(r"\.\s*([A-Za-z_]\w*)\b")
CLEARS_CONTEXTS = {"", ".all", ".context"}
CLOSERS = {"(": ")", "[": "]", "{": "}"}


def code_only(source, keep_strings=False):
    """Blank comments, and string literals unless keep_strings, keeping every line break."""
    def blank(match):
        if match[2] and keep_strings:
            return match[0]
        return re.sub(r"[^\n]", " ", match[0])
    return LITERAL.sub(blank, source)


def skip_spaces(code, index, newlines):
    spaces = " \t\r\n" if newlines else " \t\r"
    while index < len(code) and code[index] in spaces:
        index += 1
    return index


def group_end(code, index):
    """Return the index just past the bracketed group that opens at code[index]."""
    expected = []
    while index < len(code):
        character = code[index]
        if character in CLOSERS:
            expected.append(CLOSERS[character])
        elif expected and character == expected[-1]:
            expected.pop()
            if not expected:
                return index + 1
        index += 1
    return index


def chain_calls(code, index, initializer=False):
    """List each (member, arguments) of the member chain that continues at code[index], with None for a
    member called with only a trailing closure or not called. An initializer first skips the closure that
    builds a keyed Factory."""
    start = skip_spaces(code, index, newlines=False)
    if initializer and code.startswith("{", start):
        index = group_end(code, start)
    calls = []
    while True:
        index = skip_spaces(code, index, newlines=True)
        if not code.startswith(".", index) or not (member := IDENTIFIER.match(code, index + 1)):
            return calls
        index = member.end()
        arguments = None
        opening = skip_spaces(code, index, newlines=False)
        if code.startswith("(", opening):
            index = group_end(code, opening)
            arguments = code[opening + 1:index - 1].strip()
            opening = skip_spaces(code, index, newlines=False)
        if code.startswith("{", opening):
            index = group_end(code, opening)
        calls.append((member[0], arguments))


def test_context_factories(source):
    """Return the names of the factories that a container extension gives a .test context."""
    code = code_only(source, keep_strings=True)
    heads = [(match[1], match.end(), False) for match in STATEMENT.finditer(code)]
    heads += [(match[1], match.end(), True) for match in KEYED_FACTORY.finditer(code)]
    return {name for name, end, initializer in heads
            if ("context", ".test") in chain_calls(code, end, initializer)}


def shadowed_registrations(source, factories):
    """Yield the line and factory of each .register call on one of factories that its chain doesn't first
    clear of contexts."""
    code = code_only(source)
    for match in MEMBER.finditer(code):
        if match[1] not in factories:
            continue
        for member, arguments in chain_calls(code, match.end()):
            if member == "reset" and arguments in CLEARS_CONTEXTS:
                break
            if member == "register":
                yield code.count("\n", 0, match.start()) + 1, match[1]
                break


class FactoryOverrideTests(unittest.TestCase):
    def test_tests_do_not_register_over_test_contexts(self):
        factories = set().union(*(test_context_factories(path.read_text()) for path in CONTAINERS))
        found = [f"{path.relative_to(ROOT)}:{line}: {name}.register"
                 for folder in TESTS for path in sorted(folder.rglob("*.swift"))
                 for line, name in shadowed_registrations(path.read_text(), factories)]
        self.assertFalse(found, "Factory resolves a .test context before a .register override, so these "
                         "registrations change nothing. Override the context instead, as "
                         "Container.shared.<name>.context(.test) { ... } followed by "
                         "Container.shared.<name>.reset(.scope) to drop a cached instance:\n" + "\n".join(found))

    def test_reads_the_test_containers_contexts(self):
        app, package, shared = (test_context_factories(path.read_text()) for path in CONTAINERS)
        self.assertLessEqual({"avPlayer", "uiApplication"}, app)
        self.assertNotIn("uiDevice", app)
        self.assertIn("mainBundle", package)
        self.assertLessEqual({"continuousClockNow", "fileManager", "sleeper"}, shared)

    def test_finds_test_contexts_in_chains_and_keyed_factories(self):
        source = """\
extension Container: @retroactive AutoRegistering {
  public func autoRegister() {
    manager.circularDependencyTesting = false
    sleeper.context(.test) { FakeSleeper() }.scope(.cached)
    clock.context(.test) {
      { self.fakeClock().now }
    }
    .scope(.cached)
    _ = Factory<any AVPlayable>(self, key: "avPlayer") {
      Assert.fatal("avPlayer default closure resolved in tests — .test override should always win")
    }
    .context(.test) { FakeAVPlayer() }
    .scope(.cached)
    _ = Factory<any Keyed>(self, key: "keyedWithoutTest") { Keyed() }.scope(.cached)
    appDB.context(.preview) { AppDB.inMemory() }.scope(.cached)
    // commented.context(.test) { Fake() }
    let handler: Handler = { url in throw TestError.unconfiguredRequest(url) }
    session.scope(.cached).context(.test) { FakeSession(handler) }
  }
}
"""
        self.assertEqual(test_context_factories(source), {"sleeper", "clock", "avPlayer", "session"})

    def test_flags_registrations_over_test_contexts(self):
        source = """\
struct ThingTests {
  @Test func registers() async throws {
    Container.shared.sleeper.register { FakeSleeper() }
    Container.shared.clock
      .register { { now } }
    Container.shared.sleeper.reset(.scope).register { FakeSleeper() }
    Container.shared.clock.scope(.cached).register { { now } }
    container.sleeper.register(factory: { FakeSleeper() })
  }
}
"""
        self.assertEqual(list(shadowed_registrations(source, {"sleeper", "clock"})),
                         [(3, "sleeper"), (4, "clock"), (6, "sleeper"), (7, "clock"), (8, "sleeper")])

    def test_skips_cleared_contexts_other_factories_instances_and_text(self):
        source = """\
struct ThingTests {
  @Test func skips() async throws {
    Container.shared.sleeper.reset().register { FakeSleeper() }.scope(.cached)
    Container.shared.clock.reset(.context).register { { now } }
    Container.shared.sleeper
      .reset(.all)
      .register { FakeSleeper() }
    Container.shared.clock.context(.test) { { now } }
    Container.shared.clock.reset(.scope)
    Container.shared.uiDevice.register { Device() }
    Container.shared.sleeper().register(sleep)
    processor.register()
    scheduler.register { complete in complete(true) }
    // Container.shared.sleeper.register { FakeSleeper() }
    let text = "Container.shared.sleeper.register { FakeSleeper() }"
  }
}
"""
        self.assertEqual(list(shadowed_registrations(source, {"sleeper", "clock"})), [])


if __name__ == "__main__":
    unittest.main()
