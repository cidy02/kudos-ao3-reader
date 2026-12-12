# AO3 HTML download facts

Design that these facts feed: [DESIGN.md](DESIGN.md).

Snapshot: otwarchive `212662125ae5d7e67b2c3e32f8c592848b54c740` (2026-11-21). Every AO3 claim below is that commit, cited `file:line`. Nothing here was fetched from archiveofourown.org. Production overrides live in an undeclared `local.yml` (`config/config.yml:1-3`); they are not in git. Committed branding, which the fixtures use, is `APP_NAME` `Example Archive`, `APP_HOST` `archiveofourown.org`, `APP_URL` `http://www.example.org` (`config/config.yml:61-64`). A parser must not key off the archive's name.

The downloads pin in `docs/OTWARCHIVE_PINS.tsv` is already this commit. This lane does not edit the TSV. Paths read that are not on that row are listed at the end, for the lane that changes a parser.

## 1. How the menu is built, and how a format disappears

`DOWNLOAD_FORMATS` is `['azw3', 'epub', 'mobi', 'pdf', 'html']` (`config/config.yml:250`).

The work-page menu is rendered only when `downloadable?` and `AdminSetting.current.downloads_enabled?` (`app/views/works/_work_header_navigation.html.erb:110-118`). `downloads_enabled?` defaults to true (`app/models/admin_setting.rb:26`). `downloadable?` is posted, not hidden by an admin, and not in an unrevealed collection (`app/helpers/works_helper.rb:173-175`). It does not look at `restricted`.

Each format is one link, `link_to ts(format.upcase)`, in array order, inside `li.download > ul.expandable.secondary` (`_work_header_navigation.html.erb:110-116`). Button and noscript heading are both the locale string `Download` (`config/locales/views/en.yml:3769-3771`, `work_header_navigation.download`). Rendered shape:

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

The menu the app may trust is the `ul.work.navigation.actions` that `div.work` renders outside `#workskin` (`app/views/works/show.html.erb:29-44` renders the navigation, then the skin and `#chapters`). Comments is unconditional (`_work_header_navigation.html.erb:66-74`): a guest with no comments still gets `<li class="comments" id="show_comments_link_top"><a href="#comments">Comments</a></li>`. An empty actions list is not a page this template renders. Share is present for a revealed work unless every creator has disabled share links (`:102-106`).

Chapter HTML is sanitized with classes allowed (`lib/otw_sanitize/user_class_sanitizer.rb:30-38` keeps a class matching `^[a-zA-Z][\w\-]+$`, so `download`, `expandable` and `secondary` survive). `a[href]` may be relative (`sanitizer_config.rb:33-38`). `button` is not an ARCHIVE element and `noscript` is `remove_contents` (`sanitizer_config.rb:6-15,45-52`), so a stored chapter cannot keep the live menu's button. It can keep a `ul.work.navigation.actions` of `li`/`h4`/`a`. A document-wide selector matches that decoy. Fixtures: `ao3_download_work_menu.html` (all five), `ao3_download_work_menu_html_only.html` (derived, decoy inside `#chapters`), `ao3_download_work_menu_unavailable.html` (the `if` at `:110` false, same decoy).

The URL that carries the menu is not always the work URL. `WorksController#show` sends a chaptered work to its first chapter unless `view_full_work` is set or the signed-in user prefers full works (`works_controller.rb:195-204`). `chapters/show.html.erb:25-42` renders the same navigation and the same meta. A guest therefore spends the work-page response and the chapter-page response before the menu exists. Fixture `ao3_download_chapter_page.html` is that landing page for work 900000002. The chapter pager is omitted; the comment in the file says so.

