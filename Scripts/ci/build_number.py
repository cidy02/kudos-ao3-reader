#!/usr/bin/env python3
"""The one build number of a commit, the same on GitHub and on the owner's Mac: python3 Scripts/ci/build_number.py

On the trunk it is the count of commits, as it was before, so numbers already handed out stay in line. A commit that
is not on the trunk yet (a build for the owner's phone that holds work not yet public, or a branch) gets the number
of the trunk commit it stands on, a dot, and how many commits it is ahead: 3712.41. So a build from the trunk and a
build from a branch never share a number, the next landing is always higher than every build before it, and a number
without a dot is always the trunk's. `main` has one with a dot as soon as it holds a merge that the trunk doesn't.

The trunk is origin/<TRUNK>; in a clone that doesn't have it, the count of commits is all there is to say.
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
        return git("rev-list", "--count", commit, cwd=cwd)
    on_trunk = git("rev-list", "--count", base, cwd=cwd)
    ahead = git("rev-list", "--count", f"{base}..{commit}", cwd=cwd)
    return on_trunk if ahead == "0" else f"{on_trunk}.{ahead}"


if __name__ == "__main__":
    print(number(*sys.argv[1:3]))
