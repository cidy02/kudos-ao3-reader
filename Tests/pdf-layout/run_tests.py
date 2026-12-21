# Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
"""Runs the paragraph tests: builds the test PDFs, runs kpl_dump on each, compares with expected/*.json, and checks
the behaviour each requirement asks for (so a wrong expected file cannot hide a regression).

usage: python3 run_tests.py KPL_DUMP BUILD_DIR [--update]"""

import json
import os
import subprocess
import sys
import textwrap

HERE = os.path.dirname(os.path.abspath(__file__))
sys.path.insert(0, HERE)
import make_test_pdfs as m  # noqa: E402

MARKER = "* * *"
failures = []


def check(condition, message):
    if not condition:
        failures.append(message)


def texts(page):
    return [block["text"] for block in page["blocks"]]


def dump(tool, mode, path):
    result = subprocess.run([tool, mode, path], capture_output=True, text=True, check=True)
    return json.loads(result.stdout)


def check_req1(doc):
    pages = doc["pages"]
    check([len(p["blocks"]) for p in pages] == [3, 3, 3, 4], "req1: paragraph counts per page")
    for index, page in enumerate(pages):
        count = 4 if index == 3 else 3
        check(texts(page) == m.PROSE[0:count], f"req1: page {index + 1} paragraphs are not the drawn paragraphs")


def check_req1_lines(doc):
    page = doc["pages"][0]
    expected = [line for para in m.PROSE[0:3] for line in m.wrap(para)]
    check(texts(page) == expected, "req1: lines of page 1 are not the drawn lines")


def check_req2(doc):
    blocks = texts(doc["pages"][0])
    check(len(blocks) == 2, "req2: expected two paragraphs")
    expected = " ".join(m.wrap(m.PROSE[0])[:2] + [
        "these words are drawn with glyphs that report no size at all, yet they still",
        "count as text and belong to this same paragraph like any other line does",
        "and so does this ordinary closing line, written in a plain font with ordinary glyph boxes."])
    check(blocks and blocks[0] == expected, "req2: letters lost or reordered in the zero-size paragraph")
    check(len(blocks) > 1 and blocks[1].startswith("A hidden line"), "req2: invisible text lost")


def check_req3(doc):
    blocks = texts(doc["pages"][0])
    check(len(blocks) == 2, f"req3: expected 2 paragraphs, got {len(blocks)}")
    check(len(blocks) == 2 and blocks[1] == m.PROSE[1], "req3: second paragraph wrong")
    check(blocks and blocks[0].startswith("ÉMILE") and blocks[0].endswith("perfectly ordinary one."),
          "req3: first paragraph split by ink")


def check_req4(doc):
    blocks = texts(doc["pages"][0])
    check(len(blocks) == 3, f"req4: expected 3 paragraphs, got {len(blocks)}")
    if len(blocks) == 3:
        check("\n" not in blocks[0], "req4: prose with a bad box lost its page measure (kept line breaks)")
        check("every glyph box reversed" in blocks[0], "req4: reversed-box line lost")
        check(blocks[1] == "\n".join(m.VERSE), "req4: verse line breaks not kept")
        check(blocks[2] == m.PROSE[3], "req4: last paragraph wrong")


def check_req5(doc):
    page1, page2 = doc["pages"][0], doc["pages"][1]
    blocks = texts(page1)
    left = " ".join(textwrap.wrap(m.PROSE[0], 40)).split()
    right = " ".join(textwrap.wrap(m.PROSE[1], 40)).split()
    check(len(blocks) == 2, f"req5: expected 2 column blocks, got {len(blocks)}")
    if len(blocks) == 2:
        check(blocks[0].split() == left, "req5: left column glued or reordered")
        check(blocks[1].split() == right, "req5: right column glued or reordered")
    blocks = texts(page2)
    check(len(blocks) == 3, f"req5: page 2 expected 3 blocks, got {len(blocks)}")
    if len(blocks) == 3:
        check(blocks[0].startswith("A note set in the footer"), "req5: footer drawn first was moved")
        check("note mark1 after the word" in blocks[1], "req5: superscript note mark left its line")
        check(blocks[2] == m.PROSE[3], "req5: tightly set paragraph wrong")


def check_drawn_rule(doc):
    blocks = texts(doc["pages"][0])
    check(blocks.count(MARKER) == 1 and len(blocks) > 1 and blocks[1] == MARKER,
          f"rule: expected one scene break after the first paragraph, got {blocks}")


def check_gap(doc):
    blocks = texts(doc["pages"][0])
    check(blocks.count(MARKER) == 1 and len(blocks) > 3 and blocks[3] == MARKER,
          "gap: expected one scene break in the large gap")


def check_gap_before_heading(doc):
    blocks = [b.replace("\n", " ") for b in texts(doc["pages"][0])]
    check(blocks.count(MARKER) == 1, "gap before heading: expected exactly one scene break")
    if MARKER in blocks:
        at = blocks.index(MARKER)
        check(at > 0 and blocks[at - 1] == m.GAP_HEADING_PARAGRAPHS[6]
              and blocks[at + 1:at + 2] == [m.GAP_HEADING_PARAGRAPHS[7]],
              "gap before heading: scene break not between the two body paragraphs")
    check("Chapter Two" in blocks and "Part Three" in blocks, "gap before heading: heading lost")
    indented = m.GAP_INDENTED
    check(len(doc["pages"]) == 2 and texts(doc["pages"][1]) == indented[:2] + [MARKER] + indented[2:],
          "gap before heading: scene break lost above a one-line indented paragraph")


def check_edge_blank(doc):
    page1, page2 = texts(doc["pages"][0]), texts(doc["pages"][1])
    check(page1 and page1[-1] == MARKER and page1.count(MARKER) == 1, "edge blank: no scene break at page bottom")
    check(MARKER not in page2, "edge blank: stray scene break on page 2")