Before either page, an adult work with no `view_adult` cookie renders `works/_adult.html.erb` and returns (`works_controller.rb:187-192`). The copy is `works.adult` (`config/locales/views/en.yml:3626-3633`): heading "Adult Content Warning", the caution, "Yes, Continue" (`current_path_with(view_adult: true)`), "No, Go Back" (`link_to :back`). It does not render the navigation. The blurb at `_adult.html.erb:27-29` is omitted from the fixture; `_work_blurb.html.erb` has no download list. The metadata route the app already uses is `?view_adult=true` (`AO3Client.swift:1967-1986`), which sets the cookie and skips the interstitial (`works_controller.rb:188-189`). Fixture `ao3_download_adult_interstitial.html`. The "No, Go Back" href is Rails' `:back` helper, not a string in the erb.

Removing a format from `DOWNLOAD_FORMATS` is the mechanism the snapshot's own spec demonstrates, not a record of what production did on 2026-12-04. `spec/controllers/downloads_controller_spec.rb:9-22` stubs the array as `%w[azw3 mobi pdf html]` and expects `.epub` to redirect to `/404` while `.html` stays 200. `respond_to` is built from that array (`downloads_controller.rb:9`), so an extension that is not in it raises `ActionController::UnknownFormat`. This commit's array is still all five (`config/config.yml:250`). **Inference, not a snapshot fact:** the 2026-12-04 switch-off was that deletion. The pin cannot show it. The app tells which formats are on by reading the navigation menu above, not by assuming this array. Link text is `ts(format.upcase)` (`_work_header_navigation.html.erb:114`). Href is root-relative. No `li.download` means not downloadable or downloads disabled globally (`works_helper.rb:173-175` and `admin_setting.rb:26`); those two are not distinguishable from the menu, and both mean do not request a file. Save, the queue and Preservation often have no work page yet (`DownloadQueue.swift:373`, `ReadingQueueService.swift:859-863` and `:1260`); see DESIGN.md.

The app does not parse this menu today. `AO3Client.downloadEPUB` always GETs `\(base)/downloads/\(workID)/work.epub` with no `updated_at` (`kudos-ao3-reader/Services/AO3Client.swift:1945-1962`).

## 2. URL, and what comes back

Route: `get 'downloads/:id/:download_title.:format' => 'downloads#show'` (`config/routes.rb:61`). The controller never reads `download_title` or `updated_at`. Any slug works. The work id is the only path segment that matters.

The href the menu prints is `Download#public_path` plus the query (`app/helpers/works_helper.rb:177-180`):

`/downloads/#{id}/#{file_name}.#{format}?updated_at=#{work.updated_at.to_i}`

`updated_at` is the ActiveRecord timestamp in unix seconds, not `revised_at`, and not the "Updated:" date in the preface. It is a cache buster. The helper percent-encodes any remaining spaces (`works_helper.rb:177-180`). `file_name` (`app/models/download.rb:54-61`, `clean` at `:130`) strips HTML entities, forces ASCII, keeps word characters, space, `_` and `-`, squashes spaces, truncates to 24 characters on a word boundary, then turns spaces into underscores. A name shorter than 3 characters becomes `Work_#{id}` or `name_Work_#{id}`. `Sodium Lamp` becomes `Sodium_Lamp`.

Save must request the href the work page printed, not a synthesized slug. One request for the whole work. Not chapter by chapter, and not `view_full_work`.

HTML success: `DownloadWriter#generate_html` renders `downloads/show` with layout `barebones` (`app/models/download_writer.rb:17-30`) and `generate_html_download` writes UTF-8 (`:35-39`). Ebook formats then run web2disk, zip and calibre. The HTML early return is `generate_ebook_download unless download.file_type == "html"` (`download_writer.rb:13`), not `:12` (that line always generates the HTML). `send_data` sends `@download.mime_type` (`downloads_controller.rb:23-24`). `Download#mime_type` is Marcel's type for the extension (`download.rb:7`). `config/initializers/mime_types.rb` registers azw3 (`:1-3`), epub as `application/epub` (`:4-6`, not `application/epub+zip`), and mobi (`:8-9`). `.html` is Marcel's `text/html`, not `application/xhtml+xml`. Status 200 when the file exists (`downloads_controller.rb:14-25`). Rails' default disposition is attachment. **Framework default, not a line in this commit:** `send_data` without a `:disposition` uses `attachment`.

