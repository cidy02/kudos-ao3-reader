# Kudos original code (clean-room). Uses PDFium's public API; contains no MuPDF code.
"""A tiny PDF writer for the layout tests: base-14 fonts, two Type 3 fonts with odd glyph boxes, a Type 3 font for
Hebrew, Arabic, Japanese, digits, Latin letters and emoji, another for Polish, Greek and Cyrillic, raw content
streams.

Every string these tests draw is invented example text."""

BASE14 = {
    "F1": "Times-Roman",
    "F2": "Times-Italic",
    "F3": "Times-Bold",
    "F4": "Times-BoldItalic",
    "F5": "Helvetica",
}

# Type 3 fonts cover these characters. Glyph names are the standard ones, so PDFium's Unicode mapping is exact;
# a ToUnicode map is added as well.
T3_CHARS = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ .,"
T3_NAMES = {" ": "space", ".": "period", ",": "comma"}


def _glyph_name(ch):
    return T3_NAMES.get(ch, ch)


def _escape(text):
    return text.replace("\\", "\\\\").replace("(", "\\(").replace(")", "\\)")


def text(txt, x, y, font="F1", size=12, extra=""):
    """One text object drawing `txt` with its baseline start at (x, y) in PDF user space (origin bottom left)."""
    return f"BT /{font} {size} Tf {extra} {x} {y} Td ({_escape(txt)}) Tj ET\n"


def runs(pieces, x, y, size=12):
    """One text object drawing several (font, text) runs one after another on one baseline."""
    body = " ".join(f"/{font} {size} Tf ({_escape(t)}) Tj" for font, t in pieces)
    return f"BT {x} {y} Td {body} ET\n"


def hline(x0, x1, y, width=1.0):
    return f"{width} w {x0} {y} m {x1} {y} l S\n"


def rect(x, y, w, h, fill=True):
    return f"{x} {y} {w} {h} re {'f' if fill else 'S'}\n"


def paragraph(lines, x, top, size=12, pitch=14, font="F1"):
    """Draws `lines` with baselines `pitch` apart; returns (content, baseline of the last line)."""
    out = []
    y = top
    for line in lines:
        out.append(text(line, x, y, font, size))
        y -= pitch
    return "".join(out), y + pitch


class Page:
    def __init__(self, content, mediabox=(0, 0, 612, 792), rotate=None, cropbox=None, raw_contents=None):
        self.content = content
        self.mediabox = mediabox
        self.rotate = rotate
        self.cropbox = cropbox
        self.raw_contents = raw_contents  # e.g. "99 0 R" for a reference to a missing object


def _type3_font(add, glyph_d1, matrix="0.001 0 0 0.001 0 0"):
    """A Type 3 font whose every glyph has advance 500/1000 em, the d1 box `glyph_d1` (llx lly urx ury) and the
    FontMatrix `matrix`."""
    names = [_glyph_name(c) for c in T3_CHARS]
    procs = {}
    for name in names:
        body = f"500 0 {glyph_d1}\nd1\n".encode("latin-1")
        procs[name] = add(f"<< /Length {len(body)} >>\nstream\n".encode("latin-1") + body + b"\nendstream")
    codes = list(range(32, 32 + len(T3_CHARS)))
    differences = " ".join(f"{code} /{name}" for code, name in zip(codes, names))
    cmap_lines = "\n".join(f"<{code:02X}> <{ord(ch):04X}>" for code, ch in zip(codes, T3_CHARS))
    cmap = ("/CIDInit /ProcSet findresource begin 12 dict begin begincmap\n"
            "/CMapName /KudosTest def /CMapType 2 def\n1 begincodespacerange <00> <FF> endcodespacerange\n"
            f"{len(codes)} beginbfchar\n{cmap_lines}\nendbfchar\nendcmap CMapName currentdict /CMap defineresource pop end end\n")
    cmap_bytes = cmap.encode("latin-1")
    to_unicode = add(f"<< /Length {len(cmap_bytes)} >>\nstream\n".encode("latin-1") + cmap_bytes + b"\nendstream")
    charprocs = " ".join(f"/{name} {procs[name]} 0 R" for name in names)
    widths = " ".join("500" for _ in codes)
    return add(f"<< /Type /Font /Subtype /Type3 /FontBBox [0 0 0 0] /FontMatrix [{matrix}] "
               f"/CharProcs << {charprocs} >> /Encoding << /Type /Encoding /Differences [{differences}] >> "
               f"/FirstChar {codes[0]} /LastChar {codes[-1]} /Widths [{widths}] /ToUnicode {to_unicode} 0 R >>")


