#!/bin/sh
# Downloads the otwarchive files the golden generators run (generate.rb, words.rb) into upstream/otwarchive.
# They are GPL-licensed AO3 source, so they are fetched at generate time and never committed (upstream/ is
# gitignored). Each file is pinned to one otwarchive commit and checked by sha256.
# Source: github.com/otwcode/otwarchive (never archiveofourown.org).
#
# usage: test/golden/generate/fetch-upstream.sh [--force]
set -eu

HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$HERE/upstream/otwarchive"
COMMIT="452391b648f2fb06b55c36133812449747634504"
BASE="https://raw.githubusercontent.com/otwcode/otwarchive/$COMMIT"

# repo path, local path, sha256
FILES="LICENSE LICENSE db296f2f7f35bca3a174efb0eb392b3b17bd94b341851429a3dff411b1c2fc73
config/config.yml config.yml bc8fef70def07c843299cb11636be514cdb133f4e3faa1012a6941cd9ca80881
config/initializers/gem-plugin_config/sanitizer_config.rb config/initializers/gem-plugin_config/sanitizer_config.rb 80c6288a77f4b69b60b7c5f261e0d8bfeb3246b59a5ab1a7b40e92e4c791df2b
lib/html_cleaner.rb lib/html_cleaner.rb 9da4a49a0faf0bbb1902760ed79238a43d409fcbbc149374e15386cf9ef3d9fe
lib/otw_sanitize/embed_sanitizer.rb lib/otw_sanitize/embed_sanitizer.rb f747e00d36c1910e22667925c4d131e3afc14df9926ded0de243c9db3e1cc193
lib/otw_sanitize/media_sanitizer.rb lib/otw_sanitize/media_sanitizer.rb 9d16ad749e5073b6af5ae89fdf7807774da997eb6b76e1963817ab8236a16424
lib/otw_sanitize/user_class_sanitizer.rb lib/otw_sanitize/user_class_sanitizer.rb c3cf225da93232b0b04e0199516e3b4ef82180bd584e12c2eeca59bb926d1c0e
lib/paragraph_maker.rb lib/paragraph_maker.rb 69e9870e7431d58c1fcf629244d27ee6179d68ae33b22fbc51c66c5902323a87
lib/word_counter.rb lib/word_counter.rb 758038d317ac6686fa074b8fba876f17530a684f6078a9e70e22d5ac70b2a1fa"

if [ "${1:-}" = "--force" ]; then rm -rf "$OUT"; fi

sha() { if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -c1-64; else shasum -a 256 "$1" | cut -c1-64; fi; }

echo "$FILES" | while read -r src dst want; do
  path="$OUT/$dst"
  if [ -f "$path" ] && [ "$(sha "$path")" = "$want" ]; then continue; fi
  mkdir -p "$(dirname "$path")"
  curl -sSfL -o "$path.part" "$BASE/$src"
  got="$(sha "$path.part")"
  if [ "$got" != "$want" ]; then
    rm -f "$path.part"
    echo "fetch-upstream: checksum mismatch for $src (got $got)" >&2
    exit 1
  fi
  mv "$path.part" "$path"
done
echo "fetch-upstream: otwarchive files at $COMMIT are in $OUT"