### Switched-off format

`respond_to` does not include the extension, so Rails raises `ActionController::UnknownFormat`. The rescue is registered at `application_controller.rb:15` (`rescue_from ActionController::UnknownFormat, with: :raise_not_found`). The handler is `raise_not_found` at `:23-24`, `redirect_to '/404'`, a 302. `GET /404` is `errors#404` (`config/routes.rb:52`), which renders `app/views/errors/404.html.erb` at status 404 (`app/controllers/errors_controller.rb:2-4`). `exceptions_app` is the routes (`config/application.rb:117`). URLSession follows redirects, so the client sees the final 404. The spec asserts the redirect, not the followed body (`downloads_controller_spec.rb:14-16`).

Title, from `browser_page_title` (`app/helpers/application_helper.rb:584`, `process_title` at `application_controller.rb:188`): action `404` plus singularized controller `error`, then ` | ` and `APP_NAME` → `404 Error | Example Archive`. `#main` class is `system errors error-404` plus the layout's `region` (`application_helper.rb:41-42`). Body, hardcoded in the erb, not in the locale: `h2` "Error 404", `h3` "The page you were looking for doesn't exist.", `p` "You may have mistyped the address or the page may have been deleted." The optional `@message` paragraph is absent; `errors#404` does not set it. The app's own not-found string (`AO3Models.swift`, "That work or page couldn't be found…") is not AO3's.

Fixture: `KudosTests/Fixtures/ao3_download_unknown_format.html`. Header, footer and stylesheet includes from `layouts/application` are omitted. The landmarks above are the contract.

### Missing work

`DownloadsController#load_work` calls `Work.find(params[:id])` (`downloads_controller.rb:43`). A missing row raises `ActiveRecord::RecordNotFound`. `WorksController#load_work` raises the same exception itself when `find_by` returns nil (`works_controller.rb:757-760`). `ApplicationController`'s `rescue_from` lines are `:4`, `:6`, `:15`, `:16` and `:27`. None is `RecordNotFound`. `config.exceptions_app = self.routes` (`config/application.rb:117`) and `GET /404` renders the same 404 template at status 404 (`errors_controller.rb:2-4`). **Framework inference, not a line in this commit:** Rails' exceptions app, pointed at the routes, rewrites an unrescued `RecordNotFound` into that `/404` request, so the client sees status 404 and this body with no 302. The snapshot does not contain a test that asserts the missing-work status. Fixture `ao3_download_missing_work.html` is byte-identical to `ao3_download_unknown_format.html` on purpose. The status path is the difference, and it is not in the file.

### Restricted work, signed out

This is a work-page fact, not a download-endpoint refusal. `WorksController` runs `check_visibility` on `show` (`app/controllers/works_controller.rb:20`, assigned at `:767`). A guest on a restricted work is redirected to `new_user_session_path(restricted: true, return_to: request.fullpath)` (`application_controller.rb:497-499`): 302 to `/users/login?restricted=true&return_to=…` (`config/routes.rb:45`, devise `sign_in: "login"`). The login body is `app/views/users/sessions/new.html.erb` with layout `session` (`app/controllers/users/sessions_controller.rb:3`). `#main` class is `sessions-new system session region` (`app/views/layouts/session.html.erb:41`). Visible title is "New Session | Example Archive" (the layout's `<title>` also contains the template's indentation).

