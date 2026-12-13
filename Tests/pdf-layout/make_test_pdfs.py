# Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
"""Builds the layout test PDFs. One case per requirement in docs/clean-room/pdf-pdfium-spec.md, plus cases for the
paragraph rules the converter relies on. All text is invented.

usage: python3 make_test_pdfs.py OUTDIR"""

import os
import sys
import textwrap

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from pdfwriter import Page, hline, paragraph, rect, runs, text, type3_encode, write_pdf  # noqa: E402

LEFT = 72
TOP = 720
WRAP = 88

PROSE = [
    "Mara counted the lanterns along the harbour wall twice, because the first count came out odd and the old "
    "keeper had always insisted there were forty. The fog made the far ones look like smudges of butter on grey "
    "paper, and the bell on the breakwater rang whenever a wave leaned on it hard enough.",
    "By the time the ferry horn sounded she had given up on the lanterns and started on the gulls instead, which "
    "was hopeless, since they would not hold still and kept trading places on the railings like children at a "
    "birthday party who had been told to sit down.",
    "Tobin found her there an hour later, sitting on an upturned crate with a notebook full of crossed out numbers "
    "and a paper cup of tea that had gone cold long ago. He sat on the next crate without asking and waited for "
    "her to finish the line she was writing.",
    "The two of them watched the tide come in over the slipway until the lamplighter arrived with his long pole "
    "and his tuneless whistle, and then they walked back up the hill together, arguing pleasantly about whether "
    "forty had ever been the right number at all.",
    "Nobody in the village could settle it. The parish records said thirty eight, the postcard in the bakery window "
    "showed thirty nine, and the keeper's widow said forty with such certainty that most people stopped asking.",
]

VERSE = [
    "Salt on the window,",
    "bells in the fog,",
    "a gull on the railing",
    "and the tide on the log.",
]


def wrap(paragraph_text, width=WRAP):
    return textwrap.wrap(paragraph_text, width)


def prose_page(paragraphs, pitch=14, gap=26, size=12, indent=0, top=TOP):
    """Paragraphs of wrapped prose: baselines `pitch` apart inside a paragraph, `gap` apart between paragraphs."""
    out = []
    y = top
    for index, para in enumerate(paragraphs):
        lines = wrap(para)
        for line_index, line in enumerate(lines):
            x = LEFT + (indent if line_index == 0 else 0)
            out.append(text(line, x, y, "F1", size))
            y -= pitch
        y -= gap - pitch
    return "".join(out)


def case_req1_paragraph_lines_one_block():
    pages = [
        Page(prose_page(PROSE[0:3], pitch=14, gap=26)),            # ordinary leading, blank line between
        Page(prose_page(PROSE[0:3], pitch=18, gap=30)),            # loose (1.5) leading
        Page(prose_page(PROSE[0:3], pitch=12, gap=21)),            # tight (1.0) leading
        Page(prose_page(PROSE[0:4], pitch=14, gap=14, indent=24)), # book style: indent only, no extra space
    ]
    return pages


def case_req2_no_letters_lost():
    content, last = paragraph(wrap(PROSE[0])[:2], LEFT, TOP)
    y = last - 14
    # Glyphs whose boxes have zero size: every letter must still come through.
    content += text(type3_encode("these words are drawn with glyphs that report no size at all, yet they still"),
                    LEFT, y, "Z", 12)
    y -= 14
    content += text(type3_encode("count as text and belong to this same paragraph like any other line does"),
                    LEFT, y, "Z", 12)
    y -= 14
    content += text("and so does this ordinary closing line, written in a plain font with ordinary glyph boxes.",
                    LEFT, y, "F1", 12)
    y -= 14
    # Invisible text (render mode 3, as an OCR layer uses) is still text.
    content += text("A hidden line sits under a picture here, the way a scanned page keeps its recognised words.",
                    LEFT, y - 12, "F1", 12, extra="3 Tr")
    return [Page(content)]


def case_req3_baselines_not_ink():
    # Lines whose ink differs wildly (capitals with accents, descender-heavy words, lines with no ascenders at all)
    # but whose baselines are evenly spaced: one paragraph, then a second after a real gap.
    first = [
        "\xc9MILE AND \xc5SA WALKED \xceLE-DE-FRANCE ROADS UNTIL \xc0NGEL SAID THE \xd1AND\xda MAP WAS UPSIDE DOWN,",
        "so a once more curious aunt came over to see us, a woman carrying wax on a cart axle oven",
        "jiggly puppy, gypsy grey, quaggy jetty, pygmy goats, queasy yaks, giddy pigs and jaunty jays",
        "[(followed)] {by} |the| §very§ last line of the paragraph, which is a perfectly ordinary one.",
    ]
    content = ""
    y = TOP
    for line in first:
        content += text(line, LEFT, y)
        y -= 14
    y -= 12
    for line in wrap(PROSE[1]):
        content += text(line, LEFT, y)
        y -= 14
    return [Page(content)]


