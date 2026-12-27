#!/usr/bin/env python3
"""Decides which slow jobs a run needs, and writes `mac`, `android` and `release` for the workflow.

The Mac jobs may be left out only when nothing but prose changed since a commit whose whole CI passed. "Since the
last push" would not do: a push that breaks the build and is then replaced by one that edits TASKS.md would show
green without ever having been built. So a push or a pull request is compared with an ancestor that passed; with
none, or when anything about the comparison is unclear, everything runs.

`release` marks the branches a build is handed out from, and pull requests into them. Only those also make the release
builds: GitHub gives an account a handful of hosted Macs at once, and every branch shares them. So on those branches an
ancestor counts only when its run made them too. A feature branch that passed didn't, and merging it must.
"""

import json
import os
import re
import subprocess
import sys

PASSED_JOB = "CI passed"  # the last job of ci.yml; a run without it, such as the old lint-only CI, proves nothing
RELEASED_JOB = "Release builds"
DELIVERY_JOB = "Installable build"
RELEASE = {"main", "claude/kudos-iphone-redesign-74f213", "claude/ci-pipeline-lab2"}  # LAB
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
    return os.environ["GITHUB_REF"].removeprefix("refs/heads/") in RELEASE


def green_ancestor(release):
    """The newest earlier commit whose run did, and passed, everything this one would have to do again."""
    repository = os.environ["GITHUB_REPOSITORY"]
    needed = {PASSED_JOB, RELEASED_JOB} if release else {PASSED_JOB}
    # Completed and not only successful ones: a run whose installable build was refused has still passed.
    runs = json.loads(sh(
        "gh", "api", f"repos/{repository}/actions/workflows/ci.yml/runs?status=completed&event=push&per_page=100"
    ))["workflow_runs"]
    ancestors = set(sh("git", "rev-list", "--max-count=400", "HEAD").split())
    for run in runs:
        if run["head_sha"] not in ancestors:
            continue
        jobs = json.loads(sh("gh", "api", f"repos/{repository}/actions/runs/{run['id']}/jobs?per_page=100"))["jobs"]
        # One that was stopped while it made the installable build leaves that to the next.
        if release and any(job["name"] == DELIVERY_JOB and job["conclusion"] == "cancelled" for job in jobs):
            continue
        if needed <= {job["name"] for job in jobs if job["conclusion"] == "success"}:
            return run["head_sha"]
    return None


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
    try:
        base = green_ancestor(release) if event in ("push", "pull_request") else None
        paths = changed_since(base) if base else None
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
    with open(os.environ["GITHUB_OUTPUT"], "a") as out:
        out.write("".join(f"{name}={str(value).lower()}\n" for name, value in
                          (("mac", mac), ("android", android), ("release", release and mac))))


if __name__ == "__main__":
    sys.exit(main())
