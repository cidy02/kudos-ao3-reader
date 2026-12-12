# AO3 HTML download facts

Design that these facts feed: [DESIGN.md](DESIGN.md).

Snapshot: otwarchive `212662125ae5d7e67b2c3e32f8c592848b54c740` (2026-11-21). Every AO3 claim below is that commit, cited `file:line`. Nothing here was fetched from archiveofourown.org. Production overrides live in an undeclared `local.yml` (`config/config.yml:1-3`); they are not in git. Committed branding, which the fixtures use, is `APP_NAME` `Example Archive`, `APP_HOST` `archiveofourown.org`, `APP_URL` `http://www.example.org` (`config/config.yml:61-64`). A parser must not key off the archive's name.

The downloads pin in `docs/OTWARCHIVE_PINS.tsv` is already this commit. This lane does not edit the TSV. Paths read that are not on that row are listed at the end, for the lane that changes a parser.

## 1. How the menu is built, and how a format disappears

`DOWNLOAD_FORMATS` is `['azw3', 'epub', 'mobi', 'pdf', 'html']` (`config/config.yml:250`).

The work-page menu is rendered only when `downloadable?` and `AdminSetting.current.downloads_enabled?` (`app/views/works/_work_header_navigation.html.erb:110-118`). `downloads_enabled?` defaults to true (`app/models/admin_setting.rb:26`). `downloadable?` is posted, not hidden by an admin, and not in an unrevealed collection (`app/helpers/works_helper.rb:173-175`). It does not look at `restricted`.

Each format is one link, `link_to ts(format.upcase)`, in array order, inside `li.download > ul.expandable.secondary` (`_work_header_navigation.html.erb:110-116`). Button and noscript heading are both the locale string `Download` (`config/locales/views/en.yml` `work_header_navigation.download`, next to the view). Rendered shape:

```html
<li class="download"><noscript><h4 class="heading">Download</h4></noscript><button class="hidden">Download</button>
  <ul class="expandable secondary">
    <li><a href="/downloads/900000001/Sodium_Lamp.azw3?updated_at=1712016000">AZW3</a></li>
    <li><a href="/downloads/900000001/Sodium_Lamp.epub?updated_at=1712016000">EPUB</a></li>
    <li><a href="/downloads/900000001/Sodium_Lamp.mobi?updated_at=1712016000">MOBI</a></li>
    <li><a href="/downloads/900000001/Sodium_Lamp.pdf?updated_at=1712016000">PDF</a></li>
    <li><a href="/downloads/900000001/Sodium_Lamp.html?updated_at=1712016000">HTML</a></li>
  </ul>
</li>
```

Hiding a format is removing it from `DOWNLOAD_FORMATS`. The link is then not printed, and `respond_to` will not answer that extension (`app/controllers/downloads_controller.rb:9`). This commit still lists all five. The 2026-12-04 switch-off of EPUB, MOBI, PDF and AZW3 is later than the pin and is not a diff in this commit. The app tells which formats are on by reading `li.download ul.expandable.secondary a` on the work page it already fetches. Link text is the uppercased format (`HTML`, `EPUB`, `MOBI`, `PDF`, `AZW3`). Href is root-relative. No `li.download` means not downloadable or downloads disabled globally; those two are not distinguishable from the menu, and both mean do not request a file.

The app does not parse this menu today. `AO3Client.downloadEPUB` always GETs `\(base)/downloads/\(workID)/work.epub` with no `updated_at` (`kudos-ao3-reader/Services/AO3Client.swift:1945-1962`).

## 2. URL, and what comes back

Route: `get 'downloads/:id/:download_title.:format' => 'downloads#show'` (`config/routes.rb:61`). The controller never reads `download_title` or `updated_at`. Any slug works. The work id is the only path segment that matters.

The href the menu prints is `Download#public_path` plus the query (`app/helpers/works_helper.rb:177-180`):

