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
        "kashida_a": ([" ".join(pick.choice(words) for _ in range(40)) + "." for _ in range(3)], "DejaVu Sans", 12),
        "kashida_b": ([" ".join(words[(index * 7) % len(words)] for index in range(40)) + "." for _ in range(3)],
                      "DejaVu Sans", 12),
    }
    # FreeSans draws long stretches as two strokes, and PDFium reads a stretched word's closing space between its
    # pieces. Small type stretches more.
    for size in (9, 12):
        pick = random.Random(size)
        documents[f"kashida_freesans_{size}"] = ([" ".join(pick.choice(words) for _ in range(45)) + "."
                                                  for _ in range(3)], "FreeSans", size)
    failures = 0
    for name, (paragraphs, font, size) in documents.items():
        body = "".join(f'<text:p text:style-name="AR">{text}</text:p>' for text in paragraphs)
        source = os.path.join(build_dir, name + ".fodt")
        with open(source, "w", encoding="utf-8") as handle:
            handle.write(KASHIDA_DOCUMENT.format(body=body).replace("'DejaVu Sans'", f"'{font}'")
                         .replace("12pt", f"{size}pt"))
        subprocess.run(["soffice", "--headless", "--convert-to", "pdf", "--outdir", build_dir, source],
                       check=True, capture_output=True, timeout=180)
        doc = json.loads(subprocess.run([tool, "paragraphs", os.path.join(build_dir, name + ".pdf")],
                                        capture_output=True, text=True, check=True).stdout)
        got = " ".join(b["text"] for page in doc["pages"] for b in page["blocks"]).replace(".", " ").split()
        unknown = [word for word in got if word not in words]
        if unknown or len(got) != sum(len(text.split()) for text in paragraphs):
            print(f"FAIL libreoffice {name}: {len(got)} words, unknown {unknown[:8]}")
            failures += 1
    return failures


LAM_ALEF = ["قال لا أعرف والله إلا السلام عليكم", "لم يقل شيئا ثم قال سلام لا أكثر"]


def check_lam_alef(tool, build_dir):
    """Arabic set ragged in DejaVu Sans: lam with alef is one glyph, which PDFium reports as two characters with the
    same box, in visual order. They must come out in reading order, so the text matches the source. Returns the
    failure count."""
    body = "".join(f'<text:p text:style-name="AR">{text}</text:p>' for text in LAM_ALEF)
    source = os.path.join(build_dir, "lamalef.fodt")
    with open(source, "w", encoding="utf-8") as handle:
        handle.write(KASHIDA_DOCUMENT.format(body=body).replace('fo:text-align="justify"', 'fo:text-align="end"'))
    subprocess.run(["soffice", "--headless", "--convert-to", "pdf", "--outdir", build_dir, source],
                   check=True, capture_output=True, timeout=180)
    doc = json.loads(subprocess.run([tool, "paragraphs", os.path.join(build_dir, "lamalef.pdf")],
                                    capture_output=True, text=True, check=True).stdout)
    got = [" ".join(b["text"].split()) for page in doc["pages"] for b in page["blocks"]]
    if got != LAM_ALEF:
        print("FAIL libreoffice lamalef: lam-alef out of reading order")
        for line in got:
            print("   ", line)
        return 1
    return 0


DIALOGUE_WORDS = ("the keeper lantern harbour gull tide rope bell slipway ferry fog quay window stair lamp evening "
                  "she he they walked counted watched said whispered laughed nothing quietly slowly again before "
                  "after over under and but so because while until when then into onto across a an old grey long "
                  "cold small bright").split()


def dialogue_paragraphs(seed, count):
    """Invented paragraphs: lines of dialogue (one line each) mixed with narration of one to six sentences."""
    rng = random.Random(seed)

    def sentence(words):
        text = " ".join(rng.choice(DIALOGUE_WORDS) for _ in range(words))
        return text[0].upper() + text[1:] + rng.choice(".?!.")

    paragraphs = []
    for _ in range(count):
        if rng.random() < 0.35:
            paragraphs.append(f"\u201c{sentence(rng.randint(2, 7))}\u201d {rng.choice(['she said.', 'he said.'])}")
        else:
            paragraphs.append(" ".join(sentence(rng.randint(4, 18)) for _ in range(rng.randint(1, 6))))
    return paragraphs


