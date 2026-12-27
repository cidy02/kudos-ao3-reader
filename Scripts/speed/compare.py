#!/usr/bin/env python3
"""Compares speed runs of two or more builds. The first build named is the one the others are held against.

    compare.py OUT NAME [NAME ...]        reads OUT/NAME/ROUND/times.json, check.txt and the pictures

How a difference earns the words "faster" or "slower":
  1. The rounds separate: a Mann-Whitney rank test puts the odds of chance under 1 in 100. That takes 5 rounds.
  2. It is at least 10%, and at least what a person or the battery could notice (FIGURES has the smallest step).
  3. It is half as big again as the machine's own wobble: the difference between two runs of one build under two
     names, when there is such a pair.
Everything else is printed as "no clear change".

No figure is judged for a build that lost a round, was still catching up on upkeep, saved something else, or did
something else in a step than the baseline: a build that does less work also looks quick. The exit code is 2 then.
"""
import json
import math
import re
import statistics
import struct
import sys
import zlib
from itertools import combinations
from pathlib import Path

FIGURES = [
    ("done", "finished after", "ms", 15),
    ("wait", "answers again after", "ms", 15),
    ("longest", "longest freeze", "ms", 15),
    ("mainCPU", "main thread work", "ms", 15),
    ("allCPU", "all threads' work", "ms", 15),
    ("hitch", "late frames", "ms/s", 3),
    ("frameCPU", "work per frame", "ms", 0.5),
    ("typicalFrame", "usual frame", "ms", 1),
    ("letterWorst", "slowest letter", "ms", 15),
    ("memory", "memory", "MB", 10),
]
FLOOR_SHARE, ENOUGH_ROUNDS = 0.10, 5
# While scrolling, a quicker build draws more frames in the same seconds, so these can't show it.
NOT_FOR_SCROLLING = ("done", "wait", "mainCPU", "allCPU")


def load(out, name):
    runs = []
    for folder in sorted((out / name).iterdir(), key=lambda p: p.name.zfill(4)):
        file = folder / "times.json"
        if not file.is_file():
            continue
        report = json.loads(file.read_text())
        for step in report["steps"]:
            if step.get("letters"):
                step["letterWorst"] = max(step["letters"])
        report["folder"] = folder
        # A step that never came to rest ends at an arbitrary moment, and what it had left falls to the next one.
        order = [step["name"] for step in report["steps"]]
        report["spoiled"] = {name for index, step in enumerate(report["steps"]) if not step["settled"]
                             for name in order[index:index + 2] if name not in ("everything", "between-steps")}
        report["byStep"] = {step["name"]: step for step in report["steps"]}
        runs.append(report)
    return runs


def rank_odds(a, b):
    """Two-sided exact Mann-Whitney p for small samples, ties counted half."""
    if len(a) < 2 or len(b) < 2:
        return 1.0
    both = a + b
    n, m = len(a), len(b)

    def score(pick):
        chosen = [both[i] for i in pick]
        rest = [both[i] for i in range(n + m) if i not in pick]
        return sum((x < y) + 0.5 * (x == y) for x in chosen for y in rest)

    middle = n * m / 2
    seen = abs(score(set(range(n))) - middle)
    if math.comb(n + m, n) <= 13_000:
        picks = [set(pick) for pick in combinations(range(n + m), n)]
        return sum(abs(score(pick) - middle) >= seen - 1e-9 for pick in picks) / len(picks)
    spread = math.sqrt(n * m * (n + m + 1) / 12)
    return math.erfc((seen - 0.5) / spread / math.sqrt(2))


def values(runs, step, key):
    return [run["byStep"][step][key] for run in runs
            if step in run["byStep"] and run["byStep"][step].get(key) is not None
            and not (run["byStep"][step].get("note") or "").startswith(("Nothing", "No ", "The reader never"))
            and step not in run["spoiled"] and not (step.endswith("-scroll") and key in NOT_FOR_SCROLLING)]