`/downloads/#{id}/#{file_name}.#{format}?updated_at=#{work.updated_at.to_i}`

`updated_at` is the ActiveRecord timestamp in unix seconds, not `revised_at`, and not the "Updated:" date in the preface. It is a cache buster. The helper percent-encodes any remaining spaces (`works_helper.rb:177-180`). `file_name` (`app/models/download.rb:54-61`, `clean` at `:130`) strips HTML entities, forces ASCII, keeps word characters, space, `_` and `-`, squashes spaces, truncates to 24 characters on a word boundary, then turns spaces into underscores. A name shorter than 3 characters becomes `Work_#{id}` or `name_Work_#{id}`. `Sodium Lamp` becomes `Sodium_Lamp`.

Save must request the href the work page printed, not a synthesized slug. One request for the whole work. Not chapter by chapter, and not `view_full_work`.

HTML success: `DownloadWriter` renders `downloads/show` with layout `barebones` and writes UTF-8 (`app/models/download_writer.rb:18-41`). Ebook formats then run web2disk, zip and calibre; HTML returns before that (`download_writer.rb:12`). `send_data` uses Marcel's type for the extension (`app/models/download.rb` mime, `config/initializers/mime_types.rb` registers azw3, epub and mobi only). `.html` is `text/html`, not `application/xhtml+xml`. Status 200. Rails' default disposition is attachment.

### Switched-off format

`respond_to` does not include the extension, so Rails raises `ActionController::UnknownFormat`. `ApplicationController` rescues it with `redirect_to '/404'` (`application_controller.rb:23-24`), a 302. `GET /404` is `errors#404` (`config/routes.rb:52`), which renders `app/views/errors/404.html.erb` at status 404 (`app/controllers/errors_controller.rb:3-4`). `exceptions_app` is the routes (`config/application.rb:117`). URLSession follows redirects, so the client sees the final 404.

Title, from `browser_page_title` (`app/helpers/application_helper.rb:584`, `process_title` at `application_controller.rb:188`): action `404` plus singularized controller `error`, then ` | ` and `APP_NAME` → `404 Error | Example Archive`. `#main` class is `system errors error-404` plus the layout's `region` (`application_helper.rb:41-42`). Body, hardcoded in the erb, not in the locale: `h2` "Error 404", `h3` "The page you were looking for doesn't exist.", `p` "You may have mistyped the address or the page may have been deleted." The optional `@message` paragraph is absent; `errors#404` does not set it. The app's own not-found string (`AO3Models.swift`, "That work or page couldn't be found…") is not AO3's.

Fixture: `KudosTests/Fixtures/ao3_download_unknown_format.html`. Header, footer and stylesheet includes from `layouts/application` are omitted. The landmarks above are the contract.

### Missing work

`Work.find` raises `ActiveRecord::RecordNotFound`. There is no `rescue_from RecordNotFound` in `ApplicationController`. With `exceptions_app = routes`, Rails' exceptions app rewrites the request to `/404` and the client sees status 404 and the same 404 body directly, with no 302. The body is not a different document. Fixture `ao3_download_missing_work.html` is byte-identical to `ao3_download_unknown_format.html` on purpose. The status path is the difference, and it is not in the file.

### Restricted work, signed out

This is a work-page fact, not a download-endpoint refusal. `WorksController` runs `check_visibility` on `show` (`app/controllers/works_controller.rb:20`, assigned at `:767`). A guest on a restricted work is redirected to `new_user_session_path(restricted: true, return_to: request.fullpath)` (`application_controller.rb:497-499`): 302 to `/users/login?restricted=true&return_to=…` (`config/routes.rb:45`, devise `sign_in: "login"`). The login body is `app/views/users/sessions/new.html.erb` with layout `session` (`app/controllers/users/sessions_controller.rb:3`). `#main` class is `sessions-new system session region` (`app/views/layouts/session.html.erb:41`). Visible title is "New Session | Example Archive" (the layout's `<title>` also contains the template's indentation).

