#!/usr/bin/env python3
"""What the tests did, read from Xcode's own records and never from its closing line.

  results.py collect   read one test job's result bundle into a small JSON file
  results.py verify    hold every job's file against the list of tests that exist

Why it's this strict: a test process that crashes takes every test after it with it, and Xcode
can still end with a cheerful line (2,190 of 4,320 tests once ran in a "finished" gate). So
`verify` starts from the list of tests that exist and fails for each one that has no result.

A run passes only if all of this holds:
  - every job that should have run tests delivered a file, for this commit;
  - the build holds exactly the tests that Scripts/ci/tests.txt names, and every one of them ran;
  - every one passed; one that was skipped, or failed as a "known issue", is in Scripts/ci/skips-allowed.txt;
  - the test process never crashed, and xcodebuild itself ended well.
"""

import argparse
import json
import pathlib
import re
import sys

import test_list

PASSED = "Passed"
# Neither proves anything about the app, so each needs its reason in skips-allowed.txt. The reason of a known issue
# begins with KNOWN: otherwise its test could be switched off unnoticed.
EXCUSED = {"Skipped": "skipped", "Expected Failure": "failed as a known issue"}
KNOWN = "known issue: "
CRASHED = re.compile(
    r"Restarting after unexpected exit|crashed with signal|Test crashed|"
    r"The test runner (?:crashed|exited|hung|timed out)|Failed to open the store"
)
# What a Swift program or the system says just before it stops. The Mac's own report often leaves it out.
LAST_WORDS = re.compile(r"\bFatal error\b|Terminating app due to")


def fail(message):
    print(f"::error::{message}")


def case_id(bundle, node):
    identifier = node.get("nodeIdentifier") or node.get("name") or ""
    return f"{bundle}/{identifier}"


def texts(node, kinds):
    """Every message under a test: with arguments, they sit a level or two down."""
    found = []
    for child in node.get("children") or []:
        if child.get("nodeType") in kinds:
            found.append((child.get("name") or "").strip())
        found.extend(texts(child, kinds))
    return found


def badness(entry):
    return 0 if entry["result"] == PASSED else 1 if entry["result"] in EXCUSED else 2


def walk(node, bundle, tests):
    kind = node.get("nodeType") or ""
    if kind.endswith("test bundle"):
        bundle = (node.get("name") or "").removesuffix(".xctest")
    if kind == "Test Case":
        key = case_id(bundle, node)
        entry = {
            "result": node.get("result") or "unknown",
            "seconds": round(node.get("durationInSeconds") or 0, 3),
        }
        if entry["result"] == "Skipped":
            entry["why"] = "; ".join(texts(node, {"Skip Message", "Runtime Warning", "Test Value"}))[:300]
        elif entry["result"] != PASSED:
            entry["why"] = " | ".join(texts(node, {"Failure Message"}))[:1500]
        # The same test recorded twice (a repetition, or two devices) counts as its worst result.
        earlier = tests.get(key)
        if earlier is None or badness(entry) > badness(earlier):
            tests[key] = entry
        return
    for child in node.get("children") or []:
        walk(child, bundle, tests)


def read_tests(document):
    tests = {}
    for node in document.get("testNodes") or []:
        walk(node, "", tests)
    return tests


def listed_tests(document):
    """The identifiers in `xcodebuild -enumerate-tests` JSON (flat style)."""
    found = set()
    for value in document.get("values") or []:
        for key in ("enabledTests", "disabledTests"):
            for test in value.get(key) or []:
                found.add(test["identifier"])
    return found


def crash_story(text):
    """Why a program stopped and where, from the report that the Mac writes about it."""
    report = json.loads(text.split("\n", 1)[1])
    images = report.get("usedImages") or []

    def place(frame):
        image = images[frame["imageIndex"]].get("name") if frame.get("imageIndex", -1) in range(len(images)) else None
        return f"    {image or '?'}  {frame.get('symbol') or hex(frame.get('imageOffset', 0))}"

    exception = report.get("exception") or {}
    why = [exception.get("type"), exception.get("subtype"), (report.get("termination") or {}).get("indicator")]
    why += [line for lines in (report.get("asi") or {}).values() for line in lines]
    threads = report.get("threads") or []
    stopped = report.get("faultingThread", 0)
    frames = report.get("lastExceptionBacktrace") or threads[stopped]["frames"]
    return "\n".join([". ".join(str(part) for part in why if part)] + [place(frame) for frame in frames[:30]])