def pixels(path):
    data = path.read_bytes()
    at, parts, header = 8, [], None
    while at < len(data):
        size, kind = struct.unpack(">I4s", data[at:at + 8])
        body = data[at + 8:at + 8 + size]
        if kind == b"IHDR":
            header = struct.unpack(">IIBBBBB", body)
        elif kind == b"IDAT":
            parts.append(body)
        at += 12 + size
    width, height, depth, color, _, _, interlace = header
    channels = {0: 1, 2: 3, 4: 2, 6: 4}.get(color)
    if channels is None or interlace or depth not in (8, 16):
        return None
    unit = channels * depth // 8
    raw, stride = zlib.decompress(b"".join(parts)), width * unit
    rows, above = [], bytearray(stride)
    for y in range(height):
        kind = raw[y * (stride + 1)]
        line = bytearray(raw[y * (stride + 1) + 1:(y + 1) * (stride + 1)])
        if kind == 2:
            line = bytearray((v + u) & 255 for v, u in zip(line, above))
        elif kind:
            for x in range(stride):
                left = line[x - unit] if x >= unit else 0
                up = above[x]
                if kind == 1:
                    add = left
                elif kind == 3:
                    add = (left + up) // 2
                else:
                    corner = above[x - unit] if x >= unit else 0
                    guess = left + up - corner
                    a, b, c = abs(guess - left), abs(guess - up), abs(guess - corner)
                    add = left if a <= b and a <= c else up if b <= c else corner
                line[x] = (line[x] + add) & 255
        rows.append(line)
        above = line
    return width, height, unit, rows


def picture_change(one, two):
    """Share of pixels that differ by more than a shade, in percent."""
    a, b = pixels(one), pixels(two)
    if a is None or b is None or a[:3] != b[:3]:
        return 100.0
    width, height, unit, first = a
    changed = 0
    for left, right in zip(first, b[3]):
        if left == right:
            continue
        changed += sum(any(abs(left[x + c] - right[x + c]) > 12 for c in range(min(unit, 3)))
                       for x in range(0, width * unit, unit))
    return 100 * changed / (width * height)


def saved(run):
    file = run["folder"] / "check.txt"
    text = file.read_text() if file.is_file() else ""
    return None if not text or text.startswith("unreadable") else text


def alike(one, two):
    """Notes that say the same, give or take one: a page turn can be swallowed on any build."""
    numbers = [[int(number) for number in re.findall(r"\d+", note or "")] for note in (one, two)]
    return re.sub(r"\d+", "#", one or "") == re.sub(r"\d+", "#", two or "") \
        and all(abs(a - b) <= 1 for a, b in zip(*numbers))


def detectable(old, twin, least):
    """The smallest share by which a figure must fall for these rounds to show it, with the twin's runs as stand-in."""
    level = statistics.median(old) / (statistics.median(twin) or 1)
    for share in range(5, 96, 5):
        new = [value * level * (1 - share / 100) for value in twin]
        gap = statistics.median(old) - statistics.median(new)
        if rank_odds(old, new) < 0.01 and gap > max(least, statistics.median(old) * FLOOR_SHARE):
            return share
    return None


def screens(builds, name, base, twin):
    """How far the untimed last look at Library and Home differs from the baseline's, in percent of the picture."""
    first = next((run["folder"] for run in builds[base] if list(run["folder"].glob("*last-look*.png"))), None)
    other = next((run["folder"] for run in builds[name] if list(run["folder"].glob("*last-look*.png"))), None)
    if not first or not other:
        return {}
    looks = {picture.stem.split("last-look-")[1]: picture for picture in first.glob("*last-look*.png")}
    found = {}
    for tab, picture in looks.items():
        match = next(iter(other.glob(f"*last-look-{tab}.png")), None)
        found[tab] = picture_change(picture, match) if match else 100.0
    return found


