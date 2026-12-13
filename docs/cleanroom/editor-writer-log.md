# Writer log (editor v2, clean-room)

Pages, files and downloads opened outside editor-core, as the spec asks. The full record with times and reasons
is in docs/cleanroom/editor-process-record.md.

## Opened outside editor-core

- README-CLEANROOM.md and docs/clean-room/editor-v2-spec.md on `claude/cleanroom-editor-inputs`.
- npm registry packages pinned in editor-core/package-lock.json, installed with `npm ci`.
- https://rubygems.org/downloads/sanitize-6.1.0.gem (MIT): lib/sanitize.rb, lib/sanitize/config.rb,
  lib/sanitize/transformers/clean_element.rb, clean_comment.rb, clean_doctype.rb, clean_cdata.rb, LICENSE.
- https://rubygems.org/downloads/uri-1.1.1.gem (BSD-2-Clause): lib/uri/rfc3986_parser.rb, generic.rb, http.rb,
  https.rb, ftp.rb, mailto.rb, common.rb, BSDL.
- https://rubygems.org/downloads/addressable-2.9.0.gem (Apache-2.0): lib/addressable/uri.rb.

Nothing else: no other branch or history, no otwarchive code, no AO3 page.

## Spec errors and omissions found

1. B: the stage parses inside a wrapper element named `myroot`, so a literal `</myroot>` drops what follows.
2. B: literal `<split>` and `<split long>` elements in the input act as boundaries and lose their contents; inside
   `<title>` a boundary appears as the literal text `<split>`.
3. B: a no-break space is not part of the whitespace absorbed around a newline (the spec says POSIX whitespace).
4. B: an empty `<p>` inside an inline run is kept; rule 8 applies only at container level and to a paragraph
   emptied by a split.
5. B: rule 6 never changes any golden.
6. D.3: the param-in-object path cannot run, because the object is removed before its children are visited; an
   embed inside an object is cleaned as a standalone embed.
7. D.4: the `SanitizerFailure` check covers the src of audio and video only, not source or track.
8. Done means: "corpus.json is what corpus.ts generates" needs `KudosTests/Fixtures`, which is not on the inputs
   branch, so that test cannot pass there.
