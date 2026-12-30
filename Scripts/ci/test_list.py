#!/usr/bin/env python3
"""Keeps Scripts/ci/tests.txt, the list of every test there is, in step with the tests in the source.

  test_list.py check   the list and the source name the same tests
  test_list.py write   bring the list up to date (needs no Mac); look at what changed before you commit it

A test can go missing without anything turning red: it is deleted, or it moves behind an `#if` that doesn't hold. A
number of tests doesn't show that when another one is added meanwhile, so the list has their names. `check` reads the
source without asking whether an `#if` holds. `results.py verify` then compares the list with the tests that Xcode found
in the finished build, and so finds the ones that weren't built.
"""

import pathlib
import re
import sys

LIST = "Scripts/ci/tests.txt"
BUNDLES = ("KudosTests", "KudosUITests")
HEADER = """\
# Every test there is, one to a line, in the order of the alphabet. Scripts/ci/test_list.py write brings it up to date.
# A reason after two spaces is for a test that CI doesn't build. A line that goes is a test that goes: say why.
"""


class Unreadable(Exception):
    pass


# `/…/` or `#/…/#`, where a value can stand: after an opening bracket, an operator or a word like `return`.
REGEX = re.compile(r"/(?![\s/*])(?:\\.|[^\\/\n])+/|#/(?:\\.|[^\\\n])+?/#")
BEFORE_REGEX = re.compile(r"(?:[(\[{,=:!&|?;]|\b(?:return|in|case|try|await))\s*\Z")


def bare(text):
    """The source without comments, and with every string emptied, so that no brace or `func` in them counts."""
    out = []
    at = 0
    end = len(text)

    def string(at):
        """The place after the string that starts at `at`."""
        hashes = 0
        while text[at] == "#":
            hashes += 1
            at += 1
        # `#""""#` is a short string with two quotes in it; a long one begins on the next line.
        quote = '"""' if re.compile(r'"""[ \t]*\n').match(text, at) else '"'
        at += len(quote)
        close, escape = quote + "#" * hashes, "\\" + "#" * hashes
        while at < end:
            if text.startswith(close, at):
                return at + len(close)
            if text.startswith(escape, at):
                at += len(escape)
                if text[at:at + 1] == "(":
                    at = code(at + 1, None)
                else:
                    at += 1
            elif quote == '"' and text[at] == "\n":
                break
            else:
                at += 1
        raise Unreadable(f"a string has no end, near line {text.count(chr(10), 0, at) + 1}")

    def code(at, out):
        """Copies code to `out` until the end, or for an interpolation (no `out`) until its bracket closes."""
        depth = 1
        while at < end:
            if text.startswith("//", at):
                at = (text.find("\n", at) + 1 or end + 1) - 1
            elif text.startswith("/*", at):
                nested = 1
                at += 2
                while nested:
                    mark = re.compile(r"/\*|\*/").search(text, at)
                    if not mark:
                        raise Unreadable("a comment has no end")
                    nested += 1 if mark[0] == "/*" else -1
                    at = mark.end()
            elif (pattern := REGEX.match(text, at)) and BEFORE_REGEX.search(text, max(0, at - 40), at):
                at = pattern.end()
            elif re.compile(r'#*"').match(text, at):
                at = string(at)
                if out is not None:
                    out.append('""')
            else:
                if out is None:
                    depth += {"(": 1, ")": -1}.get(text[at], 0)
                    if depth == 0:
                        return at + 1
                else:
                    out.append(text[at])
                at += 1
        return at

    code(at, out)
    return "".join(out)


TOKEN = re.compile(
    r"(?P<open>\{)|(?P<close>\})|(?P<test>@(?:Testing\.)?Test\b)"
    r"|\b(?:struct|class|actor|enum|extension)\s+(?!func\b|var\b|let\b|subscript\b)(?P<type>[\w.`]+)[^{;}]*(?=\{)"
    r"|\bfunc\s+(?P<func>`[^`]+`|[^\s(<]+)"
)


