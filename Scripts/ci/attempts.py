#!/usr/bin/env python3
"""What earlier attempts of this run failed at, in the log and in the run's summary.

A job that got no Mac ran no step, and running it again is what "Re-run failed jobs" is for. One that ran and failed, or
was stopped in the middle of a step because its time was up, is another matter: when it passes the next time, a test
fails now and then, and that has to be repaired. This only tells. It never fails the run.
"""

import json
import os
import subprocess


def failures(jobs):
    """The jobs of one attempt that ran and failed or were stopped, each with the steps where that was."""
    for job in jobs:
        for conclusion, what in (("failure", "failed at"), ("cancelled", "was stopped in")):
            steps = [f'"{step["name"]}"' for step in job.get("steps") or [] if step.get("conclusion") == conclusion]
            if steps and job.get("conclusion") != "success" and not job["name"].startswith("CI passed"):
                yield f"attempt {job['run_attempt']}: {job['name']} {what} {', '.join(steps)}"


def main():
    run = f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{os.environ['GITHUB_RUN_ID']}"
    found, unread = [], ""
    try:
        for attempt in range(1, int(os.environ["GITHUB_RUN_ATTEMPT"])):
            answer = subprocess.run(["gh", "api", f"{run}/attempts/{attempt}/jobs?per_page=100"],
                                    check=True, capture_output=True, text=True, timeout=60).stdout
            found += failures(json.loads(answer)["jobs"])
    except Exception as error:  # whatever it is, the result of the run doesn't hang on it
        unread = f"The earlier attempts of this run can't be read ({type(error).__name__})"
        print(f"::warning::{unread}")
    found = list(dict.fromkeys(found))
    for line in found:
        print(f"::warning::{line}")
    if not found and not unread:
        print("No earlier attempt of this run failed at more than getting a Mac")
    text = "### Failed in an earlier attempt, and not for want of a Mac\n\n" + "".join(f"- {line}\n" for line in found)
    if found and (path := os.environ.get("GITHUB_STEP_SUMMARY")):
        with open(path, "a") as out:
            out.write(text + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
