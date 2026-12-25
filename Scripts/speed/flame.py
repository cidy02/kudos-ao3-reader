#!/usr/bin/env python3
"""Folds a Time Profiler export (or a sample(1) report) into a small file, and lists what cost most.

    flame.py fold INPUT OUT.json.gz [times.json]   INPUT: xctrace's time-profile XML, or sample's text
    flame.py top  FOLDED.json.gz [STEP]            the heaviest Kudos functions on the main thread, by step

A recording run spins `kudosSpeedMarker` before each step and `kudosSpeedMarkerEnd` after it, which is how the
samples are cut into steps. Figures are milliseconds of running time.
"""
import gzip
import json
import re
import sys
import xml.etree.ElementTree as ElementTree
from collections import defaultdict

START, END = "kudosSpeedMarker", "kudosSpeedMarkerEnd"


def tidy(name):
    name = re.sub(r"\s*\+\s*\d+$", "", name.strip())
    return name if len(name) <= 220 else name[:217] + "..."


def rows_of_xml(path):
    """Yields (time ns, thread name, weight ms, frames from the outermost in)."""
    known, value = {}, {}
    for _, node in ElementTree.iterparse(path, events=("end",)):
        tag = node.tag
        if tag == "row":
            time = thread = frames = None
            weight = 1.0
            for child in node:
                got = value.get(child)
                if child.tag == "sample-time":
                    time = got
                elif child.tag == "thread":
                    thread = got
                elif child.tag == "weight":
                    weight = (got or 1_000_000) / 1_000_000
                elif child.tag in ("backtrace", "tagged-backtrace"):
                    frames = got
            if time is not None and frames:
                yield time, thread or "", weight, frames
            value.clear()
            node.clear()
            continue
        if "ref" in node.attrib:
            value[node] = known.get(node.attrib["ref"])
            continue
        if tag in ("sample-time", "weight"):
            got = int(node.text or 0)
        elif tag == "thread":
            got = node.attrib.get("fmt", "")
        elif tag == "binary":
            got = node.attrib.get("name", "")
        elif tag == "frame":
            binary = next((value.get(child) for child in node if child.tag == "binary"), "") or ""
            got = (binary, tidy(node.attrib.get("name", "?")))
        elif tag == "backtrace":
            got = [value.get(child) for child in node if child.tag == "frame"][::-1]
        elif tag == "tagged-backtrace":
            got = next((value.get(child) for child in node if child.tag == "backtrace"), None)
        else:
            continue
        value[node] = got
        if "id" in node.attrib:
            known[node.attrib["id"]] = got


ASLEEP = ("mach_msg2_trap", "mach_msg_trap", "__psynch_cvwait", "__ulock_wait", "__workq_kernreturn", "kevent_id",
          "__semwait_signal", "semaphore_wait_trap", "__select", "poll", "kevent_qos")


def rows_of_sample(path):
    """sample(1) prints a tree of counts; each line's own share is its count less its children's."""
    thread, stack = "", []
    pending = []

    def close(depth):
        while stack and stack[-1][0] >= depth:
            _, count, name, spent = stack.pop()
            own = count - spent
            if own > 0 and not name[1].startswith(ASLEEP):
                pending.append((0, thread, float(own), [part[2] for part in stack] + [name]))

    for line in open(path, encoding="utf-8", errors="replace"):
        if line.startswith("Total number in stack") or line.startswith("Sort by top of stack"):
            break
        head = re.match(r"^    (\d+) (Thread_\S+.*)$", line)
        if head:
            close(0)
            thread = "Main Thread" if "main-thread" in head.group(2) or "Main Thread" in head.group(2) else head.group(2)
            continue
        row = re.match(r"^([ +!:|]+)(\d+) (.+?)  \(in ([^)]+)\)", line)
        if not row or not thread:
            continue
        depth, count = len(row.group(1)), int(row.group(2))
        close(depth)
        name = (row.group(4), tidy(row.group(3)))
        if stack:
            stack[-1][3] += count
        stack.append([depth, count, name, 0])
        yield from pending
        pending.clear()
    close(0)
    yield from pending


def fold(source, out, times=None):
    names, order = {}, []
    if times:
        try:
            order = [step["name"] for step in json.load(open(times))["steps"] if step.get("marked")]
        except (OSError, ValueError, KeyError):
            order = []
    stacks = defaultdict(lambda: defaultdict(float))
    is_xml = open(source, "rb").read(200).lstrip().startswith(b"<")
    rows = rows_of_xml(source) if is_xml else rows_of_sample(source)
    if is_xml:
        rows = sorted(rows, key=lambda row: row[0])
    step, count, inside = "launch" if is_xml else "whole run", 0, None
    for _, thread, weight, frames in rows:
        called = [frame[1] for frame in frames if frame]
        mark = END if any(name.startswith(END) for name in called) else \
            START if any(name.startswith(START) for name in called) else None
        if mark:
            if mark != inside:
                if mark == START:
                    step = order[count] if count < len(order) else f"step {count + 1}"
                    count += 1
                else:
                    step = "between steps"
            inside = mark
            continue
        if thread.startswith("Main Thread"):
            inside = None
        lane = "main" if thread.startswith("Main Thread") else "other"
        key = tuple(names.setdefault(f"{binary}`{name}", len(names)) for binary, name in
                    (frame for frame in frames if frame))
        stacks[f"{lane}|{step}"][key] += weight
    result = {
        "names": list(names),
        "steps": {step: [[list(key), round(ms, 2)] for key, ms in found.items()] for step, found in stacks.items()},
    }
    with gzip.open(out, "wt", encoding="utf-8") as file:
        json.dump(result, file, separators=(",", ":"))


def top(path, only=None):
    data = json.load(gzip.open(path, "rt", encoding="utf-8"))
    names = data["names"]
    ours = [name.split("`")[0] in ("Kudos", "Kudos.debug.dylib") for name in names]
    for step, stacks in data["steps"].items():
        lane, title = step.split("|", 1)
        if only and only != title:
            continue
        total = sum(ms for _, ms in stacks)
        if lane == "other":
            print(f"\n{title}: {total:.0f} ms on other threads")
            continue
        print(f"\n{title}: {total:.0f} ms on the main thread")
        within = defaultdict(float)
        for key, ms in stacks:
            for index in {index for index in key if ours[index]}:
                within[index] += ms
        for index, ms in sorted(within.items(), key=lambda item: -item[1])[:14]:
            if ms >= max(3, total * 0.02):
                print(f"  {ms:8.0f}  {names[index].split('`', 1)[1][:150]}")


if __name__ == "__main__":
    if len(sys.argv) >= 4 and sys.argv[1] == "fold":
        fold(*sys.argv[2:5])
    elif len(sys.argv) >= 3 and sys.argv[1] == "top":
        top(*sys.argv[2:4])
    else:
        sys.exit(__doc__)
