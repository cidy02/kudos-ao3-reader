# Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
"""Builds the layout test PDFs. One case per requirement in docs/cleanroom/specs/pdf-pdfium-spec.md, plus cases for the
paragraph rules the converter relies on. All text is invented.

usage: python3 make_test_pdfs.py OUTDIR"""

import os
import sys
import textwrap

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from pdfwriter import (Page, hline, paragraph, rect, runs, text, type3_encode, uni_encode, uni_width,  # noqa: E402
                       v_encode, write_pdf)

LEFT = 72
TOP = 720
WRAP = 88

GAP_HEADING_PARAGRAPHS = [
    "The ferry left at dawn with nobody aboard but the pilot and a crate of oranges.",
    "By noon the fog had lifted from the strait and the gulls followed the wake.",
    "Marta counted the lighthouses as they passed, the way her father had taught her.",
    "There were seven on the northern shore and only two on the southern one.",
    "She wrote the numbers in the back of her notebook and drew a line under them.",
    "The island rose out of the water like the back of a sleeping animal.",
    "Nobody met the boat, so she carried the crate up the hill herself.",
    "The house at the top had been empty for a year and smelled of dust and salt.",
    "She opened every window and sat on the step until the light went orange.",
]

GAP_INDENTED = ["The keeper climbed the tower stairs one slow step at a time while the gulls argued on "
                "the rail below him and the boats knocked against the quay in the grey light before morning.",
                "She trimmed the wick and wiped the glass and counted the ships that had come home in the night, "
                "and then she went down to the kitchen to make the tea.",
                "Then we wait for the tide to turn, Tobin said at last, and sat on the step.",
                "Nobody in the village could remember a winter as long as that one, and the older men who mended "
                "nets on the harbour wall said that the sea itself had forgotten how to thaw again."]

# Long enough that, starting at the first-line indent, it ends as far from the right edge: it looks centred.
INDENT_ONE_LINER = "Then we wait for the tide to turn, Tobin said at last, and sat down on the step."
# Too long to look centred, and ending short of the right margin: a one-line paragraph, not part of the next.
INDENT_ONE_LINER_LONG = "Then we wait for the tide to turn, Tobin said at last, and he sat down on the cold step."

# A chat log set with a hanging indent: the speaker, then the message, whose wrapped lines start under the message.
CHAT_LOG = [
    ("MARA:", ["The lantern on the far end of the breakwater", "went out again just after ten,",
               "so I counted thirty nine."]),
    ("TOBIN:", ["Forty, if you count the one in the bakery", "window, which the keeper always did,", "every winter."]),
    ("MARA:", ["Then the keeper was wrong about the", "number, and right about the bakery."]),
]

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


def case_gap_before_heading():
    # Wide space above a centred chapter heading in the body's size, and above a left-aligned larger heading, is the
    # heading's own and no scene break; the same space between two body paragraphs still is one.
    short = GAP_HEADING_PARAGRAPHS
    pieces = [short[0], short[1], ("Chapter Two", 273, "F3", 12), short[2], short[3], short[4],
              ("Part Three", LEFT, "F3", 18), short[5], short[6], short[7], short[8]]
    content = ""
    y = TOP
    for index, piece in enumerate(pieces):
        if isinstance(piece, tuple):
            title, x, font, size = piece
            content += text(title, x, y, font, size)
            y -= 30
            continue
        for line in wrap(piece, 50):  # two lines each, so the page's own line pitch is a line's
            content += text(line, LEFT, y)
            y -= 14
        following = pieces[index + 1] if index + 1 < len(pieces) else None
        y -= 70 if isinstance(following, tuple) or piece == short[6] else 12
    # Page 2: indented paragraphs, where a one-line paragraph after the gap stands about mid-page (its first-line
    # indent on the left, the rest of the measure on the right) without being centred: the gap stays a scene break.
    page2 = ""
    y = TOP
    for index, piece in enumerate(GAP_INDENTED):
        for number, line in enumerate(wrap(piece, 92)):
            page2 += text(line, LEFT + (48 if number == 0 else 0), y)
            y -= 14
        y -= 70 if index == 1 else 12
    return [Page(content), Page(page2)]


def case_indent_only_scene_break():
    # Paragraphs marked only by a first-line indent, with no space between them; a two-line gap is the scene break,
    # and the one-line paragraph after it starts at the indent, roughly mid-page. Page 3 opens with a chapter title.
    pages = []
    for one_liner in (INDENT_ONE_LINER, INDENT_ONE_LINER_LONG):
        content = ""
        y = TOP
        for index, piece in enumerate(PROSE[0:3] + [one_liner] + PROSE[3:5]):
            for number, line in enumerate(wrap(piece, 92)):
                content += text(line, LEFT + (48 if number == 0 else 0), y)
                y -= 14
            if index == 2:
                y -= 28
        pages.append(Page(content))
    # One blank line between scenes, the usual mark in a manuscript, is a break too.
    content = ""
    y = TOP
    for index, piece in enumerate(PROSE[0:4]):
        for number, line in enumerate(wrap(piece, 92)):
            content += text(line, LEFT + (48 if number == 0 else 0), y)
            y -= 14
        if index == 1:
            y -= 14
    pages.append(Page(content))
    # A chapter title in the body's size and bold, with a wide band below it: the title's own space, no break.
    content = text("Chapter Two", LEFT, TOP, font="F3")
    y = TOP - 50
    for piece in PROSE[0:3]:
        for number, line in enumerate(wrap(piece, 92)):
            content += text(line, LEFT + (48 if number == 0 else 0), y)
            y -= 14
    pages.append(Page(content))
    # Pages 5 and 6: a page number in the footer, a little above the bottom margin band, set off by about a blank
    # line from a full page's text and by half a page from a short last page's. Page chrome, no break.
    for pieces, number in ((PROSE[0:3], "17"), (PROSE[3:4], "18")):
        lines = [(line, number == 0) for piece in pieces for number, line in enumerate(wrap(piece, 92))]
        y = 104 + 14 * (len(lines) - 1) if number == "17" else TOP
        content = ""
        for line, first in lines:
            content += text(line, LEFT + (48 if first else 0), y)
            y -= 14
        pages.append(Page(content + text(number, 528, 74)))
    # Page 7: two stanzas of a song set apart by one blank line, and page 8: a chapter title in plain type with a blank
    # line on either side. One blank line beside verse or a lone line is that block's own space, no break.
    for middle in ([VERSE[0:2], VERSE[2:4]], [["Chapter Three"]]):
        content = ""
        y = TOP
        blocks = [[(line, number == 0) for number, line in enumerate(wrap(PROSE[0], 92))]]
        blocks += [[(line, False) for line in stanza] for stanza in middle]
        blocks += [[(line, number == 0) for number, line in enumerate(wrap(PROSE[1], 92))]]
        for index, block in enumerate(blocks):
            for line, first in block:
                content += text(line, LEFT + (48 if first else 0), y)
                y -= 14
            y -= 14 if index < len(blocks) - 1 else 0
        pages.append(Page(content))
    # Page 9: a block quote set in a quarter inch from both margins, with a blank line on either side: its own space.
    content = ""
    y = TOP
    quote = wrap(PROSE[2], 84)
    blocks = [(wrap(PROSE[0], 92), LEFT, 48), (quote, LEFT + 18, 0), (wrap(PROSE[1], 92), LEFT, 48)]
    for index, (lines, x0, indent) in enumerate(blocks):
        for number, line in enumerate(lines):
            content += text(line, x0 + (indent if number == 0 else 0), y)
            y -= 14
        y -= 14
    pages.append(Page(content))
    return pages


DIALOGUE_REPLY = "\"Then run,\" he said."
DIALOGUE_LINE = "\"We could still make the last ferry if we run for it,\" she said, and did not run."


def case_indent_only_dialogue():
    # Paragraphs marked only by a first-line indent, with a line of dialogue between two of them: a one-line paragraph
    # at the indent, about as far from either margin. Page 2 has one blank line after it: a scene break. Page 3 has a
    # shorter line of dialogue above it.
    pages = []
    for blank, pieces in ((0, [PROSE[0], DIALOGUE_LINE, PROSE[1]]), (14, [PROSE[0], DIALOGUE_LINE, PROSE[1]]),
                          (0, [PROSE[0], DIALOGUE_REPLY, DIALOGUE_LINE, PROSE[1]])):
        content = ""
        y = TOP
        for index, piece in enumerate(pieces):
            for number, line in enumerate(wrap(piece, 92)):
                content += text(line, LEFT + (48 if number == 0 else 0), y)
                y -= 14
            if index == 1:
                y -= blank
        pages.append(Page(content))
    return pages


def case_indent_only_spaced_lines():
    # Paragraphs marked only by a first-line indent, their lines set at 1.15 or more (a pitch of 17 points), which
    # opens a few points between every line; one blank line between scenes is a break.
    content = ""
    y = TOP
    for index, piece in enumerate(PROSE[0:5]):
        for number, line in enumerate(wrap(piece, 92)):
            content += text(line, LEFT + (48 if number == 0 else 0), y)
            y -= 17
        if index == 2:
            y -= 17
    return [Page(content)]


def case_hanging_indent_chat():
    # Each message's wrapped lines start under its first word; messages are a few points apart.
    content = ""
    y = TOP
    for speaker, lines in CHAT_LOG:
        content += text(speaker, LEFT, y)
        for line in lines:
            content += text(line, LEFT + 86, y)
            y -= 14
        y -= 3
    return [Page(content)]


INSET_QUOTE = ["Keep the light burning, my mother wrote, whatever the weather does and",
               "whoever knocks after dark."]


def inset_quote_page(gap, indent):
    """Two prose paragraphs around a block quote set in half an inch from both margins, whose full first line is
    balanced on the page and whose short last line is not."""
    out = []
    y = TOP
    blocks = ((wrap(PROSE[0]), LEFT, indent), (INSET_QUOTE, LEFT + 36, 0), (wrap(PROSE[1]), LEFT, indent))
    for block, x0, first in blocks:
        for index, line in enumerate(block):
            out.append(text(line, x0 + (first if index == 0 else 0), y))
            y -= 14
        y -= gap
    return Page("".join(out))


# A quote set in from the left margin only, and the paragraph after it, whose indented first line ends just right of
# the quote's longest line (Times: " me" is 17.7 points, so 24 + 17.7 - 36 = 5.7 points right of it).
LEFT_INSET_QUOTE = ["Keep the light burning, my mother wrote, whatever the weather does to", "the harbour wall."]
LEFT_INSET_AFTER = [LEFT_INSET_QUOTE[0] + " me",
                    "she said again, and nobody on the quay could tell whether she was laughing or not."]
SHORT_INDENTED = ["Nobody came to the door.", "She knocked again, harder.",
                  "Somewhere inside the house a clock was striking the hour, slowly and rather sadly too."]