def check(builds, name, base, planned):
    """Why this build's figures can't be judged; empty when they can."""
    runs, found = builds[name], []
    if len(runs) < planned:
        found.append(f"{planned - len(runs)} of {planned} rounds gave no result")
    behind = {run.get("upkeep") for run in runs} - {"done"}
    if behind:
        found.append(f"runs were still catching up ({', '.join(map(str, behind))})")
    texts = [saved(run) for run in runs]
    if None in texts:
        found.append(f"what was saved is unknown after {texts.count(None)} rounds")
    known = [text for run in builds[base] if (text := saved(run))]
    usual = max(known, key=known.count) if known else ""
    for text in {text for text in texts if text and text != usual}:
        odd = [f"{a!r}, usually {b!r}" for a, b in zip(text.splitlines(), usual.splitlines()) if a != b]
        found.append(f"saved something else in {texts.count(text)} rounds: {(odd or ['(length)'])[0]}")
    notes = {step["name"]: step.get("note") for step in builds[base][0]["steps"]}
    other = {f"{step['name']} ({step.get('note')})" for run in runs for step in run["steps"]
             if not alike(step.get("note"), notes.get(step["name"], "new step"))}
    other |= {f"{name} is missing" for name in notes for run in runs if name not in run["byStep"]}
    if other:
        found.append("steps went differently: " + ", ".join(sorted(other)))
    return found


