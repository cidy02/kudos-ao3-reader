#!/usr/bin/env python3
"""Fails when a build adds a compiler warning to Kudos's own code.

  compiler_warnings.py check <build.log> <root> [--baseline FILE]
  compiler_warnings.py write <build.log> <root> [--baseline FILE]

The warnings the code already had are in Scripts/ci/compiler-warnings.json, counted by file and text (no line
numbers, so moving code changes nothing). A new one fails; a fixed one only asks you to run `write`, which can
never be used to pass by accident: the baseline is a file in the same diff.
"""

import collections
import json
import pathlib
import re
import sys

LINE = re.compile(r"^(?P<file>/[^:]+\.(?:swift|m|mm|h|c)):(?P<line>\d+):(?P<column>\d+): warning: (?P<text>.*)$")
OWN = ("kudos-ao3-reader/", "KudosShared/", "KudosWidgets/", "KudosTests/", "KudosUITests/")


def read(log, root):
    root = str(pathlib.Path(root).resolve()) + "/"
    seen = set()
    for line in pathlib.Path(log).read_text(errors="replace").splitlines():
        match = LINE.match(line)
        if not match or not match["file"].startswith(root):
            continue
        file = match["file"][len(root):]
        if file.startswith(OWN):
            seen.add((file, match["line"], match["column"], match["text"].strip()))
    return collections.Counter(f"{file}: {text}" for file, _, _, text in seen), seen


def main():
    arguments = sys.argv[1:]
    baseline = pathlib.Path("Scripts/ci/compiler-warnings.json")
    if "--baseline" in arguments:
        at = arguments.index("--baseline")
        baseline = pathlib.Path(arguments[at + 1])
        del arguments[at:at + 2]
    command, log, root = arguments
    now, places = read(log, root)
    if "** TEST BUILD SUCCEEDED **" not in (text := pathlib.Path(log).read_text(errors="replace")) \
            and "** BUILD SUCCEEDED **" not in text:
        print("::error::compiler_warnings.py: the log isn't of a finished build")
        return 1
    if command == "write":
        baseline.write_text(json.dumps(dict(sorted(now.items())), indent=0, ensure_ascii=False) + "\n")
        print(f"{sum(now.values())} warnings written to {baseline}")
        return 0
    known = collections.Counter(json.loads(baseline.read_text()))
    new = now - known
    for key, count in sorted(new.items()):
        where = ", ".join(sorted({f"line {l}" for f, l, _, t in places if f"{f}: {t}" == key}))
        print(f"::error::new compiler warning ({count} more than before): {key} ({where})")
    gone = known - now
    print(f"{sum(now.values())} compiler warnings in Kudos's code, {sum(new.values())} new, {sum(gone.values())} fixed")
    if gone and not new:
        print("::notice::Some warnings are fixed: update Scripts/ci/compiler-warnings.json so they stay fixed.")
    return 1 if new else 0


if __name__ == "__main__":
    sys.exit(main())
