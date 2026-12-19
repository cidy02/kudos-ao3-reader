#!/usr/bin/env python3
"""Generate the "KudosMail (Rust)" section of kudos-ao3-reader/Legal/ThirdPartyNotices.txt.

KudosMail.xcframework (Scripts/build-mail-xcframework.sh) is a Rust static
library, so every crate compiled into it is redistributed inside the iOS app.
This script lists those crates and reproduces their licence texts, so the
section can be rebuilt whenever kudos-mail-core/Cargo.lock changes.

Usage (from the repository root):
    python3 -I Scripts/generate-mail-notices.py            # print the section
    python3 -I Scripts/generate-mail-notices.py --write    # replace it in place
    python3 -I Scripts/generate-mail-notices.py --check    # exit 1 if stale
    python3 -I Scripts/generate-mail-notices.py --check-editor   # section 17 only, no cargo
    python3 -I Scripts/generate-mail-notices.py --write-editor   # section 17 only, no cargo

--write and --check also keep the writing-editor section (17) in step: its
body is an exact copy of kudos-ao3-reader/Resources/EditorCore/
THIRD-PARTY-NOTICES.txt, indented by three spaces, which changes whenever
editor.js is rebuilt. --check-editor and --write-editor do only that, without cargo or the network, so
Scripts/check-invariants.sh can run --check-editor on every verify.

How it works:
  * The crate list is `cargo tree -p kudos-mail-ffi -e normal,no-proc-macro
    --locked` for aarch64-apple-ios and aarch64-apple-ios-sim. Proc-macro and
    build-only crates run on the build machine and are not linked, so they are
    left out. Path crates (kudos-mail-core, kudos-mail-ffi) are Kudos's own.
  * Licence fields, repositories and authors come from `cargo metadata`.
  * Licence texts are read from each crate's published package as cargo
    unpacked it under ~/.cargo/registry/src (cargo checks every package
    against the checksum in Cargo.lock). The files are only read as text;
    nothing in them is run.
  * MIT texts are grouped: each distinct permission text is printed once,
    with every crate's own copyright lines above it. Apache-2.0 files whose
    terms match the Apache 2.0 text already in ThirdPartyNotices.txt (under
    DifferenceKit) are referenced, and any copyright line or extra text they
    add (for example rustix's LLVM exception) is printed. Every other licence
    file (ISC, BSD, CDLA, ring's files, ...) is printed in full.

Needs cargo with network access the first time (to fetch the index and the
packages); later runs work from cargo's cache.
"""
import json
import os
import re
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CRATE_DIR = os.path.join(ROOT, "kudos-mail-core")
NOTICES = os.path.join(ROOT, "kudos-ao3-reader", "Legal", "ThirdPartyNotices.txt")
TARGETS = ["aarch64-apple-ios", "aarch64-apple-ios-sim"]
SEPARATOR = "-" * 78
SECTION_START = re.compile(r"^\d+\. KudosMail \(Rust")
EDITOR_START = re.compile(r"^\d+\. Writing editor script")
EDITOR_NOTICES = os.path.join(ROOT, "kudos-ao3-reader", "Resources", "EditorCore",
                              "THIRD-PARTY-NOTICES.txt")
EDITOR_COPY_MARK = "   again (every line indented by three spaces)."
INDENT = "   "

# Licence files that live in a crate's package but are not part of what is
# compiled (test fixtures and the like).
SKIP_DIRS = {"tests", "test", "resources", "examples", "benches", "fuzz", "docs"}

# Files printed in full even when they would otherwise be grouped or referenced.
FORCE_FULL = {
    "ring": {"LICENSE", "LICENSE-BoringSSL", "LICENSE-other-bits"},
}

# Alternative licence files that are not reproduced, with the reason printed
# in their place. Recorded for review in docs/cleanroom/REVIEW-LATER.md.
SKIP_FILES = {
    ("self_cell", "LICENSE-GPLv2"): (
        "self_cell is offered under Apache-2.0 OR GPL-2.0-only; Kudos "
        "redistributes it under Apache-2.0, so its GPL-2.0 file is not "
        "reproduced."
    ),
}

