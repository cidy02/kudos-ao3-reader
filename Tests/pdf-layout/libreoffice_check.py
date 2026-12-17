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


def check_dialogue_cuts(tool, build_dir):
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


def convert(build_dir, name, document, tool):
    """Writes `document` (flat ODT), has LibreOffice set it as a PDF, and returns its blocks' texts, page by page,
    with white space folded."""
    source = os.path.join(build_dir, name + ".fodt")
    with open(source, "w", encoding="utf-8") as handle:
        handle.write(document)
    subprocess.run(["soffice", "--headless", "--convert-to", "pdf", "--outdir", build_dir, source],
                   check=True, capture_output=True, timeout=180)
    doc = json.loads(subprocess.run([tool, "paragraphs", os.path.join(build_dir, name + ".pdf")],
                                    capture_output=True, text=True, check=True).stdout)
    return [[" ".join(b["text"].split()) for b in page["blocks"]] for page in doc["pages"]]


def narration(seed, count):
    """Invented paragraphs of two to six sentences."""
    rng = random.Random(seed)

    def sentence():
        text = " ".join(rng.choice(DIALOGUE_WORDS) for _ in range(rng.randint(4, 16)))
        return text[0].upper() + text[1:] + rng.choice(".?!.")

    return [" ".join(sentence() for _ in range(rng.randint(2, 6))) for _ in range(count)]


DINKUS_DOCUMENT = """<?xml version="1.0" encoding="UTF-8"?>
<office:document xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"
 xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0"
 xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"
 xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0"
 xmlns:svg="urn:oasis:names:tc:opendocument:xmlns:svg-compatible:1.0"
 office:version="1.3" office:mimetype="application/vnd.oasis.opendocument.text">
<office:font-face-decls><style:font-face style:name="F" svg:font-family="'{font}'"/></office:font-face-decls>
<office:styles><style:default-style style:family="paragraph"><style:text-properties style:font-name="F"
 fo:font-size="{size}pt" fo:language="en" fo:country="US" fo:hyphenate="false"/></style:default-style>
<style:style style:name="Standard" style:family="paragraph"/></office:styles>
<office:automatic-styles>
<style:page-layout style:name="B"><style:page-layout-properties fo:page-width="6in" fo:page-height="9in"
 fo:margin-left="0.9in" fo:margin-right="0.9in" fo:margin-top="0.8in" fo:margin-bottom="0.8in"/></style:page-layout>
<style:style style:name="P" style:family="paragraph" style:parent-style-name="Standard">
<style:paragraph-properties fo:text-align="start" fo:margin-bottom="0in" fo:text-indent="0.5in"/></style:style>
<style:style style:name="C" style:family="paragraph" style:parent-style-name="P">
<style:paragraph-properties fo:text-align="center" fo:text-indent="0in"/></style:style>
</office:automatic-styles>
<office:master-styles><style:master-page style:name="Standard" style:page-layout-name="B"/></office:master-styles>
<office:body><office:text>{body}</office:text></office:body></office:document>
"""


def check_dinkus_before_indent(tool, build_dir):
    """Ragged paragraphs marked by a first-line indent alone, with centred dinkuses ("* * *") between them and no
    space around them: the first line of a paragraph after a dinkus, from the indent and about as far from the right
    edge, looks centred too, but must not join the dinkus. Returns the failure count."""
    failures = 0
    for font, size, seed in (("FreeSerif", 10, 3), ("Liberation Serif", 11, 7), ("DejaVu Sans", 10, 11)):
        story = narration(seed, 24)
        body = ""
        for index, text in enumerate(story):
            body += f'<text:p text:style-name="P">{text}</text:p>'
            if index % 2 == 1 and index + 1 < len(story):
                body += '<text:p text:style-name="C">* * *</text:p>'
        name = f"dinkus_{seed}"
        source = os.path.join(build_dir, name + ".fodt")
        with open(source, "w", encoding="utf-8") as handle:
            handle.write(DINKUS_DOCUMENT.format(font=font, size=size, body=body))
        subprocess.run(["soffice", "--headless", "--convert-to", "pdf", "--outdir", build_dir, source],
                       check=True, capture_output=True, timeout=180)
        doc = json.loads(subprocess.run([tool, "paragraphs", os.path.join(build_dir, name + ".pdf")],
                                        capture_output=True, text=True, check=True).stdout)
        joined = [b["text"] for page in doc["pages"] for b in page["blocks"]
                  if b["text"].startswith("* * *") and b["text"].strip() != "* * *"]
        if joined:
            failures += 1
            print(f"FAIL libreoffice {name}: {len(joined)} dinkuses joined the paragraph after them")
            for text in joined[:3]:
                print("   ", text[:100])
    return failures


