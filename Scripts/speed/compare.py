#!/usr/bin/env python3
"""Compares speed runs of two or more builds. The first build named is the one the others are held against.

    compare.py OUT NAME [NAME ...]        reads OUT/NAME/ROUND/times.json, check.txt and the pictures

How a difference earns the words "faster" or "slower":
  1. The rounds separate: a Mann-Whitney rank test puts the odds of chance under 1 in 100.
  2. It is bigger than the machine's own wobble. When one commit is built or run under two names, the largest
     difference between those two is the wobble for that step. Without such a pair the floor is 10% and 15 ms.
Everything else is printed as "no clear change". Runs whose saved data or pictures differ are listed, because a
build that does less work also looks quick.
"""
import json
import math
import statistics
import struct
import sys
import zlib
from itertools import combinations
from pathlib import Path

FIGURES = [
    ("wait", "answers again after", "ms"),
    ("longest", "longest freeze", "ms"),
    ("mainCPU", "main thread work", "ms"),
    ("allCPU", "all threads' work", "ms"),
    ("hitch", "late frames", "ms/s"),
    ("letterWorst", "slowest letter", "ms"),
    ("memory", "memory", "MB"),
]
FLOOR_SHARE, FLOOR_MS = 0.10, 15.0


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
            and not (run["byStep"][step].get("note") or "").startswith(("Nothing", "No ", "The reader never"))]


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

    twins = [(a, b) for a, b in combinations(names, 2) if commits[a] == commits[b]]
    wobble = {}
    for a, b in twins:
        for step in steps:
            for key, _, _ in FIGURES:
                x, y = values(builds[a], step, key), values(builds[b], step, key)
                if x and y:
                    gap = abs(statistics.median(x) - statistics.median(y))
                    wobble[step, key] = max(wobble.get((step, key), 0), gap)

    rows = []
    for name in names[1:]:
        for step in steps:
            for key, title, unit in FIGURES:
                old, new = values(builds[base], step, key), values(builds[name], step, key)
                if not old or not new:
                    continue
                before, after = statistics.median(old), statistics.median(new)
                gap, odds = after - before, rank_odds(old, new)
                floor = max(wobble[step, key] * 1.5, FLOOR_MS / 3) if (step, key) in wobble \
                    else max(FLOOR_MS, before * FLOOR_SHARE)
                real = odds < 0.01 and abs(gap) > floor
                rows.append(dict(
                    build=name, step=step, figure=key, unit=unit, title=title, before=round(before, 1),
                    after=round(after, 1), beforeRange=[round(min(old), 1), round(max(old), 1)],
                    afterRange=[round(min(new), 1), round(max(new), 1)], odds=round(odds, 4), floor=round(floor, 1),
                    verdict=("faster" if gap < 0 else "slower") if real else "no clear change"))
    (out / "comparison.json").write_text(json.dumps(rows, indent=1))

    print("\nBaseline, median of its runs (lowest-highest)")
    print(f"{'step':<20}{'answers again':>22}{'longest freeze':>22}{'main work':>22}{'late frames/s':>18}")
    for step in steps:
        cells = []
        for key, width in (("wait", 22), ("longest", 22), ("mainCPU", 22), ("hitch", 18)):
            got = values(builds[base], step, key)
            text = f"{statistics.median(got):.0f} ({min(got):.0f}-{max(got):.0f})" if got else "-"
            cells.append(text.rjust(width))
        print(f"{step:<20}{''.join(cells)}")

    for name in names[1:]:
        print(f"\n{name} against {base}")
        shown = [row for row in rows if row["build"] == name and row["verdict"] != "no clear change"]
        for row in shown:
            share = 100 * (row["after"] / row["before"] - 1) if row["before"] else float("inf")
            print(f"  {row['verdict']:<7}{row['step']:<20}{row['title']:<22}"
                  f"{row['before']:>9.0f} -> {row['after']:.0f} {row['unit']} ({share:+.0f}%)")
        total = sum(row["build"] == name for row in rows)
        print(f"  {total - len(shown)} of {total} figures: no clear change")

    print("\nThe work itself")
    lines = {}
    for name in names:
        for run in builds[name]:
            file = run["folder"] / "check.txt"
            text = file.read_text() if file.is_file() else "missing\n"
            lines.setdefault(text, []).append(f"{name}/{run['folder'].name}")
    if len(lines) == 1:
        print("  saved data: identical after every run")
    else:
        common = max(lines, key=lambda text: len(lines[text]))
        print(f"  saved data: {len(lines)} different results")
        for text, who in lines.items():
            if text != common:
                odd = [a for a, b in zip(text.splitlines(), common.splitlines()) if a != b] or ["(length)"]
                print(f"    {', '.join(who[:6])}: {odd[0]}")
    skipped = {(name, step["name"], step["note"]) for name in names for run in builds[name]
               for step in run["steps"] if not step["settled"]}
    for name, step, note in sorted(skipped, key=str):
        print(f"  not measured: {name} {step}: {note or 'still busy after 90 s'}")
    for name in names[1:]:
        changes = []
        if builds[name]:
            for picture in sorted(first["folder"].glob("*.png")):
                other = builds[name][0]["folder"] / picture.name
                share = picture_change(picture, other) if other.is_file() else 100.0
                if share > 0.5:
                    changes.append(f"{picture.stem} {share:.1f}%")
        print(f"  pictures, {name}: " + ("all the same" if not changes else "differ in " + ", ".join(changes)))


if __name__ == "__main__":
    main()