DIALOGUE_DOCUMENT = """<?xml version="1.0" encoding="UTF-8"?>
<office:document xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"
 xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0"
 xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"
 xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0"
 xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0"
 office:version="1.3" office:mimetype="application/vnd.oasis.opendocument.text">
<office:font-face-decls><style:font-face style:name="F" svg:font-family="'{font}'"/></office:font-face-decls>
<office:styles><style:default-style style:family="paragraph"><style:text-properties style:font-name="F"
 fo:font-size="12pt" fo:language="en" fo:country="US"/></style:default-style>
<style:style style:name="Standard" style:family="paragraph"/></office:styles>
<office:automatic-styles><style:style style:name="P" style:family="paragraph" style:parent-style-name="Standard">
<style:paragraph-properties fo:text-align="{align}" fo:margin-bottom="0in" fo:text-indent="{indent}"/></style:style>
</office:automatic-styles>
<office:body><office:text>{body}</office:text></office:body></office:document>
"""


def check_dialogue_runs(tool, build_dir):
    """Paragraphs marked by a first-line indent alone, with runs of one-line dialogue: no paragraph may be cut in two
    within a page (runs of one-liners may still join, REVIEW-LATER item 49). Returns the failure count."""
    failures = 0
    for align, font in (("start", "DejaVu Sans"), ("justify", "Liberation Serif")):
        paragraphs = dialogue_paragraphs(4, 40)
        indent = "0.3in"
        name = f"dialogue_{align}"
        source = os.path.join(build_dir, name + ".fodt")
        body = "".join(f'<text:p text:style-name="P">{text}</text:p>' for text in paragraphs)
        with open(source, "w", encoding="utf-8") as handle:
            handle.write(DIALOGUE_DOCUMENT.format(font=font, align=align, indent=indent, body=body))
        subprocess.run(["soffice", "--headless", "--convert-to", "pdf", "--outdir", build_dir, source],
                       check=True, capture_output=True, timeout=180)
        doc = json.loads(subprocess.run([tool, "paragraphs", os.path.join(build_dir, name + ".pdf")],
                                        capture_output=True, text=True, check=True).stdout)
        pages = [[" ".join(b["text"].split()) for b in page["blocks"]] for page in doc["pages"]]
        blocks = [block for page in pages for block in page]
        blocks += [pages[i][-1] + " " + pages[i + 1][0] for i in range(len(pages) - 1) if pages[i] and pages[i + 1]]
        cut = [text for text in paragraphs if not any(text in block for block in blocks)]
        if cut:
            failures += 1
            print(f"FAIL libreoffice {name}: {len(cut)} paragraphs cut in two")
            for text in cut[:3]:
                print("   ", text[:100])
    return failures


def check_word_drop_cap(tool, build_dir):
    """A drop cap three lines tall that is a whole word with an opening quote mark: the lines beside it, and the full
    lines below it, are one paragraph (they are not an inset quote). Returns the failure count."""
    rng = random.Random(7)
    words = DIALOGUE_WORDS

    def sentence():
        text = " ".join(rng.choice(words) for _ in range(rng.randint(6, 14)))
        return text[0].upper() + text[1:] + "."

    rest = [" ".join(sentence() for _ in range(5)) for _ in range(2)]
    style = ('<style:style style:name="D" style:family="paragraph" style:parent-style-name="Standard">'
             '<style:paragraph-properties fo:text-align="justify" fo:margin-bottom="0.1in">'
             '<style:drop-cap style:lines="3" style:length="word" style:distance="0.05in"/>'
             '</style:paragraph-properties></style:style>')
    body = "".join(f'<text:p text:style-name="D">\u201cFloat {text}</text:p>' for text in rest)
    document = DIALOGUE_DOCUMENT.format(font="Liberation Serif", align="justify", indent="0in", body=body)
    document = document.replace("</office:automatic-styles>", style + "</office:automatic-styles>")
    source = os.path.join(build_dir, "wordcap.fodt")
    with open(source, "w", encoding="utf-8") as handle:
        handle.write(document)
    subprocess.run(["soffice", "--headless", "--convert-to", "pdf", "--outdir", build_dir, source],
                   check=True, capture_output=True, timeout=180)
    doc = json.loads(subprocess.run([tool, "paragraphs", os.path.join(build_dir, "wordcap.pdf")],
                                    capture_output=True, text=True, check=True).stdout)
    blocks = [" ".join(b["text"].split()) for page in doc["pages"] for b in page["blocks"]]
    cut = [text for text in rest if not any(text in block for block in blocks)]
    if cut:
        print(f"FAIL libreoffice wordcap: {len(cut)} paragraphs beside a word drop cap cut in two")
        for block in blocks:
            print("   ", block[:100])
        return 1
    return 0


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
    failures += check_lam_alef(tool, build_dir)
    failures += check_dialogue_runs(tool, build_dir)
    failures += check_word_drop_cap(tool, build_dir)
    print(f"LibreOffice check: {failures} failures")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