def check_indent_only(doc):
    check(len(doc["pages"]) == 9, "indent only: expected 9 pages")
    if len(doc["pages"]) == 9:
        pages = [texts(page) for page in doc["pages"]]
        check(pages[4] == m.PROSE[0:3] and pages[5] == m.PROSE[3:4],
              "indent only: a footer page number kept, or a scene break made above it")
        check(pages[6] == [m.PROSE[0], "\n".join(m.VERSE[0:2]), "\n".join(m.VERSE[2:4]), m.PROSE[1]],
              "indent only: a scene break between two stanzas")
        check(pages[7] == [m.PROSE[0], "Chapter Three", m.PROSE[1]], "indent only: a scene break beside a plain title")
        check(pages[8] == [m.PROSE[0], m.PROSE[2], m.PROSE[1]], "indent only: a scene break beside a block quote")
        check(texts(doc["pages"][2]) == m.PROSE[0:2] + [MARKER] + m.PROSE[2:4],
              "indent only: one blank line between scenes made no break")
        check(texts(doc["pages"][3]) == ["Chapter Two"] + m.PROSE[0:3], "indent only: scene break under a heading")
    for page, one_liner in zip(doc["pages"][:2], (m.INDENT_ONE_LINER, m.INDENT_ONE_LINER_LONG)):
        expected = m.PROSE[0:3] + [MARKER, one_liner] + m.PROSE[3:5]
        check(texts(page) == expected, "indent only: scene break or one-line paragraph lost (no space between them)")
        found = [block for block in page["blocks"] if block["text"] == one_liner]
        check(found and not found[0].get("centered"), "indent only: indented one-line paragraph marked centred")


def check_indent_only_spaced_lines(doc):
    check(texts(doc["pages"][0]) == m.PROSE[0:3] + [MARKER] + m.PROSE[3:5],
          "indent only: one blank line made no break with lines set at 1.15")


def check_indent_only_dialogue(doc):
    paragraphs = [m.PROSE[0], m.DIALOGUE_LINE, m.PROSE[1]]
    check(texts(doc["pages"][0]) == paragraphs, "indent only: a line of dialogue joined a paragraph beside it")
    check(texts(doc["pages"][1]) == paragraphs[0:2] + [MARKER] + paragraphs[2:3],
          "indent only: one blank line after a line of dialogue made no break")
    # Two lines of dialogue in a row are a paragraph each.
    got = texts(doc["pages"][2])
    check(got == [m.PROSE[0], m.DIALOGUE_REPLY, m.DIALOGUE_LINE, m.PROSE[1]],
          f"indent only: two lines of dialogue in a row not a paragraph each {got}")


def check_hanging_chat(doc):
    blocks = [b.replace("\n", " ") for b in texts(doc["pages"][0])]
    for speaker, lines in m.CHAT_LOG:
        rest = " ".join(lines[1:])
        check(any(rest in block for block in blocks), f"hanging chat: wrapped lines of {speaker} message split apart")


def check_margin_numbers(doc):
    for page in doc["pages"]:
        blocks = texts(page)
        check(not any(b.strip("- ") in ("11", "12") for b in blocks), "margins: page number kept")
        check("1952" in blocks, "margins: number in the body dropped")


def check_verse(doc):
    blocks = texts(doc["pages"][0])
    check(len(blocks) == 2 and blocks[0] == "\n".join(m.VERSE), "verse: line breaks not kept")
    check(len(blocks) == 2 and "something of a temper" in blocks[1] and "\n" not in blocks[1],
          "hyphen: hyphenated line end not joined")


def check_line_joins(doc):
    blocks = doc["pages"][0]["blocks"]
    check(len(blocks) == 1, "line joins: expected one paragraph")
    if len(blocks) == 1:
        got = blocks[0]["text"]
        for want in ("quite unremarkable in every", "the old\u2014swallowing gulls", "come from\u2014she knew",
                     "could not quite remembered the next"):
            check(want in got, f"line joins: {want!r} not in the text")
        check(blocks[0]["italic"] == ["remembered"], f"line joins: italic range {blocks[0]['italic']}")
    kept = texts(doc["pages"][1]) if len(doc["pages"]) == 3 else []
    check(len(kept) == 1 and "both the pre- and post-storm" in kept[0] and "only: I d-don't know" in kept[0]
          and "give the address himself" in kept[0] and "to reorder the new" in kept[0]
          and all(want in kept[0] for want in ("met face-to-face about", "and the color of", "old photo, which",
                                                "a rock-and-roll sort", "said; th-that was",
                                                "She murmured the names of Barbara and her mother-in-law, and the "
                                                "double-edged cocoon of fog", "her mother-in-law laughed at the "
                                                "twenty-seven-year-old forget-me-not", "Then W-What, she asked, in the "
                                                "nineteenth-century house by the seventeen-year-old non-English "
                                                "sailor, and the COVID-19 notice")),
          f"line joins: line-end hyphens kept or dropped wrongly {kept}")
    capitals = texts(doc["pages"][2]) if len(doc["pages"]) == 3 else []
    check(capitals == ["The sign over the door said NO ADMITTANCE WITHOUT WRITTEN PERMISSION, and the paper said STORM "
                       "WRECKS THE OLD LIGHTHOUSE, though Angus Mac-Donald shouted I AM NOT GOING BACK TO THAT "
                       "UNBELIEVABLE PLACE, I C-CAN'T, NO-NOT NOW, and sat down on the wall by the DNA-based "
                       "test kit. IT WAS THE COLDEST WINter, and they were all so AN-ANGRY THE STALL SOLD FRESH "
                       "COCONUT MILK. He said NO-NO! and the FBI DNA-based report named a UNESCO-listed site. "
                       "IT WAS A COLD WINter, said THE KEEPER'S WINdow."],
          f"line joins: words in capitals broken across lines joined wrongly {capitals}")