def signature(text, at):
    """The names of a function's parameters as Xcode writes them, `(_:scroll:)`, from its first bracket after `at`."""
    at = text.index("(", at) + 1
    depth, labels, start = 0, [], at
    while True:
        letter = text[at]
        if (letter == "," and depth == 0) or (letter == ")" and depth == 0):
            if words := text[start:at].split():
                labels.append(words[0].rstrip(":") + ":")
            start = at + 1
            if letter == ")":
                return "(" + "".join(labels) + ")"
        depth += {"(": 1, "[": 1, "{": 1, ")": -1, "]": -1, "}": -1}.get(letter, 0)
        at += 1


def tests_in(text):
    """(name, line) of every test in a file, whatever `#if` it stands in."""
    code = bare(text)
    scopes = []  # for each open brace the type it belongs to, or None
    classes = {m[1] for m in re.finditer(r"\bclass\s+(\w+)[^{]*:[^{]*\bXCTestCase\b", code)}
    upcoming = waiting = None
    for token in TOKEN.finditer(code):
        if token["open"]:
            scopes.append(upcoming)
            upcoming = None
        elif token["close"]:
            if not scopes:
                raise Unreadable("it closes more braces than it opens")
            scopes.pop()
        elif token["test"]:
            waiting = len(scopes)
        elif token["type"]:
            upcoming = token["type"].replace("`", "").replace(".", "/")
        else:
            name = token["func"].strip("`")
            upcoming = None
            marked = waiting == len(scopes)
            if marked:
                waiting = None
            if None in scopes:
                continue
            older = bool(scopes) and scopes[-1] in classes and name.startswith("test")
            if marked or older:
                line = code.count("\n", 0, token.start()) + 1
                yield "/".join([*scopes, name + signature(code, token.end())]), line
    if scopes:
        raise Unreadable("it opens more braces than it closes")


def in_source(root):
    """Every test in the source, with the place it stands."""
    found = {}
    for bundle in BUNDLES:
        for file in sorted((root / bundle).rglob("*.swift")):
            try:
                for name, line in tests_in(file.read_text()):
                    found[f"{bundle}/{name}"] = f"{file.relative_to(root)}:{line}"
            except (Unreadable, ValueError, IndexError) as error:
                raise SystemExit(f"{file.relative_to(root)}: test_list.py can't read this file: {error}") from error
    return found


def read(path):
    """The list: every test's name, with the reason why CI doesn't build it, or nothing."""
    tests = {}
    for number, line in enumerate(pathlib.Path(path).read_text().splitlines(), 1):
        if line.strip() and not line.startswith("#"):
            name, _, why = line.strip().partition("  ")
            if name in tests:
                raise SystemExit(f"{path}:{number}: {name} is there twice")
            tests[name] = why.strip()
    if not tests:
        raise SystemExit(f"{path} names no tests")
    return tests


def main(arguments, root=pathlib.Path(__file__).resolve().parents[2]):
    if arguments not in (["check"], ["write"]):
        print(__doc__, file=sys.stderr)
        return 64
    source = in_source(root)
    path = root / LIST
    if arguments == ["write"]:
        before = read(path) if path.exists() else {}
        lines = [f"{name}  {before[name]}" if before.get(name) else name for name in sorted(source)]
        path.write_text(HEADER + "\n".join(lines) + "\n")
        print(f"{len(source)} tests: {len(source.keys() - before)} new, {len(before.keys() - source)} gone")
        return 0
    listed = read(path)
    problems = [f"{place}: {name} isn't in {LIST}" for name, place in source.items() if name not in listed]
    problems += [f"{LIST} names a test that is gone: {name}" for name in sorted(listed.keys() - source)]
    for problem in problems[:60]:
        print(f"::error::{problem}")
    if problems:
        print(f"{len(problems)} differences. Run `python3 Scripts/ci/test_list.py write` and commit {LIST}. If a test "
              f"went on purpose, say why in the message.")
        return 1
    print(f"{len(source)} tests, all in {LIST}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