def case_inset_quote():
    # Page 1: paragraphs with space between them. Page 2: paragraphs marked by first-line indents alone. Page 3: a
    # quote inset on the left only, between indented paragraphs with no space around it. Page 4: two short one-line
    # paragraphs at the indent, a one-line paragraph that ends a short word from the margin, and a paragraph whose first
    # line, at the indent, stops short of the margin too and whose second goes on at the margin: the last two are
    # paragraphs, not a block set in on the left whose long line wrapped.
    page3 = prose_page(PROSE[0:1], indent=24)
    y = TOP - 14 * len(wrap(PROSE[0]))
    for line in LEFT_INSET_QUOTE:
        page3 += text(line, LEFT + 36, y)
        y -= 14
    for index, line in enumerate(LEFT_INSET_AFTER):
        page3 += text(line, LEFT + (24 if index == 0 else 0), y)
        y -= 14
    page4 = prose_page(PROSE[0:1], indent=24)
    y = TOP - 14 * len(wrap(PROSE[0]))
    for line in SHORT_INDENTED:
        page4 += text(line, LEFT + 24, y)
        y -= 14
    for index, line in enumerate(wrap(PROSE[1])):
        page4 += text(line, LEFT + (24 if index == 0 else 0), y)
        y -= 14
    return [inset_quote_page(12, 0), inset_quote_page(0, 22), Page(page3), Page(page4)]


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


LINE_JOINS = [
    "The keeper said the corridor was long and grey and, to anyone passing through it, quite unremark-",
    "able in every way; she had walked it a hundred times before the lamps were lit and the old\x97",
    "swallowing gulls settled on the wall. Nobody asked where the man with the pole had come from",
    "\x97she knew better than to ask\x97and when he whistled his four notes she only nodded and kept",
]
LINE_JOINS_ITALIC = ("her eyes on the door, where somebody had chalked a word she could not quite ", "remem-", "bered",
                     " the next morning, though she tried for most of the long walk home again.")
LINE_JOINS_KEPT = [
    "The plans for the harbour had been drawn up long before the storm came, and both the pre-",
    "and post-storm surveys were kept in the office with a note from Tobin that said only: I d-",
    "don't know where the rest went. The man who came to the meeting meant to give the ad-",
    "dress himself, and then they voted to keep the old charts by the door, and to re-",
    "order the new ones by date, with a list of the boats that had come home in the night. They met face-",
    "to-face about the boats, and the col-",
    "or of the sky told them more than the old pho-",
    "to, which had faded. It was a rock-",
    "and-roll sort of summer. Wait, she said; th-",
    "that was not the plan. She mur-",
    "mured the names of Bar-",
    "bara and her moth-",
    "er-in-law, and the dou-",
    "ble-edged co-",
    "coon of fog held them both, and her mother-",
    "in-law laughed at the twenty-",
    "seven-year-old forget-",
    "me-not in the window. Then W-",
    "What, she asked, in the nine-",
    "teenth-century house by the seven-",
    "teen-year-old non-",
    "English sailor, and the COVID-",
    "19 notice on the door?",
]

LINE_JOINS_CAPITALS = [
    "The sign over the door said NO ADMITTANCE WITHOUT WRITTEN PERMIS-",
    "SION, and the paper said STORM WRECKS THE OLD LIGHT-",
    "HOUSE, though Angus Mac-",
    "Donald shouted I AM NOT GOING BACK TO THAT UNBELIEV-",
    "ABLE PLACE, I C-",
    "CAN'T, NO-",
    "NOT NOW, and sat down on the wall by the DNA-",
    "based test kit. IT WAS THE COLDEST WIN-",
    "ter, and they were all so AN-",
    "ANGRY THE STALL SOLD FRESH COCO-",
    "NUT MILK. He said NO-",
    "NO! and the FBI DNA-",
    "based report named a UNESCO-",
    "listed site. IT WAS A COLD WIN-",
    "ter, said THE KEEPER'S WIN-",
    "dow.",
]


def case_line_joins():
    # (\x97 is the em dash in the base fonts' WinAnsi encoding.) Wrapped lines of one paragraph: a word broken by a
    # line-end hyphen joins without the hyphen or a space, an unspaced em dash at either side of a break joins with
    # nothing between, and an italic word broken across lines keeps its italic range whole and no wider.
    content = "".join(text(line, LEFT, TOP - 14 * i) for i, line in enumerate(LINE_JOINS))
    y = TOP - 14 * len(LINE_JOINS)
    a, b, c, d = LINE_JOINS_ITALIC
    content += runs([("F1", a), ("F2", b)], LEFT, y) + runs([("F2", c), ("F1", d)], LEFT, y - 14)
    # Page 2: hyphens at a line's end that stay: a suspended one ("pre-" then "and post-storm") and a stammer ("d-"
    # then "don't"); and two that go though they look alike ("ad-" then "dress", "re-" then "order").
    page2 = "".join(text(line, LEFT, TOP - 14 * i) for i, line in enumerate(LINE_JOINS_KEPT))
    # Page 3: words in capitals broken across lines join without the hyphen; a name, a stammer ("C-" then "CAN'T",
    # "NO-" then "NOT") and a word in capitals before a lowercase rest ("DNA-" then "based") keep it.
    page3 = "".join(text(line, LEFT, TOP - 14 * i) for i, line in enumerate(LINE_JOINS_CAPITALS))
    return [Page(content), Page(page2), Page(page3)]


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


GUTTER_SUBTITLE = "Being an Account of the Keeper and the Lamps Along the Wall"


def case_centered_heading():
    content = text("Chapter Two", 245, TOP, "F3", 20)
    content += text("The Lamplighter", 262, TOP - 30, "F2", 14)
    content += prose_page(PROSE[0:3], top=TOP - 70)
    # Page 2: a text column set 48 points right of the page's centre (a binding margin), with a long subtitle in the
    # body's size centred in the column, not on the page.
    page2 = ""
    y = TOP
    for index, piece in enumerate(PROSE[0:2]):
        for line in wrap(piece):
            page2 += text(line, LEFT + 48, y)
            y -= 14
        y -= 12
        if index == 0:
            page2 += text(GUTTER_SUBTITLE, 180, y - 14)
            y -= 54
    return [Page(content), Page(page2)]


CENTERED_STANZA = ["Salt on the window,", "bells in the fog,", "a gull on the railing above the harbour wall",
                   "and the tide on the log."]

RIGHT_STANZA = [CENTERED_STANZA[1], CENTERED_STANZA[0], CENTERED_STANZA[2]]


def case_centered_stanza():
    # A centred stanza whose third line is much longer than the two above it (it starts well to their left and ends
    # well to their right), then a paragraph. The stanza is one block.
    content = ""
    y = TOP
    for line in CENTERED_STANZA:
        content += text(line, 306 - 2.75 * len(line), y)
        y -= 14
    content += prose_page(PROSE[0:1], top=y - 12)
    # Page 2: three lines set flush right, each longer than the last (in the fixed-advance font, so their right edges
    # meet), then a paragraph; again one block. (A line shorter than the one above it would start right of it, which
    # reads as a first-line indent: REVIEW-LATER item 59.)
    right = ""
    y = TOP
    for line in RIGHT_STANZA:
        right += text(type3_encode(line), 540 - 6 * len(line), y, "N", 12)  # every glyph 6 pt wide
        y -= 14
    right += prose_page(PROSE[0:1], top=y - 12)
    return [Page(content), Page(right)]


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


# Text for the script cases. Invented, like everything else here.
FALLBACK_SEGMENTS = ["Authors note, thanks for reading ", "\u2728", "and for all the kudos ", "\U0001f49c",
                     "see you soon, when"]
FALLBACK_LINE2 = "the lighthouse finally gets its new lamp and the keeper learns the truth."
FALLBACK_PARA1 = "Authors note, thanks for reading \u2728 and for all the kudos \U0001f49c see you soon, when " \
                 "the lighthouse finally gets its new lamp and the keeper learns the truth."
ASTRAL_PARA = "A gothic letter \U0001d504 stands in this line, drawn in its place in the stream."

HEBREW = [
    ["\u05d4\u05e9\u05d5\u05de\u05e8 \u05d4\u05dc\u05da \u05dc\u05d0\u05d5\u05e8\u05da "
     "\u05d4\u05d7\u05d5\u05de\u05d4 \u05d1\u05db\u05dc \u05e2\u05e8\u05d1 \u05d5\u05e1\u05e4\u05e8 "
     "\u05d0\u05ea \u05d4\u05e4\u05e0\u05e1\u05d9\u05dd \u05e9\u05d3\u05dc\u05e7\u05d5 "
     "\u05de\u05e2\u05dc \u05d4\u05de\u05d9\u05dd",
     "\u05d4\u05e2\u05e8\u05e4\u05dc \u05db\u05d9\u05e1\u05d4 \u05d0\u05ea \u05d4\u05e0\u05de\u05dc "
     "\u05d5\u05d4\u05e4\u05e2\u05de\u05d5\u05df \u05e6\u05dc\u05e6\u05dc \u05d1\u05db\u05dc "
     "\u05e4\u05e2\u05dd \u05e9\u05d2\u05dc \u05e4\u05d2\u05e2 \u05d1\u05e9\u05d5\u05d1\u05e8 "
     "\u05d4\u05d2\u05dc\u05d9\u05dd,",
     "\u05d5\u05d0\u05d9\u05e9 \u05dc\u05d0 \u05e9\u05d0\u05dc \u05d0\u05d5\u05ea\u05d5 "
     "\u05de\u05d3\u05d5\u05e2."],
    ["\u05d4\u05e1\u05e4\u05d9\u05e0\u05d4 \u05d7\u05d6\u05e8\u05d4 \u05dc\u05e0\u05de\u05dc "
     "\u05de\u05d0\u05d5\u05d7\u05e8 \u05d1\u05dc\u05d9\u05dc\u05d4 \u05d5\u05d4\u05d3\u05d9\u05d9"
     "\u05d2\u05d9\u05dd \u05e7\u05e9\u05e8\u05d5 \u05d0\u05d5\u05ea\u05d4 \u05dc\u05e8\u05e6\u05d9"
     "\u05e3 \u05d4\u05d9\u05e9\u05df",
     "\u05d1\u05e9\u05e7\u05d8 \u05e8\u05d1."],
]

JAPANESE = ["\u706f\u53f0\u5b88\u306f\u591c\u306b\u6e2f\u306e\u8239\u3092\u6570\u3048\u307e\u3057\u305f"
            "\u3002\u9727\u304c\u6d77\u304b\u3089\u6e2f\u306b\u304b\u304b\u308b\u3068\u3001\u9060\u304f"
            "\u3067",
            "\u9418\u304c\u9cf4\u308a\u307e\u3057\u305f\u3002\u8239\u306f\u65e5\u672c\u306e\u6e2f\u306b"
            "\u5e30\u308a\u307e\u3057\u305f\u304c\u3001\u706f\u53f0\u5b88\u306f\u591c\u306e\u6d77",
            "\u3092\u6570\u3048\u3066\u3044\u307e\u3057\u305f\u3002"]

SMALL_CAPS = textwrap.wrap(PROSE[0], 60)[:3]
LETTER_SPACED = [textwrap.wrap(PROSE[1], 50)[0].split(), textwrap.wrap(PROSE[1], 50)[1].split()]
MARGIN_NOTE = "Printed from an invented archive"