def check_unicode_hyphen_joins(doc):
    # Words broken across lines in Polish, Russian and Greek join as English ones do: small letters and capitals
    # beyond Latin-1, a stammer keeps its hyphen whatever the case of its fragment ("Ł-" then "ładnie").
    want = [
        ["a mały chłopiec", "o starym małżeństwie rybaków"],
        ["KOLOR BYŁ ŻÓŁTY JAK", "ja n-nie wiem", "tu jest Ł-ładnie,"],
        ["в гавань ещё", "о ветре, хотя"],
        ["ПИСЬМЕННОМУ РАЗРЕШЕНИЮ, но", "я н-не знаю", ": Н-нет, здесь"],
        ["στο λιμάνι πριν", "τη θάλασσα και"],
        ["Η ΕΙΣΟΔΟΣ ΧΩΡΙΣ", ": δ-δεν ξέρω", ": Ν-ναι, εδώ"],
    ]
    got = [block for page in doc["pages"] for block in texts(page)]
    check(len(doc["pages"]) == 3 and [len(page["blocks"]) for page in doc["pages"]] == [2, 2, 2],
          f"unicode hyphen joins: expected two paragraphs a page, got {got}")
    for paragraph, wanted in zip(got, want):
        for piece in wanted:
            check(piece in paragraph, f"unicode hyphen joins: {piece!r} not in {paragraph!r}")
        check("- " not in paragraph and "\n" not in paragraph,
              f"unicode hyphen joins: a hyphen kept with a space or a line break kept in {paragraph!r}")


def check_styles(doc):
    blocks = doc["pages"][0]["blocks"]
    check(len(blocks) == 3, "styles: expected 3 paragraphs")
    if len(blocks) == 3:
        check(blocks[0]["italic"] == ["whispered", "both"] and blocks[0]["bold"] == ["shouted", "both"],
              "styles: font styles lost")
        check(blocks[1]["bold"] == ["drawn bold"] and blocks[1]["italic"] == ["slanted words"],
              "styles: faked styles lost")
        check(blocks[2]["italic"] == ["the tide came in over the slipway"], "styles: run across line join lost")


def check_heading(doc):
    blocks = doc["pages"][0]["blocks"]
    check(len(blocks) == 5, "heading: expected 5 blocks")
    if len(blocks) == 5:
        check(blocks[0]["centered"] and blocks[0]["larger"] and blocks[0]["bold"] == ["Chapter Two"],
              "heading: chapter heading flags")
        check(blocks[1]["centered"] and blocks[1]["larger"], "heading: subtitle flags")
        check(not any(b["larger"] or b["centered"] for b in blocks[2:]), "heading: body flagged")
    gutter = doc["pages"][1]["blocks"] if len(doc["pages"]) == 2 else []
    check([(b["text"], b["centered"]) for b in gutter]
          == [(m.PROSE[0], False), (m.GUTTER_SUBTITLE, True), (m.PROSE[1], False)],
          "heading: long line centred in a column off the page's centre not flagged centred")


def check_rotated(doc):
    pages = doc["pages"]
    check(len(pages) == 2 and texts(pages[0]) == m.PROSE[0:2], "rotation: landscape page wrong")
    check(len(pages) == 2 and texts(pages[1]) == m.PROSE[2:4], "crop box: page wrong")


def check_bad_page(doc):
    pages = doc["pages"]
    check(len(pages) == 4, "bad page: page count")
    if len(pages) == 4:
        check(texts(pages[0]) == m.PROSE[0:1], "bad page: page 1")
        check(texts(pages[1]) == [], "bad page: page 2 not empty")
        check(m.PROSE[1] in texts(pages[2]), "bad page: page 3")
        check(texts(pages[3]) == m.PROSE[2:3], "bad page: page 4")


def check_astral_and_fallback(doc):
    blocks = texts(doc["pages"][0])
    check(len(blocks) == 2, f"astral: expected 2 paragraphs, got {len(blocks)}")
    check(blocks[:1] == [m.FALLBACK_PARA1], "astral: fallback glyphs not put back in their line, or paragraph split")
    check(blocks[1:2] == [m.ASTRAL_PARA], "astral: letter above U+FFFF not kept as one character")
    check(not any("\ufffd" in b for b in blocks), "astral: replacement characters in the text")


def check_right_to_left(doc):
    blocks = texts(doc["pages"][0])
    expected = [" ".join(para) for para in m.HEBREW] + [m.PROSE[0]]
    check(blocks == expected, "rtl: Hebrew paragraphs not kept whole in logical order")


def check_cjk_spacing(doc):
    blocks = texts(doc["pages"][0])
    check(blocks == ["".join(m.JAPANESE), m.PROSE[0]], "cjk: spaces put between Japanese characters or lines")


def check_small_caps_and_letter_spacing(doc):
    blocks = texts(doc["pages"][0])
    check(len(blocks) == 3, f"small caps: expected 3 paragraphs, got {len(blocks)}")
    check(blocks[:1] == [" ".join(m.SMALL_CAPS).upper()], "small caps: paragraph split at its lines")
    check(blocks[1:2] == [" ".join(w for line in m.LETTER_SPACED for w in line)],
          "letter spacing: letters split apart or word spaces lost")
    check(blocks[2:3] == [m.PROSE[2]], "small caps: following paragraph wrong")


def check_rotated_text(doc):
    pages = doc["pages"]
    check(len(pages) == 2 and texts(pages[0]) == m.PROSE[0:2], "rotated: sideways margin note not kept out of the body")
    check(len(pages) == 2 and not any(b["larger"] for b in pages[0]["blocks"]), "rotated: body flagged larger")
    check(len(pages) == 2 and texts(pages[1]) == m.PROSE[2:4], "rotated: page drawn turned without /Rotate not read")


