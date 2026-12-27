#!/usr/bin/env python3
"""Takes the older library out of the log of a job that ran make-fixture.sh.

    gh api repos/<owner>/<repo>/actions/jobs/<id>/logs > job.log
    Scripts/ci/upgrade/from-log.py job.log KudosTests/Fixtures/Upgrade
"""

import base64
import io
import pathlib
import re
import sys
import tarfile


def main():
    lines = [re.sub(r"^\ufeff?\S+Z ", "", line.rstrip("\r\n")) for line in open(sys.argv[1], encoding="utf-8")]
    start = next(i for i, line in enumerate(lines) if line.startswith("UPGRADE-FIXTURE-START "))
    name = lines[start].split()[1]
    if not re.fullmatch(r"library-[0-9-]+[0-9a-f]{9}", name):
        raise SystemExit(f"odd name: {name}")
    end = lines.index("UPGRADE-FIXTURE-END", start)
    packed = base64.b64decode("".join(lines[start + 1:end]), validate=True)
    out = pathlib.Path(sys.argv[2])
    out.mkdir(parents=True, exist_ok=True)
    with tarfile.open(fileobj=io.BytesIO(packed), mode="r:gz") as archive:
        for wanted in (f"{name}.zip", f"{name}.json"):
            data = archive.extractfile(wanted).read()
            (out / wanted).write_bytes(data)
            print(f"{out / wanted}: {len(data)} bytes")


if __name__ == "__main__":
    main()