Always-present copy (`config/locales/views/en.yml` under `users.sessions.new.restricted` and `.login`, and `users.sessions.passwd`): `h3` "Sorry!", "This work is only available to registered users of the Archive.", "If you already have an Archive of Our Own account, log in now.", then `#loginform` / `form#new_user` POST `/users/login` with `user[login]`, `user[password]`, `user[remember_me]`, submit "Log in", and the forgot-password paragraph. Those "Archive of Our Own" words are locale strings, not `APP_NAME`. Invite and signup sentences are conditional on `AdminSetting` (`new.html.erb`). `ACCOUNT_CREATION_ENABLED` is false. `creation_requires_invite` is a database column and is not in `DEFAULT_SETTINGS`, so those sentences are omitted from the fixture. The authenticity token is synthetic.

`DownloadsController#check_download_visibility` does not look at `restricted`. It explicitly does not call `check_visibility`, "because this controller doesn't have access to cookies on production or staging" (`downloads_controller.rb:54-65`). A signed-out GET of a restricted work's HTML download is generated and sent as a normal 200 file. Do not treat that 200 as a refusal. The control is upstream: do not request the download unless the work page was the work, with a download menu, rather than this login page.

Fixture: `ao3_download_restricted_signed_out.html`. Site chrome omitted, same as the 404 fixture.

### Other download redirects (no fixture)

These set a flash and `redirect_to work_path` (302). The followed response is 200 HTML of the work page. Flash is a session cookie; the download client may not replay it, so a guard must not depend on flash text. It must check the final URL and the document shape. A 200 work page saved as the download is the current bug (`downloadEPUB` calls `checkStatus` on the final response only).

| Case | Flash |
| --- | --- |
| Downloads disabled | "Sorry, downloads are currently disabled." (`downloads_controller.rb` `load_work`) |
| Hidden by admin | "Sorry, you can't download a work that has been hidden by an admin." |
| Unrevealed | "Sorry, you can't download an unrevealed work." |
| Draft | "Sorry, you can't download a draft." |
| Render failure | "We were not able to render this work. Please try again in a little while or try another format." |

No fixture invents a work page. `features/works/work_download.feature` is the structural check that hidden, unrevealed and unposted works have no Download link.

### Maintenance

This commit contains no HTTP 418 and no `<h2>The archive is down for maintenance.</h2>`. The only in-repo maintenance document is `public/nomaintenance.html`: title "Down for Maintenance | Archive of Our Own", `#main` class `system errors error-503-maintenance region` (`public/nomaintenance.html:101-103`), `h2` "Error 503", `h3` "AO3 is temporarily down for maintenance." It is a static file. The status is whatever the server sends; the class says 503.

The live page the app already detects is a different document: status 418 or a non-2xx body matching `<h2>…the archive is down for maintenance` (`AO3Client.swift:515-539`), fixture `KudosTests/Fixtures/ao3_maintenance.html` (captured 2026-11-03, not from this snapshot). A 2xx body is never inspected. The content guard has to reject both shapes. `isMaintenancePage` alone misses `nomaintenance.html`, because the `h2` there is "Error 503".

Fixture: `ao3_download_maintenance.html` is `public/nomaintenance.html` at this commit, copied whole, chrome included, because that file is the whole response.

## 3. Structure of the HTML file

`barebones.html.erb` is the whole document. XHTML 1.0 Strict doctype and `xmlns` (`app/views/layouts/barebones.html.erb:1-2`). That doctype occurs nowhere else in the snapshot. The only stylesheet is the inline `<style>` in that layout (Nimbus Roman / Times on `#chapters` and `.userstuff`; `.toc-heading { display: none }` at `:21`). There is no external stylesheet link. `public/stylesheets/ebooks.css` is calibre `--extra-css` for azw3, epub and mobi (`download_writer.rb:97`), not shipped in the HTML file. web2disk's `--dont-download-stylesheets` (`download_writer.rb:135`) is on the ebook path only.