def check_negative_font_size(doc):
    ferry = "The ferry left at dawn with nobody aboard but the pilot and a crate of oranges."
    check(texts(doc["pages"][0]) == [ferry, m.PROSE[1]],
          "negative font size: text set upright by a turned matrix misread")


def check_mirrored_type3_negative_size(doc):
    check(texts(doc["pages"][0]) == [m.PROSE[0]],
          "mirrored Type 3 font at a negative size: the cancelling flips were not read as left-to-right text")
    check(texts(doc["pages"][1]) == [m.MIRRORED_WORDS],
          "mirrored Type 3 font at a negative size: a word of one glyph in its own text object was lost")


def check_rtl_line_openers(doc):
    # Each line is its own paragraph (the fixture steps a blank line). The line itself is not split or reordered.
    expected = ["- " + m.HEB_A, "12 " + m.ARABIC, "Lantern " + m.HEB_B, "- " + m.HEB_B]
    check(texts(doc["pages"][0]) == expected,
          "rtl openers: a right-to-left line opening with a dash, digits or a Latin word was split or reordered")


def check_rtl_mixed_spacing(doc):
    shalom = m.SHALOM
    expected = ["בשנה ב1990 היה", "سلام123من", "abc" + shalom + "def", "hello " + shalom + " world",
                shalom + "... " + m.HEB_B]
    # Lines only: which of these test lines share a block is not what this checks.
    got = [line for text in texts(doc["pages"][0]) for line in text.split("\n")]
    check(got == expected, "rtl spacing: space invented (or lost) at a change of direction")


def check_rtl_astral(doc):
    line = m.SHALOM + " \U0001f600 " + m.SHALOM
    check(texts(doc["pages"][0]) == [line, line], "rtl astral: emoji in right-to-left text not joined or placed")


def check_turned_page_order(doc):
    pages = doc["pages"]
    expected = [" ".join(para) for para in m.TURNED_PARAGRAPHS]
    check(len(pages) == 5, "turned: page count")
    for index in range(min(4, len(pages))):
        got = [t.replace("\n", " ") for t in texts(pages[index])]
        check(got == expected, f"turned: page {index + 1} paragraphs out of order or split")
    if len(pages) == 5:
        got = [t.replace("\n", " ") for t in texts(pages[4])]
        check(got == [m.PROSE[0], m.PROSE[1]], "turned: columns of a /Rotate 90 page out of order")


def check_letter_spaced_headings(doc):
    check(texts(doc["pages"][0]) == [h for h, _, _ in m.SPACED_HEADINGS],
          "letter spacing: short letter-spaced heading split into letters")


def check_drop_cap(doc):
    for index, page in enumerate(doc["pages"]):
        check(texts(page) == [m.PROSE[0]], f"drop cap: page {index + 1} initial not joined to its paragraph")
        check(not any(b["larger"] for b in page["blocks"]), f"drop cap: page {index + 1} flagged larger")


def check_drop_cap_after_spaces(doc):
    for index, page in enumerate(doc["pages"][:2]):
        check(texts(page) == [m.PROSE[0]], f"drop cap after spaces: page {index + 1} initial not joined")
    check(texts(doc["pages"][2]) == ["IV", m.PROSE[0]], "drop cap after spaces: page 3 initial not joined")


def check_dialogue_turns(doc):
    pages = [texts(page) for page in doc["pages"]]
    check(len(pages) == 3, "dialogue turns: page count")
    if len(pages) == 3:
        check(pages[0] == [m.PROSE[0], m.DIALOGUE_REPLY, "\"Forty,\" she said.", m.DIALOGUE_FULL_LINE,
                           m.DIALOGUE_LINE, m.PROSE[1]],
              f"dialogue turns: a line of dialogue or a full line of narration joined another {pages[0]}")
        check(pages[1] == [m.PROSE[0], m.DIALOGUE_NARRATION, m.DIALOGUE_AFTER_NARRATION, MARKER, m.PROSE[1]],
              f"dialogue turns: narration and a line of dialogue joined, or no scene break {pages[1]}")
        check(pages[2] == [m.PROSE[0], m.DIALOGUE_FULL_LINE, m.PROSE[1]],
              f"dialogue turns: a full line of narration joined the paragraph after it {pages[2]}")


def check_number_under_one_liner(doc):
    first = m.wrap(m.FERRY_PROSE, 80)[0]
    pages = [texts(page) for page in doc["pages"]]
    check(len(pages) == 5, "number under one-liner: page count")
    if len(pages) == 5:
        check(pages[0][-2:] == [first, "12"], f"number under one-liner: page number glued {pages[0][-2:]}")
        check(pages[1][-2:] == [first, "II."], f"number under one-liner: numeral glued {pages[1][-2:]}")
        check(pages[2][-1] == first + " home.", f"number under one-liner: wrapped last word split {pages[2][-2:]}")
        check(pages[3][-1] == first + " DID.", f"number under one-liner: word in capitals split {pages[3][-2:]}")
        check(pages[4][-2:] == [first, "XIV"], f"number under one-liner: numeral glued {pages[4][-2:]}")