def n_text(txt, x, y, size=12):
    """Text in the "N" Type 3 font, whose every glyph advances half an em, so positions can be worked out here."""
    return f"BT /N {size} Tf {x} {y} Td <{type3_encode(txt).encode('latin-1').hex()}> Tj ET\n"


def case_astral_and_fallback_glyphs():
    # Paragraph 1 is set the way a word processor sets glyphs its main font lacks: the line is one text object with
    # holes, and the fallback glyphs (here emoji, one above U+FFFF and so written as a UTF-16 surrogate pair) are
    # drawn into the holes after the rest of the line. They must land in their holes, in one paragraph with the
    # next line.
    x = LEFT
    slots = []
    pieces = []
    for segment in FALLBACK_SEGMENTS:
        if segment in ("\u2728", "\U0001f49c"):
            slots.append((segment, x))
            hole = uni_width(segment, 12) + 3   # the glyph, then a word space after it
            pieces.append(f"{-hole * 1000 / 12:.0f}")
            x += hole
        else:
            pieces.append(f"<{type3_encode(segment).encode('latin-1').hex()}>")
            x += 6 * len(segment)
    content = f"BT /N 12 Tf {LEFT} {TOP} Td [{' '.join(pieces)}] TJ ET\n"
    for glyph, slot_x in slots:
        content += f"BT /U 12 Tf {slot_x} {TOP} Td {uni_encode(glyph)} Tj ET\n"
    content += n_text(FALLBACK_LINE2, LEFT, TOP - 14)
    # Paragraph 2 draws a letter above U+FFFF in stream order.
    before, after = ASTRAL_PARA.split("\U0001d504")
    y = TOP - 40
    content += n_text(before, LEFT, y)
    x = LEFT + 6 * len(before)
    content += f"BT /U 12 Tf {x} {y} Td {uni_encode(chr(0x1d504))} Tj ET\n"
    content += n_text(after, x + uni_width(chr(0x1d504), 12), y)
    return [Page(content)]


def case_right_to_left():
    # Hebrew, right aligned, drawn the way word processors draw it: each line's glyphs left to right in visual
    # order. PDFium gives the characters back in logical order, each left of the one before.
    content = ""
    y = TOP
    for para in HEBREW:
        for line in para:
            visual = line[::-1]
            x = 540 - uni_width(visual, 12)
            content += f"BT /U 12 Tf {x:.2f} {y} Td {uni_encode(visual)} Tj ET\n"
            y -= 14
        y -= 12
    content += prose_page(PROSE[0:1], top=y)
    return [Page(content)]


def case_cjk_spacing():
    # Japanese prose: full-width advances, ink much narrower. No space may appear inside a line or at a line join.
    content = ""
    y = TOP
    for line in JAPANESE:
        content += f"BT /U 12 Tf {LEFT} {y} Td {uni_encode(line)} Tj ET\n"
        y -= 16
    content += prose_page(PROSE[0:1], top=y - 14)
    return [Page(content)]


def case_small_caps_and_letter_spacing():
    # Paragraph 1 in small caps as a word processor draws it: capitals and punctuation at 12 pt, the other letters
    # as capitals at 9.6 pt, leading set for 12 pt. Paragraph 2 letter-spaced (3 pt tracking), words placed with
    # gaps and no space glyphs. Then ordinary prose at the same leading.
    content = ""
    y = TOP
    for line in SMALL_CAPS:
        pieces = []
        for ch in line:
            size = 9.6 if ch.islower() else 12
            pieces.append(f"/F1 {size} Tf ({ch.upper()}) Tj")
        content += f"BT {LEFT} {y} Td " + " ".join(pieces) + " ET\n"
        y -= 13.8
    y -= 14
    for words in LETTER_SPACED:
        body = " -500 ".join(f"({word})" for word in words)
        content += f"BT /F1 12 Tf 3 Tc {LEFT} {y} Td [{body}] TJ 0 Tc ET\n"
        y -= 13.8
    y -= 14
    for line in wrap(PROSE[2]):
        content += text(line, LEFT, y)
        y -= 13.8
    return [Page(content)]


def case_rotated_text():
    # Page 1: body text with a sideways note in the margin (its own text matrix, no /Rotate). Page 2: a whole
    # page drawn turned a quarter, with no /Rotate, so all its text runs up the page.
    content = f"BT /F1 8 Tf 0 1 -1 0 30 200 Tm ({MARGIN_NOTE}) Tj ET\n" + prose_page(PROSE[0:2])
    sideways = "q 0 1 -1 0 612 0 cm\n" + prose_page(PROSE[2:4], top=540) + "Q\n"
    return [Page(content), Page(sideways)]


def case_negative_font_size():
    # A negative font size turns the glyphs half a turn; a text matrix turned half a turn too sets them upright again,
    # running left to right like any other line.
    lines = ["The ferry left at dawn with nobody aboard but the pilot", "and a crate of oranges."]
    content = "".join(f"BT /F1 -12 Tf -1 0 0 -1 {LEFT} {TOP - 14 * i} Tm ({line}) Tj ET\n"
                      for i, line in enumerate(lines))
    return [Page(content + prose_page(PROSE[1:2], top=TOP - 40))]



def case_mirrored_type3_negative_size():
    # A Type 3 font whose FontMatrix mirrors x, set at a negative size and turned upright by a text matrix that mirrors
    # y: the two x flips cancel, so the glyphs advance rightward and the lines read as one ordinary paragraph.
    # Page 2: each word its own text object, so "a" and "I" are objects of one glyph with no neighbour to step to.
    codes = [type3_encode(line).encode("latin-1").hex() for line in wrap(PROSE[0], 78)]
    content = "".join(f"BT /M -12 Tf 1 0 0 -1 {LEFT} {TOP - 14 * i} Tm <{code}> Tj ET\n" for i, code in enumerate(codes))
    words = ""
    for row, line in enumerate(wrap(MIRRORED_WORDS, 60)):
        x = LEFT
        for word in line.split():
            code = type3_encode(word).encode("latin-1").hex()
            words += f"BT /M -12 Tf 1 0 0 -1 {x} {TOP - 14 * row} Tm <{code}> Tj ET\n"
            x += 6 * (len(word) + 1)
    return [Page(content), Page(words)]


MIRRORED_WORDS = "I saw a gull and a crab on a rock by the sea, and I left a note for Tobin at the quay."


# A one-line paragraph ending a little short of where a block set in by the indent on both sides would end, then a
# run of short lines of dialogue at the indent: no quote. Every "N" glyph is 6 points wide; the text runs from 72 to 540
# and paragraphs open 36 points in, so such a block would end at 504.
NEAR_INSET_LINE = "Tobin had been out on the breakwater since the lamps were lit."
NEAR_INSET_DIALOGUE = ["Forty, she said.", "Thirty nine, said Tobin.", "Forty, then."]


def case_near_inset_dialogue():
    content = ""
    y = TOP
    for number, piece in enumerate(wrap(PROSE[0], 78)):
        content += n_text(piece, LEFT + (36 if number == 0 else 0), y)
        y -= 14
    for piece in [NEAR_INSET_LINE] + NEAR_INSET_DIALOGUE:
        content += n_text(piece, LEFT + 36, y)
        y -= 14
    for number, piece in enumerate(wrap(PROSE[2], 78)):
        content += n_text(piece, LEFT + (36 if number == 0 else 0), y)
        y -= 14
    return [Page(content)]

# Cases for defects found in review (2026-12-14).

def u_text(txt, x, y, size=12):
    """Text in the "U" Type 3 font, drawn left to right in the order given (visual order for right-to-left text)."""
    return f"BT /U {size} Tf {x:.2f} {y} Td {uni_encode(txt)} Tj ET\n"


def u_right(txt, y, right=540, size=12):
    """Right-aligned "U" text: `txt` in visual order, ending at `right`."""
    return u_text(txt, right - uni_width(txt, size), y, size)


def visual_rtl(logical):
    """Visual (left-to-right drawing) order of a right-to-left line: digit and Latin runs keep their own order,
    everything else is mirrored, and the runs come right to left. Enough for the simple lines drawn here."""
    import re
    pieces = re.findall(r"[0-9A-Za-z]+|[^0-9A-Za-z]+", logical)
    return "".join(p if re.match(r"[0-9A-Za-z]", p) else p[::-1] for p in reversed(pieces))


HEB_A = "שלום אמר האיש לשכנו"
HEB_B = "והוא ענה לו בשמחה"
ARABIC = "سلام من البحر"
SHALOM = "שלום"


def case_rtl_line_openers():
    # Right-to-left lines that open with a dash, with digits, or with a Latin word: each is one line (here each
    # its own paragraph), never split at the opener.
    content = ""
    y = TOP
    for logical in ["- " + HEB_A, "12 " + ARABIC, "Lantern " + HEB_B, "- " + HEB_B]:
        content += u_right(visual_rtl(logical), y)
        y -= 30
    return [Page(content)]


def case_rtl_mixed_spacing():
    # Words that change direction with no space between them get none: a Hebrew prefix letter on a year, digits
    # inside an Arabic word, and a Hebrew word between Latin letters, all drawn as one text object each. Real
    # spaces at a change of direction stay. Last, an ellipsis after a Hebrew word, its dots drawn left to right at the
    # word's left end: it touches the word.
    content = ""
    y = TOP
    for line in [visual_rtl("בשנה ב1990 היה"),
                 visual_rtl("سلام123من"),
                 "abc" + SHALOM[::-1] + "def",
                 "hello " + SHALOM[::-1] + " world",
                 visual_rtl(SHALOM + "... " + HEB_B)]:
        content += u_text(line, 300, y)
        y -= 30
    return [Page(content)]


KASHIDA_LINES = [("سلا\u0003م من البحر", "سلام من البحر"), ("سلا~م من الب~حر", "سلام من البحر"),
                 ("سلا=م من الب_حر", "سلا=م من الب_حر"), ("سلا-م من البحر~", "سلا-م من البحر~"),
                 ("abc~def", "abc~def"), ("سلا~~م من الب\u0003\u0003حر", "سلام من البحر"),
                 # Hebrew with a hyphen and one-dot leaders, which PDFium reads as ".".
                 ("\u05d1\u05d9\u05ea\u2010\u05e1\u05e4\u05e8 \u05d0\u2024\u05d1\u2024\u05d2\u05d5\u05dc\u05df",
                  "\u05d1\u05d9\u05ea\u2010\u05e1\u05e4\u05e8 \u05d0.\u05d1.\u05d2\u05d5\u05dc\u05df"),
                 # One stroke glyph read as "~~" is dropped; one ellipsis glyph read as "..." stays.
                 ("سلا\ue002م من البحر", "سلام من البحر"), ("سلا\ue003م من البحر", "سلا...م من البحر"),
                 # An ellipsis mapped to the C1 code U+0085 between Hebrew letters stays, as "…".
                 ("\u05e9\u05dc\u05d5\u05dd\ue004\u05e2\u05d5\u05dc\u05dd",
                  "\u05e9\u05dc\u05d5\u05dd\u2026\u05e2\u05d5\u05dc\u05dd")]