Positive shape for a finished download: the XHTML 1.0 Strict doctype, `id="preface"`, `id="afterword"`, and a closing `</html>`. `#preface` and `#afterword` occur only in the download partials. `#chapters` also occurs on the work page (`app/views/works/show.html.erb:44`), on chapter show and on the previews, so `#chapters` alone is not a download. The afterword's please-comment paragraph is unconditional, so a file with no `#afterword` is truncated.

`@page_title` is `title - authors - fandom` (`download.rb:95-99`). More than three fandoms becomes `Multifandom`. No fandom becomes `No fandom specified`. Authors are pseud bylines joined with `, `, or `Anonymous` when the work is anonymous. The download is rendered with `visibility: "public"`, so an anonymous work says Anonymous even for its author.

### Preface (`_download_preface.html.erb`)

`#preface`, hidden `h2` "Preface", then `p.message`: title, then "Posted originally on the %{archive} at %{work url}." Archive link text is `APP_NAME` (`Example Archive` in this commit). Work link text is the absolute work URL. Renderer host is `APP_HOST` with https (`download_writer.rb:18-21`), so links are `https://archiveofourown.org/…`.

`dl.tags` follows `Tag::VISIBLE` (`app/models/tag.rb`: Rating, ArchiveWarning, Category, Fandom, Relationship, Character, Freeform). Media and Banned are not listed. The label is `NAME` or `NAME.pluralize` (`config/config.yml:253-285`): Rating, Archive Warning / Archive Warnings, Category / Categories, Fandom / Fandoms, Relationship / Relationships, Character / Characters. Freeform's `NAME` is already `Additional Tags`, and `"Additional Tags".pluralize` stays `Additional Tags`, so one freeform and many freeforms use the same label. `ArchiveWarning#display_name` maps "Choose Not To Use Archive Warnings" to "Creator Chose Not To Use Archive Warnings". The tag's `to_param` still uses the stored name (`tag.rb` `to_param`: `/` `&` `.` `?` `#` become `*s*` `*a*` `*d*` `*q*` `*h*`; spaces stay and are percent-encoded). Several tags in one `dd` are joined with `support.array.words_connector`, which this commit does not override, so Rails' `", "`.

Then Language (plain name, not a link), Series ("Part N of" a `/series/:id` link; `Series` has no `to_param`, so the id), Collections (`/collections/` plus `name`), Stats. Stats are one `dd`: `Published:` `l(first_chapter.published_at)`. No `date.formats.default` is set in the committed locale, so Rails' `%Y-%m-%d`. If that date is before `revised_at.to_date`, a WIP (`work.rb` `is_wip`: expected count nil, or expected ≠ posted count) says `Updated:`; otherwise `Completed:`. Then `Words:` with a delimiter, then `Chapters:` via `chapter_total_display` (`works_helper.rb:229-231`): `posted/expected` or `posted/?`.

Then `h1` title, `div.byline` "by" a link `rel="author"`. Pseud byline is the pseud name, or `name (login)` when they differ (`app/models/pseud.rb:156-157`, comparison is case-sensitive). URL is `https://archiveofourown.org/users/:login/pseuds/:pseud_name` (`user.rb` `to_param` is login, `pseud.rb` `to_param` is the name). Summary is `blockquote.userstuff`. Notes: a "Notes" line and the beginning notes when present; when end notes exist, "See the end of the work for more notes" (`#endnotes`) if beginning notes exist, otherwise "notes".

### Chapters (`downloads/show.html.erb`, `_download_chapter.html.erb`)