Always-present copy (`config/locales/views/en.yml` under `users.sessions.new.restricted` and `.login`, and `users.sessions.passwd`): `h3` "Sorry!", "This work is only available to registered users of the Archive.", "If you already have an Archive of Our Own account, log in now.", then `#loginform` / `form#new_user` POST `/users/login` with `user[login]`, `user[password]`, `user[remember_me]`, submit "Log in", and the forgot-password paragraph. Those "Archive of Our Own" words are locale strings, not `APP_NAME`. Invite and signup sentences are conditional on `AdminSetting` (`new.html.erb:6-10`). `ACCOUNT_CREATION_ENABLED` is false. `creation_requires_invite` is a database column and is not in `DEFAULT_SETTINGS`, so those sentences are omitted from the fixture. The authenticity token is synthetic. The fixture has no `<input name="utf8">`. **Inference from `config.load_defaults 8.1` (`config/application.rb:42`):** that load pulls the Rails 6+ default `action_view.default_enforce_utf8 = false`, so `form_for` (`users/sessions/_passwd.html.erb:1`) does not emit the utf8 checkmark. This commit has no line that sets `default_enforce_utf8` itself.

`DownloadsController#check_download_visibility` does not look at `restricted`. It explicitly does not call `check_visibility`, "because this controller doesn't have access to cookies on production or staging" (`downloads_controller.rb:54-65`). A signed-out GET of a restricted work's HTML download is generated and sent as a normal 200 file. Do not treat that 200 as a refusal. The control is upstream: do not request the download unless the work page was the work, with a download menu, rather than this login page.

Fixture: `ao3_download_restricted_signed_out.html`. Site chrome omitted, same as the 404 fixture.

### Other download redirects (no fixture)

What the snapshot guarantees is the first hop: a 302 to `work_path` (`downloads_controller.rb:39`, `:64`, `:70`, `:17`), with a flash set in the same action. The flash is a session cookie. A download client that does not replay the session will not see the flash text, so a guard must not depend on it.

The final response after that hop is not guaranteed by these lines. `WorksController` runs `check_visibility` on `show` (`works_controller.rb:20`). For a guest, a restricted work redirects again (`application_controller.rb:497-499`). A hidden work that the user may not see calls `access_denied` (`:503-507`), which for a guest redirects to the login page (`:272-276`). A visible public work then renders `works/show`. Do not document "200 HTML of the work page" as the outcome of every row below.

| Case | First hop | Flash |
| --- | --- | --- |
| Downloads disabled | `redirect_to work_path(params[:id])` (`downloads_controller.rb:37-40`) | "Sorry, downloads are currently disabled." |
| Hidden by admin | `redirect_to work_path(@work)` (`:56-65`) | "Sorry, you can't download a work that has been hidden by an admin." |
| Unrevealed | same `:56-65` | "Sorry, you can't download an unrevealed work." |
| Draft | `redirect_to work_path(@work)` (`:67-70`) | "Sorry, you can't download a draft." |
| Render failure | `redirect_to work_path(@work)` (`:15-18`) | "We were not able to render this work. Please try again in a little while or try another format." |

Today's client accepts the followed response at the transport layer. `AO3Client.downloadEPUB` calls `checkStatus` on the final response only (`AO3Client.swift:1956`). A final 200 is returned as the file. Where a later step exists, it is EPUB-specific: `ReadingQueueService.replaceEPUB` runs `EPUBDocument.inspectPackage` before replacement (`ReadingQueueService.swift:1342-1344`). An HTML body that followed a redirect has no such check today. The HTML guard rejects a final URL that is not under `/downloads/<id>/` (DESIGN.md). No fixture invents a work page. `features/works/work_download.feature` is the structural check that hidden, unrevealed and unposted works have no Download link.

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

