#!/usr/bin/env python3
"""Decides which slow jobs a run needs, and writes `mac`, `android`, `release` and `deliver` for the workflow, and with
them `linux_only` and `tested`, the number of the earlier run that tested the app when this one doesn't.

GitHub's Macs are asked for only where they add something to the gate on the owner's Mac, which every change passes
before it lands (docs/CI.md, "Where a check runs"): on the trunk, on a `landing/` branch, on a branch whose name ends
in `-ci`, and for a pull request. Any other push gets the Linux jobs, about a minute. In December 2026 a third of
the attempts at a hosted Mac got none, and a full run took 66 minutes against 8 on the owner's Mac.

The Mac jobs may be left out only when nothing but prose changed since a commit whose whole CI passed. "Since the
last push" would not do: a push that breaks the build and is then replaced by one that edits TASKS.md would show
green without ever having been built. So a push or a pull request is compared with an ancestor that passed; with
none, or when anything about the comparison is unclear, everything runs.

`release` marks the branches a build is handed out from, and pull requests into them. Only those also make the release
builds: GitHub gives an account a handful of hosted Macs at once, and every branch shares them. So on those branches an
ancestor counts only when its run made them too. A feature branch that passed didn't, and merging it must.
"""

import functools
import json
import os
import re
import subprocess
import sys
import urllib.parse

# The last job of ci.yml. A run without it, such as the old lint-only CI, proves nothing, and one that only ran on Linux
# calls it "CI passed (Linux only)".
PASSED_JOB = "CI passed"
RELEASED_JOB = "Release builds"
DELIVERY_JOB = "Installable build"
BUILD_JOB = "Build for iPhone"  # a run that passed without it tested nothing on a Mac, and proves nothing about one
RELEASE = {"main", "claude/kudos-iphone-redesign-74f213"}
# A merge that is tested before it becomes one of those branches' tip: it makes the release builds, and no build is
# handed out from it. Pushing the same commit on to the branch itself then needs no Mac again.
CANDIDATE = re.compile(r"^landing/")
# A branch that asks for the hosted Macs by its name: a worker without a Mac of its own ends its branch in -ci.
ASKS_FOR_MACS = re.compile(r"-ci$")
PROSE = re.compile(
    r"^(?:[^/]+\.md|docs/.*\.(?:md|html|png|jpg|jpeg|txt|css|js|svg)|discussions/.*|Design/.*|site/.*|LICENSE)$"
)
ANDROID = re.compile(r"^android/")
# android/ as it was when Android was put on hold (December 27, 2026). It fails its own checks: one unit test and five
# lint errors. As long as nothing in the folder changes, that is known and the job is left out, or no branch could pass
# without fixing Android first. Any change brings the job back, and then all of it has to pass. When Android has
# passed, take this out.
ANDROID_ON_HOLD = "871dc6b46004c905d7d29d618b5c9b3f195b9764"  # git rev-parse HEAD:android


def sh(*command):
    return subprocess.run(command, check=True, capture_output=True, text=True).stdout


def decide(paths):
    """What a set of changed paths needs: (mac, android)."""
    mac = any(not PROSE.match(p) and not ANDROID.match(p) for p in paths)
    # KudosTests reads the cross-platform backup files that the Android tests keep.
    mac = mac or any(p.startswith("android/app/src/test/resources/cross-platform/") for p in paths)
    return mac, any(ANDROID.match(p) for p in paths)


def is_release(event):
    if event == "pull_request":
        return os.environ["GITHUB_BASE_REF"] in RELEASE
    branch = os.environ["GITHUB_REF"].removeprefix("refs/heads/")
    return branch in RELEASE or bool(CANDIDATE.match(branch))


def gets_macs(branch):
    return branch in RELEASE or bool(CANDIDATE.match(branch) or ASKS_FOR_MACS.search(branch))


def hosted_macs(event):
    """Whether this run may ask GitHub for Macs at all: a pull request, a schedule and a run started by hand always do."""
    return event != "push" or gets_macs(os.environ["GITHUB_REF"].removeprefix("refs/heads/"))


def hands_out(event):
    return event == "push" and os.environ["GITHUB_REF"].removeprefix("refs/heads/") in RELEASE


def finished_runs(repository):
    """This commit's own runs on any branch, this branch's, and the newest of all. The last alone would not do: every
    push to every branch leaves a run, so with many branches at work a green one is out of the newest 100 in a day."""
    branch = os.environ.get("GITHUB_HEAD_REF") or os.environ["GITHUB_REF"].removeprefix("refs/heads/")
    head = sh("git", "rev-parse", "HEAD").strip()
    runs = {}
    for only in (f"&head_sha={head}", f"&branch={urllib.parse.quote(branch, safe='')}", ""):
        # Completed and not only successful ones: a run whose installable build was refused has still passed.
        found = sh("gh", "api", f"repos/{repository}/actions/workflows/ci.yml/runs?status=completed&event=push"
                   f"&per_page=100{only}")
        for run in json.loads(found)["workflow_runs"]:
            runs.setdefault(run["id"], run)
    return runs.values()