def tell_crashes(folder, log):
    """For whoever reads the log: the app's own last words, and the newest three reports of the Mac."""
    said = [line.strip()[:500] for line in log.splitlines() if LAST_WORDS.search(line)]
    told = list(dict.fromkeys(said))[:10]
    newest = sorted(((path.stat().st_mtime, path) for path in folder.glob("Kudos*.ips") if path.is_file()), reverse=True)
    for _, path in newest[:3]:
        try:
            told.append(f"{path.name}: {crash_story(path.read_text(errors='replace'))}")
        except Exception as error:  # whatever is odd about a report, the rest of the results still has to be told
            told.append(f"{path.name} can't be read: {type(error).__name__}")
    for text in told:
        # GitHub takes a line that begins with one of these for a command.
        print(re.sub(r"(?m)^\s*::|##\[", " ", text))


def collect(args):
    tests = read_tests(json.loads(pathlib.Path(args.tests).read_text()))
    log = pathlib.Path(args.log).read_text(errors="replace")
    crashes = sorted({line.strip()[:300] for line in log.splitlines() if CRASHED.search(line)})
    report = {
        "job": args.job,
        "commit": args.commit,
        "xcodebuild": args.exit,
        "crashes": crashes,
        "tests": tests,
    }
    if args.listed:
        report["listed"] = sorted(listed_tests(json.loads(pathlib.Path(args.listed).read_text())))
    pathlib.Path(args.out).write_text(json.dumps(report, indent=1))

    bad = {k: v for k, v in tests.items() if badness(v) == 2}
    excused = [k for k, v in tests.items() if badness(v) == 1]
    seconds = sum(v["seconds"] for v in tests.values())
    print(f"{args.job}: {len(tests)} tests ran, {len(bad)} failed, {len(excused)} skipped or known to fail, "
          f"{seconds:.0f} s of tests")
    for key, entry in sorted(bad.items()):
        fail(f"{key}: {entry['result']}. {entry.get('why', '')}".replace("\n", " "))
    for line in crashes:
        fail(f"the test process stopped: {line}")
    if crashes:
        tell_crashes(pathlib.Path(args.crash_reports), log)
    if not tests:
        fail(f"{args.job} ran no tests at all")
    if args.exit != 0 and not bad:
        fail(f"xcodebuild ended with {args.exit} although no test is marked as failed")
    return 1 if bad or crashes or not tests or args.exit != 0 else 0


def allowed_skips(path):
    allowed = {}
    for number, line in enumerate(pathlib.Path(path).read_text().splitlines(), 1):
        line = line.strip()
        if not line or line.startswith("#"):
            continue
        name, _, why = line.partition("  ")
        if not why.strip():
            raise SystemExit(f"{path}:{number}: give the reason after the test's name and two spaces")
        allowed[name] = why.strip()
    return allowed


