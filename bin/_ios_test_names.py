"""Complete the name of a Swift Testing function that bin/test-ios is given without its parentheses.

xcodebuild knows such a function only by its full name, such as PlayerTests/closes(by:). It ignores PlayerTests/closes
without an error, so -only-testing runs nothing for it and -skip-testing skips nothing. An XCTest method's name takes no
parentheses. The sources of a commit tell the two apart before anything is built: this finds the functions that types
declare there by matching braces, which takes no Swift compiler. Where that finds no such function, the name stays as it
is.
"""

import re
import subprocess

import _ios_app as app
from _ios_tests import CheckFailure

# Comments and string literals, whose braces and words aren't code. A name in backticks can hold their marks.
NOT_CODE = re.compile(r'(?P<name>`[^`\n]*`)|//[^\n]*|/\*.*?\*/|(?P<raw>#+)".*?"(?P=raw)|""".*?"""|"(?:\\.|[^"\\\n])*"',
                      re.DOTALL)
TOKEN = re.compile(r"(?P<test>@(?:Testing\.)?Test\b)|"
                   r"\b(?:struct|class|actor|enum|extension)\s+(?!func\b)(?P<type>[\w.]+)|"
                   r"\bfunc\s+(?P<function>\w+|`[^`]+`)|[{}]")
LABEL = re.compile(r"(?:^|,)\s*`?(\w+)`?(?:\s+[\w`]+)?\s*:")


def full_name(name, code):
    """Return the function's name as xcodebuild gives it, with its parentheses and argument labels, given the code that
    follows it. Only a name that isn't a word, such as one with spaces, keeps its backticks."""
    depth, parameters = 0, ""
    for character in code:
        if character in ")]}":
            depth -= 1
            if not depth:
                break
        if depth == 1:
            parameters += character
        if character in "([{":
            depth += 1
    labels = "".join(f"{label}:" for label in LABEL.findall(parameters))
    return f"{name if name.isidentifier() else f'`{name}`'}({labels})"


def functions(source):
    """Yield each function that the source declares in its types, or outside any: the types' names, its own without
    backticks, its full name, and whether it is a Swift Testing function."""
    code = NOT_CODE.sub(lambda found: found["name"] or " ", source)
    # The names that each open brace adds, None for one that opens no type, and where the last @Test was.
    scopes, opening, test = [], None, None
    for token in TOKEN.finditer(code):
        if token["test"]:
            test = len(scopes)
        elif token["type"]:
            opening = token["type"].split(".")
        elif token["function"]:
            if None not in scopes:
                name = token["function"].strip("`")
                yield ([part for names in scopes for part in names], name, full_name(name, code[token.end():]),
                       test == len(scopes))
            test = None
        elif token[0] == "{":
            scopes.append(opening)
            opening = None
        elif scopes:
            scopes.pop()


def completed(test, commit):
    """Return the full name of the Swift Testing function that the test, such as AppTests/PlayerTests/closes, names in
    the commit's sources without its parentheses, or the test as it is when it names none there, or an XCTest method
    too. Fail when it names several."""
    target, *types = test.split("/")
    if not types or test.endswith(")"):
        return test
    name = types.pop().strip("`")
    try:
        files = app.git("grep", "-lzF", "--all-match", *(part for word in (*types, name) for part in ("-e", word)),
                        commit, "--", "*.swift").split("\0")[:-1]
    except subprocess.CalledProcessError as error:
        if error.returncode != 1:
            raise
        # No file holds these words.
        return test
    found = {(full, swift_testing) for file in files for path, function, full, swift_testing
             in functions(app.git("show", file)) if (path, function) == (types, name)}
    names = sorted("/".join([target, *types, full]) for full, swift_testing in found if swift_testing)
    if not names or (f"{name}()", False) in found:
        return test
    if len(names) > 1:
        raise CheckFailure(f"{test} could be any of these Swift Testing functions, so name each one you mean in full: "
                           + ", ".join(f"'{name}'" for name in names))
    return names[0]