def case_kashida_strokes():
    # Kashida stretches inside Arabic words, mapped to a control character or to "~", are dropped without splitting
    # the word; thin strokes that stand off the baseline, a taller glyph, a stroke ending a word, a stroke between
    # Latin letters, and a serif hyphen or a full stop between Hebrew letters stay text.
    content = ""
    y = TOP
    for drawn, _ in KASHIDA_LINES:
        content += u_text(visual_rtl(drawn) if drawn[0] != "a" else drawn, 300, y)
        y -= 40
    return [Page(content)]


# Characters above U+FFFF (two UTF-16 halves in PDFium's text) beside the glyphs the layout drops or makes up as it
# reads: a kashida stroke and a control character inside Arabic words, an unused C1 code, a space PDFium makes up
# between two words, and a stroke glyph that maps to an emoji between two Arabic letters (a character above U+FFFF
# is never taken for a kashida). Each pair: the line as drawn (logical order; visual_rtl mirrors Arabic lines) and
# the text expected back. No half of a pair may come back alone as U+FFFD.
ASTRAL_BESIDE_DROPPED = [("\u0633\u0644\u0627~\u0645 \U0001f600 \u0645\u0646",
                          "\u0633\u0644\u0627\u0645 \U0001f600 \u0645\u0646"),
                         ("\u0633\u0644\u0627~\U0001f600\u0645 \u0645\u0646",
                          "\u0633\u0644\u0627~\U0001f600\u0645 \u0645\u0646"),
                         ("\u0633\u0644\u0627\u0003\U0001f600\u0645 \u0645\u0646",
                          "\u0633\u0644\u0627\U0001f600\u0645 \u0645\u0646"),
                         ("\u0633\u0644\u0627\ue005\u0645 \u0645\u0646",
                          "\u0633\u0644\u0627\U0001f30a\u0645 \u0645\u0646"),
                         # (U+0081's blank advance still makes a gap, so a space.)
                         ("abc\x81\U0001f600 def", "abc \U0001f600 def")]
ASTRAL_AFTER_MADE_UP_SPACE = "abc \U0001f600def"


def case_astral_beside_dropped_glyphs():
    content = ""
    y = TOP
    for drawn, _ in ASTRAL_BESIDE_DROPPED:
        content += u_text(visual_rtl(drawn) if drawn[0] != "a" else drawn, 300, y)
        y -= 40
    # Two words with a gap and no space between them, the second opening with an emoji: PDFium makes up the space.
    content += u_text("abc", 300, y) + u_text("\U0001f600def", 300 + uni_width("abc", 12) + 5, y)
    return [Page(content)]


def case_c1_controls():
    # A font whose map gives C1 control codes for quotes, dashes and an ellipsis (U+0093 for a left double quote, as a
    # Windows code page reads): they read as those marks; U+0081, which Windows leaves unused, is dropped (it ends the
    # line, so its blank advance makes no gap).
    return [Page(u_text("\x93abc\x97def\x85\x94 \x91ghi\x92 jk\x96lm\x81", LEFT, TOP))]


# Arabic lines with lam-alef ligatures ("\ue000" draws one glyph that maps to lam then alef), as a word and inside
# words. Each pair: the line as drawn (logical order, mirrored when drawn) and the text expected back.
LAM_ALEF_LINES = [("سلام \ue000 بد من البحر", "سلام لا بد من البحر"),
                  ("ب\ue000د بيضا و\ue000 ماي", "بلاد بيضا ولا ماي")]
# A left-to-right line with a "fi" ligature ("\ue001"), whose two characters are already in order.
LIGATURE_LTR = ("a \ue001ne day by the \ue001re", "a fine day by the fire")


def case_lam_alef():
    # PDFium hands back the two characters of one ligature glyph with the same box. Reversing the right-to-left
    # line must not reverse them, or "لا" comes out as "ال". A left-to-right ligature is left as it is.
    content = ""
    y = TOP
    for drawn, _ in LAM_ALEF_LINES:
        content += u_text(visual_rtl(drawn), 300, y)
        y -= 40
    content += u_text(LIGATURE_LTR[0], 300, y)
    return [Page(content)]


def case_rtl_astral():
    # An emoji inside right-to-left lines: PDFium hands back its surrogate halves low first there. Line 1 draws it
    # in the stream, line 2 draws it afterwards into a gap left for it.
    content = u_text(SHALOM[::-1] + " \U0001f600 " + SHALOM[::-1], 300, TOP)
    width = uni_width(SHALOM, 12)
    emoji = uni_width("\U0001f600", 12)
    y = TOP - 30
    content += u_text(SHALOM[::-1], 300, y) + u_text(SHALOM[::-1], 300 + width + emoji + 6, y)
    content += u_text("\U0001f600", 300 + width + 3, y)
    return [Page(content)]


TURNED_PARAGRAPHS = [
    ["First paragraph line one goes here and is long enough", "first paragraph line two continues the same"],
    ["Second paragraph begins after a gap here and is long", "second paragraph line two ends it"],
]


def turned_paragraphs(top=500):
    content = ""
    y = top
    for para in TURNED_PARAGRAPHS:
        for line in para:
            content += text(line, LEFT, y)
            y -= 14
        y -= 16
    return content


def case_turned_page_order():
    # Pages whose text runs down the screen (PDFium lists their lines last first): upright content on a /Rotate 90
    # page, and content turned with a matrix on a page with no /Rotate. Then /Rotate 180 and 270 pages, which already
    # read right, and a /Rotate 90 page with two columns, whose order must stay.
    columns = (paragraph(wrap(PROSE[0], 30), LEFT, 540)[0]
               + paragraph(wrap(PROSE[1], 30), 330, 540)[0])
    return [Page(turned_paragraphs(), rotate=90),
            Page("q 0 -1 1 0 0 792 cm\n" + turned_paragraphs() + "Q\n"),
            Page(turned_paragraphs(), rotate=180),
            Page(turned_paragraphs(), rotate=270),
            Page(columns, rotate=90)]


SPACED_HEADINGS = [("THE END", 6, 18), ("PART ONE", 6, 18), ("ONE", 6, 18), ("Act II", 5, 14), ("Ten", 3, 9)]


def case_letter_spaced_headings():
    # Short letter-spaced headings (2 to 5 gaps between letters), each its own paragraph.
    content = ""
    y = TOP
    for heading, tracking, size in SPACED_HEADINGS:
        content += f"BT /F1 {size} Tf {tracking} Tc 200 {y} Td ({heading}) Tj 0 Tc ET\n"
        y -= 40
    return [Page(content)]


def drop_cap_lines():
    out = ""
    y = TOP
    for index, line in enumerate(wrap(PROSE[0][1:], 70)):
        out += text(line, 120 if index < 3 else LEFT, y)
        y -= 14
    return out


def case_drop_cap():
    # A three-line drop cap, drawn before its paragraph (page 1) and after it (page 2). At 52 pt its capital height
    # (about 0.7 of its size) reaches the first line's capitals, as a word processor sizes a three-line initial.
    cap = text(PROSE[0][0], LEFT, TOP - 28, size=52)
    return [Page(cap + drop_cap_lines()), Page(drop_cap_lines() + cap)]


def case_drop_cap_after_spaces():
    # The initial's text object starts with two body-size space glyphs before the capital, drawn before its
    # paragraph (page 1) and after it (page 2): the capital is measured against the line beside it, not the spaces.
    # Page 3: a chapter number drawn after three tabs, above a drop cap drawn before its paragraph.
    cap = f"BT {LEFT - 6} {TOP - 28} Td /F1 12 Tf (  ) Tj /F1 52 Tf ({PROSE[0][0]}) Tj ET\n"
    head = text("\t\t\tIV", LEFT, TOP + 60)
    plain_cap = text(PROSE[0][0], LEFT, TOP - 28, size=52)
    return [Page(cap + drop_cap_lines()), Page(drop_cap_lines() + cap), Page(head + plain_cap + drop_cap_lines())]



# A line of narration as long as the page's longest, at the first-line indent, between lines of dialogue there.
DIALOGUE_FULL_LINE = ("The keeper climbed the tower stairs one slow step at a time while the gulls argued on the "
                      "railing.")
# One sentence of narration that ends a few ems short of a quote's right edge, then a line of dialogue.
DIALOGUE_NARRATION = "Tobin had been out on the breakwater since the lamps were lit at six that evening."
DIALOGUE_AFTER_NARRATION = "\"We could still make the last ferry if we run,\" she said."


def case_dialogue_turns():
    # Paragraphs marked only by a first-line indent. Page 1: two short lines of dialogue, a one-line paragraph of
    # narration that fills the measure, and another line of dialogue, each at the indent. Page 2: a one-line
    # paragraph of narration that ends where a quote set in by the indent might wrap, a line of dialogue, one blank
    # line, and an unindented paragraph. Page 3: the full line of narration, then a paragraph that opens without a
    # quotation mark at the indent and goes on at the margin.
    content = ""
    y = TOP
    pieces = [PROSE[0], DIALOGUE_REPLY, "\"Forty,\" she said.", DIALOGUE_FULL_LINE, DIALOGUE_LINE, PROSE[1]]
    for piece in pieces:
        for number, line in enumerate([piece] if piece == DIALOGUE_FULL_LINE else wrap(piece, 92)):
            content += text(line, LEFT + (48 if number == 0 else 0), y)
            y -= 14
    page1 = Page(content)
    content = ""
    y = TOP
    for index, piece in enumerate([PROSE[0], DIALOGUE_NARRATION, DIALOGUE_AFTER_NARRATION, PROSE[1]]):
        for number, line in enumerate(wrap(piece, 92)):
            content += text(line, LEFT + (48 if number == 0 and index < 3 else 0), y)
            y -= 14
        if index == 2:
            y -= 14
    page2 = Page(content)
    content = ""
    y = TOP
    for piece in [PROSE[0], DIALOGUE_FULL_LINE, PROSE[1]]:
        for number, line in enumerate([piece] if piece == DIALOGUE_FULL_LINE else wrap(piece, 92)):
            content += text(line, LEFT + (48 if number == 0 else 0), y)
            y -= 14
    return [page1, page2, Page(content)]


FERRY_PROSE = ("The ferry came in late that evening, long after the lamps along the harbour wall had been lit, and the "
               "keeper stood on the quay with his coat buttoned to the chin and watched the boat swing round the end "
               "of the pier while the gulls settled on the roof of the fish market for the night.")


def case_number_under_one_liner():
    # Paragraphs marked by a first-line indent, the last of one line that all but fills the measure, then a short line
    # at the left margin right under it: "12" (page 1) and "II." (page 2) stand alone; a last word wrapped there,
    # "home." (page 3), belongs to the paragraph, and so does a word in capitals made of numeral letters, "DID."
    # (page 4), which no numeral is spelt as; "XIV" (page 5) stands alone. Pages 4 and 5 indent by more, so that
    # the short line ends left of the indent.
    pages = []
    for last in ("12", "II.", "home.", "DID.", "XIV"):
        content = ""
        y = TOP
        indent = 40 if last in ("DID.", "XIV") else 24
        for _ in range(4):
            for number, line in enumerate(wrap(FERRY_PROSE, 80)):
                content += text(line, LEFT + (indent if number == 0 else 0), y)
                y -= 14
        content += text(wrap(FERRY_PROSE, 80)[0], LEFT + indent, y) + text(last, LEFT, y - 14)
        pages.append(Page(content))
    return pages