def check_drop_cap_paragraphs(doc):
    pages = [texts(page) for page in doc["pages"]]
    capped = "T" + " ".join(m.CAP_BESIDE)
    body, following = " ".join(m.CAP_BODY), " ".join(m.CAP_NEXT)
    check(len(pages) == 6, "drop cap paragraphs: page count")
    if len(pages) == 6:
        check(pages[4] == [capped + " " + m.CAP_SHORT_END, body],
              "drop cap paragraphs: a last line shorter than the initial split from its paragraph")
        stacked = "".join(pages[5]).replace("\n", " ").replace(" ", "")
        check(stacked.startswith("ON") and stacked.endswith("".join(m.CAP_STACKED).replace(" ", "")),
              "drop cap paragraphs: a letter lost from two stacked initials")
        check([t.replace("\n", " ") for t in pages[3]] == ["M" + " ".join(m.CAP_RAGGED)],
              "drop cap paragraphs: ragged paragraph split after the short line beside a two-line initial")
        check(pages[0] == [body, capped, following], "drop cap paragraphs: paragraphs around the initial wrong")
        check(pages[1] == [" ".join(m.CAP_QUOTE), capped, MARKER, body, following],
              "drop cap paragraphs: initial's paragraph glued to the quotation or the dinkus")
        # (Short column lines read as kept line breaks; this checks only where the paragraphs split.)
        check([t.replace("\n", " ") for t in pages[2]]
              == [" ".join(m.CAP_LEFT_COLUMN), "T" + " ".join(m.CAP_RIGHT_COLUMN)],
              "drop cap paragraphs: right-hand column's initial joined to the left-hand column")


def check_inset_quote(doc):
    pages = [texts(page) for page in doc["pages"]]
    quote = " ".join(m.INSET_QUOTE)
    check(len(pages) == 4, "inset quote: page count")
    if len(pages) == 4:
        check(pages[3][-2:] == [m.SHORT_INDENTED[2], m.PROSE[1]],
              f"inset quote: a one-line paragraph near the margin joined the paragraph after it {pages[3][-2:]}")
        check(pages[2] == [m.PROSE[0], " ".join(m.LEFT_INSET_QUOTE), " ".join(m.LEFT_INSET_AFTER)],
              f"inset quote: a quote inset on the left joined to the paragraph after it {pages[2]}")
        check(pages[0] == [m.PROSE[0], quote, m.PROSE[1]], "inset quote: a block quote split after its first line")
        # With no space between paragraphs, the quote must stay whole and the wider paragraph after it stand apart.
        check(pages[1] == [m.PROSE[0], quote, m.PROSE[1]],
              "inset quote: a block quote split or joined in a book with no space between paragraphs")


def check_large_glyphs_inline(doc):
    got = texts(doc["pages"][0])
    words = m.LARGE_INLINE
    body = f"{words[0]} {words[1]}2{words[2]} {words[3]}SO{words[4]}"
    check(got == ["1* The Storm on the Wall", body], "large glyphs: a large glyph that is no drop cap split its line")
    check(len(doc["pages"]) == 2 and texts(doc["pages"][1]) == [m.LARGE_ABOVE, "2 The Calm After", m.LARGE_RIGHT],
          "large glyphs: a chapter number split from its title by text near it")


def check_kashida_strokes(doc):
    # Lines only: which of these test lines share a block is not what this checks.
    got = [line for text in texts(doc["pages"][0]) for line in text.split("\n")]
    want = [logical for _, logical in m.KASHIDA_LINES]
    check(got == want, f"kashida strokes: {got}")


def check_astral_beside_dropped_glyphs(doc):
    # Lines only, as for the kashida strokes.
    got = [line for text in texts(doc["pages"][0]) for line in text.split("\n")]
    want = [logical for _, logical in m.ASTRAL_BESIDE_DROPPED] + [m.ASTRAL_AFTER_MADE_UP_SPACE]
    check(got == want, f"astral beside dropped glyphs: {[ascii(line) for line in got]}")
    check(not any("\ufffd" in line for line in got), "astral beside dropped glyphs: replacement characters")


def check_c1_controls(doc):
    got = texts(doc["pages"][0])
    check(got == ["\u201cabc\u2014def\u2026\u201d \u2018ghi\u2019 jk\u2013lm"], f"C1 controls: {got}")


def check_lam_alef(doc):
    got = [line for text in texts(doc["pages"][0]) for line in text.split("\n")]
    want = [logical for _, logical in m.LAM_ALEF_LINES] + [m.LIGATURE_LTR[1]]
    check(got == want, f"lam-alef: {got}")


def check_centered_stanza(doc):
    for page, lines in ((0, m.CENTERED_STANZA), (1, m.RIGHT_STANZA)):
        got = texts(doc["pages"][page])
        check(got == ["\n".join(lines), m.PROSE[0]], f"stanza page {page + 1}: split or joined {got}")


def check_same_baseline_columns(doc):
    pages = doc["pages"]
    check(len(pages) == 3, "columns: page count")
    if len(pages) == 3:
        got = [t.replace("\n", " ") for t in texts(pages[0])]
        right = " ".join(textwrap.wrap(m.PROSE[1], 40)[:3])
        check(got == [m.PROSE[0], right], "columns: columns sharing a baseline glued")
        check(texts(pages[1]) == [" ".join(m.JUSTIFIED)], "columns: justified paragraph split at wide word spaces")
        check(texts(pages[2]) == [m.SHALOM + " " + m.SHALOM, m.SHALOM + "\n" + m.SHALOM],
              "columns: right-to-left columns sharing a baseline glued")


def check_half_sideways(doc):
    got = [t.replace("\n", " ") for t in texts(doc["pages"][0])]
    check(got == [" ".join(m.HALF_SIDEWAYS), " ".join(m.SIDEWAYS)], "half sideways: one orientation's text lost")


def check_huge_media_box(doc):
    for index, page in enumerate(doc["pages"]):
        check(texts(page) == ["Hello there big page\nand a second line"], f"huge media box: page {index + 1} wrong")



def check_near_inset_dialogue(doc):
    got = texts(doc["pages"][0])
    check(got == [m.PROSE[0], m.NEAR_INSET_LINE, "\n".join(m.NEAR_INSET_DIALOGUE), m.PROSE[2]],
          f"near inset: a one-line paragraph and a run of dialogue read as a quote, or the next paragraph joined {got}")

