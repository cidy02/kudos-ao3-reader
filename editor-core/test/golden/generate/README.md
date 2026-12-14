# Golden generators

`generate.rb` and `words.rb` run AO3's own Ruby code (otwarchive, github.com/otwcode/otwarchive, commit
`452391b648f2fb06b55c36133812449747634504`, GPL-2.0) over the test inputs and write the expected outputs in
`../`. Kudos's TypeScript is tested against those outputs; it contains no otwarchive code.

The otwarchive files are not in this repository. `npm run golden` first runs `fetch-upstream.sh`, which downloads
the pinned files into `upstream/otwarchive/` (gitignored) and checks each sha256. Files used: config/config.yml
(FIELDS_* lists), lib/html_cleaner.rb, lib/paragraph_maker.rb, lib/word_counter.rb,
lib/otw_sanitize/{embed,media,user_class}_sanitizer.rb, config/initializers/gem-plugin_config/sanitizer_config.rb.

Clean-room rule: an agent that reads these files must not then write or edit editor-core/src or
kudos-ao3-reader/Models/AO3WordCounter.swift. See docs/cleanroom/README.md.