def check_line_spacing(tool, build_dir):
    """Paragraphs marked by a first-line indent alone, set at 1.5 and double line spacing: the page's paragraph
    indent edge is still found, so no paragraph's first line is cut off, and a last word wrapped under a first line
    (left of its indent) stays with it. Returns the failure count."""
    failures = 0
    for spacing, seed in (("150%", 2), ("200%", 2), ("150%", 10)):
        paragraphs = narration(seed, 14)
        body = "".join(f'<text:p text:style-name="P">{text}</text:p>' for text in paragraphs)
        document = DIALOGUE_DOCUMENT.format(font="Liberation Serif", align="start", indent="0.5in", body=body)
        document = document.replace('fo:margin-bottom="0in"', f'fo:margin-bottom="0in" fo:line-height="{spacing}"')
        name = f"spacing_{spacing[:-1]}_{seed}"
        pages = convert(build_dir, name, document, tool)
        blocks = [block for page in pages for block in page]
        blocks += [pages[i][-1] + " " + pages[i + 1][0] for i in range(len(pages) - 1) if pages[i] and pages[i + 1]]
        cut = [text for text in paragraphs if text not in blocks]
        if cut:
            failures += 1
            print(f"FAIL libreoffice {name}: {len(cut)} paragraphs cut or joined")
            for text in cut[:3]:
                print("   ", text[:100])
    return failures


def check_quote_inset_by_indent(tool, build_dir):
    """Paragraphs with a half-inch first-line indent around block quotes set in half an inch on both sides (so the
    quote's lines start where the paragraphs' first lines do), justified, one with a blank paragraph before and
    after it: each quote is one block of its own, and the blank lines are no scene breaks. Returns the
    failure count."""
    # Set ragged, a quote's lines and a following paragraph's first line can end anywhere short of the margin, so
    # only a justified page shows where the quote ends (REVIEW-LATER: ragged inset quotes).
    failures = 0
    quote_style = ('<style:style style:name="Q" style:family="paragraph" style:parent-style-name="Standard">'
                   '<style:paragraph-properties fo:text-align="{align}" fo:margin-left="0.5in" '
                   'fo:margin-right="0.5in" fo:margin-bottom="0in"/><style:text-properties fo:font-style="italic"/>'
                   '</style:style>')
    for align, seed in (("justify", 9), ("justify", 3)):
        paragraphs = narration(seed, 12)
        quotes = [paragraphs[2], paragraphs[6], paragraphs[9]]

        def p(text, style):
            return f'<text:p text:style-name="{style}">{text}</text:p>'

        body = ""
        for index, text in enumerate(paragraphs):
            if index == 6:
                body += p("", "P") + p(text, "Q") + p("", "P")
            else:
                body += p(text, "Q" if text in quotes else "P")
        document = DIALOGUE_DOCUMENT.format(font="Liberation Serif", align="justify", indent="0.5in", body=body)
        document = document.replace("</office:automatic-styles>",
                                    quote_style.format(align=align) + "</office:automatic-styles>")
        name = f"quote_by_indent_{seed}"
        pages = convert(build_dir, name, document, tool)
        blocks = [block for page in pages for block in page]
        joined = blocks + [pages[i][-1] + " " + pages[i + 1][0] for i in range(len(pages) - 1)
                           if pages[i] and pages[i + 1]]
        wrong = [text for text in quotes if text not in joined] + [block for block in blocks if block == "* * *"]
        if wrong:
            failures += 1
            print(f"FAIL libreoffice {name}: {len(wrong)} quotes not whole and alone, or scene breaks")
            for block in blocks:
                print("   ", block[:100])
    return failures