CAP_BESIDE = ["he keeper climbed the tower stairs one slow step at a time while the gulls argued on the",
              "rail below him and the boats knocked against the quay in the grey light before morning",
              "and the tide went out across the flats as it always had and always would too."]
CAP_NEXT = ["She trimmed the wick and wiped the glass and counted the ships that had come home",
            "in the night, and then she went down the stairs to the kitchen to make the tea for both of them."]
CAP_BODY = ["Nobody in the village could remember a winter as long as that one, and the older men",
            "who mended nets on the harbour wall said that the sea itself had forgotten how to thaw again."]
CAP_QUOTE = ["Keep the light burning, my mother wrote, whatever the weather does and whoever",
             "knocks at the door after dark, until the last of the boats is safely home in the harbour."]
CAP_LEFT_COLUMN = wrap(PROSE[1], 46)[:5]
CAP_RIGHT_COLUMN = ["he ferry left at dawn with nobody", "aboard but the pilot and a crate of",
                    "oranges, and by noon the fog had", "lifted from the strait and the gulls had",
                    "followed the wake all the way to the island."]


def case_drop_cap_paragraphs():
    # Paragraph breaks around a three-line drop cap whose paragraph fits beside it. Page 1: its short last line beside
    # the initial must not read as centred, and the next paragraph, indented less than the lines beside the initial,
    # still starts a new paragraph. Page 2: the initial's paragraph follows an indented quotation whose lines start
    # where the lines beside the initial do, and a centred dinkus follows it.
    cap = text("T", LEFT, TOP - 28 - 28, size=52)
    page1 = paragraph(CAP_BODY, LEFT, TOP)[0] + cap + paragraph(CAP_BESIDE, 108, TOP - 28)[0]
    page1 += text(CAP_NEXT[0], LEFT + 22, TOP - 70) + text(CAP_NEXT[1], LEFT, TOP - 84)
    page2 = paragraph(CAP_QUOTE, 108, TOP)[0] + text("T", LEFT, TOP - 28 - 28, size=52)
    page2 += paragraph(CAP_BESIDE, 108, TOP - 28)[0] + text("* * *", 291, TOP - 70)
    page2 += paragraph(CAP_BODY, LEFT, TOP - 84)[0] + text(CAP_NEXT[0], LEFT + 22, TOP - 112)
    page2 += text(CAP_NEXT[1], LEFT, TOP - 126)
    # Page 3: a drop cap at the top of the right-hand column, drawn after the left-hand column, whose third line
    # shares the initial's baseline.
    page3 = paragraph(CAP_LEFT_COLUMN, LEFT, TOP)[0] + text("T", 330, TOP - 28, size=52)
    page3 += paragraph(CAP_RIGHT_COLUMN[:3], 366, TOP)[0] + paragraph(CAP_RIGHT_COLUMN[3:], 330, TOP - 42)[0]
    # Page 4: a two-line drop cap in ragged text, whose first line beside it ends well short.
    page4 = text("M", LEFT, TOP - 14, size=34) + text(CAP_RAGGED[0], LEFT + 30, TOP)
    page4 += text(CAP_RAGGED[1], LEFT + 30, TOP - 14) + paragraph(CAP_RAGGED[2:], LEFT, TOP - 28)[0]
    # Page 5: a three-line drop cap whose paragraph ends below it on a line shorter than the initial is wide.
    page5 = text("T", LEFT, TOP - 28, size=52) + paragraph(CAP_BESIDE, LEFT + 36, TOP)[0]
    page5 += text(CAP_SHORT_END, LEFT, TOP - 42) + text(CAP_BODY[0], LEFT + 22, TOP - 56)
    page5 += text(CAP_BODY[1], LEFT, TOP - 70)
    # Page 6: two outsized initials, a 60-point "O" and a 30-point "N" beside it, before the text.
    page6 = text("O", LEFT, TOP - 40, size=60) + text("N", LEFT + 48, TOP - 10, size=30)
    page6 += paragraph(CAP_STACKED, LEFT + 74, TOP + 4)[0]
    return [Page(page1), Page(page2), Page(page3), Page(page4), Page(page5), Page(page6)]


CAP_SHORT_END = "hill."
CAP_STACKED = ["ce upon a time the keeper climbed the tower stairs", "one slow step at a time while the gulls argued"]


CAP_RAGGED = ["orning came slowly over the harbour and the keeper",
              "climbed the stairs one at a time, counting each step aloud as his father had done,",
              "and the gulls watched him from the rail until he reached the lamp room at the top of",
              "the tower and set the wick alight."]

LARGE_INLINE = ["The keeper climbed the tower stairs one slow step at a time while the gulls argued on",
                "the rail below him", " and the boats knocked against the quay in the grey light,",
                "and she said it was ", " cold on the wall that the gulls froze to the rail."]
LARGE_ABOVE = "She put the kettle on and waited."
LARGE_RIGHT = "Notes from the lamp room"


def case_large_glyphs_inline():
    # Glyphs far larger than the text beside them that are not drop caps, so stay in their lines: a chapter number
    # set at 30 points with a note mark raised beside it before its 14-point title, a word after a small superscript,
    # and a 26-point word inside a paragraph whose line above runs on over it.
    content = (f"BT /F3 30 Tf {LEFT} {TOP} Td (1) Tj /F3 7 Tf 5 Ts (*) Tj 0 Ts "
               "/F3 14 Tf ( The Storm on the Wall) Tj ET\n")
    y = TOP - 40
    content += text(LARGE_INLINE[0], LEFT, y)
    content += f"BT /F1 12 Tf {LEFT} {y - 14} Td ({LARGE_INLINE[1]}) Tj /F1 6 Tf 4 Ts (2) Tj 0 Ts " \
               f"/F1 12 Tf ({LARGE_INLINE[2]}) Tj ET\n"
    content += f"BT /F1 12 Tf {LEFT} {y - 28} Td ({LARGE_INLINE[3]}) Tj /F1 26 Tf (SO) Tj " \
               f"/F1 12 Tf ({LARGE_INLINE[4]}) Tj ET\n"
    # Page 2: the chapter number with text near it that is not beside it: an indented line well above its capitals,
    # and a line far to its right, within its height.
    heading = f"BT /F3 30 Tf {LEFT} {TOP - 30} Td (2) Tj /F3 14 Tf ( The Calm After) Tj ET\n"
    page2 = text(LARGE_ABOVE, LEFT + 22, TOP) + heading + text(LARGE_RIGHT, 330, TOP - 16)
    return [Page(content), Page(page2)]


JUSTIFIED = wrap(PROSE[2], 60)


def case_same_baseline_columns():
    # Page 1: two columns; the right one starts on the baseline of the left one's last line. Page 2: a justified
    # paragraph whose word spaces are stretched by a full em, which must stay one paragraph.
    left = wrap(PROSE[0], 40)
    content, last = paragraph(left, LEFT, TOP)
    content += paragraph(wrap(PROSE[1], 40)[:3], 330, last)[0]
    justified = ""
    y = TOP
    for index, line in enumerate(JUSTIFIED):
        spacing = 12 if index < len(JUSTIFIED) - 1 else 0
        justified += f"BT /F1 12 Tf {spacing} Tw {LEFT} {y} Td ({line}) Tj 0 Tw ET\n"
        y -= 14
    # Page 3: right-to-left columns on one baseline: two Hebrew words at the right, one more far to the left.
    rtl = u_text(SHALOM[::-1] + " " + SHALOM[::-1], 400, TOP) + u_text(SHALOM[::-1], 100, TOP)
    rtl += u_text(SHALOM[::-1], 100, TOP - 14)
    return [Page(content), Page(justified), Page(rtl)]


HALF_SIDEWAYS = [f"Upright line number {n} of the body text here" for n in range(8)]
SIDEWAYS = [f"Sideways line number {n} of the turned text here" for n in range(8)]


def case_half_sideways():
    # Half the page's text runs up the page: both halves are read, each in its own direction.
    content = paragraph(HALF_SIDEWAYS, LEFT, TOP)[0]
    content += "q 0 1 -1 0 612 0 cm\n" + paragraph(SIDEWAYS, LEFT, 540)[0] + "Q\n"
    return [Page(content)]


def case_huge_media_box():
    # Media boxes so large that 64 device units per point overflow an int (2^26 points wraps to zero).
    body = text("Hello there big page", LEFT, 700) + text("and a second line", LEFT, 686)
    return [Page(body, mediabox=(0, 0, 67108864, 792)), Page(body, mediabox=(0, 0, 40000000, 40000000))]



# Cases for defects found in review round 3 (2026-12-16).

GAP_PARAGRAPH = ["The rain had stopped by the time she reached the old house on the hill and the windows were",
                 "dark. She stood at the gate for a long while, listening to the wind move through the trees",
                 "and wondered whether anyone still lived there at all, or whether the house had been empty"]
STRETCHED = ["He", "said", "nothing", "at", "all."]
DIALOGUE = [("JOHN:", "I told you not to come back here."), ("MARY:", "And I told you I would anyway."),
            ("JOHN:", "Then we are both stubborn.")]
CONTENTS = [("Chapter One: The House", "5"), ("Chapter Two: The Garden", "17"), ("Chapter Three: Night", "29"),
            ("Epilogue", "41")]
CAESURA = [("The moon is up,", "the sea is still,"), ("and I am here", "against my will.")]
NARROW = ["Some ordinary text in a narrow column of prose", "here and there in the story"]


def positioned_words(words, y, width=None, x=LEFT, size=12):
    """One line of "N" text drawn a word at a time with no space glyphs, as LibreOffice and Word do, the words spread
    to fill `width` when given (a justified line), else set with a word space of a third of an em."""
    natural = sum(6 * len(w) for w in words)
    space = (width - natural) / (len(words) - 1) if width else size / 3
    out = ""
    for word in words:
        out += n_text(word, x, y, size)
        x += 6 * len(word) + space
    return out