def main():
    out, names = Path(sys.argv[1]), sys.argv[2:]
    builds = {name: load(out, name) for name in names}
    commits = {name: (out / name / "commit.txt").read_text().split()[0]
               if (out / name / "commit.txt").is_file() else name for name in names}
    base = names[0]
    if not builds[base]:
        sys.exit(f"no finished runs for {base}")
    first = builds[base][0]
    print(f"{first['works']} works, {first['device']}, iOS {first['system']}, "
          f"Low Power Mode {'on' if first['lowPower'] else 'off'}, {first['refreshRate']} Hz")
    for name in names:
        print(f"  {name}: {commits[name][:9]}, {len(builds[name])} finished runs")
    steps = [step["name"] for step in first["steps"]]

    planned = int((out / "rounds.txt").read_text()) if (out / "rounds.txt").is_file() else max(map(len, builds.values()))
    faults = {name: check(builds, name, base, planned) for name in names}
    twin = next((name for name in names[1:] if commits[name] == commits[base]), None)
    chance = screens(builds, twin, base, None) if twin else {}
    for name in names[1:]:
        if name == twin:
            continue
        for tab, share in screens(builds, name, base, twin).items():
            if share > chance.get(tab, 0) + 0.02:
                faults[name].append(f"the last look at {tab} shows something else ({share:.2f}% of the picture)")

    twins = [(a, b) for a, b in combinations(names, 2) if commits[a] == commits[b]]
    wobble = {}
    for a, b in twins:
        for step in steps:
            for key, _, _, _ in FIGURES:
                x, y = values(builds[a], step, key), values(builds[b], step, key)
                if x and y:
                    gap = abs(statistics.median(x) - statistics.median(y))
                    wobble[step, key] = max(wobble.get((step, key), 0), gap)

    rows = []
    for name in names[1:]:
        for step in steps:
            for key, title, unit, least in FIGURES:
                old, new = values(builds[base], step, key), values(builds[name], step, key)
                if not old or not new:
                    continue
                if twin and name != twin:
                    old = old + values(builds[twin], step, key)  # the same build, so twice the rounds to go by
                before, after = statistics.median(old), statistics.median(new)
                gap, odds = after - before, rank_odds(old, new)
                floor = max(least, before * FLOOR_SHARE)
                is_twin = commits[name] == commits[base]
                if (step, key) in wobble and not is_twin:
                    floor = max(floor, wobble[step, key] * 1.5)
                real = odds < 0.01 and abs(gap) > floor
                rows.append(dict(
                    build=name, step=step, figure=key, unit=unit, title=title, before=round(before, 1),
                    after=round(after, 1), beforeRange=[round(min(old), 1), round(max(old), 1)],
                    afterRange=[round(min(new), 1), round(max(new), 1)], odds=round(odds, 4), floor=round(floor, 1),
                    verdict=("faster" if gap < 0 else "slower") if real else "no clear change"))
    (out / "comparison.json").write_text(json.dumps(rows, indent=1))

    print("\nBaseline, median of its runs (lowest-highest)")
    print(f"{'step':<20}{'main work':>24}{'finished':>24}{'longest freeze':>24}{'work per frame':>18}{'late frames/s':>18}")
    for step in steps:
        cells = []
        for key, width in (("mainCPU", 24), ("done", 24), ("longest", 24), ("frameCPU", 18), ("hitch", 18)):
            got = values(builds[base], step, key)
            text = f"{statistics.median(got):.0f} ({min(got):.0f}-{max(got):.0f})" if got else "-"
            cells.append(text.rjust(width))
        print(f"{step:<20}{''.join(cells)}")

    loads = [float((run["folder"] / "load.txt").read_text().split()[0]) for name in names for run in builds[name]
             if (run["folder"] / "load.txt").is_file()]
    if loads:
        print(f"\nLoad on this Mac before each run: {min(loads):.0f} to {max(loads):.0f}")
    if twin and planned >= ENOUGH_ROUNDS:
        print("\nThe smallest fall in main thread work (per frame while scrolling) that these rounds can show:")
        shares = {}
        for step in steps:
            key, least = ("frameCPU", 0.5) if step.endswith("-scroll") else ("mainCPU", 15)
            old, new = values(builds[base], step, key), values(builds[twin], step, key)
            if len(old) >= 4 and len(new) >= 4:
                shares.setdefault(detectable(old, new, least), []).append(step)
        for share in sorted(shares, key=lambda share: share or 100):
            print(f"  {str(share) + '%' if share else 'none':>5}  {', '.join(shares[share])}")
    if planned < ENOUGH_ROUNDS:
        print(f"\n{planned} rounds are too few to tell a change from chance; it takes {ENOUGH_ROUNDS}.")
    for name in names[1:]:
        print(f"\n{name} against {base}" + (", the same commit: any difference here is chance"
                                           if commits[name] == commits[base] else ""))
        if faults[name] or faults[base]:
            print("  NOT JUDGED: " + "; ".join(faults[name] + [f"{base}: {fault}" for fault in faults[base]]))
        shown = [row for row in rows if row["build"] == name and row["verdict"] != "no clear change"]
        for row in shown:
            share = 100 * (row["after"] / row["before"] - 1) if row["before"] else float("inf")
            word = "(" + row["verdict"] + ")" if faults[name] or faults[base] else row["verdict"]
            print(f"  {word:<9}{row['step']:<20}{row['title']:<22}"
                  f"{row['before']:>9.0f} -> {row['after']:.0f} {row['unit']} ({share:+.0f}%)")
        total = sum(row["build"] == name for row in rows)
        print(f"  {total - len(shown)} of {total} figures: no clear change")

    print("\nThe work itself")
    if not any(faults.values()):
        print("  saved data: identical after every run; every step did the same")
    skipped = {(name, step["name"], step.get("note")) for name in names for run in builds[name]
               for step in run["steps"] if not step["settled"]}
    for name, step, note in sorted(skipped, key=str):
        print(f"  not measured: {name} {step}: {note or 'still busy after 90 s, so the step after it is left out too'}")
    for name in names[1:]:
        changes = []
        if not builds[name] or not any(first["folder"].glob("*.png")):
            changes.append("(none taken)")
        else:
            for picture in sorted(first["folder"].glob("*.png")):
                other = builds[name][0]["folder"] / picture.name
                share = picture_change(picture, other) if other.is_file() else 100.0
                if share > 0.5:
                    changes.append(f"{picture.stem} {share:.1f}%")
        print(f"  pictures, {name}: " + ("all the same" if not changes else "differ in " + ", ".join(changes)))
    if any(faults.values()):
        sys.exit(2)


if __name__ == "__main__":
    main()