# A Type 3 font for scripts the base-14 fonts lack. Each entry: characters, advance (1/1000 em), glyph box
# (llx lly urx ury). The ToUnicode map gives each code its character as UTF-16, so a character above U+FFFF maps to
# a surrogate pair, the way word processors write emoji. Glyphs draw nothing; only their metrics matter here.
UNI_GROUPS = [
    ("\u05d0\u05d1\u05d2\u05d3\u05d4\u05d5\u05d6\u05d7\u05d8\u05d9\u05da\u05db\u05dc\u05dd\u05de"
     "\u05df\u05e0\u05e1\u05e2\u05e3\u05e4\u05e5\u05e6\u05e7\u05e8\u05e9\u05ea", 550, "40 0 510 700"),  # Hebrew
    (" ", 250, "0 0 0 0"),
    (",.", 250, "60 -120 190 100"),
    # Japanese: full-width advance, ink much narrower than the advance (as kana and punctuation are).
    ("\u3002\u3001\u306e\u306f\u3057\u305f\u3044\u308b\u308a\u307e\u3059\u3067\u304c\u306b"
     "\u3068\u304b\u3089\u3066\u304d\u306a\u304f\u6d77\u3092\u706f\u53f0\u5b88\u591c\u8239\u6e2f"
     "\u5e30\u6570\u3048\u9727\u9060\u9418\u9cf4\u65e5\u672c\u8a9e", 1000, "330 -80 670 760"),
    ("\u2728\U0001f49c\U0001f600\U0001d504", 1250, "0 -150 1250 850"),  # emoji and an astral letter
    # Appended later (so the codes above stay put): digits and a hyphen, Arabic letters, Latin letters, each with an
    # ordinary half-em advance, for mixed-direction lines.
    ("0123456789-", 500, "40 0 460 700"),
    ("\u0627\u0628\u062a\u062b\u062c\u062d\u062e\u062f\u0630\u0631\u0632\u0633\u0634\u0635\u0636\u0637"
     "\u0644\u0645\u0646\u0647\u0648\u064a", 500, "40 0 460 700"),
    ("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ", 500, "40 0 460 700"),
    # Thin strokes: lying on the baseline (as a kashida's does, mapped to U+0003 or "~"), raised, and lowered.
    ("\u0003~", 500, "0 0 500 60"),
    ("=", 500, "40 250 460 330"),
    ("_", 500, "0 -150 500 -100"),
    # A serif face's hyphen (sitting 0.18 em up) and a full stop (about as wide as tall), both on or near the baseline.
    ("\u2010", 330, "20 180 310 240"),
    ("\u2024", 250, "60 0 180 100"),
    # A ligature: one glyph whose ToUnicode entry is two characters, as fonts map lam with alef (see LIGATURES).
    ("\ue000\ue001", 500, "40 0 460 700"),
    # Glyphs that PDFium reads as a few characters at one origin: a stroke on the baseline mapped to "~~", and an
    # ellipsis (three dots on the baseline, inked as thinly as a stroke) mapped to "...".
    ("\ue002", 500, "0 0 500 60"),
    ("\ue003", 1000, "60 0 940 60"),
    # C1 control codes, which some writers map their quotes and dashes to (Windows code page numbers as Unicode).
    ("\x81\x85\x91\x92\x93\x94\x96\x97", 500, "40 0 460 700"),
    # An ellipsis glyph inked as thinly as a stroke and mapped to the C1 code U+0085 (see LIGATURES).
    ("\ue004", 1000, "60 0 940 60"),
    # A stroke on the baseline, as a kashida's, mapped to a character above U+FFFF (see LIGATURES).
    ("\ue005", 500, "0 0 500 60"),
]
# Stand-ins for ligature glyphs (lam-alef, a Latin "fi", a stroke and an ellipsis, an ellipsis mapped to a C1 code,
# a stroke mapped to an emoji), and the text their one code maps to, in reading order.
LIGATURES = {"\ue000": "\u0644\u0627", "\ue001": "fi", "\ue002": "~~", "\ue003": "...", "\ue004": "\x85",
             "\ue005": "\U0001f30a"}
