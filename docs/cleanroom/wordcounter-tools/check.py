"""Applies the spec's counting rules to the golden inputs and compares with AO3's recorded counts.
Character classes come from Ruby's regex engine (script_ranges.rb). HTML is parsed with
BeautifulSoup (lxml's HTML parser), a stand-in for SwiftSoup that this container can run.
Usage: python3 -I check.py <golden dir> <tools dir> [html.parser|lxml]
The tools dir holds scripts.txt and word.txt, made by `ruby script_ranges.rb scripts` and `ruby script_ranges.rb word`."""
import bisect, json, sys
from bs4 import BeautifulSoup, Comment, CData, Doctype, Declaration, ProcessingInstruction

gold, tools = sys.argv[1], sys.argv[2]

def load_ranges(path):
    lo, hi = [], []
    for line in open(path):
        if line.startswith('#'): continue
        a, b = line.split(); lo.append(int(a, 16)); hi.append(int(b, 16))
    return lo, hi

import os
for name, kind in (('scripts.txt', 'scripts'), ('word.txt', 'word')):
    if not os.path.exists(f'{tools}/{name}'):
        sys.exit(f'{tools}/{name} is missing: make it with `ruby {tools}/script_ranges.rb {kind} > {tools}/{name}`')
SCRIPT = load_ranges(f'{tools}/scripts.txt')
WORD = load_ranges(f'{tools}/word.txt')

def inr(r, cp):
    i = bisect.bisect_right(r[0], cp) - 1
    return i >= 0 and cp <= r[1][i]

APOS = {"'", '’', '‘'}

def measure_text(text):
    total = script = 0
    in_run = False
    pending = False  # one unpaired '-' seen
    for ch in text:
        if ch == '-':
            if pending:      # '--' is a dash: separates
                pending = False; in_run = False
            else:
                pending = True
            continue
        pending = False      # a lone '-' is dropped, joining its neighbours
        if ch in APOS:
            continue
        cp = ord(ch)
        if inr(SCRIPT, cp):
            total += 1; script += 1; in_run = False
        elif inr(WORD, cp):
            if not in_run: total += 1; in_run = True
        else:
            in_run = False
    return total, script

SKIP = (Comment, CData, Doctype, Declaration, ProcessingInstruction)

def count_html(html, parser):
    if html == '': return 0
    soup = BeautifulSoup(html, parser)
    n = 0
    for s in soup.find_all(string=True):
        if isinstance(s, SKIP): continue
        if s.parent is not None and s.parent.name in ('script', 'style'): continue
        n += measure_text(str(s))[0]
    return n

parser = sys.argv[3] if len(sys.argv) > 3 else 'html.parser'
g = json.load(open(f'{gold}/words.golden.json'))
cases = json.load(open(f'{gold}/words-cases.json'))['cases']
bad = []
for c in cases:
    exp = g['words'][c['id']]
    if not isinstance(exp, int): continue
    got = count_html(c['input'], parser)
    if got != exp: bad.append((c['id'], exp, got))
print(f'hand-written cases: {len(cases)}, differ: {len(bad)}')
for b in bad: print('  ', b)

cleaned = json.load(open(f'{gold}/sanitize.golden.json'))['cases']
checked = 0; bad2 = []
for item in cleaned:
    html = (item.get('content') or {}).get('html')
    exp = g['stored'].get(item['id'])
    if html is None or not isinstance(exp, int): continue
    checked += 1
    got = count_html(html, parser)
    if got != exp: bad2.append((item['id'], exp, got))
print(f'stored (cleaned) cases checked: {checked}, differ: {len(bad2)}')
for b in bad2[:40]: print('  ', b)
