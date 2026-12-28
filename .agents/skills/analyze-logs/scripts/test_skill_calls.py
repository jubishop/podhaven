#!/usr/bin/env python3

"""Hold the script calls that the skill's pages give to each script's help, since agents make them without reading it."""

from __future__ import annotations

import re
import sys
import unittest
from pathlib import Path

SCRIPT_DIR = Path(__file__).resolve().parent
sys.path.append(str(SCRIPT_DIR.parents[3] / "bin/tests"))

import hang_guard  # noqa: E402
import service_guard  # noqa: E402,F401

SKILL_DIR = SCRIPT_DIR.parent
PAGES = [SKILL_DIR / "SKILL.md", *sorted((SKILL_DIR / "references").glob("*.md"))]
CODE_SPAN = re.compile(r"`([^`\n]+)`")
OPTION = re.compile(r"--[a-z][a-z-]*")
# An option that a value follows, not another option or, in a usage line, a closing bracket.
VALUED = re.compile(r"(--[a-z][a-z-]*) (?!-)")


def options_in_help(script: str, *subcommand: str) -> tuple[set[str], set[str]]:
    """Return the script's options, and those of them that can take a value."""
    shown = hang_guard.run(
        [sys.executable, "-B", str(SCRIPT_DIR / script), *subcommand, "--help"],
        capture_output=True, text=True, check=True,
    ).stdout
    usage = " ".join(shown.partition("\n\n")[0].split())
    return set(OPTION.findall(shown)), set(VALUED.findall(usage))


class TestSkillCalls(unittest.TestCase):
    def test_each_call_and_option_is_one_its_script_takes(self) -> None:
        called, taken, valued = set(), set(), set()
        spans = [span for page in PAGES for span in CODE_SPAN.findall(page.read_text(encoding="utf-8"))]
        for span in spans:
            if not span.startswith("scripts/"):
                continue
            script, *arguments = span.removeprefix("scripts/").split()
            subcommand = arguments[:1] if script == "unified_log.py" else []
            with self.subTest(call=span):
                options, with_value = options_in_help(script, *subcommand)
                self.assertLessEqual(set(OPTION.findall(span)), options)
                self.assertLessEqual(set(VALUED.findall(span)), with_value)
                called.add(script)
                taken |= options
                valued |= with_value

        self.assertEqual(called, {path.name for path in SCRIPT_DIR.glob("*.py") if not path.name.startswith("test_")})
        named = [span for span in spans if span.startswith("--")]
        self.assertLessEqual({option for span in named for option in OPTION.findall(span)}, taken)
        self.assertLessEqual({option for span in named for option in VALUED.findall(span)}, valued)


if __name__ == "__main__":
    unittest.main()
