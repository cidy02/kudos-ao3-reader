# Golden generators

`generate.rb` and `words.rb` run AO3's own Ruby code (otwarchive, github.com/otwcode/otwarchive, commit
`452391b648f2fb06b55c36133812449747634504`; its LICENSE file at that commit is the GNU General Public License
version 2, GPL-2.0) over the test inputs and write the expected outputs in
`../`. Kudos's TypeScript is tested against those outputs; it contains no otwarchive code.

The otwarchive files are not in this repository. `npm run golden` first runs `fetch-upstream.sh`, which downloads
the pinned files into `upstream/otwarchive/` (gitignored) and checks each sha256. Files used: config/config.yml
(FIELDS_* lists), lib/html_cleaner.rb, lib/paragraph_maker.rb, lib/word_counter.rb,
lib/otw_sanitize/{embed,media,user_class}_sanitizer.rb, config/initializers/gem-plugin_config/sanitizer_config.rb.

## Regenerate

From `editor-core/`, by hand (what `npm run golden` does, plus the corpus and the word counts):

```
node test/golden/make-corpus.ts                     # inputs: test/golden/corpus.json
test/golden/generate/fetch-upstream.sh              # otwarchive files into upstream/otwarchive/, sha256-checked
cd test/golden/generate && bundle install && bundle exec ruby generate.rb   # writes test/golden/sanitize.golden.json
```

`npm run golden` runs `fetch-upstream.sh` and `generate.rb` only. It does not run `words.rb`; the word-count goldens
are regenerated separately, after `fetch-upstream.sh` and `bundle install`:

```
node test/golden/make-words-cases.ts                # inputs: test/golden/words-cases.json
cd test/golden/generate && bundle exec ruby words.rb   # writes test/golden/words.golden.json
```

`words.rb` also counts the 510,000-character fixtures when `FIXTURES` names a JSON file of them (see its header).

Clean-room rule: an agent that reads these files must not then write or edit editor-core/src or
kudos-ao3-reader/Models/AO3WordCounter.swift. See docs/cleanroom/README.md.