`dl.tags` follows `Tag::VISIBLE` (`_download_preface.html.erb:13-18`). The types are Rating, ArchiveWarning, Category, Fandom, Relationship, Character, Freeform (`app/models/tag.rb:19`, `VISIBLE = TYPES - ['Media', 'Banned']`). The label is `NAME` or `NAME.pluralize` (`_download_preface.html.erb:16`, names in `config/config.yml:253-285`): Rating, Archive Warning / Archive Warnings, Category / Categories, Fandom / Fandoms, Relationship / Relationships, Character / Characters. Freeform's `NAME` is already `Additional Tags`, and `"Additional Tags".pluralize` stays `Additional Tags` (**framework:** ActiveSupport's pluralization; this commit does not override that word), so one freeform and many freeforms use the same label. `ArchiveWarning#display_name` maps through `DISPLAY_NAME_MAPPING` (`app/models/archive_warning.rb:28-29`); "Choose Not To Use Archive Warnings" displays as "Creator Chose Not To Use Archive Warnings" (`config/config.yml:254-255`). The tag's `to_param` still uses the stored name (`tag.rb:476-483`: `/` `&` `.` `?` `#` become `*s*` `*a*` `*d*` `*q*` `*h*`; spaces stay and are percent-encoded by `link_to`). Several tags in one `dd` are joined with `t("support.array.words_connector")` (`_download_preface.html.erb:17`). No `support.array.words_connector` key is in `config/locales` at this commit, so the joiner is Rails' default `", "` (**framework**, not a string this snapshot defines).

Then Language (plain name, not a link, `_download_preface.html.erb:21-23`), Series ("Part N of" a series link, `:26-29`; `Series` has no `to_param`, so the id), Collections (`:31-33`), Stats (`:35-42`). Stats are one `dd`: `Published:` is `l(first_chapter.published_at)` (`:37`). No `date.formats.default` is set in the committed locale, so the format is Rails' `%Y-%m-%d` (**framework**). If that date is before `revised_at.to_date` (`:38-40`), a WIP says `Updated:`; otherwise `Completed:`. `is_wip` is expected count nil, or expected ≠ posted count (`work.rb:836-837`). Then `Words:` with a delimiter (`:41`), then `Chapters:` via `chapter_total_display` (`works_helper.rb:229-231`, `wip_length` at `work.rb:738-739`): `posted/expected` or `posted/?`. `number_of_posted_chapters` is 0 when none are posted (`work.rb:773-782`).

Then `h1` title, `div.byline` "by" a link `rel="author"`. Pseud byline is the pseud name, or `name (login)` when they differ (`app/models/pseud.rb:156-157`, comparison is case-sensitive). URL is `https://archiveofourown.org/users/:login/pseuds/:pseud_name` (`user.rb` `to_param` is login, `pseud.rb` `to_param` is the name). Summary is `blockquote.userstuff`. Notes: a "Notes" line and the beginning notes when present; when end notes exist, "See the end of the work for more notes" (`#endnotes`) if beginning notes exist, otherwise "notes".

### Chapters (`downloads/show.html.erb`, `_download_chapter.html.erb`)

Inside `#chapters.userstuff` (`app/views/downloads/show.html.erb:3-16`). If `@chapters.size > 1` or `chaptered?` (`show.html.erb:5`, `work.rb:815-816`, `expected_number_of_chapters != 1`): one `_download_chapter` partial per posted chapter (`show.html.erb:6-8`). A 1/? WIP is `chaptered?` even with one posted chapter (`expected` is nil, and `nil != 1`), so it gets "Chapter 1" and chapter notes. Fixture `ao3_download_wip_one_chapter.html`. Drafts are excluded (`Download#chapters` is `where(posted: true)` unless `include_draft_chapters`, `download.rb:114-119`). The controller does not pass `include_draft_chapters` (`downloads_controller.rb:11`).

If `@chapters.size == 1` and the work is not `chaptered?`: a hidden `h2.toc-heading` of the work title, then `div.userstuff` of the chapter content (`show.html.erb:9-14`). No "Chapter 1", no chapter summary, no chapter notes. `features/works/work_download.feature:131-136` asserts the single-chapter file does not contain "Chapter 1". `:456-487` is the 1/? case, which does contain "Chapter 1: …".

Zero posted chapters still render the preface, an empty `#chapters`, and the afterword. The `elsif` exists so an empty list does not error (`show.html.erb:9-15`). `work_download.feature:138-155` downloads that skeleton and asserts the deleted and drafted prose are absent while the title remains. Fixture `ao3_download_no_chapters.html`. A guard that only checks the doctype, `#preface`, `#afterword` and `</html>` accepts this file.