def check_wide_gaps_in_one_paragraph(doc):
    pages = [[t.replace("\n", " ") for t in texts(page)] for page in doc["pages"]]
    check(len(pages) == 7, "wide gaps: page count")
    if len(pages) != 7:
        return
    whole = " ".join(m.GAP_PARAGRAPH[:2] + [" ".join(m.STRETCHED)] + m.GAP_PARAGRAPH[2:])
    check(pages[0] == [whole], "wide gaps: justified line stretched with space glyphs split its paragraph")
    check(pages[1] == [whole], "wide gaps: justified line of positioned words split its paragraph")
    check(pages[2] == [" ".join(f"{who} {line}" for who, line in m.DIALOGUE)],
          "wide gaps: dialogue split at the tab after the name")
    check(pages[3] == [f"{title} {number}" for title, number in m.CONTENTS],
          "wide gaps: contents line split from its page number")
    check(pages[4] == [" ".join(f"{a} {b}" for a, b in m.CAESURA)], "wide gaps: verse split at its caesura")
    check(pages[5] == [" ".join(m.NARROW) + " Unbelievably incomprehensible words follow after this line in the column"],
          "wide gaps: positioned words in a narrow column split")
    check(texts(doc["pages"][6]) == [m.SHALOM + " " + m.SHALOM, m.SHALOM + "\nabc"],
          "wide gaps: right-to-left column gutter with a Latin word below not split")


def check_drop_cap_words(doc):
    expected = " ".join(m.DROP_CAP_WORD_LINES)
    for index, (page, cap) in enumerate(zip(doc["pages"], "IAI")):
        check(texts(page) == [f"{cap} {expected}"], f"drop cap words: page {index + 1} lost the space after the initial")


def check_sideways_stamps(doc):
    pages = doc["pages"]
    check(len(pages) == 4, "stamps: page count")
    if len(pages) != 4:
        return
    check(texts(pages[0]) == ["Chapter Seven", "The Long Way Home", "It was late."],
          "stamps: sideways stamp on a sparse page read as a paragraph")
    check(texts(pages[1]) == ["THE END"], "stamps: page turned to a sideways stamp, or its upright text lost")
    check(texts(pages[2]) == m.PROSE[0:2] + [m.UPRIGHT_NOTE], "stamps: upright line on a turned page lost")
    got = [t.replace("\n", " ") for t in texts(pages[3])]
    check(got == [" ".join(m.SIDEWAYS[:4]), " ".join(m.SIDEWAYS[4:]), " ".join(m.HALF_SIDEWAYS[:4]), MARKER,
                  " ".join(m.HALF_SIDEWAYS[4:])], "stamps: rules or gaps of one frame applied to the other")


def check_offset_media_box(doc):
    pages = doc["pages"]
    check(len(pages) == 3, "offset box: page count")
    for index, page in enumerate(pages):
        check(texts(page) == ["Hello there big page\nand a second line"], f"offset box: page {index + 1} text lost")


def check_running_heads(doc):
    pages = doc["pages"]
    check(len(pages) == len(m.RUNNING_HEADS), "running heads: page count")
    for index, (page, (first, second)) in enumerate(zip(pages, m.RUNNING_HEADS)):
        blocks = [t.replace("\n", " ") for t in texts(page)]
        head = second if first.isdigit() or first == "xii" else first
        shown = [b[:40] for b in blocks[:2]]
        check(head in blocks, f"running heads: page {index + 1} head not a line of its own: {shown}")
        check(not any(first in b and second in b for b in blocks),
              f"running heads: page {index + 1} head and page number (or second head) glued: {shown}")
        check(any(b.startswith("Mara counted") for b in blocks), f"running heads: page {index + 1} body lost")


def check_row_major_columns(doc):
    pages = doc["pages"]
    check(len(pages) == 3, "row major: page count")
    if len(pages) != 3:
        return
    columns = [[m.ROW_LEFT, m.ROW_RIGHT], [m.ROW_LEFT, m.ROW_RIGHT], m.ROW_THREE]
    for index, (page, cols) in enumerate(zip(pages, columns)):
        joined = [" ".join(col) for col in cols]
        blocks = [t.replace("\n", " ") for t in texts(page)]
        check(all(any(b in j for j in joined) for b in blocks),
              f"row major: page {index + 1} a paragraph joins text of two columns")
        check(sorted(w for b in blocks for w in b.split()) == sorted(w for j in joined for w in j.split()),
              f"row major: page {index + 1} words lost or added")
        lines = [line for col in cols for line in col]
        check(all(line in blocks or any(line in b for b in blocks) for line in lines),
              f"row major: page {index + 1} a column line split")


def check_trailing_space_columns(doc):
    got = [t.replace("\n", " ").strip() for t in texts(doc["pages"][0])]
    right = " ".join(textwrap.wrap(m.PROSE[1], 40)[:3])
    check(got == [m.PROSE[0], right],
          f"trailing space: columns sharing a baseline after a drawn space glued: {[g[:40] for g in got]}")


def check_crowded_baseline(doc):
    check(texts(doc["pages"][0]) == [" ".join(["ab"] * m.CROWDED_WORDS), " ".join(["lantern"] * 300)],
          "crowded baseline: words lost or the crowded line split")


def check_edge_body_lines(doc):
    pages = doc["pages"]
    check(len(pages) == 6, "edge lines: page count")
    if len(pages) != 6:
        return
    lines = [" ".join(m.EDGE_FOOT), " ".join(m.EDGE_TOP), " ".join(m.FOOTNOTE)] + \
        [" ".join(h) for h in m.EDGE_HEADINGS] + [" ".join(m.EDGE_STRETCHED)]
    for index, (page, line) in enumerate(zip(pages, lines)):
        blocks = [t.replace("\n", " ") for t in texts(page)]
        check(any(line in b for b in blocks), f"edge lines: page {index + 1} line split or a word lost: {line!r}, "
              f"got {[b[:30] + '...' + b[-30:] for b in blocks]}")
        words = line.split()
        check(not any(b.strip() in (words[0], words[-1]) for b in blocks),
              f"edge lines: page {index + 1} a word of the line stands alone")
        body_start = m.EDGE_LINES[0][:30]
        check(any(body_start in b for b in blocks), f"edge lines: page {index + 1} body lost")