RTL_MARKS = [
    ("he", "DejaVu Sans", "הילד כתב (הים) ואמר «שלום» ואז לא…לא ושתק ליד הבית"),
    ("ar", "DejaVu Sans", "كتب الولد (البحر) وقال «صباح» ثم لا…لا وسكت عند الباب"),
    ("dv", "FreeSerif", "ދިވެހި ބަސް މައިކަންދު ދިވެހި ބަސް މައިކަންދު ދިވެހި ބަސް"),
]


def check_rtl_marks(tool, build_dir):
    """Right-to-left paragraphs set ragged: brackets and guillemets read in their own order (not as the mirrored
    glyphs drawn), an ellipsis between two letters stays (it is no kashida stretch), and Thaana is read as
    right-to-left text. PDFium gives an ellipsis glyph as "...". Returns the failure count."""
    failures = 0
    for language, font, text in RTL_MARKS:
        document = KASHIDA_DOCUMENT.replace("'DejaVu Sans'", f"'{font}'").replace('fo:text-align="justify"',
                                                                                  'fo:text-align="end"')
        document = document.replace('style:language-complex="ar"', f'style:language-complex="{language}"')
        body = f'<text:p text:style-name="AR">{text}</text:p>'
        got = [block for page in convert(build_dir, f"rtl_marks_{language}", document.format(body=body), tool)
               for block in page]
        if got != [text.replace("\u2026", "...")]:
            failures += 1
            print(f"FAIL libreoffice rtl_marks_{language}: {got}")
    return failures


def check_letter_drop_caps(tool, build_dir):
    """Three-line drop caps that are an accented capital (sized to fit its accent, so the letter stands lower than a
    plain one of that size) or a figure: each paragraph comes out whole. Returns the failure count."""
    rng = random.Random(11)

    def sentence():
        text = " ".join(rng.choice(DIALOGUE_WORDS) for _ in range(rng.randint(6, 14)))
        return text[0].upper() + text[1:] + "."

    openings = ("Élodie walked down to the quay.", "Ángel counted the boats.", "1990 was a long year.")
    paragraphs = [opening + " " + " ".join(sentence() for _ in range(4)) for opening in openings]
    style = ('<style:style style:name="D" style:family="paragraph" style:parent-style-name="Standard">'
             '<style:paragraph-properties fo:text-align="justify" fo:margin-bottom="0.1in">'
             '<style:drop-cap style:lines="3" style:length="1" style:distance="0.05in"/>'
             '</style:paragraph-properties></style:style>')
    body = "".join(f'<text:p text:style-name="D">{text}</text:p>' for text in paragraphs)
    document = DIALOGUE_DOCUMENT.format(font="Liberation Serif", align="justify", indent="0in", body=body)
    document = document.replace("</office:automatic-styles>", style + "</office:automatic-styles>")
    blocks = [block for page in convert(build_dir, "lettercaps", document, tool) for block in page]
    if blocks != paragraphs:
        print("FAIL libreoffice lettercaps: paragraphs beside an accented or figure drop cap cut or misjoined")
        for block in blocks:
            print("   ", block[:100])
        return 1
    return 0


