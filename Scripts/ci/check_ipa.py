#!/usr/bin/env python3
"""Looks into a finished .ipa before it is handed out: is it the app, for a phone, from this commit, with nothing extra?

  check_ipa.py <file.ipa> --commit <sha> --build <number> --project <project.pbxproj>
"""

import argparse
import pathlib
import plistlib
import re
import struct
import sys
import zipfile

APP = "Payload/Kudos.app/"
ARM64, IPHONE, BUILD_VERSION, OLDER_IPHONE = 0x0100000C, 2, 0x32, 0x25
# Parts that a build can lose without failing: the widgets, the pictures, the editor for writing, the licences.
WHOLE = ("PlugIns/KudosWidgets.appex/Info.plist", "Assets.car", "editor.html", "editor.css", "editor.js",
         "LICENSE.txt", "ThirdPartyNotices.txt", "THIRD-PARTY-NOTICES.txt")
# A program begins with the first of these. One in a wrapper, which has room for several processors, with the others:
# the wrapper's list has entries in this shape, and the third and fourth things in each are where that program begins and
# how long it is. A 32-bit program is none for a phone of today, and `platform` turns it down.
PROGRAM, WRAPPERS = b"\xcf\xfa\xed\xfe", {b"\xca\xfe\xba\xbe": ">iiIII", b"\xca\xfe\xba\xbf": ">iiQQII"}
PROGRAMS = (PROGRAM, b"\xce\xfa\xed\xfe")


def platform(binary):
    """What a program was built for, from its Mach-O header: (processor, platform)."""
    magic, processor, _, _, commands = struct.unpack_from("<IiiII", binary)
    if magic != 0xFEEDFACF:
        raise ValueError("not a 64-bit program for one processor")
    at = 32
    for _ in range(commands):
        command, size = struct.unpack_from("<II", binary, at)
        if size < 8:
            raise ValueError("a command without a size")
        if command == BUILD_VERSION:
            return processor, struct.unpack_from("<I", binary, at + 8)[0]
        if command == OLDER_IPHONE:
            return processor, IPHONE
        at += size
    return processor, None


def platforms(binary):
    """The same for each program in a wrapper. Some libraries come in one even when they are for one processor alone."""
    entry = WRAPPERS[binary[:4]]
    found = set()
    for number in range(struct.unpack_from(">I", binary, 4)[0]):
        start, size = struct.unpack_from(entry, binary, 8 + number * struct.calcsize(entry))[2:4]
        if start + size > len(binary):
            raise ValueError("cut short")
        found.add(platform(binary[start:start + size]))
    return found


def programs(ipa):
    """Every program and library in the app, extensions and frameworks included, by name: all that it was built for."""
    for name in ipa.namelist():
        with ipa.open(name) as file:
            start = file.read(4)
            if start not in PROGRAMS and start not in WRAPPERS:
                continue
            binary = start + file.read()
        try:
            yield name, {platform(binary)} if start in PROGRAMS else platforms(binary)
        except (ValueError, struct.error):
            yield name, {"unreadable"}


def look(path, commit, build, project):
    problems = []
    with zipfile.ZipFile(path) as ipa:
        names = ipa.namelist()
        if broken := ipa.testzip():
            problems.append(f"{broken} is damaged in the archive")
        if stray := [n for n in names if not n.startswith(APP) and n not in ("Payload/", APP)]:
            problems.append(f"holds more than the app: {stray[:5]}")
        # Each in its own place: an extension has pictures of its own, and those don't stand in for the app's.
        for part in WHOLE:
            if APP + part not in names:
                problems.append(f"{part} is missing")
            elif ipa.getinfo(APP + part).file_size == 0:
                problems.append(f"{part} is empty")
        info = plistlib.loads(ipa.read(APP + "Info.plist"))
        # The app's own settings, not those of its widgets or tests.
        app = " ".join(block for block in re.findall(r"buildSettings = \{(.*?)\n\t\t\t\};", project, re.S)
                       if 'PRODUCT_BUNDLE_IDENTIFIER = "$(KUDOS_BUNDLE_ID)";' in block)
        minimum = set(re.findall(r"IPHONEOS_DEPLOYMENT_TARGET = ([\d.]+);", app))
        version = set(re.findall(r"MARKETING_VERSION = ([\d.]+);", app))
        for key, wanted in {
            "CFBundleIdentifier": {"com.cidy02.Kudos"},
            "CFBundleVersion": {build},
            "CFBundleShortVersionString": version,
            "MinimumOSVersion": minimum,
        }.items():
            if info.get(key) not in wanted:
                problems.append(f"{key} is {info.get(key)!r}, not {' or '.join(sorted(wanted))}")
        stamp = info.get("KudosBuildCommit") or ""
        if len(stamp) < 7 or not commit.startswith(stamp):
            problems.append(f"says it was built from {stamp!r}, not {commit}")
        built = dict(programs(ipa))
        if APP + str(info.get("CFBundleExecutable")) not in built:
            problems.append("the app's own program is missing")
        problems.extend(f"{name.removeprefix(APP)} isn't built for an iPhone alone, but for {made_for or 'nothing'}"
                        for name, made_for in built.items() if made_for != {(ARM64, IPHONE)})
        for name in names:
            if re.fullmatch(re.escape(APP) + r"PlugIns/[^/]+\.appex/Info\.plist", name):
                part = plistlib.loads(ipa.read(name))
                for key in ("CFBundleVersion", "CFBundleShortVersionString"):
                    if part.get(key) != info.get(key):
                        problems.append(f"{name.removeprefix(APP)}: {key} is {part.get(key)!r}, not the app's")
                if not str(part.get("CFBundleIdentifier")).startswith("com.cidy02.Kudos."):
                    problems.append(f"{name.removeprefix(APP)}: {part.get('CFBundleIdentifier')!r} isn't part of the app")
                if name.removesuffix("Info.plist") + str(part.get("CFBundleExecutable")) not in built:
                    problems.append(f"{name.removeprefix(APP)}: its program is missing")
        for name in names:
            if re.search(r"embedded\.mobileprovision$|/_CodeSignature/|\.xctest/|/XCTest|/Testing\.framework/|\.debug\.dylib$", name):
                problems.append(f"{name} doesn't belong in a build that is handed out unsigned")
            if name.endswith((".p8", ".p12", ".mobileprovision", ".cer", ".env")):
                problems.append(f"{name} looks like a key or a certificate")
    return info, problems


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("ipa")
    parser.add_argument("--commit", required=True)
    parser.add_argument("--build", required=True)
    parser.add_argument("--project", required=True)
    args = parser.parse_args()
    info, problems = look(args.ipa, args.commit, args.build, pathlib.Path(args.project).read_text())
    for problem in problems:
        print(f"::error::{pathlib.Path(args.ipa).name}: {problem}", file=sys.stderr)
    print(info.get("CFBundleShortVersionString"))
    return 1 if problems else 0


if __name__ == "__main__":
    sys.exit(main())