def case_req4_bad_box():
    content = ""
    y = TOP
    lines = wrap(PROSE[2])
    for index, line in enumerate(lines):
        content += text(line, LEFT, y)
        y -= 14
        if index == 0:
            # A whole line of glyphs whose boxes run right to left.
            content += text(type3_encode("one line here has every glyph box reversed, right edge before left edge"),
                            LEFT, y, "R", 12)
            y -= 14
    y -= 12
    # Verse after it: the page measure must still be the prose width, so these short lines keep their breaks.
    for line in VERSE:
        content += text(line, LEFT, y)
        y -= 14
    y -= 12
    for line in wrap(PROSE[3]):
        content += text(line, LEFT, y)
        y -= 14
    return [Page(content)]


def case_req5_reading_order():
    # Page 1: two columns whose lines share baselines. The left column is drawn first, then the right one.
    # Lines must never be glued across the columns, and the left column must come out first.
    left = textwrap.wrap(PROSE[0], 40)
    right = textwrap.wrap(PROSE[1], 40)
    content = ""
    for index, line in enumerate(left):
        content += text(line, LEFT, TOP - 14 * index)
    for index, line in enumerate(right):
        content += text(line, 320, TOP - 14 * index)
    page1 = Page(content)
    # Page 2: a footer note drawn before the body, a line with a superscript note mark, and lines set so tightly
    # (pitch 0.8 of the size) that their font boxes overlap. Order stays the stream's; lines stay separate.
    content = text("A note set in the footer, drawn before anything else.", 200, 30, "F1", 9)
    y = TOP
    for line in wrap(PROSE[2])[:2]:
        content += text(line, LEFT, y)
        y -= 14
    content += f"BT /F1 12 Tf {LEFT} {y} Td (a line with a note mark) Tj /F1 7 Tf 5 Ts (1) Tj 0 Ts /F1 12 Tf " \
               f"( after the word, and then the sentence just keeps on going to the end of the line.) Tj ET\n"
    y -= 30
    for line in wrap(PROSE[3]):
        content += text(line, LEFT, y)
        y -= 9.6
    page2 = Page(content)
    return [page1, page2]


def case_drawn_rule_scene_break():
    content = prose_page(PROSE[0:1])
    content += "0 G\n" + hline(206, 406, 600)             # centered rule: a scene break
    y = 580
    for line in wrap(PROSE[1]):
        content += text(line, LEFT, y)
        y -= 14
    content += hline(LEFT, 140, y + 14 - 2, 0.5)         # an underline under a word: not a break
    y -= 30
    # A boxed note (a table-like frame): its top and bottom strokes are crossed by its sides, so no break.
    content += rect(LEFT - 6, y - 40, 480, 60, fill=False)
    content += text("Inside the frame sits a short boxed note that the rules must leave alone entirely.", LEFT, y)
    y -= 70
    for line in wrap(PROSE[2]):
        content += text(line, LEFT, y)
        y -= 14
    return [Page(content)]


def case_gap_scene_break():
    content = ""
    y = TOP
    for index, para in enumerate(PROSE):
        for line in wrap(para):
            content += text(line, LEFT, y)
            y -= 14
        y -= 12 if index != 2 else 70   # one empty band far larger than the usual paragraph gap
    return [Page(content)]


def case_edge_blank_scene_break():
    # Page 1 ends on a centered line of spaces (a blank paragraph marking a break) that landed at the page bottom.
    content = ""
    y = TOP
    for para in PROSE[0:4]:
        for line in wrap(para):
            content += text(line, LEFT, y)
            y -= 14
        y -= 12
    content += text("          ", 280, y - 30)
    page1 = Page(content)
    page2 = Page(prose_page(PROSE[4:5]))
    return [page1, page2]


def case_margin_page_numbers():
    pages = []
    for number in (11, 12):
        content = text(str(number), 300, 760, "F5", 9)                 # header page number, drawn first
        content += prose_page(PROSE[number - 11:number - 9], top=700)
        content += text("1952", LEFT, 520)                            # a number in the body is kept
        content += text(f"- {number} -", 290, 30, "F5", 9)            # footer page number
        pages.append(Page(content))
    return pages