# Copyright lines for crates whose published package ships no licence file.
# Each value says where the line was read.
FALLBACK_COPYRIGHT = {
    "imap-proto": [
        "Copyright (c) 2017 Dirkjan Ochtman",
        "(from LICENSE-MIT at the root of https://github.com/djc/tokio-imap,",
        "the repository the crate names; the crate package has no licence file)",
    ],
}


def run(args):
    return subprocess.run(args, cwd=CRATE_DIR, check=True, capture_output=True,
                          text=True).stdout


def linked_crates():
    found = set()
    for target in TARGETS:
        out = run(["cargo", "tree", "-p", "kudos-mail-ffi", "-e", "normal,no-proc-macro",
                   "--target", target, "--locked", "--prefix", "none"])
        for line in out.splitlines():
            line = line.replace(" (*)", "").strip()
            if not line or "(/" in line:  # path crates are Kudos's own
                continue
            name, version = line.split(" ")[:2]
            found.add((name, version.lstrip("v")))
    return found


def metadata():
    out = run(["cargo", "metadata", "--format-version", "1", "--locked",
               "--filter-platform", TARGETS[0]])
    return {(p["name"], p["version"]): p for p in json.loads(out)["packages"]}


def is_licence_name(name):
    upper = name.upper()
    return upper.startswith(("LICEN", "COPYING", "NOTICE", "COPYRIGHT", "UNLICENSE"))


def licence_files(crate_dir):
    files = []
    for dirpath, dirnames, filenames in os.walk(crate_dir):
        dirnames[:] = sorted(d for d in dirnames if d.lower() not in SKIP_DIRS)
        rel_dir = os.path.relpath(dirpath, crate_dir)
        for name in sorted(filenames):
            path = os.path.join(dirpath, name)
            in_licence_dir = os.path.basename(dirpath).upper().startswith("LICEN")
            if is_licence_name(name) or (in_licence_dir and rel_dir != "."):
                if os.path.isfile(path):
                    files.append(os.path.relpath(path, crate_dir))
    return files


def words(text):
    return re.sub(r"\s+", " ", text).strip()


def canonical_apache_terms():
    with open(NOTICES, encoding="utf-8") as f:
        text = f.read()
    start = text.index("TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION")
    end = text.index("END OF TERMS AND CONDITIONS", start)
    return words(text[start:end])


def classify(text):
    has_mit = "Permission is hereby granted, free of charge" in text
    has_apache = "Version 2.0, January 2004" in text and "END OF TERMS AND CONDITIONS" in text
    if has_mit and not has_apache:
        return "mit"
    if has_apache and not has_mit:
        # Anything before the licence's own title (a preamble naming other
        # licences, say) means the file is more than the Apache text.
        before = text[:text.index("TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION")]
        if re.sub(r"[\s#]", "", before) in ("", "ApacheLicenseVersion2.0,January2004http://www.apache.org/licenses/",
                                             "ApacheLicenseVersion2.0,January2004https://www.apache.org/licenses/"):
            return "apache"
    return "full"


def split_mit(text):
    idx = text.index("Permission is hereby granted")
    head = [l.strip() for l in text[:idx].splitlines() if l.strip()]
    return head, text[idx:].rstrip()


def split_apache(text):
    start = text.index("TERMS AND CONDITIONS FOR USE, REPRODUCTION, AND DISTRIBUTION")
    end = text.index("END OF TERMS AND CONDITIONS", start)
    terms = words(text[start:end])
    tail = text[end + len("END OF TERMS AND CONDITIONS"):]
    copyrights = [l.strip() for l in tail.splitlines()
                  if re.match(r"\s*Copyright\b", l) and "[yyyy]" not in l]
    appendix = tail.find("APPENDIX: How to apply")
    if appendix >= 0:
        stop = tail.find("limitations under the License.", appendix)
        if stop >= 0:
            tail = tail[:appendix] + tail[stop + len("limitations under the License."):]
    extra = tail.strip()
    if extra and all(re.match(r"\s*Copyright\b", l) for l in extra.splitlines() if l.strip()):
        extra = ""
    return terms, copyrights, extra