def green_ancestors(release, handing_out):
    """An earlier commit whose run did, and passed, every test this one would have to do again, with that run's number,
    and the last commit before this one whose run handed out a build. Two questions: a build that was refused (a new
    advisory, no Mac) says nothing against the tests, and must not send every later note through all of them again.
    And a run that handed out a build may have left its tests to an earlier one.

    For the tests any commit will do that only prose tells from this one. For the build only the last one counts: after a
    change was taken back, the code is that of an earlier build, but the newest one to be had still holds the change."""
    repository = os.environ["GITHUB_REPOSITORY"]
    needed = {PASSED_JOB, BUILD_JOB, RELEASED_JOB} if release else {PASSED_JOB, BUILD_JOB}
    ancestors = sh("git", "rev-list", "--max-count=400", "HEAD").split()
    runs = [run for run in finished_runs(repository)
            if run["head_sha"] in ancestors and gets_macs(run.get("head_branch") or "main")]
    place = {sha: (decide(changed_since(sha))[0], ancestors.index(sha)) for sha in {run["head_sha"] for run in runs}}

    @functools.cache
    def succeeded(run):
        jobs = json.loads(sh("gh", "api", f"repos/{repository}/actions/runs/{run}/jobs?per_page=100"))["jobs"]
        return {job["name"] for job in jobs if job["conclusion"] == "success"}

    def first(jobs, order):
        # Each run is one more question to GitHub, so not without end.
        for run in sorted(runs, key=lambda run: order(place[run["head_sha"]]))[:40]:
            if jobs <= succeeded(run["id"]):
                return run["head_sha"], run["id"]
        return None

    tested = first(needed, lambda place: place)
    delivered = first({PASSED_JOB, DELIVERY_JOB}, lambda place: place[1]) if handing_out else None
    return tested, delivered and delivered[0]


def changed_since(commit):
    # Both sides of a rename count, and so does a deleted file.
    return [p for p in sh("git", "diff", "--name-only", "--no-renames", "-z", commit, "HEAD").split("\0") if p]


def android_is_on_hold():
    try:
        return sh("git", "rev-parse", "HEAD:android").strip() == ANDROID_ON_HOLD
    except subprocess.CalledProcessError:
        return False


def main():
    event = os.environ["GITHUB_EVENT_NAME"]
    release = is_release(event)
    if not hosted_macs(event):
        _, android = decide(changed_since_trunk())
        if android and android_is_on_hold():
            android = False
        print("::notice::Linux only: no test of the app ran here. That happens on the owner's Mac before a landing (docs/CI.md, "
              "\"Where a check runs\"). GitHub's Macs run on the trunk, on landing/ and on a branch whose name ends in -ci.")
        write(mac=False, android=android, release=False, deliver=False, linux_only=True, tested="")
        return 0
    deliver = hands_out(event)
    try:
        tested, delivered = green_ancestors(release, deliver) if event in ("push", "pull_request") else (None, None)
        base, earlier_run = tested or (None, "")
        paths = changed_since(base) if base else None
        # Handed out already, and only prose since: nothing new to hand out.
        if deliver and delivered and not decide(changed_since(delivered))[0]:
            deliver = False
    except (subprocess.CalledProcessError, KeyError, ValueError) as error:
        print(f"::warning::couldn't compare with an earlier commit, so everything runs ({error})")
        paths = None
    if paths is None:
        mac, android = True, True
        print("Nothing to compare with: everything runs")
    else:
        mac, android = decide(paths)
        print(f"{len(paths)} files differ from {base[:9]}, which passed: Mac jobs {'run' if mac else 'are not needed'}, "
              f"Android {'runs' if android else 'is not needed'}")
    if android and android_is_on_hold():
        android = False
        print("::notice::Android is on hold and wasn't checked: its folder is as it was on December 27, 2026, when one "
              "test and lint failed there (docs/CI.md)")
    print("A build can be handed out from here, so the apps are also built as they are released" if release and mac else
          "No release builds for this push")
    write(mac=mac, android=android, release=release and mac, deliver=deliver, linux_only=False,
          tested="" if mac else earlier_run)
    return 0


def changed_since_trunk():
    """What a branch changed, as far as that can be told without asking GitHub. Unknown means everything."""
    for trunk in sorted(RELEASE):  # the redesign branch first: main is from August
        try:
            return changed_since(sh("git", "merge-base", "HEAD", f"origin/{trunk}").strip())
        except subprocess.CalledProcessError:
            continue
    return ["android/unknown"]


def write(**outputs):
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        out.write("".join(f"{name}={str(value).lower()}\n" for name, value in outputs.items()))


if __name__ == "__main__":
    sys.exit(main())
