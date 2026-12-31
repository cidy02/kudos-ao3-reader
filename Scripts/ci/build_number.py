#!/usr/bin/env python3
"""The build number of a commit, by one rule on GitHub and on the owner's Mac: python3 Scripts/ci/build_number.py

On the trunk it is the count of commits, as it was before, so numbers already handed out stay in line. A commit that
is not on the trunk yet (a build for the owner's phone that holds work not yet public, or a branch) gets the number
of the trunk commit it stands on, a dot, and how many commits it is ahead: 3712.41. So a build from the trunk and a
build from a branch never share a number, the next landing is always higher than every build before it, and a number
without a dot is always the trunk's. `main` has one with a dot as soon as it holds a merge that the trunk doesn't.

The trunk is origin/<TRUNK> as this clone last saw it, so fetch first: a clone that is behind gives a trunk commit a dot,
and a merge that is built before it is pushed has one too. In a clone that doesn't have the trunk, the count of commits
is all there is to say, and a word on stderr. Before January 2027 a branch's build had the plain count, which is higher
than what it gets now (4202, now 4064.138): compare commits, not numbers, with a build from then.
"""
import subprocess
import sys

TRUNK = "claude/kudos-iphone-redesign-74f213"


def git(*arguments, cwd=None):
    return subprocess.run(["git", *arguments], check=True, capture_output=True, text=True, cwd=cwd).stdout.strip()


def number(commit="HEAD", trunk=f"origin/{TRUNK}", cwd=None):
    if git("rev-parse", "--is-shallow-repository", cwd=cwd) != "false":
        raise SystemExit("the build number needs the whole history")
    try:
        base = git("merge-base", commit, trunk, cwd=cwd)
    except subprocess.CalledProcessError:
        print(f"{trunk} isn't in this clone, so the build number is only the count of commits", file=sys.stderr)
        return git("rev-list", "--count", commit, cwd=cwd)
    on_trunk = git("rev-list", "--count", base, cwd=cwd)
    ahead = git("rev-list", "--count", f"{base}..{commit}", cwd=cwd)
    return on_trunk if ahead == "0" else f"{on_trunk}.{ahead}"


if __name__ == "__main__":
    print(number(*sys.argv[1:3]))
