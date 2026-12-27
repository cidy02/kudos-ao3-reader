#!/usr/bin/env python3
"""Folds a Time Profiler export (or a sample(1) report) into a small file, and lists what cost most.

    flame.py fold INPUT OUT.json.gz [times.json]   INPUT: xctrace's time-profile XML, or sample's text
    flame.py top  FOLDED.json.gz [STEP]            the heaviest Kudos functions on the main thread, by step
    flame.py page FOLDED.json.gz RUNS WORDS.json OUT.html   a page to look at; RUNS is a folder of timed runs of the
                                                   same build, WORDS.json the page's title and findings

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
            # Xcode 27 puts the frames straight in here; earlier versions wrap them in a backtrace.
            got = next((value.get(child) for child in node if child.tag == "backtrace"), None) \
                or [value.get(child) for child in node if child.tag == "frame"][::-1]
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


# ---- the page ----------------------------------------------------------------------------------------

OWNERS = [  # what a reader needs to tell apart: the app's own code, reading the library file, drawing, the rest
    ("kudos", "Kudos", re.compile(r"^Kudos(\.debug\.dylib)?$")),
    ("store", "Library file", re.compile(r"SwiftData|CoreData|sqlite", re.I)),
    ("ui", "Drawing", re.compile(r"SwiftUI|UIKit|AttributeGraph|QuartzCore|CoreGraphics|CoreText|RenderBox|CoreUI|"
                                 r"UIFoundation|Symbols|TextLayout|DesignLibrary|vImage|ImageIO", re.I)),
    ("parts", "Reader and page parsers", re.compile(r"Readium|SwiftSoup|WebKit|JavaScriptCore|WebCore", re.I)),
    ("system", "System", re.compile("")),
]


def plain(name):
    """`closure #1 (A) -> B in LibraryView.body.getter : some` becomes `LibraryView.body`."""
    name = re.sub(r"^(specialized|generic specialization <.*?> of|partial apply (forwarder )?for|"
                  r"protocol witness for|merged|outlined [a-z ]+ of|reabstraction thunk helper .*? from) ", "", name)
    while re.match(r"^(implicit )?closure #\d+ ", name) and " in " in name:
        depth, cut = 0, None
        for index in range(len(name)):
            depth += (name[index] in "(<[") - (name[index] in ")]" or (name[index] == ">" and name[index - 1] != "-"))
            if depth == 0 and name.startswith(" in ", index):
                cut = index
                break
        if cut is None:
            break
        name = re.sub(r"^(specialized|static) ", "", name[cut + 4:])
    name = name.replace("Kudos.", "")
    name = re.sub(r" in conformance .*$| : some$", "", name)
    kept, depth = "", 0
    for index, letter in enumerate(name):
        if letter in "(<":
            depth += 1
        elif letter == ")" or (letter == ">" and name[index - 1:index] != "-"):
            depth = max(0, depth - 1)
        elif depth == 0:
            kept += letter
    kept = re.sub(r"\.(getter|modify|read|unsafeAddressor)\b.*$", "", re.sub(r" (async )?(throws )?->.*$", "", kept))
    kept = kept.replace("static ", "").strip() or name[:60]
    if re.search(r"(^|\.)(sort|sorted|_?stableSort\w*|_merge\w*|_insertionSort|_finalizeRuns|_findNextRun)$", kept):
        return "Sorting"
    return kept


SAYS_NOTHING = ("main", "MyApp.$main", "<deduplicated_symbol>", "PersistentModel.persistentBackingData",
                "AO3SeriesNavigationStack.body", "View.body")


def tree(stacks, names):
    parts = []
    for name in names:
        binary, called = name.split("`", 1)
        owner = next(index for index, (_, _, match) in enumerate(OWNERS) if match.search(binary))
        title = plain(called) if owner == 0 else OWNERS[owner][1]
        if "NSKeyValueObserverRegistration" in called:
            title = "Settings observers"  # what each @AppStorage in a row adds and removes
        if owner == 0 and re.search(r"\bSpeed(Tour|FrameClock|Monitor|Network)\b", called):
            title = "The speed test itself"
        parts.append((owner, title))
    root = [0.0, {}]
    for key, ms in stacks:
        root[0] += ms
        node, last = root, None
        for index in key:
            part = parts[index]
            # A run of one system framework is one block; so is a function and its closures. Start-up frames and
            # the run loop, under everything, say nothing.
            if part == last or (last is None and part[0] != 0) or part[1] in SAYS_NOTHING:
                continue
            node = node[1].setdefault(part, [0.0, {}])
            node[0] += ms
            last = part
        if last is None:  # none of the app's own code on the stack: the most telling framework names it
            found = [parts[index] for index in key if parts[index][0] != 0]
            part = next((part for part in found if part[1] == "Settings observers"), None) \
                or min(found, default=(4, OWNERS[4][1]))
            node = node[1].setdefault(part, [0.0, {}])
            node[0] += ms
    least = root[0] * 0.002

    def pack(node):
        found = sorted(node[1].items(), key=lambda item: -item[1][0])
        return [[owner, name, round(child[0], 1), pack(child)] for (owner, name), child in found if child[0] >= least]
    return [round(root[0], 1), pack(root)]


def page(folded, runs, words, out):
    from pathlib import Path
    from statistics import median
    data, words = json.load(gzip.open(folded, "rt", encoding="utf-8")), json.load(open(words))
    timed = defaultdict(list)
    for path in sorted(Path(runs).rglob("times.json")):
        for step in json.load(open(path))["steps"]:
            timed[step["name"]].append(step)
    steps = []
    for name, found in timed.items():
        stacks = data["steps"].get(f"main|{name}")
        if name not in words["steps"] or not stacks:
            continue
        total, blocks = tree(stacks, data["names"])
        figure = {key: median(step[key] for step in found) for key in ("wait", "longest", "mainCPU")}
        hitch = [step["hitch"] for step in found if step.get("hitch") is not None]
        steps.append({"id": name, "title": words["steps"][name], **{k: round(v) for k, v in figure.items()},
                      "hitch": round(median(hitch), 1) if hitch else None, "total": total, "blocks": blocks})
    body = Path(__file__).with_name("flame.html").read_text(encoding="utf-8")
    known = {"steps": steps, "owners": [[key, title] for key, title, _ in OWNERS], **{
        key: value for key, value in words.items() if key != "steps"}}
    data = json.dumps(known, ensure_ascii=False, separators=(",", ":")).replace("<", "\\u003c")
    Path(out).write_text(body.replace("/*DATA*/null", data), encoding="utf-8")


if __name__ == "__main__":
    if len(sys.argv) >= 4 and sys.argv[1] == "fold":
        fold(*sys.argv[2:5])
    elif len(sys.argv) >= 3 and sys.argv[1] == "top":
        top(*sys.argv[2:4])
    elif len(sys.argv) == 6 and sys.argv[1] == "page":
        page(*sys.argv[2:6])
    else:
        sys.exit(__doc__)