def check_running_head_spacing(doc):
    pages = doc["pages"]
    check(len(pages) == 24, "running head spacing: page count")
    if len(pages) != 24:
        return
    blocks = [[t.replace("\n", " ") for t in texts(page)] for page in pages]
    foot = " ".join(m.DOUBLE_FOOT)
    check(any(b.endswith(foot) for b in blocks[1]), f"running head spacing: double-spaced foot line split or a word "
          f"lost: {[b[-40:] for b in blocks[1]]}")
    heading = " ".join(m.BOLD_HEADING)
    for number in (2, 3, 7, 10, 11, 16, 21, 22):
        check(any(heading in b for b in blocks[number]),
              f"running head spacing: page {number + 1} chapter heading lost its number: "
              f"{[b[:30] for b in blocks[number]]}")
    heads = ((0, m.HEAD_TITLE, "7"), (4, m.OUTER_HEAD[0], m.OUTER_HEAD[1]), (5, m.OUTER_HEAD[0], m.OUTER_HEAD[1]),
             (6, m.CENTRED_FOOT[0], m.CENTRED_FOOT[1]), (8, m.HEAD_TITLE, "7"), (9, m.CENTRED_FOOT[0], "17"),
             (12, m.LONG_HEAD[1], m.LONG_HEAD[0]), (13, m.HEAD_TITLE, m.LONG_HEAD[0]), (17, m.CAPS_TITLE, m.LONG_HEAD[0]),
             (18, m.WIDE_TITLE, m.LONG_HEAD[0]))
    for number, head, page_number in heads:
        joined = [head + " " + page_number, page_number + " " + head]
        check(head in blocks[number] and not any(j in b for b in blocks[number] for j in joined),
              f"running head spacing: page {number + 1} head or foot kept its page number: "
              f"{[b[:30] for b in blocks[number]]}")
    for number, line in ((14, " ".join(m.CONTENTS_ROW)), (15, " ".join(m.COLUMN_TOP)), (19, " ".join(m.NO_NUMBER)),
                         (20, " ".join(m.NARROW_YEAR)), (23, " ".join(m.NARROW_YEAR))):
        check(any(b.startswith(line) for b in blocks[number]),
              f"running head spacing: page {number + 1} top line came apart: {[b[:30] for b in blocks[number]]}")


def check_blank_beside_double_space(doc):
    # Page 1's 32 pt gaps are blank lines. Page 2's 28 pt gaps are double spacing and must stay one paragraph,
    # so the document pitch is large. Page 1 must still break, and so must page 3, which has only two gaps.
    pages = doc["pages"]
    check(len(pages) == 3, "blank beside double: page count")
    if len(pages) != 3:
        return
    check(texts(pages[0]) == ["Rain Almanac", "Chapter 2: The Lake", m.SHORE_LINE, "1"],
          f"blank beside double: chapter heading or page number glued into the sentence: {texts(pages[0])}")
    got = [t.replace("\n", " ") for t in texts(pages[1])]
    check(got == [" ".join(m.DOUBLE_SPACE_LINES)],
          f"blank beside double: double-spaced page shattered or lost a line: {[t[:40] for t in got]}")
    check(texts(pages[2]) == ["Chapter 3: The Inlet", m.THREE_BLANK_SENTENCE, "2"],
          f"blank beside double: a three-line blank page borrowed the document pitch: {texts(pages[2])}")


def check_sparse_double_space(doc):
    # Page 1's smallest gap is double spacing (2.0) and its populated cluster is a blank line (3.0).
    # The wrapped sentence stays one block. Page 2's double spacing stays one paragraph, which is the
    # document pitch page 1 has to keep.
    pages = doc["pages"]
    check(len(pages) == 2, "sparse double: page count")
    if len(pages) != 2:
        return
    blocks = texts(pages[0])
    check(len(blocks) == 3 and blocks[0] == m.SPARSE_HEADING and blocks[2] == m.SPARSE_CLOSING
          and blocks[1].replace("\n", " ") == " ".join(m.SPARSE_WRAPPED),
          f"sparse double: wrapped sentence split or a blank line glued: {blocks}")
    got = [t.replace("\n", " ") for t in texts(pages[1])]
    check(got == [" ".join(m.DOUBLE_SPACE_LINES)],
          f"sparse double: double-spaced page shattered: {[t[:40] for t in got]}")


def check_sole_rotated_line(doc):
    # One rotated line and no upright text. The page's text layer is empty.
    pages = doc["pages"]
    check(len(pages) == 1 and texts(pages[0]) == [],
          f"sole rotated line: a one-line stamp became the page's text: {texts(pages[0]) if pages else pages}")


def check_wide_caesura_verse(doc):
    pages = doc["pages"]
    check(len(pages) == 2, "wide caesura: page count")
    if len(pages) != 2:
        return
    verse = [a + " " + b for a, b in m.CAESURA_WIDE]
    for index, page in enumerate(pages):
        blocks = texts(page)
        flat = [line for b in blocks for line in b.split("\n")]
        check(all(any(v in line for line in flat) for v in verse),
              f"wide caesura: page {index + 1} a verse line came apart: {[b[:40] for b in blocks]}")
    expected = " ".join(m.EDGE_LINES[:10] + verse + m.EDGE_LINES[10:20]).split()
    got = " ".join(texts(pages[1])).split()
    check(got == expected, "wide caesura: page 2 words lost or out of order around the verse")