UNI_CHARS = "".join(group[0] for group in UNI_GROUPS)

# A second such font, "V", for Polish, Greek and Cyrillic text (letters and the punctuation that text uses): the "U"
# font's one-byte codes are nearly all taken.
V_GROUPS = [
    (" ", 250, "0 0 0 0"),
    (",.:-", 250, "40 0 210 100"),
    ("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"
     "\u0105\u0107\u0119\u0142\u0144\u00f3\u015b\u017a\u017c\u0104\u0106\u0118\u0141\u0143\u00d3\u015a\u0179\u017b",
     500, "40 0 460 700"),
    ("".join(chr(c) for c in range(0x0430, 0x0450)) + "\u0451" + "".join(chr(c) for c in range(0x0410, 0x0430))
     + "\u0401", 500, "40 0 460 700"),
    ("".join(chr(c) for c in range(0x03b1, 0x03ca)) + "\u03ac\u03ad\u03ae\u03af\u03cc\u03cd\u03ce"
     + "".join(chr(c) for c in range(0x0391, 0x03aa) if c != 0x03a2), 500, "40 0 460 700"),
]
V_CHARS = "".join(group[0] for group in V_GROUPS)


def _unicode_type3_font(add, groups=None, ligatures=None, cmap_name="KudosUni"):
    groups = UNI_GROUPS if groups is None else groups
    ligatures = LIGATURES if ligatures is None else ligatures
    metrics = [(ch, width, box) for chars, width, box in groups for ch in chars]
    assert 33 + len(metrics) <= 256, "a one-byte Type 3 font holds at most 223 glyphs here"
    codes = list(range(33, 33 + len(metrics)))
    names = [f"g{code}" for code in codes]
    procs = {}
    for name, (_, width, box) in zip(names, metrics):
        body = f"{width} 0 {box}\nd1\n".encode("latin-1")
        procs[name] = add(f"<< /Length {len(body)} >>\nstream\n".encode("latin-1") + body + b"\nendstream")
    differences = " ".join(f"{code} /{name}" for code, name in zip(codes, names))
    entries = "\n".join(f"<{code:02X}> <{ligatures.get(ch, ch).encode('utf-16-be').hex().upper()}>"
                        for code, (ch, _, _) in zip(codes, metrics))
    cmap = ("/CIDInit /ProcSet findresource begin 12 dict begin begincmap\n"
            f"/CMapName /{cmap_name} def /CMapType 2 def\n1 begincodespacerange <00> <FF> endcodespacerange\n"
            f"{len(codes)} beginbfchar\n{entries}\nendbfchar\nendcmap CMapName currentdict /CMap defineresource pop end end\n")
    cmap_bytes = cmap.encode("latin-1")
    to_unicode = add(f"<< /Length {len(cmap_bytes)} >>\nstream\n".encode("latin-1") + cmap_bytes + b"\nendstream")
    charprocs = " ".join(f"/{name} {procs[name]} 0 R" for name in names)
    widths = " ".join(str(width) for _, width, _ in metrics)
    return add(f"<< /Type /Font /Subtype /Type3 /FontBBox [0 -200 1250 900] /FontMatrix [0.001 0 0 0.001 0 0] "
               f"/CharProcs << {charprocs} >> /Encoding << /Type /Encoding /Differences [{differences}] >> "
               f"/FirstChar {codes[0]} /LastChar {codes[-1]} /Widths [{widths}] /ToUnicode {to_unicode} 0 R >>")


