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
REGEX = re.compile(r"/(?![\s/*])(?:\\.|[^\\/\n])+/|#/(?:\\.|[^\\])+?/#", re.S)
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
            elif name := re.compile(r"`[^`\n]+`").match(text, at):
                if out is not None:
                    out.append(name[0])
                at = name.end()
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


NAME = r"(?:`[^`\n]+`|\w+)"
TOKEN = re.compile(
    r"(?P<open>\{)|(?P<close>\})|(?P<test>@(?:Testing\.)?Test\b)"
    r"|(?m:^[ \t]*\#(?P<if>if|elseif|else|endif)\b)"
    r"|\bimport\s+(?:struct|class|actor|enum)\b"  # opens nothing
    r"|(?<!\.)\b(?P<kind>struct|class|actor|enum|extension)\s+(?!(?:func|var|let|subscript)\b)"
    rf"(?P<type>{NAME}(?:\.{NAME})*)(?P<rest>[^{{;}}]*)(?=\{{)"
    rf"|(?P<own>\b(?:private|fileprivate|static|class)\s+(?:(?:@\w+|override|final|nonisolated|static|class)\s+)*)?\bfunc\s+(?P<func>{NAME})"
)
# A parameter begins with its name for the caller, after any attributes, and has a colon. What follows a comma inside
# `<…>` has none, so it isn't taken for a parameter.
LABEL = re.compile(rf"\s*(?:@[\w.]+(?:\([^)]*\))?\s+)*({NAME})(?:\s+{NAME})?\s*:")


def plain(name):
    """Without the backticks, unless the name needs them (`` `on its own` ``)."""
    return re.sub(r"`([^\W\d]\w*)`", r"\1", name)


def path_of(name):
    """`Outer.Inner` as Xcode writes it, `Outer/Inner`. A dot between backticks belongs to the name."""
    return "/".join(plain(part) for part in re.findall(NAME, name))


def signature(text, at):
    """The names of a function's parameters as Xcode writes them, `(_:scroll:)`, from its first bracket after `at`."""
    at = text.index("(", at) + 1
    depth, labels, start = 0, [], at
    while True:
        letter = text[at]
        if depth == 0 and letter in ",)":
            if label := LABEL.match(text, start, at + 1):
                labels.append(plain(label[1]) + ":")
            start = at + 1
            if letter == ")":
                return "(" + "".join(labels) + ")"
        depth += {"(": 1, "[": 1, "{": 1, ")": -1, "]": -1, "}": -1}.get(letter, 0)
        at += 1


def xctest_classes(sources):
    """Every class that is an XCTestCase, also by way of a class between, with the classes that it comes from."""
    parents = {}
    for code in sources:
        for name, rest in re.findall(rf"\bclass\s+({NAME})(?:<[^{{]*?>)?\s*:\s*([^{{]*)\{{", code):
            # The class above comes first; what stands in `<…>` behind it isn't one.
            above = re.match(rf"{NAME}(?:\.{NAME})*", rest)
            parents.setdefault(plain(name), set()).update([plain(re.findall(NAME, above[0])[-1])] if above else [])
    found = {"XCTestCase": set()}
    while more := {name for name, of in parents.items() if name not in found and of & found.keys()}:
        found.update((name, set()) for name in more)
    for name in found:  # once all are known, so that the answer doesn't hang on their order
        ahead = [name]
        while ahead:
            new = parents.get(ahead.pop(), set()) & found.keys() - found[name] - {name}
            found[name] |= new
            ahead += new
    return found


def tests_in(code, older):
    """(name, line, branches) of every test in a file, whatever `#if` it stands in. `code` is without comments and
    strings, `older` holds the classes of the older kind of test."""
    scopes = []  # for each open brace the type it belongs to, or None
    conditions = []  # for each open #if: its number, which of its branches this is, and the scopes where it began
    upcoming = waiting = None
    for number, token in enumerate(TOKEN.finditer(code)):
        if word := token["if"]:
            # Each branch goes on from where the #if stood.
            if word == "if":
                conditions.append([number, 0, list(scopes), upcoming])
            elif not conditions:
                raise Unreadable(f"an #{word} has no #if")
            elif word == "endif":
                conditions.pop()
            else:
                conditions[-1][1] += 1
                scopes, upcoming = list(conditions[-1][2]), conditions[-1][3]
        elif token["open"]:
            scopes.append(upcoming)
            upcoming = None
        elif token["close"]:
            if not scopes:
                raise Unreadable("it closes more braces than it opens")
            scopes.pop()
        elif token["test"]:
            waiting = len(scopes)
        elif token["type"]:
            upcoming = path_of(token["type"])
        elif token["func"]:  # not after an `import`, which opens nothing
            upcoming = None
            marked = waiting == len(scopes)
            if marked:
                waiting = None
            if None in scopes:
                continue
            name = plain(token["func"])
            whole = name + signature(code, token.end())
            in_older = bool(scopes) and scopes[-1].split("/")[-1] in older
            if marked or (in_older and not token["own"] and name.startswith("test") and whole.endswith("()")):
                yield "/".join([*scopes, whole]), code.count("\n", 0, token.start()) + 1, [c[:2] for c in conditions]
    if scopes:
        raise Unreadable("it opens more braces than it closes")


def in_source(root):
    """Every test in the source, with the place it stands."""
    found = {}
    for bundle in BUNDLES:
        sources = {}
        for file in sorted((root / bundle).rglob("*.swift")):
            sources[str(file.relative_to(root))] = file.read_text()
        try:
            for file in sources:
                sources[file] = bare(sources[file])
            older = xctest_classes(sources.values())
            for file, code in sources.items():
                for name, line, branches in tests_in(code, older):
                    name, place = f"{bundle}/{name}", f"{file}:{line}"
                    branches = [(file, *branch) for branch in branches]
                    # The same name twice is fine only in two branches of one #if, of which one alone is built.
                    for earlier, others in found.get(name, []):
                        if not any(a[:2] == b[:2] and a[2] != b[2] for a in branches for b in others):
                            raise SystemExit(f"{place}: {name} is also at {earlier}. Give one of them another name: "
                                             "with one name for two, nobody would miss the other.")
                    found.setdefault(name, []).append((place, branches))
            # A class of the older kind also runs the tests of the classes that it comes from.
            for name, above in older.items():
                for parent in above:
                    start = f"{bundle}/{parent}/"
                    for test in [test for test in found if test.startswith(start)]:
                        found.setdefault(f"{bundle}/{name}/{test[len(start):]}", found[test])
        except (Unreadable, ValueError, IndexError) as error:
            raise SystemExit(f"{file}: test_list.py can't read this file: {error}") from error
    return {name: places[0][0] for name, places in found.items()}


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
