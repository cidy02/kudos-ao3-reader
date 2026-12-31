#!/usr/bin/env python3
"""Merges the three lists that every branch touches, so that two branches no longer conflict in them.

    python3 Scripts/ci/merge_lists.py <ancestor> <ours> <theirs> <path>      (git calls it; the result goes into <ours>)
    python3 Scripts/ci/merge_lists.py install                               (once per clone: tells git about it)

.swiftlint-baseline.json is one line of 361 KB, Scripts/ci/tests.txt gets a line for every new test and
Scripts/ci/compiler-warnings.json a count per warning. Git merges them as text, so two branches that both add a
test or lengthen a long file conflict although nothing in their code does. These lists are sets: what each side
added is added, what each side took out is taken out. That is all this does.

No list gets room for a mistake that neither branch had. SwiftLint and compiler_warnings.py count how often a mistake
is excused, wherever in the file it is, so the counts are merged: when both sides added the same one, or moved it to
another line, it isn't added twice. When a file can't be read, or the two sides give one test two different reasons,
git reports a conflict, and the file is as git's own merge leaves it.

Without `install`, .gitattributes names a merge that git doesn't know, and git merges as it always did. GitHub's own
merge doesn't know it either. `install` puts a copy of this script beside git's own files, so that a merge runs this
version and not the one of whatever branch is checked out, and names the three lists there too, for branches from
before .gitattributes. Run it again when this file changes.
"""
import collections
import json
import pathlib
import shutil
import subprocess
import sys

DRIVER = "kudos-lists"


def three_way(base, ours, theirs):
    """Sets: what either side added comes in, what either side removed goes."""
    return (ours | theirs) - (base - ours) - (base - theirs)


def merged_count(was, mine, yours):
    """Two changes the same way may well be the same change, so only the larger one counts."""
    if mine > was and yours > was:
        return max(mine, yours)
    if mine < was and yours < was:
        return min(mine, yours)
    return max(0, mine + yours - was)


def lint_baseline(base, ours, theirs):
    def entries(text):
        found = collections.defaultdict(list)
        for e in json.loads(text or "[]"):
            violation = e["violation"]
            found[(violation["location"].get("file"), violation["ruleIdentifier"], violation.get("reason"), e.get("text"))].append(e)
        return found
    a, b, c = entries(base), entries(ours), entries(theirs)
    merged = []
    for key in b.keys() | c.keys():
        # Which of the entries stay says only where the mistake was once: the count is what excuses it.
        count = merged_count(len(a.get(key, [])), len(b.get(key, [])), len(c.get(key, [])))
        both = b.get(key, []) + [e for e in c.get(key, []) if e not in b.get(key, [])]
        merged += both[:count]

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
    (was_head, a), (head, b), (their_head, c) = read(base), read(ours), read(theirs)
    if head != their_head and was_head not in (head, their_head):
        raise ValueError("the comment above the list was changed on both sides")
    head = their_head if head == was_head else head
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
        count = merged_count(a.get(key, 0), b.get(key, 0), c.get(key, 0))
        if count > 0:
            merged[key] = count
    return json.dumps(dict(sorted(merged.items())), indent=0, ensure_ascii=False) + "\n"


KINDS = {
    ".swiftlint-baseline.json": lint_baseline,
    "Scripts/ci/tests.txt": test_list,
    "Scripts/ci/compiler-warnings.json": warning_counts,
}


def install():
    common = subprocess.run(["git", "rev-parse", "--path-format=absolute", "--git-common-dir"],
                            check=True, capture_output=True, text=True).stdout.strip()
    copy = pathlib.Path(common) / "kudos-merge-lists.py"
    shutil.copyfile(pathlib.Path(__file__).resolve(), copy)
    # Asked for at each merge, so that it is still found after the clone was moved.
    command = f'python3 "$(git rev-parse --git-common-dir)/{copy.name}" %O %A %B %P'
    attributes = pathlib.Path(common) / "info" / "attributes"
    known = attributes.read_text() if attributes.exists() else ""
    attributes.parent.mkdir(exist_ok=True)
    attributes.write_text(known + "".join(f"{path} merge={DRIVER}\n" for path in KINDS if f"{path} merge={DRIVER}\n" not in known))
    subprocess.run(["git", "config", f"merge.{DRIVER}.name", "Kudos lists: sets, not text"], check=True)
    subprocess.run(["git", "config", f"merge.{DRIVER}.driver", command], check=True)
    print(f"git now merges {', '.join(KINDS)} as sets, in this clone and its worktrees.\n"
          f"To undo: git config --remove-section merge.{DRIVER}, and take the lines with {DRIVER} out of {attributes}")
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
        print(f"{path}: not merged as a list ({error}); look at it by hand, also where it has no marks", file=sys.stderr)
        # As git does it: the marks go into the file, so nobody takes one side for the whole.
        subprocess.run(["git", "merge-file", "-L", "ours", "-L", "base", "-L", "theirs", ours, ancestor, theirs],
                       check=False)
        return 1
    pathlib.Path(ours).write_text(merged)
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