def check_dialogue_scene_breaks(tool, build_dir):
    """Paragraphs marked by a first-line indent alone, at 1.5 and double line spacing, with runs of two or three
    one-line dialogue paragraphs, some followed by a blank paragraph: each blank paragraph, and nothing else, is a
    scene break (a gap between two one-liners is measured against the page's line spacing). Also in FreeSerif, whose
    lines' boxes are taller than their step. Returns the failure count."""
    failures = 0
    flush = ('<style:style style:name="F" style:family="paragraph" style:parent-style-name="P">'
             '<style:paragraph-properties fo:text-indent="0in"/></style:style>')
    for spacing, seed, font in (("100%", 5, "Liberation Serif"), ("150%", 8, "Liberation Serif"),
                                ("200%", 11, "Liberation Serif"), ("100%", 24, "FreeSerif")):
        rng = random.Random(seed)
        story = narration(seed, 12)
        body = ""
        breaks_after = []
        for index, text in enumerate(story):
            body += f'<text:p text:style-name="P">{text}</text:p>'
            run = dialogue_lines(rng, rng.randint(2, 3))
            body += "".join(f'<text:p text:style-name="P">{line}</text:p>' for line in run)
            if index % 3 == 1 and index + 1 < len(story):
                body += '<text:p text:style-name="P"/>'
                breaks_after.append(story[index + 1])
        body = body.replace('<text:p text:style-name="P"/><text:p text:style-name="P">',
                            '<text:p text:style-name="P"/><text:p text:style-name="F">')
        document = DIALOGUE_DOCUMENT.format(font=font, align="justify", indent="0.4in", body=body)
        document = document.replace('fo:margin-bottom="0in"', f'fo:margin-bottom="0in" fo:line-height="{spacing}"')
        document = document.replace("</office:automatic-styles>", flush + "</office:automatic-styles>")
        name = f"dialogue_breaks_{spacing[:-1]}_{seed}"
        pages = convert(build_dir, name, document, tool)
        blocks = [block for page in pages for block in page]
        # A blank paragraph that falls at the foot or head of a page leaves no gap to see.
        tops = [page[0] for page in pages if page]
        breaks_after = [text for text in breaks_after if not any(top.startswith(text[:40]) for top in tops)]
        expected_breaks = len(breaks_after)
        found = [blocks[i + 1] for i, block in enumerate(blocks[:-1]) if block == "* * *"]
        wrong = len(found) != expected_breaks or any(not after.startswith(text[:40]) for after, text in
                                                     zip(found, breaks_after))
        if wrong:
            failures += 1
            print(f"FAIL libreoffice {name}: {len(found)} scene breaks, expected {expected_breaks}")
            for after in found[:4]:
                print("    before:", after[:80])
    return failures


BOOK_PAGE = ('<style:page-layout style:name="B"><style:page-layout-properties fo:page-width="6in" fo:page-height="9in" '
             'fo:margin-left="0.9in" fo:margin-right="0.9in" fo:margin-top="0.8in" fo:margin-bottom="0.8in"/>'
             '</style:page-layout>')
BOOK_MASTER = ('<office:master-styles><style:master-page style:name="Standard" style:page-layout-name="B"/>'
               '</office:master-styles>')


def check_double_spaced_dialogue(tool, build_dir):
    """Two one-line dialogue paragraphs between paragraphs of narration, all marked by a first-line indent alone and
    set at 1.5 and double line spacing: the gap between the two one-liners is the page's line spacing, no scene
    break. Returns the failure count."""
    failures = 0
    said = ["\u201cYou came back,\u201d he said.", "\u201cI said I would come back before the winter.\u201d"]
    for spacing, seed in (("200%", 3), ("150%", 3), ("200%", 6)):
        story = narration(seed, 9)
        paragraphs = story[:1] + said + story[1:]
        body = "".join(f'<text:p text:style-name="P">{text}</text:p>' for text in paragraphs)
        document = DIALOGUE_DOCUMENT.format(font="Liberation Serif", align="justify", indent="0.4in", body=body)
        document = document.replace('fo:margin-bottom="0in"', f'fo:margin-bottom="0in" fo:line-height="{spacing}"')
        document = document.replace("</office:automatic-styles>", BOOK_PAGE + "</office:automatic-styles>")
        document = document.replace("<office:body>", BOOK_MASTER + "<office:body>")
        name = f"double_dialogue_{spacing[:-1]}_{seed}"
        blocks = [block for page in convert(build_dir, name, document, tool) for block in page]
        if "* * *" in blocks:
            failures += 1
            print(f"FAIL libreoffice {name}: scene break between one-line paragraphs")
            index = blocks.index("* * *")
            for block in blocks[max(0, index - 1):index + 2]:
                print("   ", block[:80])
    return failures


