#!/usr/bin/env python3
"""Writes the invented books that the older version of Kudos imports (UpgradeFixtureMaker.swift).

    Scripts/ci/upgrade/books.py <output directory>

They come from the made-up AO3 of the integration tests, so they are shaped like the files AO3 makes. Two more are
made here: a work that gets deleted for good, and a book that never came from AO3.
"""

import copy
import io
import pathlib
import sys
import zipfile

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent.parent / "fake-ao3"))

import pages  # noqa: E402
import world  # noqa: E402

DELETED_FOR_GOOD = 910007
NOT_FROM_AO3 = "boathouse"


def work(identifier, title, author, summary):
    made = copy.deepcopy(world.WORKS[1])
    made.update(id=identifier, title=title, author=author, summary=summary)
    return made


def without_ao3(book, identifier):
    """The same file with no AO3 address in it, as from any other site or a friend."""
    out = io.BytesIO()
    with zipfile.ZipFile(io.BytesIO(book)) as source, zipfile.ZipFile(out, "w") as archive:
        for item in source.infolist():
            data = source.read(item)
            if item.filename.endswith((".xhtml", ".opf", ".ncx")):
                data = data.replace(b"https://archiveofourown.org/", b"https://boathouse.example/")
                data = data.replace(f"/works/{identifier}".encode(), b"/notes/1")
            archive.writestr(item, data, item.compress_type)
    if b"archiveofourown" in out.getvalue():
        raise SystemExit("the book that isn't from AO3 still names it")
    return out.getvalue()


def main():
    out = pathlib.Path(sys.argv[1])
    out.mkdir(parents=True, exist_ok=True)
    for made in world.WORKS + [work(DELETED_FOR_GOOD, "Wet Paint on the Pier", "bramblewick", "Deleted for good.")]:
        (out / f"{made['id']}.epub").write_bytes(pages.epub(made))
    other = work(910099, "Notes from the Boathouse", "ferrow", "A book that never was on the archive.")
    (out / f"{NOT_FROM_AO3}.epub").write_bytes(without_ao3(pages.epub(other), 910099))


if __name__ == "__main__":
    main()
