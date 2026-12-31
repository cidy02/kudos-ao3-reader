#!/usr/bin/env python3
"""What earlier attempts of this run failed at, in the log and in the run's summary.

A job that got no Mac ran no step, and running it again is what "Re-run failed jobs" is for. One that ran and failed is
another matter: when it passes the next time, a test fails now and then, and that has to be repaired.
"""

import json
import os
import subprocess


def failures(jobs):
    """The jobs of one attempt that ran and failed, each with the step where it did."""
    for job in jobs:
        steps = [step["name"] for step in job.get("steps") or [] if step.get("conclusion") == "failure"]
        if job.get("conclusion") in ("failure", "timed_out") and steps and not job["name"].startswith("CI passed"):
            yield f"attempt {job['run_attempt']}: {job['name']} failed at \"{steps[0]}\""


def main():
    run = f"repos/{os.environ['GITHUB_REPOSITORY']}/actions/runs/{os.environ['GITHUB_RUN_ID']}"
    found = []
    try:
        for attempt in range(1, int(os.environ["GITHUB_RUN_ATTEMPT"])):
            answer = subprocess.run(["gh", "api", f"{run}/attempts/{attempt}/jobs?per_page=100"],
                                    check=True, capture_output=True, text=True).stdout
            found += failures(json.loads(answer)["jobs"])
    except (subprocess.CalledProcessError, ValueError, KeyError) as error:
        print(f"::warning::the earlier attempts of this run can't be read ({type(error).__name__})")
    found = list(dict.fromkeys(found))
    for line in found:
        print(f"::warning::{line}")
    text = "### Failed in an earlier attempt, and not for want of a Mac\n\n" if found else "No earlier attempt of this run failed at more than getting a Mac\n"
    text += "".join(f"- {line}\n" for line in found)
    print(text)
    if found and (path := os.environ.get("GITHUB_STEP_SUMMARY")):
        with open(path, "a") as out:
            out.write(text + "\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
