---
name: ao3-ground-truth
description: >-
  Use when changing anything that parses AO3's HTML, builds an AO3 request body, picks a CSS selector,
  or adds/edits a fixture in KudosTests/Fixtures — and whenever you are about to assume how an AO3 page
  is shaped. AO3 is open source, so its own source settles these questions; guessing, or trusting a
  hand-written fixture, has shipped silently broken features in this project before.
---

# AO3's source is the ground truth

AO3 runs **otwarchive**, which is open source: `https://github.com/otwcode/otwarchive`. Anything about how
a page is shaped, what a form posts, or which parameters a controller requires is a **fact you can look up**,
not something to infer from one saved page.

## The rule

Before you change a parser, a selector, a POST body, or a fixture:

1. Read the relevant otwarchive source — `app/views/**` for page shape, `app/controllers/**` for what a
   request must carry, `app/models/**` for validation limits — for facts only (see "Read for facts, never for
   code" below).
2. **Cite the commit you read**, as `docs/COMMENTS_AO3_API_AUDIT.md` does (it pins
   `otwcode/otwarchive master 41d3878b…`, 2026-07-14). A claim about AO3 without a citation is a guess.
3. Only then write the code, and make the fixture match what the source says the page contains.
4. **Bump the pin in `docs/OTWARCHIVE_PINS.tsv`** for that parser area to the commit you read (and add any
   newly read `app/views/**`, `app/helpers/**`, or controller paths). Run `Scripts/check-otwarchive-drift.sh`
   (or `--diff <area>`) to watch `github.com/otwcode/otwarchive` for template drift since the last pin.

## Why this rule exists

The comments audit found that **every native reply failed for every signed-in account**, and top-level
comments failed for the common single-pseud account. The cause: the code read `comment[pseud_id]` from a
`<select>` element, but otwarchive renders a **hidden input** for single-pseud accounts, and the plain
`/comments/<parent>` page the app fetched renders **no comment form at all**. A saved fixture happened to
contain the `<select>`, so the tests passed. Reading `comments_controller#create` settled it in minutes.

The lesson generalises: **a fixture proves only what its author believed.** It is evidence about one page
at one moment, not about the site.

## Read for facts, never for code (owner, 2026-12-13)

otwarchive is GPL. Kudos must stay free to relicense, so what you take from its source is **facts about AO3's
interface**, never its code:

- **Fine to take:** page shape from `app/views/**` (element names, classes, ids, nesting, which fields a form
  has), what a request must carry from `app/controllers/**` (parameter names, required fields, redirects), and
  validation limits from `app/models/**` (a maximum length, an allowed value). Write these down as plain facts
  with the citation, then write Kudos's code yourself.
- **Never take:** logic. Do not translate Ruby from `app/helpers/**`, `app/models/**`, `lib/**` or anywhere else
  into Swift, TypeScript or Kotlin, line by line or function by function. Do not copy its comments, method
  names, control flow, lookup tables or regular expressions. If Kudos must reproduce something AO3 *computes*
  (cleaning HTML, counting words, formatting dates, sorting), describe the behaviour in a plain-language spec
  with inputs and outputs, and have a writer that has not read the Ruby implement it (see `docs/cleanroom/`).
- **Clean-room files:** if you have read otwarchive's `lib/**` or `config/initializers/**` in this task, do not
  edit `editor-core/src/**`, `kudos-ao3-reader/Models/AO3WordCounter.swift`, or the PDF layout files listed in
  `docs/cleanroom/README.md`. Write a spec change instead and hand it back.
- **Never vendor otwarchive files** into the repo. The golden generators download theirs at run time
  (`editor-core/test/golden/generate/fetch-upstream.sh`).

## What this does NOT license

Reading otwarchive's source is free and comes first. Talking to AO3 has rules (owner, 2026-12-12):

- `docs/AO3_NETWORKING_POLICY.md`'s "must not implement" list is binding, and its rules on pacing,
  user-agent and page budgets apply to every request.
- **Live reads are allowed, but only through the app's own code**: `AO3Client` (from a test, a script that
  links the app's networking, or the app itself), so AO3's pacing, Retry-After and 429 cooldowns and the Kudos
  User-Agent with a `feature=` tag all apply. Never contact AO3 from the model directly: no curl, WebFetch,
  browser, or raw `URLSession`.
- Use a live read to confirm or settle what the source can't. Live pages are kept local and unmodified
  (never committed, never edited or redacted); committed fixtures are still built from the source and cited.
  Tests stay offline.
- **Never write to a signed-in account**: no kudos, comments, bookmarks, subscriptions, mark-as-read, hit
  reports or any other POST. Writes are tested against fixtures only.

If the source and a fixture disagree, the source wins and the fixture is wrong — fix the fixture and say so
in your handback.
