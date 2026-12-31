#!/usr/bin/env python3
"""Merges the three lists that every branch touches, so that two branches no longer conflict in them.

    python3 Scripts/ci/merge_lists.py <ancestor> <ours> <theirs> <path>      (git calls it; the result goes into <ours>)
    python3 Scripts/ci/merge_lists.py install                               (once per clone: tells git about it)

.swiftlint-baseline.json is one line of 361 KB, Scripts/ci/tests.txt gets a line for every new test and
Scripts/ci/compiler-warnings.json a count per warning. Git merges them as text, so two branches that both add a
test or lengthen a long file conflict although nothing in their code does. These lists are sets: what each side
added is added, what each side took out is taken out. That is all this does.

It makes no list more lenient than the two branches already were: nothing is kept that both sides dropped, and
nothing appears that neither side had. Where both sides changed an entry for the same line of code, both entries
stay, and the lint that runs before a landing decides. When a file can't be read, or the two sides give one
test two different reasons, it leaves the file alone and ends with 1, and git reports an ordinary conflict.

Without `install`, .gitattributes names a merge that git doesn't know, and git merges as it always did.
"""
import json
import pathlib
import subprocess
import sys

DRIVER = "kudos-lists"


def three_way(base, ours, theirs):
    """Sets: what either side added comes in, what either side removed goes."""
    return (ours | theirs) - (base - ours) - (base - theirs)


def lint_baseline(base, ours, theirs):
    def entries(text):
        return {json.dumps(e, sort_keys=True): e for e in json.loads(text or "[]")}
    a, b, c = entries(base), entries(ours), entries(theirs)
    kept = three_way(set(a), set(b), set(c))
    merged = [({**a, **c, **b})[key] for key in kept]

    def place(entry):
        where = entry["violation"]["location"]
        return where.get("file", ""), where.get("line", 0), where.get("character", 0), entry["violation"]["ruleIdentifier"]
    merged.sort(key=place)
    # As SwiftLint writes it: one line, no spaces, every / escaped, no newline at the end.
    return json.dumps(merged, separators=(",", ":"), ensure_ascii=False).replace("/", "\\/")


def test_list(base, ours, theirs):
    def read(text):
        head, tests = [], {}
        for line in text.splitlines():
            if not line.strip():
                continue
            if line.startswith("#"):
                head.append(line)
                continue
            name, _, why = line.strip().partition("  ")
            if name in tests:
                raise ValueError(f"{name} is there twice")
            tests[name] = why.strip()
        return head, tests
    (_, a), (head, b), (_, c) = read(base), read(ours), read(theirs)
    lines = []
    for name in sorted(three_way(set(a), set(b), set(c))):
        mine, yours, was = b.get(name), c.get(name), a.get(name)
        if mine is not None and yours is not None and mine != yours:
            if was != mine and was != yours:
                raise ValueError(f"{name} has two different reasons")
            mine = yours if was == mine else mine
        why = mine if mine is not None else yours
        lines.append(f"{name}  {why}" if why else name)
    return "\n".join(head + lines) + "\n"


def warning_counts(base, ours, theirs):
    a, b, c = (json.loads(text or "{}") for text in (base, ours, theirs))
    merged = {}
    for key in three_way(set(a), set(b), set(c)):
        was, mine, yours = a.get(key, 0), b.get(key, 0), c.get(key, 0)
        # Each side's change to the count is applied once.
        count = mine + yours - was
        if count > 0:
            merged[key] = count
    return json.dumps(dict(sorted(merged.items())), indent=0, ensure_ascii=False) + "\n"


KINDS = {
    ".swiftlint-baseline.json": lint_baseline,
    "Scripts/ci/tests.txt": test_list,
    "Scripts/ci/compiler-warnings.json": warning_counts,
}


def install():
    here = pathlib.Path(__file__).resolve()
    command = f"python3 '{here}' %O %A %B %P"
    subprocess.run(["git", "config", f"merge.{DRIVER}.name", "Kudos lists: sets, not text"], check=True)
    subprocess.run(["git", "config", f"merge.{DRIVER}.driver", command], check=True)
    print(f"git now merges {', '.join(KINDS)} as sets, in this clone and its worktrees.\n"
          f"To undo: git config --remove-section merge.{DRIVER}")
    return 0


def main(arguments):
    if arguments == ["install"]:
        return install()
    if len(arguments) != 4 or arguments[3] not in KINDS:
        print(__doc__, file=sys.stderr)
        return 64
    ancestor, ours, theirs, path = arguments
    try:
        texts = [pathlib.Path(p).read_text() for p in (ancestor, ours, theirs)]
        merged = KINDS[path](*texts)
    except (ValueError, KeyError, TypeError, AttributeError, OSError) as error:
        print(f"{path}: not merged as a list ({error}); resolve it by hand", file=sys.stderr)
        return 1
    pathlib.Path(ours).write_text(merged)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
