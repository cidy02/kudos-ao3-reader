# Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
"""Generates the Unicode letter and case tables that KudosPDFParagraphs.c uses for its line joins, from Python's
unicodedata, and writes them into that file between its GENERATED markers, so the tables can be rebuilt and checked.

  letters    general category L* (Lu, Ll, Lt, Lm, Lo)
  lowercase  general category Ll
  uppercase  general category Lu or Lt
  lowering   the one-character lowercase of each Lu or Lt letter that has one (a capital whose lowercase is a basic
             Latin letter while it is not one itself, such as the Kelvin sign, is left out, so English word lists
             only ever match basic Latin letters)

Each table is a list of runs {first, last, step}: the code points first, first + step, ..., last (step 1 or 2; Latin
Extended-A and Cyrillic alternate capitals and small letters, which step 2 keeps short). Lowering runs add a delta.

usage: python3 -I gen_unicode_tables.py [--write | --check]
  (no option)  print the section
  --write      replace the section in KudosPDFParagraphs.c
  --check      exit 1 if the section in KudosPDFParagraphs.c differs from a fresh one (skipped, with a note, when
               this Python's Unicode version is not the one the section was made from)"""

import os
import re
import sys
import unicodedata

HERE = os.path.dirname(os.path.abspath(__file__))
TARGET = os.path.join(HERE, "..", "..", "kudos-ao3-reader", "Reading", "KudosPDFParagraphs.c")
BEGIN = "// BEGIN GENERATED UNICODE TABLES"
END = "// END GENERATED UNICODE TABLES"
WIDTH = 120


def code_points():
    for code in range(0x110000):
        if 0xD800 <= code <= 0xDFFF:
            continue
        yield code


def runs(codes, value=lambda code: None):
    """Groups sorted code points (with an equal `value` for each run) into runs of step 1 or 2."""
    out = []
    for code in codes:
        if out:
            first, last, step, v = out[-1]
            gap = code - last
            if v == value(code) and ((first == last and gap in (1, 2)) or (first != last and gap == step)):
                out[-1] = (first, code, gap, v)
                continue
        out.append((code, code, 1, value(code)))
    return out


def decode(table):
    found = {}
    for first, last, step, v in table:
        for code in range(first, last + 1, step):
            found[code] = v
    return found


def tables():
    categories = {code: unicodedata.category(chr(code)) for code in code_points()}
    letters = [code for code, cat in categories.items() if cat.startswith("L")]
    lower = [code for code, cat in categories.items() if cat == "Ll"]
    upper = [code for code, cat in categories.items() if cat in ("Lu", "Lt")]
    lowering = {}
    for code in upper:
        low = chr(code).lower()
        if len(low) != 1 or ord(low) == code or (ord(low) < 0x80 and code >= 0x80):
            continue
        lowering[code] = ord(low) - code
    result = {
        "kppLetterRuns": runs(letters),
        "kppLowercaseRuns": runs(lower),
        "kppUppercaseRuns": runs(upper),
        "kppLoweringRuns": runs(sorted(lowering), lambda code: lowering[code]),
    }
    # The runs must decode to exactly the sets they were made from, in order and without overlapping.
    for name, wanted in (("kppLetterRuns", dict.fromkeys(letters)), ("kppLowercaseRuns", dict.fromkeys(lower)),
                         ("kppUppercaseRuns", dict.fromkeys(upper)), ("kppLoweringRuns", lowering)):
        table = result[name]
        assert decode(table) == wanted, name
        assert all(a[1] < b[0] for a, b in zip(table, table[1:])), name
    return result


def section():
    lines = [f"{BEGIN} (Tests/pdf-layout/gen_unicode_tables.py from Unicode {unicodedata.unidata_version};",
             "// do not edit by hand: run python3 -I gen_unicode_tables.py --write there).", ""]
    for name, table in tables().items():
        kind = "KPPLoweringRun" if name == "kppLoweringRuns" else "KPPCodeRun"
        if kind == "KPPLoweringRun":
            items = [f"{{{{0x{a:X}, 0x{b:X}, {s}}}, {v}}}," for a, b, s, v in table]
        else:
            items = [f"{{0x{a:X}, 0x{b:X}, {s}}}," for a, b, s, _ in table]
        lines.append(f"static const {kind} {name}[{len(table)}] = {{")
        row = "   "
        for item in items:
            if len(row) + 1 + len(item) > WIDTH:
                lines.append(row)
                row = "   "
            row += " " + item
        lines.append(row)
        lines.append("};")
        lines.append("")
    lines.append(END)
    return "\n".join(lines) + "\n"


def main():
    fresh = section()
    if len(sys.argv) < 2:
        sys.stdout.write(fresh)
        return 0
    with open(TARGET, encoding="utf-8") as handle:
        source = handle.read()
    start = source.find(BEGIN)
    stop = source.find(END)
    if start < 0 or stop < start:
        print(f"gen_unicode_tables: no GENERATED markers in {TARGET}")
        return 1
    stop = source.index("\n", stop) + 1
    current = source[start:stop]
    if sys.argv[1] == "--write":
        with open(TARGET, "w", encoding="utf-8") as handle:
            handle.write(source[:start] + fresh + source[stop:])
        return 0
    version = re.search(r"from Unicode ([0-9.]+);", current)
    if version is None or version.group(1) != unicodedata.unidata_version:
        print(f"gen_unicode_tables: skipped (tables from Unicode {version.group(1) if version else '?'}, "
              f"this Python has {unicodedata.unidata_version})")
        return 0
    if current != fresh:
        print("gen_unicode_tables: the tables in KudosPDFParagraphs.c are not what the generator makes (run --write)")
        return 1
    print("gen_unicode_tables: tables match")
    return 0


if __name__ == "__main__":
    sys.exit(main())
