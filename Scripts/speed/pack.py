#!/usr/bin/env python3
"""Prints a run's results into the job log as one block of text, for a reader who can open logs but not artifacts.

    pack.py RESULTS            print
    pack.py unpack LOG FOLDER  turn a downloaded log back into files

Holds the figures, the folded recording, what a stuck run was doing, and small pictures of one run per build.
Everything in a speed run is invented, so nothing in here is private.
"""
import base64
import io
import re
import shutil
import subprocess
import sys
import tarfile
from pathlib import Path

BEGIN, END = "KUDOS-PACK-BEGIN", "KUDOS-PACK-END"


def small(picture):
    """A phone-sized JPEG of a picture."""
    if shutil.which("sips"):
        out = Path("/tmp/pack.jpg")
        subprocess.run(["sips", "-s", "format", "jpeg", "-s", "formatOptions", "45", "-Z", "520", str(picture),
                        "--out", str(out)], check=True, capture_output=True)
        return out.read_bytes()
    from PIL import Image
    image = Image.open(picture).convert("RGB")
    image.thumbnail((520, 520))
    out = io.BytesIO()
    image.save(out, "JPEG", quality=45)
    return out.getvalue()


def pack(root):
    data = io.BytesIO()
    with tarfile.open(fileobj=data, mode="w:xz") as tar:
        def add(name, body):
            info = tarfile.TarInfo(name)
            info.size = len(body)
            tar.addfile(info, io.BytesIO(body))
        for file in sorted(path for path in root.rglob("*") if path.is_file()):
            name = str(file.relative_to(root))
            if any(part.endswith(".trace") for part in file.parts) or file.suffix == ".xml":
                continue
            if file.suffix == ".png":
                first = sorted(file.parent.parent.glob("*/times.json"))
                if "trouble" in file.parts or (first and first[0].parent == file.parent):
                    add(name[:-4] + ".jpg", small(file))
            elif file.stat().st_size < 3_000_000 or file.name.endswith("json.gz"):
                add(name, file.read_bytes())
            else:
                add(name, file.read_bytes()[:3_000_000])
    text = base64.b64encode(data.getvalue()).decode()
    print(f"{BEGIN} {len(text)}")
    for at in range(0, len(text), 1_000):
        print(text[at:at + 1_000])
    print(END)


def unpack(log, folder):
    lines = [re.sub(r"^\S+Z ", "", line.rstrip("\n")) for line in open(log, encoding="utf-8-sig", errors="replace")]
    start = max(index for index, line in enumerate(lines) if line.startswith(BEGIN))
    stop = lines.index(END, start)
    text = "".join(lines[start + 1:stop])
    if len(text) != int(lines[start].split()[1]):
        sys.exit("the block in the log is damaged")
    with tarfile.open(fileobj=io.BytesIO(base64.b64decode(text)), mode="r:xz") as tar:
        tar.extractall(folder, filter="data")


if __name__ == "__main__":
    if len(sys.argv) == 4 and sys.argv[1] == "unpack":
        unpack(sys.argv[2], sys.argv[3])
    elif len(sys.argv) == 2:
        pack(Path(sys.argv[1]))
    else:
        sys.exit(__doc__)
