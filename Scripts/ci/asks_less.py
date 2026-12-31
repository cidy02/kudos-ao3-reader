#!/usr/bin/env python3
"""What this commit lets CI ask less than an earlier commit did: python3 Scripts/ci/asks_less.py <earlier commit> [--fail]

Every list that excuses something is a file in the same change as the thing it excuses. This compares them with the
earlier commit and says each loosening in plain words, in the log and in the run's summary. With --fail it ends with 1.
"""
import json, os, re, subprocess, sys

def old(commit, path):
    done = subprocess.run(["git", "show", f"{commit}:{path}"], capture_output=True, text=True)
    return done.stdout if done.returncode == 0 else ""

def new(path):
    try:
        return open(path).read()
    except FileNotFoundError:
        return ""

def lines(text):
    return {l.strip() for l in text.splitlines() if l.strip() and not l.lstrip().startswith("#")}

def names(text, with_reason=None):
    found = set()
    for line in lines(text):
        name, _, why = line.partition("  ")
        if with_reason is None or bool(why.strip()) == with_reason:
            found.add(name)
    return found

def count(text):  # a JSON list (SwiftLint: only what would fail the run) or {text: count} (compiler warnings)
    data = json.loads(text) if text.strip() else []
    if isinstance(data, dict):
        return sum(data.values())
    return sum((entry.get("violation", entry).get("severity", "error")).lower() == "error" for entry in data)

def main():
    base, said = sys.argv[1], []
    a, b = old(base, "Scripts/ci/tests.txt"), new("Scripts/ci/tests.txt")
    if a:  # before the list existed there is nothing to compare
        if gone := sorted(names(a) - names(b)):
            said.append(f"{len(gone)} tests are gone: " + ", ".join(gone[:8]) + (" ..." if len(gone) > 8 else ""))
        if off := sorted((names(b, True) - names(a, True)) & names(a)):
            said.append(f"{len(off)} tests are no longer built: " + ", ".join(off[:8]))
    if more := sorted(names(new("Scripts/ci/skips-allowed.txt")) - names(old(base, "Scripts/ci/skips-allowed.txt"))):
        said.append(f"{len(more)} more tests may be skipped or fail as a known issue: " + ", ".join(more[:8]))
    for path, what in ((".swiftlint-baseline.json", "lint errors"), ("Scripts/ci/compiler-warnings.json", "compiler warnings")):
        was, now = count(old(base, path)), count(new(path))
        if old(base, path) and now > was:
            said.append(f"{now - was} more known {what} ({was} before, {now} now)")
    for path, ids in (("osv-scanner.toml", r"(?:GHSA|RUSTSEC|CVE)-[\w-]+"), ("kudos-mail-core/deny.toml", r"(?:GHSA|RUSTSEC|CVE)-[\w-]+|\"[^\"]+\""),
                      (".gitleaks.toml", r"\S.*"), ("Scripts/checks/dependency-licences/licences.txt", r"\S.*")):
        was, now = old(base, path), new(path)
        found = lambda text: {m.strip() for line in lines(text) for m in re.findall(ids, line)}
        if was and (added := sorted(found(now) - found(was))):
            said.append(f"{path} excuses {len(added)} more: " + "; ".join(x[:60] for x in added[:5]))
    changed = subprocess.run(["git", "diff", "--name-only", base, "HEAD", "--", ".github", "Scripts/ci", "Scripts/checks"],
                             capture_output=True, text=True).stdout.split()
    judges = [p for p in changed if not p.endswith((".txt", ".json"))]
    if judges:
        said.append(f"the pipeline itself changed ({len(judges)} files): " + ", ".join(judges[:6]))
    text = "### This change makes CI ask for less\n\n" + "".join(f"- {s}\n" for s in said) if said else "CI asks for as much as before\n"
    print(text)
    if said and os.environ.get("GITHUB_STEP_SUMMARY"):
        open(os.environ["GITHUB_STEP_SUMMARY"], "a").write(text + "\n")
    for s in said:
        print(f"::warning::CI asks for less: {s}")
    return 1 if said and "--fail" in sys.argv else 0

if __name__ == "__main__":
    sys.exit(main())