def case_wide_gaps_in_one_paragraph():
    # Wide gaps on one baseline that are not column gutters: each page is one paragraph, or one line per drawn line.
    # Page 1: a justified paragraph whose line before a manual line break is stretched with word spacing (space
    # glyphs). Page 2: the same drawn as word processors draw it, a word at a time with no space glyphs. Page 3:
    # dialogue with a tab after the name. Page 4: a contents list without leaders. Page 5: verse with a caesura.
    # Page 6: a word spread across a narrow column by positioning (TJ).
    stretched = f"BT /F1 12 Tf 87 Tw {LEFT} {TOP - 28} Td ({' '.join(STRETCHED)}) Tj 0 Tw ET\n"
    page1 = paragraph(GAP_PARAGRAPH[:2], LEFT, TOP)[0] + stretched + paragraph(GAP_PARAGRAPH[2:], LEFT, TOP - 42)[0]
    page2 = (positioned_words(GAP_PARAGRAPH[0].split(), TOP, 540) + positioned_words(GAP_PARAGRAPH[1].split(), TOP - 14, 540)
             + positioned_words(STRETCHED, TOP - 28, 540) + positioned_words(GAP_PARAGRAPH[2].split(), TOP - 42, 540))
    page3 = "".join(text(who, LEFT, TOP - 14 * i) + text(line, LEFT + 72, TOP - 14 * i)
                    for i, (who, line) in enumerate(DIALOGUE))
    page4 = "".join(text(title, LEFT, TOP - 20 * i) + text(number, 530, TOP - 20 * i)
                    for i, (title, number) in enumerate(CONTENTS))
    page5 = "".join(text(a, 108, TOP - 14 * i) + text(b, 238, TOP - 14 * i) for i, (a, b) in enumerate(CAESURA))
    page6 = (paragraph(NARROW, LEFT, TOP)[0] + f"BT /F1 12 Tf {LEFT} {TOP - 28} Td [(Unbelievably) -3200 "
             f"(incomprehensible)] TJ ET\n" + text("words follow after this line in the column", LEFT, TOP - 42))
    # Page 7: a right-to-left column on one baseline with a word far to its left, and a Latin word under that word:
    # a real gutter, which is still split.
    page7 = u_text(SHALOM[::-1] + " " + SHALOM[::-1], 400, TOP) + u_text(SHALOM[::-1], 100, TOP)
    page7 += u_text("abc", 100, TOP - 14)
    return [Page(page1), Page(page2), Page(page3), Page(page4), Page(page5), Page(page6), Page(page7)]


DROP_CAP_WORD_LINES = ["was born in a small house at the edge of the marsh, where the",
                       "reeds grew taller than a man and the water never quite froze in winter,",
                       "and my mother kept geese that hissed at everyone except my grandfather.",
                       "Nobody in the village thought that strange, though perhaps they should have."]


def drop_cap_word_page(cap, indent, cap_first=True, leading=" ", trailing=""):
    cap_text = text(cap + trailing, LEFT, TOP - 28, size=52)
    body = ""
    y = TOP
    for index, line in enumerate(DROP_CAP_WORD_LINES):
        body += text((leading if index == 0 else "") + line, LEFT + indent if index < 3 else LEFT, y)
        y -= 14
    return Page(cap_text + body if cap_first else body + cap_text)


def case_drop_cap_words():
    # A drop cap that is a one-letter word: "I" or "A", then a space glyph before the first line's text (drawn
    # before or after the lines), or a space glyph after the initial itself. The space must survive.
    return [drop_cap_word_page("I", 17.33), drop_cap_word_page("A", 37.57, cap_first=False),
            drop_cap_word_page("I", 21.66, leading="", trailing=" ")]


STAMP = "BT /F5 10 Tf 0 1 -1 0 40 200 Tm (DRAFT - NOT FOR DISTRIBUTION) Tj ET\n"
UPRIGHT_NOTE = "An upright note in the middle of a turned page stays."


def case_sideways_stamps():
    # Page 1: a sparse chapter-title page with a sideways stamp up the margin, drawn first: the stamp is no paragraph.
    # Page 2: an end page where a sideways stamp outnumbers the body's letters: the page is not turned to the stamp
    # and "THE END" is kept. Page 3: a landscape page drawn turned, with one upright line on it: the upright line is
    # kept. Page 4: a page half set sideways, its sideways text drawn first, with a drawn scene-break rule between the
    # upright paragraphs: each frame's rules and gaps stay in that frame.
    page1 = STAMP + text("Chapter Seven", 250, 600, size=18) + text("The Long Way Home", 240, 570) \
        + text("It was late.", LEFT, 500)
    page2 = text("THE END", 270, 600, size=14) \
        + "BT /F5 10 Tf 0 1 -1 0 40 200 Tm (CONFIDENTIAL DRAFT - DO NOT SHARE) Tj ET\n"
    page3 = "q 0 1 -1 0 612 0 cm\n" + prose_page(PROSE[0:2], top=540) + "Q\n" + text(UPRIGHT_NOTE, LEFT, 300)
    sideways = "q 0 1 -1 0 612 0 cm\n" + paragraph(SIDEWAYS[:4], LEFT, 560)[0] + paragraph(SIDEWAYS[4:], LEFT, 490)[0] \
        + "Q\n"
    upright = paragraph(HALF_SIDEWAYS[:4], 300, TOP)[0] + "0 G\n" + hline(290, 560, TOP - 80) \
        + paragraph(HALF_SIDEWAYS[4:], 300, TOP - 110)[0]
    return [Page(page1), Page(page2), Page(page3), Page(sideways + upright)]


def case_offset_media_box():
    # Ordinary pages whose boxes start tens of millions of points from the origin (where the origin's device
    # position does not fit in an int), plain, turned by /Rotate 90 and cropped.
    pages = []
    for origin, rotate, crop in ((34000000, None, None), (40000000, 90, None), (36000000, None, 18)):
        body = text("Hello there big page", origin + LEFT, origin + 700) \
            + text("and a second line", origin + LEFT, origin + 686)
        cropbox = (origin + crop, origin + crop, origin + 612 - crop, origin + 792 - crop) if crop else None
        pages.append(Page(body, mediabox=(origin, origin, origin + 612, origin + 792), rotate=rotate, cropbox=cropbox))
    return pages


# Cases for defects found in review round 4 (2026-12-16).

RUNNING_HEADS = [("CHAPTER ONE", "17"), ("18", "THE LANTERNS"), ("Jane Author", "19"), ("Jane Author", "The Lanterns"),
                 ("Preface", "xii")]


def case_running_heads():
    # Running heads and feet set with a tab: a wide gap and no space glyph between the head and the page number, and
    # nothing around them but the body. The number must come apart from the head (the paragraph rules drop it as a
    # margin page number when its ink lies in the margin band, as on page 3; on pages 1 and 2 it ends just below the
    # band and stays a paragraph of its own, `REVIEW-LATER.md` item 39). Page 1: number at the right of the head; page
    # 2: at its left; page 3: a foot; page 4: a head with no number, standing apart from the body in the top margin;
    # page 5: a head with a roman page number, apart from the body in the top margin.
    body = paragraph(wrap(PROSE[0] + " " + PROSE[1], 85), LEFT, 700)[0]
    pages = [Page(text("CHAPTER ONE", LEFT, 740, "F1", 10) + text("17", 530, 740, "F1", 10) + body),
             Page(text("18", LEFT, 740, "F1", 10) + text("THE LANTERNS", 460, 740, "F1", 10) + body),
             Page(body + text("Jane Author", LEFT, 40, "F1", 9) + text("19", 530, 40, "F1", 9)),
             Page(text("Jane Author", LEFT, 750, "F1", 10) + text("The Lanterns", 470, 750, "F1", 10) + body),
             Page(text("Preface", LEFT, 748) + text("xii", 530, 748) + body)]
    return pages


ROW_LEFT = wrap(PROSE[0], 34)
ROW_RIGHT = wrap(PROSE[1], 34)
ROW_THREE = [wrap(PROSE[2], 22), wrap(PROSE[3], 22), wrap(PROSE[0], 22)]


def justified_column_line(lines, row, x, width, y):
    """Line `row` of a justified column, drawn a word at a time ("N" text, no space glyphs); the last line is set
    with ordinary word spaces."""
    return positioned_words(lines[row].split(), y, width if row + 1 < len(lines) else None, x)


def case_row_major_columns():
    # Justified columns drawn row by row: each baseline's left text, then its right text, then the next baseline.
    # Page 1: two columns; page 2: the same with the right column starting three lines lower; page 3: three columns.
    # No line may join text of two columns. (Ragged-right columns drawn row by row cannot be told from verse with a
    # caesura, and are kept whole: see REVIEW-LATER.)
    def two(offset):
        out = ""
        for row in range(max(len(ROW_LEFT), len(ROW_RIGHT) + offset)):
            y = TOP - 14 * row
            if row < len(ROW_LEFT):
                out += justified_column_line(ROW_LEFT, row, LEFT, 216, y)
            if 0 <= row - offset < len(ROW_RIGHT):
                out += justified_column_line(ROW_RIGHT, row - offset, 330, 216, y)
        return out
    three = ""
    for row in range(max(len(column) for column in ROW_THREE)):
        for column, x in zip(ROW_THREE, (LEFT, 250, 430)):
            if row < len(column):
                three += justified_column_line(column, row, x, 140, TOP - 14 * row)
    return [Page(two(0)), Page(two(3)), Page(three)]


def case_trailing_space_columns():
    # The same_baseline_columns layout with a space glyph drawn at the end of every line, as Word draws them: the
    # right column starts on the baseline of the left one's last line, after that line's trailing space.
    left = [line + " " for line in wrap(PROSE[0], 40)]
    content, last = paragraph(left, LEFT, TOP)
    content += paragraph([line + " " for line in wrap(PROSE[1], 40)][:3], 330, last)[0]
    return [Page(content)]


CROWDED_WORDS = 300


def case_crowded_baseline():
    # Hundreds of short words on one baseline, each 3 em from the next with no space glyph, over an ordinary line:
    # more runs around the gaps than are looked at, so the line is kept whole (and the check stays linear).
    content = "".join(text("ab", 10 + 16 * index, 700, "F1", 4) for index in range(CROWDED_WORDS))
    content += text(" ".join(["lantern"] * 300), 10, 694, "F1", 4)
    return [Page(content, mediabox=(0, 0, 20 + 16 * CROWDED_WORDS, 792))]


# Cases for defects found in review round 5 (2026-12-16).

EDGE_LINES = wrap(" ".join(PROSE * 3), 85)
EDGE_TOP = ["12", "was", "the", "year", "everything"]
EDGE_FOOT = ["at", "the", "age", "of", "12"]
EDGE_HEADINGS = [("Chapter 3", "The Fall"), ("Part II", "The Return of the Keeper")]
FOOTNOTE = ("3", "See the parish records for the full count of lanterns.")
EDGE_STRETCHED = ["then", "in", "1984"]


def spread_words(words, xs, y, font="F1", size=12):
    """One line drawn a word at a time at the x positions given, with no space glyphs (a justified line)."""
    return "".join(text(word, x, y, font, size) for word, x in zip(words, xs))


def case_edge_body_lines():
    # The page's top or bottom line that is body text, not a running head: none may come apart (a lone number would
    # then be dropped as a page number). Page 1: a justified foot line drawn a word at a time, ending in a number,
    # just under the body. Page 2: a justified top line starting with a number, just over the body. Page 3: a footnote
    # whose number stands 2.8 em before its text, apart from the body at the foot. Pages 4 and 5: headings set with
    # a tab, apart from the body below. Page 6: a foot line justified by word spacing (Tw: PDFium reports each space
    # glyph at its natural width), apart from the body in the bottom margin, ending in a number.
    foot_y = TOP - 14 * 46
    page1 = paragraph(EDGE_LINES[:46], LEFT, TOP)[0] + spread_words(EDGE_FOOT, [72, 150, 250, 350, 525], foot_y)
    page2 = spread_words(EDGE_TOP, [72, 150, 250, 350, 488], TOP) + paragraph(EDGE_LINES[:40], LEFT, TOP - 14)[0]
    page3 = (paragraph(EDGE_LINES[:47], LEFT, TOP)[0] + text(FOOTNOTE[0], LEFT, 36, "F1", 9)
             + text(FOOTNOTE[1], LEFT + 30, 36, "F1", 9))
    headings = [text(a, LEFT, 730, "F3", 14) + text(b, LEFT + 120, 730, "F3", 14)
                + paragraph(EDGE_LINES[:30], LEFT, 690)[0] for a, b in EDGE_HEADINGS]
    page6 = (paragraph(EDGE_LINES[:44], LEFT, TOP)[0]
             + f"BT /F1 12 Tf 150 Tw {LEFT} 40 Td ({' '.join(EDGE_STRETCHED)}) Tj 0 Tw ET\n")
    return [Page(page1), Page(page2), Page(page3)] + [Page(h) for h in headings] + [Page(page6)]