Chapter partial: `div.meta.group`, `h2.heading` "Chapter N" or "Chapter N: Title" (`config/locales/views/en.yml` `downloads.download_chapter`). A chapter byline only when the chapter's pseuds differ and the work is not anonymous. Chapter Summary, Chapter Notes, and a link to `#endnotesN` ("more notes" if the chapter has beginning notes, otherwise "notes"). The "Chapter Notes" line is printed whenever either notes field is present. Then `div.userstuff` wrapped in `<!--chapter content-->` comments, then `div.meta#endnotesN` "Chapter End Notes" when the chapter has end notes. Those end-note divs are notes, not the next chapter.

### Afterword

Hidden `h2` "Afterword". `#endnotes` "End Notes" when the work has end notes. "Works inspired by this one" when there are approved children that are not translations. Always: "Please drop by the Archive and comment to let the creator know if you enjoyed their work!" The link is `https://archiveofourown.org/works/:id/comments/new` (`config/routes.rb:417`, work comments). The locale says "creator", and the feature asserts that (`work_download.feature:122`).

A restricted related work inside the file is "[Restricted Work]". The download is the published version and has no cookies, so even a signed-in user's file hides those titles (`downloads.download_preface.inspired_by.restricted_html` and the afterword twin).

### What the sanitizer lets through

Chapter `content` is in `FIELDS_ALLOWING_HTML`, `FIELDS_ALLOWING_CSS` and `FIELDS_ALLOWING_MEDIA_EMBEDS` (`config/config.yml:371-378`). The ARCHIVE sanitizer allows `img` with `align`, `alt`, `border`, `height`, `src`, `width` (`sanitizer_config.rb:6-27`). Protocols (`:33-38`): `a[href]` may be `ftp`, `http`, `https`, `mailto`, or `:relative`; `img[src]` may be `http` or `https` only. A relative `img[src]` is joined onto `APP_URL` (`http://www.example.org`) by `RELATIVE_IMAGE_PATH_TRANSFORMER` (`sanitizer_config.rb:62-66`). `data:` URIs are not in the protocol list, so Sanitize drops them. Class survives on content via `UserClassSanitizer` when the field allows CSS (`html_cleaner.rb:68-74`, `user_class_sanitizer.rb:30-38`); a `style` attribute is not in `ARCHIVE[:attributes]`. Embed and media sanitizers can leave an allowlisted iframe (YouTube, Vimeo, and others) or `audio` / `video` in chapter content (`html_cleaner.rb:64-67`). The HTML file does not contain image bytes. Calibre's chapter xpath, useful to a parser, is `download_writer.rb:122`: preface and afterword `h2.toc-heading`, plus `#chapters` `h2.toc-heading` and `div.meta.group h2.heading`.

`sanitize_field` returns the stored string when `sanitizer_version >= ArchiveConfig.SANITIZER_VERSION` (`lib/html_cleaner.rb:10-17`). Otherwise it sanitizes again (`:15-17`). `SANITIZER_VERSION` is 4 (`config/config.yml:334`). The download calls `sanitize_field` on chapter content (`_download_chapter.html.erb:39`, and `:13` on the single-chapter branch).

## 4. Fixtures

Built from the templates at `212662125`. Invented works (ids 900000001–900000003); no live page. Whitespace inside elements follows the templates' structure and is not a byte contract. Visible strings, element order, ids and classes are. `Words:` is the model's `word_count` for the chapter prose in that fixture, not a count of the preface.