def uni_encode(txt):
    """Maps text to the "U" font's codes, as a PDF hex string."""
    return "<" + "".join(f"{33 + UNI_CHARS.index(c):02X}" for c in txt) + ">"


def uni_width(txt, size):
    """Advance of `txt` in the "U" font at `size` points."""
    widths = {ch: width for chars, width, _ in UNI_GROUPS for ch in chars}
    return sum(widths[c] for c in txt) * size / 1000.0


def v_encode(txt):
    """Maps text to the "V" font's codes, as a PDF hex string."""
    return "<" + "".join(f"{33 + V_CHARS.index(c):02X}" for c in txt) + ">"


def v_width(txt, size):
    """Advance of `txt` in the "V" font at `size` points."""
    widths = {ch: width for chars, width, _ in V_GROUPS for ch in chars}
    return sum(widths[c] for c in txt) * size / 1000.0


def type3_encode(txt):
    """Maps text to the Type 3 fonts' codes (32 + index in T3_CHARS). Every glyph advances 0.5 em."""
    return "".join(chr(32 + T3_CHARS.index(c)) for c in txt)


def write_pdf(pages, path):
    objs = []

    def add(obj):
        objs.append(obj)
        return len(objs)

    font_ids = {k: add(f"<< /Type /Font /Subtype /Type1 /BaseFont /{v} /Encoding /WinAnsiEncoding >>")
                for k, v in BASE14.items()}
    font_ids["Z"] = _type3_font(add, "0 0 0 0")          # every glyph box has zero size
    font_ids["R"] = _type3_font(add, "450 -200 50 700")  # every glyph box has right < left
    font_ids["N"] = _type3_font(add, "40 0 460 700")     # ordinary glyph boxes, every advance 500/1000 em
    font_ids["M"] = _type3_font(add, "40 0 460 700", "-0.001 0 0 0.001 0 0")  # as N, FontMatrix mirrors x
    font_ids["U"] = _unicode_type3_font(add)              # Hebrew, Japanese, emoji (see UNI_GROUPS)
    font_ids["V"] = _unicode_type3_font(add, V_GROUPS, {}, "KudosEuro")  # Polish, Greek, Cyrillic (see V_GROUPS)
    resources = "<< /Font << " + " ".join(f"/{k} {v} 0 R" for k, v in font_ids.items()) + " >> >>"
    pages_index = len(objs) + 1 + 2 * len(pages)
    kids = []
    for page in pages:
        body = page.content.encode("latin-1")
        content_id = add(f"<< /Length {len(body)} >>\nstream\n".encode("latin-1") + body + b"\nendstream")
        contents = page.raw_contents or f"{content_id} 0 R"
        extra = ""
        if page.rotate:
            extra += f" /Rotate {page.rotate}"
        if page.cropbox:
            extra += " /CropBox [%s]" % " ".join(str(v) for v in page.cropbox)
        mediabox = " ".join(str(v) for v in page.mediabox)
        kids.append(add(f"<< /Type /Page /Parent {pages_index} 0 R /MediaBox [{mediabox}]{extra} "
                        f"/Resources {resources} /Contents {contents} >>"))
    add(f"<< /Type /Pages /Kids [{' '.join(f'{k} 0 R' for k in kids)}] /Count {len(kids)} >>")
    catalog = add(f"<< /Type /Catalog /Pages {pages_index} 0 R >>")
    out = bytearray(b"%PDF-1.7\n")
    offsets = []
    for index, obj in enumerate(objs):
        offsets.append(len(out))
        if isinstance(obj, str):
            obj = obj.encode("latin-1")
        out += f"{index + 1} 0 obj\n".encode() + obj + b"\nendobj\n"
    xref = len(out)
    out += f"xref\n0 {len(objs) + 1}\n0000000000 65535 f \n".encode()
    for offset in offsets:
        out += f"{offset:010d} 00000 n \n".encode()
    out += f"trailer\n<< /Size {len(objs) + 1} /Root {catalog} 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode()
    with open(path, "wb") as handle:
        handle.write(out)
