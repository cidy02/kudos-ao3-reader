# Check of app files that cite otwarchive (2026-12-14)

Question: does any shipped Kudos code outside the clean-room pieces copy or translate otwarchive (GPL) code, or
does it only use facts about AO3's interface? This is a best-effort engineering check, not a legal opinion.

## What was checked

- Swift files only: 113 Swift files mention otwarchive or otwcode, 66 under `kudos-ao3-reader/` and 47 under
  `KudosTests/`. TypeScript (`editor-core/`), C and Objective-C, scripts and docs were not scanned by this check, and
  Android (`android/`) was not checked: it belongs to the Android lane.
- Every cited otwarchive path was grouped by kind: `app/models` 40 citations, `app/views` 25, `config/routes.rb` 19,
  `app/controllers` 13, `config/initializers` 5, `config/config.yml` 5, `app/helpers` 4, `lib/**` 6, others 6.
- Every citation of `app/models`, `app/helpers`, `app/jobs`, `lib/**` and `config/initializers` (the places where
  logic, not page shape, lives) was read in context.
- Mechanical check: 173 snake_case Ruby method names cited in comments were converted to Swift camelCase and
  searched for as `func` names. The only matches are generic words (`wordCount`, `confirmDelete`, `queryString`,
  `commentsCount`) on unrelated code, so no function was carried over by name.

## Findings

- **Views, routes, controllers:** used for page shape, form field names, required parameters and redirects. These
  are facts about the interface Kudos talks to; the Swift parsers and request builders are Kudos's own.
- **Models (mostly `app/models/search/*`):** used for search index field names and types (`revised_at`,
  `work_types`, `imported_from_url`, `expected_number_of_chapters`), tag ids for Audio and Video, and query
  syntax rules (only `/` is escaped, `OR` groups need parentheses). Again facts about the search interface. The
  densest file is `Models/AO3ExtraSearchFilters.swift` (12 citations); its code builds query strings and does not
  mirror the indexer's Ruby.
- **Helpers and lib:** cited for what the page shows (`works_helper#work_meta_list`, `byline_helper`,
  `mute_helper`, `bookmarks_helper`), for autocomplete parameters (`lib/autocomplete_source.rb`), and for which
  fields share one allow-list (`Models/AO3Markup.swift`, from `lib/html_cleaner.rb` and `config/config.yml`).
  `AO3Markup.swift` lists the tags Kudos's toolbars offer; it contains no sanitizer.
- **Clean-room pieces:** five editor-core files (`src/clean.ts`, `sanitize.ts`, `paragraph-maker.ts`,
  `addressable.ts`, `words/index.ts`) and `Models/AO3WordCounter.swift` were rewritten (see
  `docs/cleanroom/README.md`) and say "Contains no otwarchive code". The rest of `editor-core/src/` was not
  rewritten and was not part of this Swift-only scan. A later pass (2026-12-14) reworded its comments that called
  Kudos code an AO3 "port" or named otwarchive functions, so they now describe behaviour (for example "matches
  AO3's observed output").
- **Vendored otwarchive files:** removed. The golden generators download them at run time
  (`editor-core/test/golden/generate/fetch-upstream.sh`).

Verdict: no copied or translated otwarchive code found in the Swift files checked. The citations are
references for facts, which the narrowed agent rule in `.agents/skills/ao3-ground-truth/SKILL.md` now requires.

## Added after the check (2026-12-16)

The AO3 HTML download files merged from the integration branch on 2026-12-16 were not in the scan above.
`Services/AO3HTMLDownloadSanitizer.swift` documents its allowed-tag table as otwarchive's sanitizer config
(`config/initializers`) minus `img`, and its class-name check as otwarchive's user class sanitizer (`lib/`); its
facts file `docs/html-library/AO3_HTML_DOWNLOAD_FACTS.md` lists `lib/`, helper and model files as read. That does not
fit the narrowed rule, so the verdict above does not cover these files. See `REVIEW-LATER.md` item 33.

## For a second model to review later

See `docs/cleanroom/REVIEW-LATER.md`, items under "otwarchive citations".