Inside `#chapters.userstuff`. If `chapters.size > 1` or `chaptered?` (`work.rb:815`, `expected_number_of_chapters != 1`): one partial per posted chapter. A 1/? WIP is `chaptered?` even with one posted chapter, so it gets "Chapter 1" and chapter notes. Drafts are excluded (`Download#chapters` is `posted: true`). The controller does not pass `include_draft_chapters`.

If exactly one chapter and expected is 1: a hidden `h2.toc-heading` of the work title, then `div.userstuff` of the chapter content. No "Chapter 1", no chapter summary, no chapter notes. `features/works/work_download.feature:136` asserts the single-chapter file does not contain "Chapter 1". `:463-482` is the 1/? case, which does contain "Chapter 1: …".

Chapter partial: `div.meta.group`, `h2.heading` "Chapter N" or "Chapter N: Title" (`config/locales/views/en.yml` `downloads.download_chapter`). A chapter byline only when the chapter's pseuds differ and the work is not anonymous. Chapter Summary, Chapter Notes, and a link to `#endnotesN` ("more notes" if the chapter has beginning notes, otherwise "notes"). The "Chapter Notes" line is printed whenever either notes field is present. Then `div.userstuff` wrapped in `<!--chapter content-->` comments, then `div.meta#endnotesN` "Chapter End Notes" when the chapter has end notes. Those end-note divs are notes, not the next chapter.

### Afterword

Hidden `h2` "Afterword". `#endnotes` "End Notes" when the work has end notes. "Works inspired by this one" when there are approved children that are not translations. Always: "Please drop by the Archive and comment to let the creator know if you enjoyed their work!" The link is `https://archiveofourown.org/works/:id/comments/new` (`config/routes.rb:417`, work comments). The locale says "creator", and the feature asserts that (`work_download.feature:122`).

A restricted related work inside the file is "[Restricted Work]". The download is the published version and has no cookies, so even a signed-in user's file hides those titles (`downloads.download_preface.inspired_by.restricted_html` and the afterword twin).

### What the sanitizer lets through

Chapter `content` is in `FIELDS_ALLOWING_HTML`, `FIELDS_ALLOWING_CSS` and `FIELDS_ALLOWING_MEDIA_EMBEDS` (`config/config.yml:371-378`). The ARCHIVE sanitizer allows `img` with `align`, `alt`, `border`, `height`, `src`, `width`, protocols http and https only (`config/initializers/gem-plugin_config/sanitizer_config.rb`). A relative `src` is joined onto `APP_URL` (`http://www.example.org`). `data:` URIs are stripped by AO3. Class survives on content; a `style` attribute does not. Embed and media sanitizers can leave an allowlisted iframe (YouTube, Vimeo, and others) or `audio` / `video` in chapter content. The HTML file does not contain image bytes. Calibre's chapter xpath, useful to a parser, is `download_writer.rb:122`: preface and afterword `h2.toc-heading`, plus `#chapters` `h2.toc-heading` and `div.meta.group h2.heading`.

Stored chapter HTML is emitted as already sanitized unless `sanitizer_version` is behind `SANITIZER_VERSION`, in which case it is sanitized again on render.

## 4. Fixtures

Built from the templates at `212662125`. Invented works (ids 900000001–900000003); no live page. Whitespace inside elements follows the templates' structure and is not a byte contract. Visible strings, element order, ids and classes are. `Words:` is the model's `word_count` for the chapter prose in that fixture, not a count of the preface.

