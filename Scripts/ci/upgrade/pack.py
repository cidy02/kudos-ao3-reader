#!/usr/bin/env python3
"""Packs what UpgradeFixtureMaker.swift copied out: <name>.zip (the library) and <name>.json (its facts).

    Scripts/ci/upgrade/pack.py <the maker's output directory> <path without extension>
"""

import json
import pathlib
import sys
import zipfile


def main():
    made, target = pathlib.Path(sys.argv[1]), sys.argv[2]
    facts = json.loads((made / "facts.json").read_text())
    library = made / "library"
    files = sorted(p for p in library.rglob("*") if p.is_file())
    names = [p.relative_to(library).as_posix() for p in files]
    books = {n for n in names if n.startswith("Works/")}
    expected = {f"Works/{w['assetIdentifier']}" for w in facts["works"] if w["hasEPUB"]}
    if books != expected:
        raise SystemExit(f"the books on disk don't match the facts: {sorted(books ^ expected)}")
    with zipfile.ZipFile(target + ".zip", "w", zipfile.ZIP_DEFLATED) as archive:
        for path, name in zip(files, names):
            item = zipfile.ZipInfo(name, (2026, 1, 1, 0, 0, 0))
            item.compress_type = zipfile.ZIP_DEFLATED
            archive.writestr(item, path.read_bytes())
    pathlib.Path(target + ".json").write_text(json.dumps(facts, indent=1, sort_keys=True, ensure_ascii=False) + "\n")
    print(f"{target}.zip: {pathlib.Path(target + '.zip').stat().st_size} bytes, {len(names)} files")


if __name__ == "__main__":
    main()
