# Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
"""Optional check against PDFs that LibreOffice writes (embedded subset fonts, real word processor layout).
Skipped when soffice is not installed. All text is invented.

usage: python3 libreoffice_check.py KPL_DUMP BUILD_DIR"""

import json
import os
import random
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


SOFT_BREAK = ["The rain had stopped by the time she reached the old house on the hill and the windows were dark. "
              "She stood at the gate for a long while.", "He said nothing.",
              "Then she went inside, and the door closed behind her with a sound like a sigh, and the house was quiet "
              "again for the rest of the night."]


def check_soft_breaks(tool, build_dir):
    """A justified paragraph with manual line breaks: LibreOffice stretches the line before each break across the
    measure, drawing its words one by one with wide gaps. It must stay one paragraph. Returns the failure count."""
    html = ("<html><body style=\"font-family:'Liberation Serif'; font-size:12pt\">"
            f"<p style=\"text-align:justify\">{'<br>'.join(SOFT_BREAK)}</p>"
            f"<p style=\"text-align:justify\">{m.PROSE[0]}</p></body></html>")
    source = os.path.join(build_dir, "softbreak.html")
    with open(source, "w", encoding="utf-8") as handle:
        handle.write(html)
    subprocess.run(["soffice", "--headless", "--convert-to", "pdf", "--outdir", build_dir, source],
                   check=True, capture_output=True, timeout=180)
    doc = json.loads(subprocess.run([tool, "paragraphs", os.path.join(build_dir, "softbreak.pdf")],
                                    capture_output=True, text=True, check=True).stdout)
    got = [" ".join(b["text"].split()) for page in doc["pages"] for b in page["blocks"]]
    if got != [" ".join(SOFT_BREAK), m.PROSE[0]]:
        print("FAIL libreoffice softbreak: paragraph with manual line breaks split")
        for line in got:
            print("   ", line[:100])
        return 1
    return 0


KASHIDA_WORDS = "كتب الولد رسالة طويلة إلى صديقه في المدينة البعيدة وانتظر الرد كل صباح عند باب البيت القديم قرب البحر"


KASHIDA_DOCUMENT = """<?xml version="1.0" encoding="UTF-8"?>
<office:document xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"
 xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0"
 xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"
 xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0"
 xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0"
 office:version="1.3" office:mimetype="application/vnd.oasis.opendocument.text">
<office:font-face-decls><style:font-face style:name="F" svg:font-family="'DejaVu Sans'"/></office:font-face-decls>
<office:styles><style:default-style style:family="paragraph"><style:text-properties style:font-name="F"
 fo:font-size="12pt" fo:language="en" fo:country="US"/></style:default-style>
<style:style style:name="Standard" style:family="paragraph"/></office:styles>
<office:automatic-styles><style:style style:name="AR" style:family="paragraph" style:parent-style-name="Standard">
<style:paragraph-properties fo:text-align="justify" style:writing-mode="rl-tb" fo:margin-bottom="0.1in"/>
<style:text-properties style:font-name-complex="F" style:font-size-complex="12pt" style:language-complex="ar"
 style:country-complex="EG"/></style:style></office:automatic-styles>
<office:body><office:text>{body}</office:text></office:body></office:document>
"""


def check_kashida(tool, build_dir):
    """Justified Arabic paragraphs: LibreOffice stretches words with kashida, which PDFium reports as whatever the
    embedded font's text map gives (control characters, or "$"). They must not come out as text or hyphens, nor split
    a word where they stood. The two documents differ only in their words, which changes the map LibreOffice writes.
    Returns the failure count."""
    words = KASHIDA_WORDS.split()
    pick = random.Random(2)
    documents = {
        "kashida_a": [" ".join(pick.choice(words) for _ in range(40)) + "." for _ in range(3)],
        "kashida_b": [" ".join(words[(index * 7) % len(words)] for index in range(40)) + "." for _ in range(3)],
    }
    failures = 0
    for name, paragraphs in documents.items():
        body = "".join(f'<text:p text:style-name="AR">{text}</text:p>' for text in paragraphs)
        source = os.path.join(build_dir, name + ".fodt")
        with open(source, "w", encoding="utf-8") as handle:
            handle.write(KASHIDA_DOCUMENT.format(body=body))
        subprocess.run(["soffice", "--headless", "--convert-to", "pdf", "--outdir", build_dir, source],
                       check=True, capture_output=True, timeout=180)
        doc = json.loads(subprocess.run([tool, "paragraphs", os.path.join(build_dir, name + ".pdf")],
                                        capture_output=True, text=True, check=True).stdout)
        got = " ".join(b["text"] for page in doc["pages"] for b in page["blocks"]).replace(".", " ").split()
        unknown = [word for word in got if word not in words]
        if unknown or len(got) != 120:
            print(f"FAIL libreoffice {name}: {len(got)} words, unknown {unknown[:8]}")
            failures += 1
    return failures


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
    failures += check_soft_breaks(tool, build_dir)
    failures += check_kashida(tool, build_dir)
    print(f"LibreOffice check: {failures} failures")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