CHECKS = {
    "req1_paragraph_lines_one_block": check_req1,
    "req2_no_letters_lost": check_req2,
    "req3_baselines_not_ink": check_req3,
    "req4_bad_box": check_req4,
    "req5_reading_order": check_req5,
    "drawn_rule_scene_break": check_drawn_rule,
    "gap_scene_break": check_gap,
    "gap_before_heading": check_gap_before_heading,
    "drop_cap_paragraphs": check_drop_cap_paragraphs,
    "large_glyphs_inline": check_large_glyphs_inline,
    "kashida_strokes": check_kashida_strokes,
    "c1_controls": check_c1_controls,
    "astral_beside_dropped_glyphs": check_astral_beside_dropped_glyphs,
    "lam_alef": check_lam_alef,
    "centered_stanza": check_centered_stanza,
    "edge_blank_scene_break": check_edge_blank,
    "indent_only_scene_break": check_indent_only,
    "indent_only_spaced_lines": check_indent_only_spaced_lines,
    "indent_only_dialogue": check_indent_only_dialogue,
    "hanging_indent_chat": check_hanging_chat,
    "inset_quote": check_inset_quote,
    "margin_page_numbers": check_margin_numbers,
    "verse_and_hyphen": check_verse,
    "line_joins": check_line_joins,
    "styled_runs": check_styles,
    "centered_heading": check_heading,
    "rotated_and_cropped": check_rotated,
    "bad_page": check_bad_page,
    "astral_and_fallback_glyphs": check_astral_and_fallback,
    "right_to_left": check_right_to_left,
    "cjk_spacing": check_cjk_spacing,
    "small_caps_and_letter_spacing": check_small_caps_and_letter_spacing,
    "rotated_text": check_rotated_text,
    "negative_font_size": check_negative_font_size,
    "mirrored_type3_negative_size": check_mirrored_type3_negative_size,
    "rtl_line_openers": check_rtl_line_openers,
    "rtl_mixed_spacing": check_rtl_mixed_spacing,
    "rtl_astral": check_rtl_astral,
    "turned_page_order": check_turned_page_order,
    "letter_spaced_headings": check_letter_spaced_headings,
    "drop_cap": check_drop_cap,
    "drop_cap_after_spaces": check_drop_cap_after_spaces,
    "dialogue_turns": check_dialogue_turns,
    "number_under_one_liner": check_number_under_one_liner,
    "same_baseline_columns": check_same_baseline_columns,
    "half_sideways": check_half_sideways,
    "huge_media_box": check_huge_media_box,
    "wide_gaps_in_one_paragraph": check_wide_gaps_in_one_paragraph,
    "near_inset_dialogue": check_near_inset_dialogue,
    "drop_cap_words": check_drop_cap_words,
    "sideways_stamps": check_sideways_stamps,
    "offset_media_box": check_offset_media_box,
    "running_heads": check_running_heads,
    "row_major_columns": check_row_major_columns,
    "trailing_space_columns": check_trailing_space_columns,
    "crowded_baseline": check_crowded_baseline,
    "edge_body_lines": check_edge_body_lines,
    "running_head_spacing": check_running_head_spacing,
    "wide_caesura_verse": check_wide_caesura_verse,
    "unicode_hyphen_joins": check_unicode_hyphen_joins,
    "blank_beside_double_space": check_blank_beside_double_space,
    "sole_rotated_line": check_sole_rotated_line,
    "sparse_double_space": check_sparse_double_space,
}


def main():
    tool, build = sys.argv[1], sys.argv[2]
    update = "--update" in sys.argv[3:]
    pdf_dir = os.path.join(build, "pdfs")
    subprocess.run([sys.executable, "-I", os.path.join(HERE, "make_test_pdfs.py"), pdf_dir], check=True)
    expected_dir = os.path.join(HERE, "expected")
    os.makedirs(expected_dir, exist_ok=True)
    outputs = {name: dump(tool, "paragraphs", os.path.join(pdf_dir, name + ".pdf")) for name in m.CASES}
    outputs["req1_paragraph_lines_one_block.lines"] = dump(
        tool, "lines", os.path.join(pdf_dir, "req1_paragraph_lines_one_block.pdf"))
    for name, doc in outputs.items():
        path = os.path.join(expected_dir, name + ".json")
        if update:
            with open(path, "w", encoding="utf-8") as handle:
                json.dump(doc, handle, indent=1, ensure_ascii=False)
                handle.write("\n")
        else:
            try:
                with open(path, encoding="utf-8") as handle:
                    check(json.load(handle) == doc, f"{name}: output differs from expected/{name}.json")
            except FileNotFoundError:
                check(False, f"{name}: expected/{name}.json missing (run with --update)")
    for name, check_case in CHECKS.items():
        check_case(outputs[name])
    check_req1_lines(outputs["req1_paragraph_lines_one_block.lines"])
    # The first page's lines alone: the same as page 1 of all the lines, read without the pages after it.
    lines = outputs["req1_paragraph_lines_one_block.lines"]
    first = dump(tool, "firstlines", os.path.join(pdf_dir, "req1_paragraph_lines_one_block.pdf"))
    check(first == dict(lines, pages=lines["pages"][:1]), "first page lines differ from page 1 of the lines")
    check(dump(tool, "firstlines", os.path.join(pdf_dir, "not_a_pdf.pdf")) == {"error": 2}, "first lines error")
    check(dump(tool, "paragraphs", os.path.join(pdf_dir, "no_such_file.pdf")) == {"error": 1}, "missing file error")
    check(dump(tool, "paragraphs", os.path.join(pdf_dir, "not_a_pdf.pdf")) == {"error": 2}, "not-a-PDF error")
    for failure in failures:
        print("FAIL", failure)
    print(f"{len(CHECKS) + 4} cases, {len(failures)} failures")
    return 1 if failures else 0


if __name__ == "__main__":
    sys.exit(main())