| Fixture | What it is | Provenance |
| --- | --- | --- |
| `KudosTests/Fixtures/ao3_download_one_chapter.html` | Expected chapters 1. Hidden `h2` is the work title. No "Chapter 1", no chapter notes, no Updated/Completed (published date is not before `revised_at`). Byline `Riley (riley)` because the pseud name and the login differ in case. | `barebones.html.erb`, `downloads/show.html.erb` elsif branch, `_download_preface.html.erb`, `_download_afterword.html.erb` (no end notes) @ `212662125` |
| `KudosTests/Fixtures/ao3_download_multi_chapter.html` | Two posted chapters, chapter summary and notes, chapter end notes, work end notes. Chapter 1 link says "more notes". Chapter 2 has end notes only, so the "Chapter Notes" line is still present and the link says "notes". Preface says "more notes". Series and a collection. Two warnings and two relationships so the `", "` joiner and `*s*` / `*a*` tag URLs are in the file. Completed, 2/2. | same partials, plus `_download_chapter.html.erb` @ `212662125` |
| `KudosTests/Fixtures/ao3_download_inline_image.html` | One-chapter branch (no "Chapter 1") with a Completed line, rating Not Rated, warning display name "Creator Chose Not To Use Archive Warnings" whose href is the stored name `Choose Not To Use Archive Warnings`. One `img` with an absolute https `src`, plus alt, width and height. The bytes are not in the file. | same as the one-chapter fixture; img shape from `sanitizer_config.rb` @ `212662125` |
| `KudosTests/Fixtures/ao3_download_unknown_format.html` | 404 body. Status path is 302 to `/404`, then 404. Chrome omitted. | `errors/404.html.erb`, `errors_controller.rb`, `application_helper.rb` classes, `browser_page_title` @ `212662125` |
| `KudosTests/Fixtures/ao3_download_missing_work.html` | Same bytes as the unknown-format fixture. `Work.find` raises `RecordNotFound` (`downloads_controller.rb:43`); no `rescue_from` for it. A direct 404 with no 302 is a Rails exceptions-app inference (`config/application.rb:117`), not a line in this commit. | same 404 body @ `212662125` |
| `KudosTests/Fixtures/ao3_download_restricted_signed_out.html` | Login page for a guest opening the work, not the download. Download of that work would still be a 200 HTML file. Conditional invite/signup sentences omitted. Token is synthetic. No `utf8` input (inference from `load_defaults 8.1`). Chrome omitted. | `users/sessions/new.html.erb`, `_passwd.html.erb`, `layouts/session.html.erb`, locales under `users.sessions` @ `212662125` |
| `KudosTests/Fixtures/ao3_download_maintenance.html` | Static maintenance page. Not the live 418 page. | `public/nomaintenance.html` @ `212662125`, copied whole |
| `KudosTests/Fixtures/ao3_download_wip_one_chapter.html` | One posted chapter, expected `?`, so `chaptered?` is true and the chapter partial is used: "Chapter 1: The Lamp", chapter notes, chapter end notes, work end notes. Preface says Updated and `Chapters: 1/?`. Words: 11, the chapter prose only. | `downloads/show.html.erb` chaptered branch, `_download_chapter.html.erb`, preface and afterword @ `212662125`. Feature shape `work_download.feature:456-487` |
| `KudosTests/Fixtures/ao3_download_no_chapters.html` | Preface, empty `#chapters`, afterword. No chapter prose. `Chapters: 0/?`, Words: 0. Title remains. A marker-only guard accepts this. | `downloads/show.html.erb:3-18` (the empty branch), preface and afterword @ `212662125`. Feature `work_download.feature:138-155` |
| `KudosTests/Fixtures/ao3_download_work_menu.html` | Work page for 900000001. Actions list has Comments, Share, and all five download links. Preface title, rating, words and chapters are the minimum `parseWorkMetadata` accepts. One chapter, so no chapter redirect. Chrome omitted. | `_work_header_navigation.html.erb:3,66-74,102-118`, `works/show.html.erb:29-54`, `works/_meta.html.erb`, `works/_preface.html.erb`, `works_helper.rb:4-38`, `DOWNLOAD_FORMATS` at `config.yml:250` @ `212662125` |
| `KudosTests/Fixtures/ao3_download_work_menu_html_only.html` | Derived. The same page with the format loop given `['html']` only. A complete EPUB download tree inside `#chapters` is the authored decoy the sanitizer would keep. Not a capture of 2026-12-04. | same templates; the shorter-array mechanism is `downloads_controller_spec.rb:9-22`; decoy elements from `sanitizer_config.rb:6-15,33-38,45-52` @ `212662125` |
| `KudosTests/Fixtures/ao3_download_work_menu_unavailable.html` | Derived. The same page with the download `if` false. Comments and Share stay. The same authored EPUB tree is inside `#chapters`. No trusted `li.download`. | `_work_header_navigation.html.erb:66-74,102-110` @ `212662125` |
| `KudosTests/Fixtures/ao3_download_chapter_page.html` | Chapter page the show action redirects a chaptered work to. Work 900000002, all five download links, title Two Nights, chapters 2/2. Chapter pager omitted. | `works_controller.rb:195-204`, `chapters/show.html.erb:25-42`, the same navigation and meta @ `212662125` |
| `KudosTests/Fixtures/ao3_download_adult_interstitial.html` | Adult warning. No navigation and no download menu. Continue is `?view_adult=true`. Blurb omitted. | `works/_adult.html.erb`, `works_controller.rb:187-192`, `works.adult` in `config/locales/views/en.yml:3626-3633` @ `212662125` |