| Fixture | What it is | Provenance |
| --- | --- | --- |
| `KudosTests/Fixtures/ao3_download_one_chapter.html` | Expected chapters 1. Hidden `h2` is the work title. No "Chapter 1", no chapter notes, no Updated/Completed (published date is not before `revised_at`). Byline `Riley (riley)` because the pseud name and the login differ in case. | `barebones.html.erb`, `downloads/show.html.erb` elsif branch, `_download_preface.html.erb`, `_download_afterword.html.erb` (no end notes) @ `212662125` |
| `KudosTests/Fixtures/ao3_download_multi_chapter.html` | Two posted chapters, chapter summary and notes, chapter end notes, work end notes. Chapter 1 link says "more notes". Chapter 2 has end notes only, so the "Chapter Notes" line is still present and the link says "notes". Preface says "more notes". Series and a collection. Two warnings and two relationships so the `", "` joiner and `*s*` / `*a*` tag URLs are in the file. Completed, 2/2. | same partials, plus `_download_chapter.html.erb` @ `212662125` |
| `KudosTests/Fixtures/ao3_download_inline_image.html` | One-chapter branch (no "Chapter 1") with a Completed line, rating Not Rated, warning display name "Creator Chose Not To Use Archive Warnings" whose href is the stored name `Choose Not To Use Archive Warnings`. One `img` with an absolute https `src`, plus alt, width and height. The bytes are not in the file. | same as the one-chapter fixture; img shape from `sanitizer_config.rb` @ `212662125` |
| `KudosTests/Fixtures/ao3_download_unknown_format.html` | 404 body. Status path is 302 to `/404`, then 404. Chrome omitted. | `errors/404.html.erb`, `errors_controller.rb`, `application_helper.rb` classes, `browser_page_title` @ `212662125` |
| `KudosTests/Fixtures/ao3_download_missing_work.html` | Same bytes as the unknown-format fixture. Status path is a direct 404, no 302. | same 404 body @ `212662125` |
| `KudosTests/Fixtures/ao3_download_restricted_signed_out.html` | Login page for a guest opening the work, not the download. Download of that work would still be a 200 HTML file. Conditional invite/signup sentences omitted. Token is synthetic. Chrome omitted. | `users/sessions/new.html.erb`, `_passwd.html.erb`, `layouts/session.html.erb`, locales under `users.sessions` @ `212662125` |
| `KudosTests/Fixtures/ao3_download_maintenance.html` | Static maintenance page. Not the live 418 page. | `public/nomaintenance.html` @ `212662125`, copied whole |

`KudosTests/Fixtures/ao3_maintenance.html` stays the live 418 capture. It is not snapshot-derived and is not a substitute for `ao3_download_maintenance.html`.

## 5. Where this disagrees with the brief

- A restricted work, signed out, is not a refusal of the download URL. The download action returns the file. The refusal is the work page's login redirect.
- There is no 418 maintenance page in this commit. The snapshot's page is `public/nomaintenance.html` (h2 "Error 503", h3 "AO3 is temporarily down for maintenance."). The h2 the app matches today is the separate live capture.
- EPUB, MOBI, PDF and AZW3 are still listed in `DOWNLOAD_FORMATS` here. "Those formats are off" is the operational fact of 2026-12-04, implemented by deleting entries from that array, which this commit does not do.

## 6. Paths read, not added to the pin

`app/views/layouts/barebones.html.erb`, `app/views/works/_work_header_navigation.html.erb`, `app/views/works/show.html.erb`, `app/views/errors/404.html.erb`, `app/views/users/sessions/new.html.erb`, `app/views/users/sessions/_passwd.html.erb`, `app/views/layouts/session.html.erb`, `app/helpers/works_helper.rb`, `app/helpers/byline_helper.rb`, `app/helpers/application_helper.rb`, `app/models/download.rb`, `app/models/download_writer.rb`, `app/models/work.rb`, `app/models/tag.rb`, `app/models/pseud.rb`, `app/models/archive_warning.rb`, `app/models/admin_setting.rb`, `app/controllers/application_controller.rb`, `app/controllers/works_controller.rb`, `app/controllers/errors_controller.rb`, `app/controllers/users/sessions_controller.rb`, `config/config.yml`, `config/routes.rb`, `config/application.rb`, `config/initializers/mime_types.rb`, `config/initializers/gem-plugin_config/sanitizer_config.rb`, `config/locales/views/en.yml`, `public/nomaintenance.html`, `features/works/work_download.feature`.
