# Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
"""Optional check against PDFs that LibreOffice writes (embedded subset fonts, real word processor layout).
Skipped when soffice is not installed. All text is invented.

usage: python3 libreoffice_check.py KPL_DUMP BUILD_DIR"""

import json
import os
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import make_test_pdfs as m  # noqa: E402


def build(build_dir, name, style):
    paras = "".join(f"<p>{p}</p>" for p in m.PROSE[:3])
    html = (f"<html><head><style>{style}</style></head><body><h1 style=\"text-align:center\">Chapter One</h1>"
            "<p>She <i>whispered</i> the name and then she <b>shouted</b> it, and the harbour gave back "
            f"<b><i>both</i></b> in turn.</p>{paras}<p style=\"text-align:center\">* * *</p>{paras}</body></html>")
    source = os.path.join(build_dir, name + ".html")
    with open(source, "w", encoding="utf-8") as handle:
        handle.write(html)
    subprocess.run(["soffice", "--headless", "--convert-to", "pdf", "--outdir", build_dir, source],
                   check=True, capture_output=True, timeout=180)
    return os.path.join(build_dir, name + ".pdf")


def main():
    tool, build_dir = sys.argv[1], os.path.join(sys.argv[2], "libreoffice")
    if shutil.which("soffice") is None:
        print("soffice not installed; LibreOffice check skipped")
        return 0
    os.makedirs(build_dir, exist_ok=True)
    expected = (["Chapter One", "She whispered the name and then she shouted it, and the harbour gave back both in turn."]
                + m.PROSE[:3] + ["* * *"] + m.PROSE[:3])
    failures = 0
    for name, style in (("spaced", ""), ("indented", "p { margin: 0; text-indent: 2em; }")):
        doc = json.loads(subprocess.run([tool, "paragraphs", build(build_dir, name, style)], capture_output=True,
                                        text=True, check=True).stdout)
        blocks = [b for page in doc["pages"] for b in page["blocks"]]
        got = [b["text"] for b in blocks]
        if got != expected:
            failures += 1
            print(f"FAIL libreoffice {name}: paragraphs differ")
            for line in got:
                print("   ", line[:100])
        elif blocks[1]["italic"] != ["whispered", "both"] or blocks[1]["bold"] != ["shouted", "both"]:
            failures += 1
            print(f"FAIL libreoffice {name}: styles {blocks[1]['italic']} {blocks[1]['bold']}")
        elif not (blocks[0]["centered"] and blocks[0]["larger"]):
            failures += 1
            print(f"FAIL libreoffice {name}: heading flags")
    print(f"LibreOffice check: {failures} failures")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