def check_small_blank_lines(tool, build_dir):
    """Paragraphs marked by a first-line indent alone, with a blank paragraph after every third one, where the blank
    paragraph is set at tighter line spacing or in smaller type than the text, or the whole text at 90% spacing in
    FreeSerif (whose lines' boxes overlap there): each blank paragraph, and nothing else, is a scene break. Returns
    the failure count."""
    failures = 0
    for name, font, spacing, blank_spacing, blank_size in (
            ("blank_tight_115", "Liberation Serif", "115%", "100%", "12pt"),
            ("blank_small_type", "Liberation Serif", "100%", "100%", "10pt"),
            ("blank_freeserif_90", "FreeSerif", "90%", "90%", "12pt")):
        story = narration(7, 13)
        body = ""
        breaks_after = []
        for index, text in enumerate(story):
            body += f'<text:p text:style-name="P">{text}</text:p>'
            if index % 3 == 2 and index + 1 < len(story):
                body += '<text:p text:style-name="E"/>'
                breaks_after.append(story[index + 1])
        blank = ('<style:style style:name="E" style:family="paragraph" style:parent-style-name="P">'
                 f'<style:paragraph-properties fo:line-height="{blank_spacing}"/>'
                 f'<style:text-properties fo:font-size="{blank_size}"/></style:style>')
        document = DIALOGUE_DOCUMENT.format(font=font, align="justify", indent="0.4in", body=body)
        document = document.replace('fo:margin-bottom="0in"', f'fo:margin-bottom="0in" fo:line-height="{spacing}"')
        document = document.replace("</office:automatic-styles>", blank + BOOK_PAGE + "</office:automatic-styles>")
        document = document.replace("<office:body>", BOOK_MASTER + "<office:body>")
        pages = convert(build_dir, name, document, tool)
        blocks = [block for page in pages for block in page]
        # A blank paragraph that falls at the foot or head of a page leaves no gap to see.
        tops = [page[0] for page in pages if page]
        breaks_after = [text for text in breaks_after if not any(top.startswith(text[:40]) for top in tops)]
        found = [blocks[i + 1] for i, block in enumerate(blocks[:-1]) if block == "* * *"]
        if len(found) != len(breaks_after) or any(not after.startswith(text[:40]) for after, text in
                                                  zip(found, breaks_after)):
            failures += 1
            print(f"FAIL libreoffice {name}: {len(found)} scene breaks, expected {len(breaks_after)}")
            for after in found[:4]:
                print("    before:", after[:80])
    return failures