CAESURA_WIDE = [("Over the whale-road the ship went,", "under the gannet's bath the oar bent,"),
                ("salt on the steering-oar shining,", "ice on the long ropes twining,"),
                ("the keeper of lanterns waiting,", "his long count never abating,"),
                ("forty he named them at evening,", "thirty and nine by the morning.")]


def case_wide_caesura_verse():
    # Verse with a caesura whose halves are both wider than a column's least width, each line drawn left half then
    # right half: page 1 alone, page 2 between two paragraphs of prose. No verse line may come apart.
    verse_top = "".join(text(a, LEFT, TOP - 14 * i) + text(b, 300, TOP - 14 * i)
                        for i, (a, b) in enumerate(CAESURA_WIDE))
    verse_mid = "".join(text(a, LEFT + 20, 560 - 14 * i) + text(b, 300, 560 - 14 * i)
                        for i, (a, b) in enumerate(CAESURA_WIDE))
    prose = paragraph(EDGE_LINES[:10], LEFT, TOP)[0] + verse_mid + paragraph(EDGE_LINES[10:20], LEFT, 480)[0]
    return [Page(verse_top), Page(prose)]


# Cases for defects found in review rounds 6 to 8 (2026-12-16).

HEAD_TITLE = "The Lanterns"
DOUBLE_FOOT = ["then", "1984"]
BOLD_HEADING = ("3", "The Fall")
OUTER_HEAD = ("THE LANTERNS", "17")
CENTRED_FOOT = ("Jane Author", "1")
LONG_HEAD = ("17", "The Lanterns of the Long Night Returning")
CONTENTS_ROW = ("Part One", "The Fall", "3")
COLUMN_TOP = ["came in", "1984"]
CAPS_TITLE = "THE LANTERNS"
NO_NUMBER = ("Prologue", "The Fall")
NARROW_YEAR = ("they came in", "1984")
WIDE_TITLE = "The Lanterns of the Long Night Returning Home"


def case_running_head_spacing():
    # Page 1: a running head set close above the body, as a word processor's default header (its baseline 21 pt above
    # the body's first line, single-spaced 14 pt body): the page number must come apart. Page 2: a double-spaced body
    # (28 pt) with a long single-spaced block quote in the middle, whose last line "then ⇥ 1984" (justified a word at a
    # time) sits in the bottom band 28 pt under the line before: no word may come apart (the step next to the line, not
    # the page's commonest step, decides). Page 3: a bold chapter heading at body size set with a tab in the top margin
    # band. Page 4: the same heading in italic, a 5 em gap, 30 pt above the body below the margin band: "3" must stay
    # with its title in both (a chapter heading's shape: number first, title starting before the middle and ending short
    # of the right edge). Page 5: a 10 pt head 30 pt above a three-line page: the number must come apart. Page 6: a bold
    # head across the measure in the top margin band: the number must come apart. Page 7: a footer centred on the
    # measure, "Jane Author ⇥ 1", 21 pt under the body: the number must come apart. Page 8: a bold "3 ⇥ The Fall"
    # centred, 30 pt above the body below the margin band: stays whole (bold, which running heads rarely are). Page 9: a
    # close header whose number sits on a tab stop 80 pt short of the body's right edge: the number must come apart.
    # Page 10: a close header "Jane Author ⇥ 17" with the number centred: the number must come apart. Page 11: an italic
    # "3 ⇥ The Fall" over three lines (too few runs to place the measure): stays whole. Page 12: a 16 pt regular "3 ⇥
    # The Fall" centred over a 12 pt body: stays whole (larger than the body). Page 13: a close header "17 ⇥ (long
    # title)" whose whole line is centred, its title off centre: the number must come apart (a centred line is no
    # chapter heading). Page 14: a close header "17 ⇥ The Lanterns" whose title starts past the middle: the number must
    # come apart. Page 15: a contents row in three pieces, "Part One ⇥ The Fall ⇥ 3", 24 pt above the single-spaced
    # entries: stays whole (a close line in three pieces is not taken for a head). Page 16: two columns on offset
    # baselines, the left single-spaced, the right double-spaced; the right column's first line "came in ⇥ 1984"
    # (justified a word at a time) stands one double step above the next line of its own column: stays whole (the step
    # is read in the line's own column, not from the left column's lines between). Page 17: a regular "3 ⇥ The Fall"
    # with a 7 em gap 30 pt above the body: stays whole (a chapter heading's shape, though it stands apart at a wide
    # gap). Page 18: a close header "17 ⇥ THE LANTERNS" with its title centred on the body: the number must come apart.
    # Page 19: "17 ⇥ (long title)" with the number indented and the title starting before the middle and ending at the
    # body's right edge: the number must come apart. Page 20: a top line "Prologue ⇥ The Fall" 24 pt above the body:
    # stays whole (no page number). Page 21: a top line "they came in ⇥ 1984" with a 3 em gap, 24 pt above the body:
    # stays whole (too narrow a gap). Pages 22 and 23: "3 ⇥ The Fall" centred 30 pt above the body with only the title,
    # then only the number, bold: stays whole. Page 24: a chapter's first page set low, its top line "they came in ⇥
    # 1984" 30 pt above the body but far below the top band: stays whole.
    page1 = (text(HEAD_TITLE, LEFT, TOP + 21) + text("7", 530, TOP + 21)
             + paragraph(EDGE_LINES[:40], LEFT, TOP)[0])
    double_top = "".join(text(line, LEFT, TOP - 28 * i) for i, line in enumerate(EDGE_LINES[:6]))
    quote = paragraph(EDGE_LINES[6:36], LEFT + 36, TOP - 28 * 6, pitch=14)[0]
    double_end = "".join(text(line, LEFT, 132 - 28 * i) for i, line in enumerate(EDGE_LINES[36:39]))
    page2 = double_top + quote + double_end + spread_words(DOUBLE_FOOT, [LEFT, 500], 48)
    page3 = (text(BOLD_HEADING[0], LEFT, 765, "F3", 12) + text(BOLD_HEADING[1], LEFT + 120, 765, "F3", 12)
             + paragraph(EDGE_LINES[:40], LEFT, 720)[0])
    page4 = (text(BOLD_HEADING[0], LEFT, 730, "F2", 12) + text(BOLD_HEADING[1], LEFT + 66, 730, "F2", 12)
             + paragraph(EDGE_LINES[:40], LEFT, 700)[0])
    page5 = (text(OUTER_HEAD[0], LEFT, 730, "F1", 10) + text(OUTER_HEAD[1], 518, 730, "F1", 10)
             + paragraph(EDGE_LINES[:3], LEFT, 700)[0])
    page6 = (text(OUTER_HEAD[0], LEFT, 760, "F3", 12) + text(OUTER_HEAD[1], 512, 760, "F3", 12)
             + paragraph(EDGE_LINES[:40], LEFT, 720)[0])
    page7 = (paragraph(EDGE_LINES[:46], LEFT, TOP)[0]
             + text(CENTRED_FOOT[0], 230, 69) + text(CENTRED_FOOT[1], 350, 69))
    page8 = (text(BOLD_HEADING[0], 250, 730, "F3", 12) + text(BOLD_HEADING[1], 306, 730, "F3", 12)
             + paragraph(EDGE_LINES[:40], LEFT, 700)[0])
    page9 = (text(HEAD_TITLE, LEFT, TOP + 21) + text("7", 400, TOP + 21)
             + paragraph(EDGE_LINES[:40], LEFT, TOP)[0])
    page10 = (text(CENTRED_FOOT[0], LEFT, TOP + 21) + text("17", 292, TOP + 21)
              + paragraph(EDGE_LINES[:40], LEFT, TOP)[0])
    page11 = (text(BOLD_HEADING[0], LEFT, 730, "F2", 12) + text(BOLD_HEADING[1], LEFT + 66, 730, "F2", 12)
              + paragraph(EDGE_LINES[:3], LEFT, 700)[0])
    page12 = (text(BOLD_HEADING[0], 240, 730, "F1", 16) + text(BOLD_HEADING[1], 310, 730, "F1", 16)
              + paragraph(EDGE_LINES[:40], LEFT, 700)[0])
    page13 = (text(LONG_HEAD[0], 150, TOP + 21) + text(LONG_HEAD[1], 230, TOP + 21)
              + paragraph(EDGE_LINES[:40], LEFT, TOP)[0])
    page14 = (text(LONG_HEAD[0], LEFT, TOP + 21) + text(HEAD_TITLE, 330, TOP + 21)
              + paragraph(EDGE_LINES[:40], LEFT, TOP)[0])
    page15 = (spread_words(CONTENTS_ROW, [LEFT, 200, 530], TOP + 24)
              + paragraph(EDGE_LINES[:40], LEFT, TOP)[0])
    left = "".join(text(line[:34], LEFT, TOP - 7 - 14 * i) for i, line in enumerate(EDGE_LINES[:40]))
    right = "".join(text(line[:34], 320, TOP - 28 * i) for i, line in enumerate(EDGE_LINES[:20]))
    page16 = spread_words(COLUMN_TOP, [320, 500], TOP + 28) + left + right
    body = paragraph(EDGE_LINES[:40], LEFT, TOP)[0]
    page17 = text(BOLD_HEADING[0], LEFT, 730) + text(BOLD_HEADING[1], LEFT + 90, 730) + paragraph(EDGE_LINES[:40],
                                                                                                    LEFT, 700)[0]
    page18 = text(LONG_HEAD[0], LEFT, TOP + 21) + text(CAPS_TITLE, 232, TOP + 21) + body
    page19 = text(LONG_HEAD[0], 150, TOP + 21) + text(WIDE_TITLE, 250, TOP + 21) + body
    page20 = spread_words(NO_NUMBER, [LEFT, 300], TOP + 24) + body
    page21 = spread_words(NARROW_YEAR, [LEFT, 168], TOP + 24) + body
    lower = paragraph(EDGE_LINES[:40], LEFT, 700)[0]
    page22 = text(BOLD_HEADING[0], 250, 730) + text(BOLD_HEADING[1], 306, 730, "F3") + lower
    page23 = text(BOLD_HEADING[0], 250, 730, "F3") + text(BOLD_HEADING[1], 306, 730) + lower
    page24 = spread_words(NARROW_YEAR, [LEFT, 400], 480) + paragraph(EDGE_LINES[:20], LEFT, 450)[0]
    return [Page(page) for page in (page1, page2, page3, page4, page5, page6, page7, page8, page9, page10, page11,
                                    page12, page13, page14, page15, page16, page17, page18, page19, page20, page21,
                                    page22, page23, page24)]


