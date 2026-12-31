#!/usr/bin/env python3
"""What this commit lets CI ask less than an earlier commit did: python3 Scripts/ci/asks_less.py <earlier commit> [--fail]

Every list that excuses something is a file in the same change as the thing it excuses. This compares them with the
earlier commit and says each loosening in plain words, in the log and in the run's summary. A changed setting or script
is only named: whether it asks for less, somebody has to read. With --fail it ends with 1. It doesn't tell of a test
whose body was emptied, or of an excused file that grew: a person sees those in the change itself.
"""

import collections
import json
import os
import re
import subprocess
import sys

# Whatever tells a check what to look at, wherever it is in the tree. The three lists are compared line by line.
SETTINGS = re.compile(
    r"^\.github/|^Scripts/|(^|/)\.swiftlint\.yml$|(^|/)\.shellcheckrc$|^\.gitleaks|^osv-scanner\.toml$|^\.gitattributes$"
    r"|(^|/)(Cargo|deny|clippy|rust-toolchain|rustfmt)\.toml$|(^|/)rust-toolchain$|(^|/)\.cargo/|^editor-core/(package\.json|[^/]*config[^/]*)$"
    r"|\.xctestplan$|\.xcscheme$")
LISTS = {"Scripts/ci/tests.txt", "Scripts/ci/skips-allowed.txt", "Scripts/ci/compiler-warnings.json"}
# Build settings that quiet the compiler or leave code out.
QUIET = re.compile(r"WARN|SWIFT_VERSION|SWIFT_STRICT_|SWIFT_UPCOMING_|OTHER_SWIFT_FLAGS|EXCLUDED_SOURCE_FILE_NAMES"
                   r"|membershipExceptions|SWIFT_ACTIVE_COMPILATION_CONDITIONS")
# In the code itself: "don't look here".
LOOK_AWAY = re.compile(r"swiftlint:disable|shellcheck disable|#!?\[(?:allow|ignore|expect)\b|eslint-disable|@ts-ignore|"
                       r"\b(?:it|test|describe)\.(?:skip|todo)\b|\bzizmor: ignore")


def git(*arguments):
    return subprocess.run(["git", *arguments], capture_output=True, text=True)


def old(commit, path):
    done = git("show", f"{commit}:{path}")
    return done.stdout if done.returncode == 0 else ""


def new(path):
    try:
        with open(path) as file:
            return file.read()
    except FileNotFoundError:
        return ""


def entries(text):
    """{name: reason} of a list with a reason after two spaces."""
    found = {}
    for line in text.splitlines():
        if line.strip() and not line.lstrip().startswith("#"):
            name, _, why = line.strip().partition("  ")
            found[name] = why.strip()
    return found


def lint_errors(text):
    """How often each rule is excused in each file. Only what would fail the run: warnings don't."""
    return collections.Counter(
        f"{e['violation'].get('ruleIdentifier')} in {e['violation'].get('location', {}).get('file')}"
        for e in json.loads(text or "[]") if e["violation"].get("severity", "error").lower() == "error")


def some(names, limit=8):
    names = sorted(names)
    return ", ".join(names[:limit]) + (f" and {len(names) - limit} more" if len(names) > limit else "")


def loosened(base):
    before, now = entries(old(base, "Scripts/ci/tests.txt")), entries(new("Scripts/ci/tests.txt"))
    if before:  # before the list existed there is nothing to compare
        if gone := before.keys() - now.keys():
            yield f"{len(gone)} tests are gone: {some(gone)}"
        if off := {name for name, why in now.items() if why and not before.get(name)}:
            yield f"{len(off)} tests aren't built: {some(off)}"
    before, now = entries(old(base, "Scripts/ci/skips-allowed.txt")), entries(new("Scripts/ci/skips-allowed.txt"))

    def may_fail(why):
        return why.startswith("known issue: ")
    if more := now.keys() - before.keys():
        yield f"{len(more)} more tests may be skipped or fail as a known issue: {some(more)}"
    if worse := {name for name in now.keys() & before.keys() if may_fail(now[name]) and not may_fail(before[name])}:
        yield f"{len(worse)} tests that could be skipped may now fail: {some(worse)}"
    for path, what, read in (
            (".swiftlint-baseline.json", "lint errors", lint_errors),
            ("Scripts/ci/compiler-warnings.json", "compiler warnings", lambda text: collections.Counter(json.loads(text or "{}")))):
        if was := old(base, path):
            if more := read(new(path)) - read(was):
                yield f"{sum(more.values())} more known {what}: {some(more)}"
    changed = git("diff", "--name-only", "--no-renames", base, "--").stdout.splitlines()
    if settings := [path for path in changed if SETTINGS.search(path) and path not in LISTS]:
        yield f"{len(settings)} settings and scripts of the checks changed, so read them: {some(settings)}"
    quiet = [line for line in git("diff", "-U0", base, "--", "*.pbxproj", "*.xcconfig").stdout.splitlines()
             if line[:1] in "+-" and QUIET.search(line)]
    if quiet:
        yield f"build settings that can quiet the compiler or leave code out changed: {some({line[1:].strip()[:90] for line in quiet}, 4)}"
    # What only moved is there on both sides, so the lines are counted.
    away, path = collections.Counter(), ""
    for line in git("diff", "-U0", "--no-renames", base, "--", ".", ":!android", ":!docs", ":!*.md").stdout.splitlines():
        if line.startswith(("+++ b/", "--- a/")):
            path = line[6:]
        elif line[:1] in "+-" and LOOK_AWAY.search(line) and not path.startswith("Scripts/ci/"):
            away[f"{line[1:].strip()[:90]} ({path})"] += 1 if line[0] == "+" else -1
    if more := +away:
        yield f"{sum(more.values())} more places in the code tell a check to look away: {some(more, 5)}"
    if gone := [path for path in git("diff", "--name-only", "--no-renames", "--diff-filter=D", base, "--", "editor-core",
                                     "kudos-mail-core").stdout.splitlines() if "test" in path.lower()]:
        yield f"{len(gone)} test files of the editor or the mail core are gone: {some(gone)}"


def main(arguments):
    if not arguments or git("rev-parse", "--verify", "--quiet", arguments[0] + "^{commit}").returncode != 0:
        print(f"::error::no earlier commit to compare with: {' '.join(arguments) or 'none given'}")
        return 64
    said = list(loosened(arguments[0]))
    if not said:
        print(f"Nothing found that makes CI ask for less than at {arguments[0][:9]}")
        return 0
    text = f"### Where CI may ask for less than at {arguments[0][:9]}\n\n" + "".join(f"- {s}\n" for s in said)
    print(text)
    if path := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(path, "a") as out:
            out.write(text + "\n")
    for s in said:
        print(f"::warning::CI may ask for less: {s}")
    return 1 if "--fail" in arguments else 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