def copyright_lines(text):
    found = []
    lines = text.splitlines()
    for i, line in enumerate(lines):
        if "[yyyy]" in line:
            continue
        if re.match(r"^[\s/#*]*(Copyright\b|©)", line):
            found.append(line.strip().lstrip("/#* ").strip())
            continue
        m = re.search(r"Copyright (\(c\)|©)?\s*\d", line)
        if m:
            # mid-sentence: keep the statement from "Copyright" on, with its
            # continuation line when the sentence runs on
            cp = line[m.start():].strip()
            if re.search(r"(\band|,)$", cp) and i + 1 < len(lines) and lines[i + 1].strip():
                cp += " " + lines[i + 1].strip()
            found.append(cp)
    return found


def has_holder(line):
    """True when a copyright line names someone, not just a year."""
    return bool(re.sub(r"Copyright|\(c\)|©|[\d\s,.\-–]", "", line, flags=re.I))


def indent(text):
    return "\n".join((INDENT + l).rstrip() for l in text.rstrip().splitlines())


def build():
    crates = sorted(linked_crates())
    meta = metadata()
    apache_terms = canonical_apache_terms()

    entries = []        # per-crate summary
    mit_groups = {}     # body words -> (body text, [(crate, header lines)])
    full_texts = []     # (title, text)
    apache_notes = []   # (crate, file, copyrights, extra)
    mpl_crates = []

    for name, version in crates:
        pkg = meta[(name, version)]
        crate_dir = os.path.dirname(pkg["manifest_path"])
        label = "%s %s" % (name, version)
        files = licence_files(crate_dir)
        crate_copyrights = []
        primary_copyrights = []  # from the crate's MIT/Apache files
        notes = []
        for rel in files:
            if (name, rel) in SKIP_FILES:
                notes.append(SKIP_FILES[(name, rel)])
                continue
            with open(os.path.join(crate_dir, rel), encoding="utf-8", errors="replace") as f:
                text = f.read()
            kind = classify(text)
            if rel in FORCE_FULL.get(name, set()):
                kind = "full"
            if kind == "apache":
                terms, cps, extra = split_apache(text)
                if terms != apache_terms:
                    kind = "full"
                else:
                    crate_copyrights += cps
                    primary_copyrights += cps
                    if cps or extra:
                        apache_notes.append((label, rel, cps, extra))
            if kind == "mit":
                head, body = split_mit(text)
                cps = [h for h in head if re.search(r"copyright|\(c\)|©", h, re.I)]
                crate_copyrights += cps
                primary_copyrights += cps
                group = mit_groups.setdefault(words(body), (body, []))
                group[1].append((label if "/" not in rel else "%s (%s)" % (label, rel), head))
            elif kind == "full":
                crate_copyrights += copyright_lines(text)
                full_texts.append(("%s, %s" % (label, rel), text))
        if not files:
            if pkg["license"] == "MPL-2.0":
                mpl_crates.append((name, version))
            options = [o.strip() for o in (pkg["license"] or "").split(" OR ")]
            simple = all(re.fullmatch(r"[A-Za-z0-9.\-]+", o) for o in options)
            if simple and "Apache-2.0" in options:
                notes.append("The published package ships no licence file; Kudos uses it under\n"
                             "Apache-2.0 (text under DifferenceKit in this file).")
            elif simple and "MIT" in options:
                notes.append("The published package ships no licence file; Kudos uses it under\n"
                             "MIT (the MIT text under MIT LICENSE TEXTS below).")
            else:
                notes.append("The published package ships no licence file.")
        if name in FALLBACK_COPYRIGHT:
            crate_copyrights += FALLBACK_COPYRIGHT[name]
        if pkg.get("authors") and not any(has_holder(c) for c in primary_copyrights):
            crate_copyrights.append("Authors (from Cargo.toml): " + ", ".join(pkg["authors"]))
        if not crate_copyrights:
            crate_copyrights = ["(the package names no copyright holder or author)"]
        seen = []
        for c in crate_copyrights:
            if c not in seen:
                seen.append(c)
        entries.append((label, pkg["license"] or "(none declared)", pkg.get("repository") or "",
                        files, seen, notes))

    out = []
    out.append("16. KudosMail (Rust static library, linked on iOS only)")
    out.append(indent(
        "Built by Scripts/build-mail-xcframework.sh from kudos-mail-core and its\n"
        "kudos-mail-ffi wrapper (Kudos's own code, AGPL-3.0) and linked into the\n"
        "iOS app as KudosMail.xcframework (libkudos_mail_ffi.a). Crate versions are\n"
        "pinned by kudos-mail-core/Cargo.lock. The crates below are every crates.io\n"
        "crate compiled into that static library for aarch64-apple-ios and\n"
        "aarch64-apple-ios-sim, as listed by `cargo tree -e normal,no-proc-macro`;\n"
        "proc-macro and build-only crates run on the build machine and are not\n"
        "linked; the Rust standard library parts it contains follow the list.\n"
        "Licence texts are taken from each crate's published crates.io\n"
        "package (checksummed by Cargo.lock). This section is generated by\n"
        "Scripts/generate-mail-notices.py; edit that script, not this text.\n"
        "\n"
        "The Apache License 2.0 text is reproduced under DifferenceKit in this\n"
        "file and the Mozilla Public License 2.0 text under ONNX Runtime (Eigen).\n"
        "MIT texts, with each crate's copyright lines, and every other licence\n"
        "text follow the list."))
    out.append("")
    out.append(indent("CRATES\n------"))
    for label, lic, repo, files, cps, notes in entries:
        out.append("")
        out.append(INDENT + label)
        out.append(INDENT + "  Licence: " + lic)
        if repo:
            out.append(INDENT + "  Source: " + repo)
        for c in cps:
            out.append(INDENT + "  " + c)
        for n in notes:
            first, *rest = n.split("\n")
            out.append(INDENT + "  Note: " + first)
            for r in rest:
                out.append(INDENT + "    " + r)

    out.append("")
    out.append(indent(
        "RUST STANDARD LIBRARY\n"
        "---------------------\n"
        "A Rust static library also contains the parts of the Rust toolchain's\n"
        "standard library that it uses: core, alloc, std, compiler_builtins,\n"
        "std_detect, panic_abort/panic_unwind and unwind, and the crates the\n"
        "standard library itself is built from (among them hashbrown, libc,\n"
        "memchr, cfg-if, rustc-demangle, addr2line, gimli, object, miniz_oxide and\n"
        "adler2). Their versions are those of the Rust toolchain that built the\n"
        "library (Scripts/build-mail-xcframework.sh uses rustup's default\n"
        "toolchain), not Cargo.lock.\n"
        "  Licence: MIT OR Apache-2.0 for most of them; Kudos uses those under\n"
        "  Apache-2.0 (text under DifferenceKit in this file). memchr is\n"
        "  Unlicense OR MIT and is used under MIT. compiler_builtins is\n"
        "  MIT AND Apache-2.0 WITH LLVM-exception AND (MIT OR Apache-2.0): it\n"
        "  contains code from LLVM's compiler-rt under Apache-2.0 WITH\n"
        "  LLVM-exception and some code under MIT alone. For the MIT terms, see\n"
        "  the MIT text under MIT LICENSE TEXTS below.\n"
        "  Source: https://github.com/rust-lang/rust (library/) and each crate's\n"
        "  crates.io package.\n"
        "  Copyright (c) The Rust Project Contributors. Copyrights in the Rust\n"
        "  project are retained by their contributors (the Rust project's\n"
        "  COPYRIGHT file). memchr: Copyright (c) 2015 Andrew Gallant. The\n"
        "  holders of compiler_builtins' MIT-only code were not checked\n"
        "  separately."))

    if mpl_crates:
        out.append("")
        out.append(indent(
            "MOZILLA PUBLIC LICENSE 2.0 (uniffi)\n"
            "-----------------------------------\n"
            + ", ".join("%s %s" % c for c in mpl_crates) + "\n"
            "are licensed under the Mozilla Public License 2.0 (full text under\n"
            "ONNX Runtime, Eigen, in this file). Kudos uses them unmodified. Their\n"
            "Source Code Form is available at https://github.com/mozilla/uniffi-rs\n"
            "(tag v" + mpl_crates[0][1] + ") and as the published crates.io packages:"))
        for name, version in mpl_crates:
            out.append(INDENT + "  https://static.crates.io/crates/%s/%s-%s.crate" % (name, name, version))
        out.append("")
        out.append(indent(
            "The Swift bindings compiled into the app\n"
            "(kudos-ao3-reader/Generated/KudosMail/kudos_mail_core.swift) are\n"
            "generated by uniffi's bindgen (uniffi_bindgen " + mpl_crates[0][1] + ", MPL-2.0, same\n"
            "repository and tag) from its Swift templates. Scripts/build-mail-xcframework.sh\n"
            "only wraps the generated file in `#if os(iOS)` and trims trailing\n"
            "whitespace; the file itself is in the Kudos repository."))

    if apache_notes:
        out.append("")
        out.append(indent("APACHE LICENSE 2.0: COPYRIGHT LINES AND ADDITIONS\n"
                          "-------------------------------------------------\n"
                          "These crates' Apache 2.0 files match the text under DifferenceKit and\n"
                          "add the following."))
        for label, rel, cps, extra in apache_notes:
            out.append("")
            out.append(INDENT + "--- %s, %s ---" % (label, rel))
            for c in cps:
                out.append(INDENT + c)
            if extra:
                out.append(indent(extra))

    out.append("")
    out.append(indent("MIT LICENSE TEXTS\n-----------------"))
    for _, (body, users) in sorted(mit_groups.items(), key=lambda kv: -len(kv[1][1])):
        out.append("")
        out.append(INDENT + "Used by the following crates, each with its own copyright lines:")
        for label, head in users:
            out.append(INDENT + "  " + label + (": " + " / ".join(head) if head else
                                                ": (no copyright line in its MIT file)"))
        out.append("")
        out.append(indent(body))

    out.append("")
    out.append(indent("OTHER LICENCE TEXTS, IN FULL\n----------------------------"))
    for title, text in full_texts:
        out.append("")
        out.append(INDENT + "--- " + title + " ---")
        out.append("")
        out.append(indent(text))
    return "\n".join(out) + "\n"