def check_no_false_breaks(tool, build_dir):
    """Paragraphs marked by a first-line indent alone, with no scene break anywhere: once at exact line spacing with
    one word in each fourth paragraph set larger than the spacing allows, and once with a run of paragraphs in the
    middle set apart by space after each. No scene break may be found. Returns the failure count."""
    failures = 0
    for name, size in (("exact_big_word", "16pt"), ("exact_big_word_24", "24pt"), ("spaced_section", None)):
        story = narration(17, 16)
        body = ""
        for index, text in enumerate(story):
            if size and index % 4 == 1:
                words = text.split(" ")
                words[len(words) // 2] = f'<text:span text:style-name="B">{words[len(words) // 2]}</text:span>'
                text = " ".join(words)
            style = "S" if not size and 5 <= index < 11 else "P"
            body += f'<text:p text:style-name="{style}">{text}</text:p>'
        extra = ('<style:style style:name="B" style:family="text">'
                 f'<style:text-properties fo:font-size="{size or "12pt"}"/></style:style>'
                 '<style:style style:name="S" style:family="paragraph" style:parent-style-name="P">'
                 '<style:paragraph-properties fo:margin-bottom="0.17in"/></style:style>')
        document = DIALOGUE_DOCUMENT.format(font="Liberation Serif", align="justify", indent="0.4in", body=body)
        if size:
            document = document.replace('fo:margin-bottom="0in"', f'fo:margin-bottom="0in" fo:line-height="{size}"')
        document = document.replace("</office:automatic-styles>", extra + BOOK_PAGE + "</office:automatic-styles>")
        document = document.replace("<office:body>", BOOK_MASTER + "<office:body>")
        pages = convert(build_dir, name, document, tool)
        found = sum(block == "* * *" for page in pages for block in page)
        if found:
            failures += 1
            print(f"FAIL libreoffice {name}: {found} scene breaks, expected none")
    return failures


def check_short_scenes(tool, build_dir):
    """Paragraphs marked by a first-line indent alone, with blank paragraphs as scene breaks: once with scenes of a
    single paragraph (two breaks one paragraph apart) whose blank paragraphs are set at 100% while the text is set
    looser, and once at 200% with the last 30 words (two or three lines) of each paragraph before a break set in smaller
    type. Each blank paragraph, and nothing else, is a scene break. (A tail of a single smaller line is not covered: it
    is an open item in REVIEW-LATER.md.) Returns the failure count."""
    failures = 0
    for name, font, spacing, small in (("single_scene_115", "Liberation Serif", "115%", None),
                                       ("single_scene_150", "Carlito", "150%", None),
                                       ("small_tail_200", "DejaVu Sans", "200%", "8pt")):
        story = narration(23, 14)
        breaks_after = []
        body = ""
        for index, text in enumerate(story):
            if small and index in (3, 4, 9, 10):
                words = text.split(" ")
                cut = max(1, len(words) - 30)
                tail = " ".join(words[cut:])
                text = " ".join(words[:cut]) + ' <text:span text:style-name="T">' + tail + "</text:span>"
            body += f'<text:p text:style-name="P">{text}</text:p>'
            if index in (3, 4, 9, 10):
                body += '<text:p text:style-name="E"/>'
                breaks_after.append(story[index + 1])
        extra = ('<style:style style:name="E" style:family="paragraph" style:parent-style-name="P">'
                 '<style:paragraph-properties fo:line-height="100%"/></style:style>'
                 '<style:style style:name="T" style:family="text">'
                 f'<style:text-properties fo:font-size="{small or "12pt"}"/></style:style>')
        document = DIALOGUE_DOCUMENT.format(font=font, align="justify", indent="0.4in", body=body)
        document = document.replace('fo:margin-bottom="0in"', f'fo:margin-bottom="0in" fo:line-height="{spacing}"')
        document = document.replace("</office:automatic-styles>", extra + BOOK_PAGE + "</office:automatic-styles>")
        document = document.replace("<office:body>", BOOK_MASTER + "<office:body>")
        pages = convert(build_dir, name, document, tool)
        blocks = [block for page in pages for block in page]
        # A blank paragraph that falls at the foot or head of a page leaves no gap to see.
        tops = [page[0] for page in pages if page]
        breaks_after = [text for text in breaks_after if not any(top.startswith(text[:40]) for top in tops)]
        found = [blocks[i + 1] for i, block in enumerate(blocks[:-1]) if block == "* * *"]
        if len(found) != len(breaks_after) or any(not after.startswith(text[:40]) for after, text in
                                                  zip(found, breaks_after)):
            failures += 1
            print(f"FAIL libreoffice {name}: {len(found)} scene breaks, expected {len(breaks_after)}")
    return failures


def check_left_inset_blocks(tool, build_dir):
    """Paragraphs with a half-inch first-line indent around a stanza and a letter set in half an inch on the left only
    (lines broken by hand, one of them long enough to run to the margin and wrap), justified and ragged, at single
    and 1.5 line spacing: every paragraph of narration is one block of its own, neither cut nor joined to the inset
    text, and the inset text keeps all its words, its long lines whole. Returns the failure count."""
    failures = 0
    stanza = ["Rain on the slipway, lamps on the quay,", "a heron asleep on the ferry rope,",
              "and the slow brown river turning over and over under the arches of the old bridge toward the sea,",
              "and nobody counting the barges in."]
    letter = ["Dear Wenna,", "The orchard is bare and the geese have gone.",
              "I walk down to the ferry steps every evening since you went away, and every evening the river is the "
              "same brown colour and the herons stand on the far bank, and the ferryman asks after you and I tell him "
              "you are well.", "Your loving sister,", "Elske"]
    inset = ('<style:style style:name="V" style:family="paragraph" style:parent-style-name="Standard">'
             '<style:paragraph-properties fo:text-align="start" fo:margin-left="0.5in" fo:margin-bottom="0in" '
             'fo:text-indent="0in"/></style:style>')
    for align, spacing, seed in (("justify", "100%", 4), ("justify", "150%", 4), ("start", "100%", 7)):
        story = narration(seed, 6)
        body = ""
        for index, text in enumerate(story):
            body += f'<text:p text:style-name="P">{text}</text:p>'
            if index in (1, 3):
                lines = stanza if index == 1 else letter
                body += '<text:p text:style-name="V">' + "<text:line-break/>".join(lines) + "</text:p>"
        document = DIALOGUE_DOCUMENT.format(font="Liberation Serif", align=align, indent="0.5in", body=body)
        document = document.replace("</office:automatic-styles>", BOOK_PAGE + inset + "</office:automatic-styles>")
        document = document.replace('fo:margin-bottom="0in"', f'fo:margin-bottom="0in" fo:line-height="{spacing}"')
        document = document.replace("<office:body>", BOOK_MASTER + "<office:body>")
        name = f"left_inset_{align}_{spacing[:-1]}"
        pages = convert(build_dir, name, document, tool)
        blocks = [block for page in pages for block in page]
        blocks += [pages[i][-1] + " " + pages[i + 1][0] for i in range(len(pages) - 1) if pages[i] and pages[i + 1]]
        cut = [text for text in story if text not in blocks]
        words = " ".join(blocks).split()
        lost = [word for word in " ".join(stanza + letter).split() if word not in words]
        split = [line for line in (stanza[2], letter[2]) if not any(line in block for block in blocks)]
        if cut or lost or split:
            failures += 1
            print(f"FAIL libreoffice {name}: {len(cut)} paragraphs cut or joined, {len(lost)} inset words lost, "
                  f"{len(split)} wrapped inset lines split")
            for text in cut[:3]:
                print("   ", text[:100])
    return failures


def dialogue_lines(rng, count):
    """One-line dialogue paragraphs, each well short of the measure."""
    lines = []
    for _ in range(count):
        words = " ".join(rng.choice(DIALOGUE_WORDS) for _ in range(rng.randint(2, 5)))
        lines.append(f"\u201c{words[0].upper() + words[1:]}.\u201d {rng.choice(['she said.', 'he said.'])}")
    return lines


def check_dialogue_runs(tool, build_dir):
    """Runs of two to four one-line dialogue paragraphs, some of them over half the measure and ending a few ems
    short of the right edge, between paragraphs of narration with a first-line indent, and a narration paragraph of
    one line that all but fills the measure just before a run, and a blank paragraph after two of the runs: every
    line of dialogue and that one-line paragraph are blocks of their own, and each blank paragraph is a scene break.
    Returns the failure count."""
    failures = 0
    flush = ('<style:style style:name="F" style:family="paragraph" style:parent-style-name="P">'
             '<style:paragraph-properties fo:text-indent="0in"/></style:style>')
    for align, spacing, seed in (("justify", "100%", 2), ("start", "100%", 5), ("justify", "115%", 9)):
        rng = random.Random(seed)
        story = narration(seed, 8)
        expected, body, breaks_before = [], "", []
        for index, text in enumerate(story):
            expected.append(text)
            body += f'<text:p text:style-name="P">{text}</text:p>'
            if index == 3:
                full = ("Over the bell and the stair the gulls were calling across the quay until the evening tide "
                        "came in.")
                expected.append(full)
                body += f'<text:p text:style-name="P">{full}</text:p>'
            if index % 2 == 1:
                said = []
                for _ in range(rng.randint(2, 4)):
                    words = " ".join(rng.choice(DIALOGUE_WORDS) for _ in range(rng.randint(5, 9)))
                    said.append(f"\u201c{words[0].upper() + words[1:]}{rng.choice('.!?')}\u201d "
                                f"{rng.choice(['she said.', 'he said.', 'said Tobin.'])}")
                expected += said
                body += "".join(f'<text:p text:style-name="P">{text}</text:p>' for text in said)
                if index in (3, 5):
                    body += '<text:p text:style-name="P"/>'
                    breaks_before.append(story[index + 1])
        body = body.replace('<text:p text:style-name="P"/><text:p text:style-name="P">',
                            '<text:p text:style-name="P"/><text:p text:style-name="F">')
        document = DIALOGUE_DOCUMENT.format(font="Liberation Serif", align=align, indent="0.4in", body=body)
        document = document.replace('fo:margin-bottom="0in"', f'fo:margin-bottom="0in" fo:line-height="{spacing}"')
        document = document.replace("</office:automatic-styles>",
                                    BOOK_PAGE + flush + "</office:automatic-styles>")
        document = document.replace("<office:body>", BOOK_MASTER + "<office:body>")
        name = f"dialogue_runs_{align}_{spacing[:-1]}"
        pages = convert(build_dir, name, document, tool)
        blocks = [block for page in pages for block in page]
        blocks += [pages[i][-1] + " " + pages[i + 1][0] for i in range(len(pages) - 1) if pages[i] and pages[i + 1]]
        joined = [text for text in expected if text not in blocks]
        # A blank paragraph that falls at the foot or head of a page leaves no gap to see.
        tops = [page[0] for page in pages if page]
        marked = [after for block, after in zip(blocks, blocks[1:]) if block == "* * *"]
        missed = [text for text in breaks_before
                  if not any(top.startswith(text[:40]) for top in tops + marked)]
        if joined or missed:
            failures += 1
            print(f"FAIL libreoffice {name}: {len(joined)} paragraphs not blocks of their own, "
                  f"{len(missed)} scene breaks missed")
            for text in (joined + missed)[:3]:
                print("   ", text[:80])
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
    failures += check_lam_alef(tool, build_dir)
    failures += check_dialogue_cuts(tool, build_dir)
    failures += check_word_drop_cap(tool, build_dir)
    failures += check_line_spacing(tool, build_dir)
    failures += check_quote_inset_by_indent(tool, build_dir)
    failures += check_rtl_marks(tool, build_dir)
    failures += check_dialogue_scene_breaks(tool, build_dir)
    failures += check_double_spaced_dialogue(tool, build_dir)
    failures += check_small_blank_lines(tool, build_dir)
    failures += check_no_false_breaks(tool, build_dir)
    failures += check_short_scenes(tool, build_dir)
    failures += check_left_inset_blocks(tool, build_dir)
    failures += check_dialogue_runs(tool, build_dir)
    failures += check_letter_drop_caps(tool, build_dir)
    failures += check_dinkus_before_indent(tool, build_dir)
    print(f"LibreOffice check: {failures} failures")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
