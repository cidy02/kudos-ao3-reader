#!/usr/bin/env python3
"""The last word on a run: passes only if every job that had to run did, and succeeded.

GitHub counts a skipped job as fine and lets later jobs decide for themselves, so nothing here is taken for
granted: each job is named, and one that was skipped, cancelled or never mentioned fails the run, unless the plan
(plan.py) said that this push needs no such job.

Reads NEEDS (`toJSON(needs)`) and writes a table to the run's summary. The jobs that must be there are listed
below and not taken from NEEDS, so a job dropped from the workflow's `needs` list is noticed too.
"""

import json
import os
import re
import sys

ALWAYS = ["plan", "checks", "dependencies", "mail-core", "editor-core"]
# By the plan's word for them.
PLANNED = {"mac": ["build", "warnings", "test", "integration"], "release": ["mac-app"], "android": ["android"]}


def judge(needs):
    problems, rows = [], []
    plan = (needs.get("plan") or {}).get("outputs") or {}
    wanted = {name: True for name in ALWAYS}
    for group, names in PLANNED.items():
        value = plan.get(group)
        if value not in ("true", "false"):
            problems.append(f"the plan doesn't say whether the {group} jobs are needed")
        # Anything but a plain "false" means that the jobs have to be there.
        wanted.update({name: value != "false" for name in names})
    for name, needed in wanted.items():
        result = (needs.get(name) or {}).get("result", "missing")
        rows.append((name, result if needed or result != "skipped" else "not needed"))
        if result == "success" or (result == "skipped" and not needed):
            continue
        problems.append(f"{name}: {result}")
    for name in sorted(set(needs) - set(wanted)):
        problems.append(f"{name} isn't in gate.py's lists")
    return problems, rows


def main():
    problems, rows = judge(json.loads(os.environ["NEEDS"]))
    text = "### Jobs\n\n| Job | Result |\n|---|---|\n" + "".join(f"| {n} | {r} |\n" for n, r in rows)
    print(text)
    if path := os.environ.get("GITHUB_STEP_SUMMARY"):
        with open(path, "a") as out:
            out.write(text + "\n")
    for problem in problems:
        print(f"::error::{problem}")
    print("CI did not pass" if problems else "Every job that had to run passed")
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