def case_verse_and_hyphen():
    content = ""
    y = TOP
    for line in VERSE:
        content += text(line, LEFT, y)
        y -= 14
    y -= 12
    content += text("The keeper wrote that the lamps along the wall were lit at dusk by a man with a long pole and some-",
                    LEFT, y)
    y -= 14
    content += text("thing of a temper, who whistled the same four notes every evening without ever finishing the tune.",
                    LEFT, y)
    return [Page(content)]


def case_styled_runs():
    content = ""
    y = TOP
    content += runs([("F1", "She "), ("F2", "whispered"), ("F1", " the name and then she "), ("F3", "shouted"),
                     ("F1", " it, and the harbour gave back "), ("F4", "both"), ("F1", " in turn, which nobody")], LEFT, y)
    y -= 14
    content += runs([("F1", "expected, least of all the gulls, who rose in one grey sheet and settled again on the far wall.")],
                    LEFT, y)
    y -= 26
    # Faked styles: bold drawn by filling and stroking, italic made by slanting the text matrix.
    content += f"BT /F1 12 Tf {LEFT} {y} Td (Faked styles come next: ) Tj 0.4 w 2 Tr (drawn bold) Tj 0 Tr " \
               f"( and then ) Tj ET\n"
    content += f"BT /F1 12 Tf 1 0 0.3 1 292 {y} Tm (slanted words) Tj ET\n"
    content += f"BT /F1 12 Tf 1 0 0 1 362 {y} Tm ( to close a line that runs to the margin.) Tj ET\n"
    # A styled phrase that runs across a line join.
    y -= 26
    content += runs([("F1", "The last paragraph keeps one phrase in italics across a wrapped line: "),
                     ("F2", "the tide came in")], LEFT, y)
    y -= 14
    content += runs([("F2", "over the slipway"), ("F1", " while the two of them argued about lanterns and the long evening.")],
                    LEFT, y)
    return [Page(content)]


def case_centered_heading():
    content = text("Chapter Two", 245, TOP, "F3", 20)
    content += text("The Lamplighter", 262, TOP - 30, "F2", 14)
    content += prose_page(PROSE[0:3], top=TOP - 70)
    return [Page(content)]


def case_rotated_and_cropped():
    # A landscape page stored portrait: /Rotate 90 turns the page clockwise for display, and the content is drawn
    # turned the other way, so it reads upright on screen (792 wide, 612 tall).
    rotated = Page("q 0 1 -1 0 612 0 cm\n" + prose_page(PROSE[0:2], top=540) + "Q\n", rotate=90)
    cropped = Page(prose_page(PROSE[2:4]), cropbox=(36, 36, 576, 756))
    return [rotated, cropped]


def case_bad_page():
    pages = [Page(prose_page(PROSE[0:1])),
             Page("", raw_contents="999 0 R"),                     # contents point at a missing object
             Page("BT /F9 12 Tf 72 700 Td (no such font) Tj ET\nq 1 0 0 1 0 0 cm Q Q Q\n" + prose_page(PROSE[1:2])),
             Page(prose_page(PROSE[2:3]))]
    return pages


CASES = {
    "req1_paragraph_lines_one_block": case_req1_paragraph_lines_one_block,
    "req2_no_letters_lost": case_req2_no_letters_lost,
    "req3_baselines_not_ink": case_req3_baselines_not_ink,
    "req4_bad_box": case_req4_bad_box,
    "req5_reading_order": case_req5_reading_order,
    "drawn_rule_scene_break": case_drawn_rule_scene_break,
    "gap_scene_break": case_gap_scene_break,
    "edge_blank_scene_break": case_edge_blank_scene_break,
    "margin_page_numbers": case_margin_page_numbers,
    "verse_and_hyphen": case_verse_and_hyphen,
    "styled_runs": case_styled_runs,
    "centered_heading": case_centered_heading,
    "rotated_and_cropped": case_rotated_and_cropped,
    "bad_page": case_bad_page,
}


def main():
    outdir = sys.argv[1]
    os.makedirs(outdir, exist_ok=True)
    for name, build in CASES.items():
        write_pdf(build(), os.path.join(outdir, name + ".pdf"))
    with open(os.path.join(outdir, "not_a_pdf.pdf"), "wb") as handle:
        handle.write(b"This file only pretends to be a PDF.\n")


if __name__ == "__main__":
    main()