def verify(args):
    problems = []
    reports = {}
    for path in sorted(pathlib.Path(args.reports).rglob("results-*.json")):
        report = json.loads(path.read_text())
        if report["job"] in reports:
            problems.append(f"two results for the job {report['job']}")
        reports[report["job"]] = report

    for job in args.jobs:
        if job not in reports:
            problems.append(f"the job {job} left no results")
    for job, report in reports.items():
        if job not in args.jobs:
            problems.append(f"results from a job nobody expected: {job}")
        if report["commit"] != args.commit:
            problems.append(f"{job} tested {report['commit']}, not {args.commit}")
        if report["xcodebuild"] != 0:
            problems.append(f"{job}: xcodebuild ended with {report['xcodebuild']}")
        problems.extend(f"{job}: the test process stopped: {line}" for line in report["crashes"])

    listed = set()
    for report in reports.values():
        listed |= set(report.get("listed") or [])
    if not listed:
        problems.append("no job listed the tests that exist")

    ran = {}
    for job, report in reports.items():
        for key, entry in report["tests"].items():
            if key in ran:
                problems.append(f"{key} ran in {ran[key][0]} and in {job}")
            ran[key] = (job, entry)

    allowed = allowed_skips(args.skips)
    named = test_list.read(args.list)
    built = {key for key, why in named.items() if not why}
    differences = [f"{key} is in {args.list}, and the build doesn't have it. Is it behind an #if that doesn't hold?"
                   for key in sorted(built - listed)]
    differences += [f"{key} is built now, although {args.list} gives a reason why it isn't"
                    for key in sorted((listed & named.keys()) - built)]
    differences += [f"{key} isn't in {args.list}: run Scripts/ci/test_list.py write"
                    for key in sorted(listed - named.keys())]
    problems.extend(differences[:60])
    if len(differences) > 60:
        problems.append(f"... and {len(differences) - 60} more differences between the list and the build")
    missing = sorted(listed - set(ran))
    problems.extend(f"never ran: {key}" for key in missing[:60])
    if len(missing) > 60:
        problems.append(f"... and {len(missing) - 60} more never ran")
    problems.extend(f"ran but isn't in the list of tests: {key}" for key in sorted(set(ran) - listed)[:20])

    excused = 0
    for key, (_, entry) in sorted(ran.items()):
        if entry["result"] == PASSED:
            if key in allowed:
                problems.append(f"{key} passes now: take it out of {args.skips}, so it can't be skipped unnoticed")
        elif entry["result"] in EXCUSED:
            excused += 1
            if key not in allowed or allowed[key].startswith(KNOWN) != (entry["result"] == "Expected Failure"):
                problems.append(f"{EXCUSED[entry['result']]} without being allowed to: {key} ({entry.get('why', '')})")
        else:
            problems.append(f"{entry['result']}: {key}. {entry.get('why', '')}".replace("\n", " "))
    for key in sorted(set(allowed) - listed):
        problems.append(f"{args.skips} names a test that doesn't exist: {key}")

    passed = sum(1 for _, e in ran.values() if e["result"] == PASSED)
    print(f"{len(listed)} tests exist ({len(built)} should), {len(ran)} ran: {passed} passed, "
          f"{excused} skipped or known to fail")
    slowest = sorted(ran.items(), key=lambda item: -item[1][1]["seconds"])[:15]
    print("Slowest: " + ", ".join(f"{k.split('/', 1)[1]} {e['seconds']:.0f} s" for k, (_, e) in slowest))
    for problem in problems:
        fail(problem)
    if args.summary:
        with open(args.summary, "a") as out:
            out.write(f"### Tests\n\n| Exist | Ran | Passed | Skipped or known to fail | Problems |\n|---|---|---|---|---|\n")
            out.write(f"| {len(listed)} | {len(ran)} | {passed} | {excused} | {len(problems)} |\n\n")
            for problem in problems[:100]:
                out.write(f"- {problem}\n")
    return 1 if problems else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    commands = parser.add_subparsers(dest="command", required=True)
    one = commands.add_parser("collect")
    one.add_argument("--job", required=True)
    one.add_argument("--commit", required=True)
    one.add_argument("--tests", required=True, help="xcresulttool get test-results tests")
    one.add_argument("--log", required=True)
    one.add_argument("--crash-reports", default=str(pathlib.Path.home() / "Library/Logs/DiagnosticReports"))
    one.add_argument("--exit", type=int, required=True, help="xcodebuild's exit status")
    one.add_argument("--listed", help="xcodebuild -enumerate-tests, flat JSON")
    one.add_argument("--out", required=True)
    every = commands.add_parser("verify")
    every.add_argument("--reports", required=True)
    every.add_argument("--jobs", nargs="+", required=True)
    every.add_argument("--commit", required=True)
    every.add_argument("--skips", default="Scripts/ci/skips-allowed.txt")
    every.add_argument("--list", default=test_list.LIST)
    every.add_argument("--summary")
    args = parser.parse_args()
    return collect(args) if args.command == "collect" else verify(args)


if __name__ == "__main__":
    sys.exit(main())