# Words broken across lines in Polish, Russian and Greek, small letters and capitals: each page holds a paragraph of
# lowercase breaks and one of capitals, stammers and a capital before a small letter (see check_unicode_hyphen_joins).
UNICODE_HYPHEN_PAGES = [
    [["Latarnik szedł powoli po nabrzeżu i liczył łodzie, które wróciły do portu, a ma-",
      "ły chłopiec biegł obok niego z koszykiem ryb i opowiadał o starym mał-",
      "żeństwie rybaków, choć nikt nie wierzył, że jutro znowu będzie ładna pogoda."],
     ["Napis nad drzwiami głosił: WSTĘP TYLKO ZA PISEMNYM POZWOLENIEM, A KOLOR BYŁ ŻÓŁ-",
      "TY JAK SŁOŃCE, lecz stróż tylko machnął ręką na wszystko i powiedział: ja n-",
      "nie wiem, co to znaczy, a potem dodał cicho, patrząc na łódź, że tu jest Ł-",
      "ładnie, choć zimno, i poszedł do domu przez ciemny las nad brzegiem morza."]],
    [["Смотритель маяка медленно шёл по набережной и считал лодки, вернувшиеся в га-",
      "вань ещё до темноты, а маленький мальчик бежал рядом и пел песню о море и о вет-",
      "ре, хотя никто не верил, что завтра снова будет хорошая погода над заливом."],
     ["Надпись над дверью гласила: ВХОД ТОЛЬКО ПО ПИСЬМЕННОМУ РАЗРЕШЕ-",
      "НИЮ, но старый сторож только махнул рукой на всё это и сказал: я н-",
      "не знаю, что это значит, а потом тихо добавил, глядя на лодку: Н-",
      "нет, здесь всегда холодно, и ушёл домой через тёмный лес у самого моря."]],
    [["Ο φύλακας του φάρου περπατούσε αργά στην προκυμαία και μετρούσε τις βάρκες στο λι-",
      "μάνι πριν νυχτώσει, ενώ ένα μικρό αγόρι έτρεχε δίπλα του και τραγουδούσε για τη θά-",
      "λασσα και τον αέρα, αν και κανείς δεν πίστευε ότι αύριο θα είχε πάλι καλό καιρό."],
     ["Η πινακίδα στην πόρτα έγραφε με μεγάλα γράμματα: ΑΠΑΓΟΡΕΥΕΤΑΙ ΑΥΣΤΗΡΑ Η ΕΙΣΟ-",
      "ΔΟΣ ΧΩΡΙΣ ΑΔΕΙΑ, αλλά ο γέρος φύλακας κούνησε το χέρι του και είπε μόνο: δ-",
      "δεν ξέρω, και ύστερα πρόσθεσε σιγά, κοιτάζοντας τη μικρή βάρκα στο νερό: Ν-",
      "ναι, εδώ κάνει πάντα κρύο, και έφυγε για το σπίτι μέσα από το σκοτεινό δάσος."]],
]


def case_unicode_hyphen_joins():
    pages = []
    for paragraphs in UNICODE_HYPHEN_PAGES:
        content = ""
        y = TOP
        for lines in paragraphs:
            for line in lines:
                content += f"BT /V 10 Tf {LEFT} {y} Td {v_encode(line)} Tj ET\n"
                y -= 13
            y -= 13
        pages.append(Page(content))
    return pages


# Page 1 of blank_beside_double_space: four lines a blank line apart (32 pt at 12 pt type, ratio 2.667).
SHORE_LINE = "The skiff stayed out on the grey water until the fog hid the western shore."
# Page 3: three lines, so only two gaps. Both are blank lines; the page must not borrow page 2's pitch.
THREE_BLANK_SENTENCE = "The oars came up wet and the skiff turned back toward the lights along the inlet."
# Page 2: ten full lines at 28 pt (ratio 2.333), the double spacing a real paragraph keeps.
DOUBLE_SPACE_LINES = [
    "The lake kept a long grey swell and the skiff rode it out past the last of the channel markers",
    "while the fog lay flat on the water and the western shore was only a darker band beyond the swell",
    "Mara shipped the oars and let the boat drift until the bell on the breakwater rang twice more",
    "and counted the lamps along the wall the way the keeper had taught her to count them in winter",
    "The first count came out odd so she started again from the quay and wrote each one in her book",
    "By the time the ferry horn sounded the fog had lifted and the gulls had settled on the far rail",
    "Tobin was waiting on the step with a paper cup of tea that had gone cold long before she arrived",
    "They walked up the hill together arguing about whether forty had ever been the right number at all",
    "Nobody in the village could settle it and the parish records disagreed with the postcard in the shop",
    "She closed the notebook and watched the tide come in over the slipway until the light went orange",
]


def case_blank_beside_double_space():
    # A blank-line page beside a double-spaced one. The blank-line page has no wrapped pair, so its own pitch
    # would be unknown and the document pitch (page 2, about 2.33) would glue the chapter heading and the page
    # number into the sentence. Page 3 has only two such gaps: too few to cluster, and still blank lines.
    def stacked(lines, step):
        content = ""
        y = TOP
        for line in lines:
            content += text(line, LEFT, y)
            y -= step
        return content

    page1 = stacked(["Rain Almanac", "Chapter 2: The Lake", SHORE_LINE, "1"], 32)
    page2 = stacked(DOUBLE_SPACE_LINES, 28)
    page3 = stacked(["Chapter 3: The Inlet", THREE_BLANK_SENTENCE, "2"], 32)
    return [Page(page1), Page(page2), Page(page3)]


def case_sole_rotated_line():
    # No upright glyphs. One vertical line must not become the page's text: a scanned page whose only
    # selectable text is a stamp stays empty so the converter can OCR the scan under it.
    stamp = "BT /F5 12 Tf 0 1 -1 0 40 200 Tm (PROOF COPY) Tj ET\n"
    return [Page(stamp)]


# Page 1 of sparse_double_space: heading, a 36 pt gap, two lines 24 pt apart, a 36 pt gap, a closing line.
# Ratios 3.0, 2.0, 3.0. The 2.0 pair is double spacing, not a blank line.
SPARSE_HEADING = "Chapter 4: The Channel"
SPARSE_WRAPPED = [
    "The skiff rode the long grey swell until the fog hid the western mark and the channel bell",
    "and the keeper counted the lamps along the wall until the tide covered the last of the slipway",
]
SPARSE_CLOSING = "She closed the book and watched the water go dark."


def case_sparse_double_space():
    # A sparse double-spaced page beside a double-spaced one. The sparse page's populated cluster is the
    # 36 pt gap, and it also has a 24 pt wrapped pair. That pair is not a blank line, so the page keeps
    # the document's double spacing and the sentence stays one block.
    def at(lines_and_steps):
        content = ""
        y = TOP
        for line, step in lines_and_steps:
            content += text(line, LEFT, y)
            y -= step
        return content

    page1 = at([
        (SPARSE_HEADING, 36),
        (SPARSE_WRAPPED[0], 24),
        (SPARSE_WRAPPED[1], 36),
        (SPARSE_CLOSING, 24),
    ])
    page2 = ""
    y = TOP
    for line in DOUBLE_SPACE_LINES:
        page2 += text(line, LEFT, y)
        y -= 24
    return [Page(page1), Page(page2)]


CASES = {
    "req1_paragraph_lines_one_block": case_req1_paragraph_lines_one_block,
    "req2_no_letters_lost": case_req2_no_letters_lost,
    "req3_baselines_not_ink": case_req3_baselines_not_ink,
    "req4_bad_box": case_req4_bad_box,
    "req5_reading_order": case_req5_reading_order,
    "drawn_rule_scene_break": case_drawn_rule_scene_break,
    "gap_scene_break": case_gap_scene_break,
    "gap_before_heading": case_gap_before_heading,
    "drop_cap_paragraphs": case_drop_cap_paragraphs,
    "large_glyphs_inline": case_large_glyphs_inline,
    "edge_blank_scene_break": case_edge_blank_scene_break,
    "indent_only_scene_break": case_indent_only_scene_break,
    "indent_only_spaced_lines": case_indent_only_spaced_lines,
    "hanging_indent_chat": case_hanging_indent_chat,
    "inset_quote": case_inset_quote,
    "margin_page_numbers": case_margin_page_numbers,
    "verse_and_hyphen": case_verse_and_hyphen,
    "line_joins": case_line_joins,
    "styled_runs": case_styled_runs,
    "centered_heading": case_centered_heading,
    "rotated_and_cropped": case_rotated_and_cropped,
    "bad_page": case_bad_page,
    "astral_and_fallback_glyphs": case_astral_and_fallback_glyphs,
    "right_to_left": case_right_to_left,
    "cjk_spacing": case_cjk_spacing,
    "small_caps_and_letter_spacing": case_small_caps_and_letter_spacing,
    "rotated_text": case_rotated_text,
    "negative_font_size": case_negative_font_size,
    "mirrored_type3_negative_size": case_mirrored_type3_negative_size,
    "rtl_line_openers": case_rtl_line_openers,
    "rtl_mixed_spacing": case_rtl_mixed_spacing,
    "rtl_astral": case_rtl_astral,
    "kashida_strokes": case_kashida_strokes,
    "lam_alef": case_lam_alef,
    "c1_controls": case_c1_controls,
    "astral_beside_dropped_glyphs": case_astral_beside_dropped_glyphs,
    "centered_stanza": case_centered_stanza,
    "indent_only_dialogue": case_indent_only_dialogue,
    "turned_page_order": case_turned_page_order,
    "letter_spaced_headings": case_letter_spaced_headings,
    "drop_cap": case_drop_cap,
    "drop_cap_after_spaces": case_drop_cap_after_spaces,
    "dialogue_turns": case_dialogue_turns,
    "number_under_one_liner": case_number_under_one_liner,
    "same_baseline_columns": case_same_baseline_columns,
    "half_sideways": case_half_sideways,
    "huge_media_box": case_huge_media_box,
    "wide_gaps_in_one_paragraph": case_wide_gaps_in_one_paragraph,
    "near_inset_dialogue": case_near_inset_dialogue,
    "drop_cap_words": case_drop_cap_words,
    "sideways_stamps": case_sideways_stamps,
    "offset_media_box": case_offset_media_box,
    "running_heads": case_running_heads,
    "row_major_columns": case_row_major_columns,
    "trailing_space_columns": case_trailing_space_columns,
    "crowded_baseline": case_crowded_baseline,
    "edge_body_lines": case_edge_body_lines,
    "wide_caesura_verse": case_wide_caesura_verse,
    "running_head_spacing": case_running_head_spacing,
    "unicode_hyphen_joins": case_unicode_hyphen_joins,
    "blank_beside_double_space": case_blank_beside_double_space,
    "sole_rotated_line": case_sole_rotated_line,
    "sparse_double_space": case_sparse_double_space,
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