`KudosTests/Fixtures/ao3_maintenance.html` stays the live 418 capture. It is not snapshot-derived and is not a substitute for `ao3_download_maintenance.html`.

## 5. Where this disagrees with the brief

- A restricted work, signed out, is not a refusal of the download URL. The download action returns the file. The refusal is the work page's login redirect.
- There is no 418 maintenance page in this commit. The snapshot's page is `public/nomaintenance.html` (h2 "Error 503", h3 "AO3 is temporarily down for maintenance."). The h2 the app matches today is the separate live capture.
- EPUB, MOBI, PDF and AZW3 are still listed in `DOWNLOAD_FORMATS` here. "Those formats are off" is the operational fact of 2026-12-04. **Inference:** it was done by deleting entries from that array, which is what `downloads_controller_spec.rb:9-22` tests. This commit does not do it, and the pin cannot show the production edit.

## 6. Paths read, not added to the pin

`app/views/layouts/barebones.html.erb`, `app/views/works/_work_header_navigation.html.erb`, `app/views/works/show.html.erb`, `app/views/works/_meta.html.erb`, `app/views/works/_preface.html.erb`, `app/views/works/_adult.html.erb`, `app/views/works/_work_blurb.html.erb`, `app/views/chapters/show.html.erb`, `app/views/downloads/show.html.erb`, `app/views/downloads/_download_preface.html.erb`, `app/views/downloads/_download_chapter.html.erb`, `app/views/downloads/_download_afterword.html.erb`, `app/views/errors/404.html.erb`, `app/views/users/sessions/new.html.erb`, `app/views/users/sessions/_passwd.html.erb`, `app/views/layouts/session.html.erb`, `app/helpers/works_helper.rb`, `app/helpers/byline_helper.rb`, `app/helpers/application_helper.rb`, `app/models/download.rb`, `app/models/download_writer.rb`, `app/models/work.rb`, `app/models/tag.rb`, `app/models/pseud.rb`, `app/models/archive_warning.rb`, `app/models/admin_setting.rb`, `app/controllers/application_controller.rb`, `app/controllers/works_controller.rb`, `app/controllers/downloads_controller.rb`, `app/controllers/errors_controller.rb`, `app/controllers/users/sessions_controller.rb`, `lib/html_cleaner.rb`, `lib/otw_sanitize/user_class_sanitizer.rb`, `spec/controllers/downloads_controller_spec.rb`, `config/config.yml`, `config/routes.rb`, `config/application.rb`, `config/initializers/mime_types.rb`, `config/initializers/gem-plugin_config/sanitizer_config.rb`, `config/locales/views/en.yml`, `public/nomaintenance.html`, `features/works/work_download.feature`.