def replace_section(text, section):
    lines = text.split("\n")
    start = next((i for i, l in enumerate(lines) if SECTION_START.match(l)), None)
    if start is None:
        raise SystemExit("no KudosMail section found in ThirdPartyNotices.txt")
    end = next(i for i in range(start + 1, len(lines)) if lines[i] == SEPARATOR)
    return "\n".join(lines[:start] + section.rstrip("\n").split("\n") + [""] + lines[end:])


def sync_editor(text):
    """Replace the body of the editor section with the editor's notices file."""
    lines = text.split("\n")
    start = next((i for i, l in enumerate(lines) if EDITOR_START.match(l)), None)
    if start is None:
        raise SystemExit("no writing-editor section found in ThirdPartyNotices.txt")
    mark = next(i for i in range(start, len(lines)) if lines[i] == EDITOR_COPY_MARK)
    end = next(i for i in range(mark, len(lines)) if lines[i] == SEPARATOR)
    with open(EDITOR_NOTICES, encoding="utf-8") as f:
        body = [(INDENT + l).rstrip() for l in f.read().rstrip("\n").split("\n")]
    return "\n".join(lines[:mark + 1] + [""] + body + [""] + lines[end:])


def main():
    if len(sys.argv) > 1 and sys.argv[1] in ("--write-editor", "--check-editor"):
        with open(NOTICES, encoding="utf-8") as f:
            current = f.read()
        updated = sync_editor(current)
        if sys.argv[1] == "--check-editor":
            if updated != current:
                print("ThirdPartyNotices.txt's writing-editor section (17) does not match "
                      "kudos-ao3-reader/Resources/EditorCore/THIRD-PARTY-NOTICES.txt (editor.js was rebuilt); run "
                      "Scripts/generate-mail-notices.py --write-editor", file=sys.stderr)
                sys.exit(1)
            return
        with open(NOTICES, "w", encoding="utf-8") as f:
            f.write(updated)
        return
    section = build()
    if len(sys.argv) > 1 and sys.argv[1] in ("--write", "--check"):
        with open(NOTICES, encoding="utf-8") as f:
            current = f.read()
        updated = sync_editor(replace_section(current, section))
        if sys.argv[1] == "--check":
            if updated != current:
                print("ThirdPartyNotices.txt's KudosMail or editor section is stale; run "
                      "Scripts/generate-mail-notices.py --write", file=sys.stderr)
                sys.exit(1)
            return
        with open(NOTICES, "w", encoding="utf-8") as f:
            f.write(updated)
    else:
        sys.stdout.write(section)


if __name__ == "__main__":
    main()
