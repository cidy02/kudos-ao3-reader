"""The made-up archive's pages: AO3's structure, as otwarchive's templates lay it out, with our own words."""

import datetime
import html
import io
import re
import zipfile

e = html.escape
# One grey dot, for a reader without a picture.
ICON = bytes.fromhex("89504e470d0a1a0a0000000d49484452000000010000000108000000003a7e9b55"
                     "0000000a49444154789c636800000082008177cd72b60000000049454e44ae426082")


def words(work):
    text = " ".join(chapter["html"] for chapter in work["chapters"])
    return len(text.replace("<p>", " ").replace("</p>", " ").split())


def figure(number):
    return f"{number:,}"


def tag(name, kind="works"):
    return f'<a class="tag" href="/tags/{e(name.replace("/", "*s*").replace(" ", "%20"))}/{kind}">{e(name)}</a>'


def layout(body, *, token, reader=None, flash="", main_class="", title="Archive"):
    if reader:
        state, greeting = "logged-in", f"""
    <ul id="greeting" class="user navigation actions" role="navigation">
      <li class="dropdown"><a href="/users/{e(reader)}" class="dropdown-toggle" data-toggle="dropdown">Hi, {e(reader)}!</a>
        <ul class="menu dropdown-menu">
          <li><a href="/users/{e(reader)}">My Dashboard</a></li>
          <li><a href="/users/{e(reader)}/preferences">My Preferences</a></li>
        </ul>
      </li>
      <li><a rel="nofollow" data-method="delete" href="/users/logout">Log Out</a></li>
    </ul>"""
    else:
        state, greeting = "logged-out", '<div id="login"><a id="login-dropdown" href="/users/login">Log In</a></div>'
    return f"""<!DOCTYPE html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>{e(title)}</title>
<meta name="csrf-param" content="authenticity_token">
<meta name="csrf-token" content="{e(token)}">
</head>
<body class="{state}">
<div id="outer" class="wrapper">
<div id="header" class="region"><h1 class="heading"><a href="/">Made-up Archive</a></h1>{greeting}</div>
<div id="inner" class="wrapper">
<div id="main" class="{main_class} region" role="main">
{flash}
{body}
</div></div></div>
</body></html>"""


def flash(kind, text):
    return f'<div class="flash {kind}">{e(text)}</div>' if text else ""


def login(token, error=""):
    return f"""{flash("error", error)}
<h2 class="heading">Log In</h2>
<div id="loginform">
<form class="new_user" id="new_user" action="/users/login" accept-charset="UTF-8" method="post">
<input type="hidden" name="authenticity_token" value="{e(token)}" autocomplete="off">
<dl>
<dt><label for="user_login">User name or email:</label></dt>
<dd><input type="text" name="user[login]" id="user_login"></dd>
<dt><label for="user_password">Password:</label></dt>
<dd><input type="password" name="user[password]" id="user_password"></dd>
<dt><label for="user_remember_me">Remember Me</label></dt>
<dd><input name="user[remember_me]" type="hidden" value="0"><input type="checkbox" value="1" name="user[remember_me]" id="user_remember_me"></dd>
<dt class="landmark">Submit</dt>
<dd class="submit actions"><input type="submit" name="commit" value="Log In" class="submit"></dd>
</dl></form></div>"""


def dashboard(name, pseuds):
    """What a reader who hasn't posted anything finds on their own page."""
    home = f"/users/{e(name)}"
    places = [("", "Dashboard"), ("/profile", "Profile"), ("/preferences", "Preferences"), ("/works", "Works (0)"),
              ("/series", "Series (0)"), ("/bookmarks", "Bookmarks (0)"), ("/collections", "Collections (0)"),
              ("/inbox", "Inbox (0)"), ("/subscriptions", "Subscriptions"), ("/readings", "History")]
    links = "".join(f'<li><a href="{home}{path}">{label}</a></li>' for path, label in places)
    own = "".join(f'<li><a href="{home}/pseuds/{e(pseud)}">{e(pseud)}</a></li>' for pseud, _ in pseuds)
    return f"""<div id="dashboard" class="region" role="navigation">
  <ul class="expandable secondary">{own}</ul><ul class="navigation actions">{links}</ul>
</div>
<div class="user home">
  <div class="primary header module">
    <h2 class="heading">{e(name)}</h2>
    <p class="icon"><a href="{home}"><img alt="" src="/images/skins/iconsets/default/icon_user.png"></a></p>
    <ul class="navigation actions"><li><a href="{home}/profile">Profile</a></li></ul>
  </div>
</div>"""


def profile(name, pseuds):
    own = ", ".join(f'<a href="/users/{e(name)}/pseuds/{e(pseud)}">{e(pseud)}</a>' for pseud, _ in pseuds)
    return f"""<div class="user home profile">
  <div class="primary header module"><h2 class="heading">{e(name)}</h2></div>
  <div class="wrapper"><dl class="meta">
    <dt>My pseuds:</dt><dd class="pseuds">{own}</dd>
    <dt>I joined on:</dt><dd>2026-02-03</dd>
    <dt>My user ID is:</dt><dd>{pseuds[0][1]}</dd>
  </dl></div>
</div>"""


def inbox():
    return '<h2 class="heading">My Inbox (0 comments, 0 unread)</h2>'


def subscriptions():
    return '<h2 class="heading">My Subscriptions</h2><dl class="subscription index group"></dl>'


def byline(work):
    name = e(work["author"])
    return f'<a rel="author" href="/users/{name}/pseuds/{name}">{name}</a>'


def total(work):
    return str(work["total"]) if work["total"] else "?"


def blurb(work):
    rating = work["rating"]
    warnings = "".join(f'<li class="warnings"><strong>{tag(w)}</strong></li>' for w in work["warnings"])
    kinds = "".join(
        f'<li class="{kind}">{tag(name)}</li>'
        for kind in ("relationships", "characters", "freeforms") for name in work[kind]
    )
    lock = '<img alt="(Restricted)" title="Restricted" src="/images/lockblue.png" width="15" height="15">' \
        if work["restricted"] else ""
    done = ("complete-yes", "Complete Work") if work["complete"] else ("complete-no", "Work in Progress")
    kudos = work["guest_kudos"] + len(work["kudos"])
    return f"""<li id="work_{work['id']}" class="work blurb group work-{work['id']}" role="article">
<div class="header module">
<h4 class="heading"><a href="/works/{work['id']}">{e(work['title'])}</a> by {byline(work)} {lock}</h4>
<h5 class="fandoms heading"><span class="landmark">Fandoms:</span> {', '.join(tag(f) for f in work['fandoms'])}</h5>
<ul class="required-tags">
<li><a class="help symbol question modal" href="/help/symbols-key.html"><span class="rating" title="{e(rating)}"><span class="text">{e(rating)}</span></span></a></li>
<li><a class="help symbol question modal" href="/help/symbols-key.html"><span class="warnings" title="{e(', '.join(work['warnings']))}"><span class="text">{e(', '.join(work['warnings']))}</span></span></a></li>
<li><a class="help symbol question modal" href="/help/symbols-key.html"><span class="category" title="{e(', '.join(work['categories']))}"><span class="text">{e(', '.join(work['categories']))}</span></span></a></li>
<li><a class="help symbol question modal" href="/help/symbols-key.html"><span class="{done[0]} iswip" title="{done[1]}"><span class="text">{done[1]}</span></span></a></li>
</ul>
<p class="datetime">{datetime.date.fromisoformat(work["updated"]):%d %b %Y}</p>
</div>
<h6 class="landmark heading">Tags</h6>
<ul class="tags commas">{warnings}{kinds}</ul>
<h6 class="landmark heading">Summary</h6>
<blockquote class="userstuff summary"><p>{e(work['summary'])}</p></blockquote>
<dl class="stats">
<dt class="language">Language:</dt><dd class="language" lang="en">{e(work['language'])}</dd>
<dt class="words">Words:</dt><dd class="words">{figure(words(work))}</dd>
<dt class="chapters">Chapters:</dt><dd class="chapters">{len(work['chapters'])}/{total(work)}</dd>
<dt class="comments">Comments:</dt><dd class="comments"><a href="/works/{work['id']}?show_comments=true">{len(work['comments'])}</a></dd>
<dt class="kudos">Kudos:</dt><dd class="kudos"><a href="/works/{work['id']}#kudos">{figure(kudos)}</a></dd>
<dt class="hits">Hits:</dt><dd class="hits">{figure(work['hits'])}</dd>
</dl></li>"""


def search_results(works, query, page, per_page):
    pages = max(1, -(-len(works) // per_page))
    shown = works[(page - 1) * per_page:page * per_page]
    if not works:
        listing = '<p>No results found. You may want to edit your search to make it less specific.</p>'
    else:
        listing = (
            f'<h3 class="heading">{figure(len(works))} Found <a class="help symbol question modal" '
            'href="/help/work-search-results-help.html"><span class="symbol question"><span>?</span></span></a></h3>'
            + pagination(page, pages)
            + '<h3 class="landmark heading">Works List</h3><ol class="work index group">'
            + "".join(blurb(work) for work in shown) + "</ol>"
        )
    return f"""<h2 class="heading">Search Results</h2>
<h4 class="heading">You searched for: {e(query)}</h4>
<ul class="navigation actions" role="navigation"><li><a href="/works/search?edit_search=true">Edit Your Search</a></li></ul>
{listing}"""


def pagination(page, pages):
    if pages == 1:
        return ""
    items = "".join(
        f'<li><span class="current">{n}</span></li>' if n == page
        else f'<li><a href="/works/search?page={n}">{n}</a></li>' for n in range(1, pages + 1)
    )
    before = f'<a rel="prev" href="/works/search?page={page - 1}">← Previous</a>' if page > 1 \
        else '<span class="disabled">← Previous</span>'
    after = f'<a rel="next" href="/works/search?page={page + 1}">Next →</a>' if page < pages \
        else '<span class="disabled">Next →</span>'
    return f'<ol class="pagination actions" role="navigation"><li class="previous">{before}</li>{items}<li class="next">{after}</li></ol>'


def adult_notice(work):
    return f"""<p class="caution notice">This work could have adult content. If you continue, you have agreed that you are
willing to see such content.</p>
<ul class="actions" role="navigation"><li><a href="/works/{work['id']}?view_adult=true">Yes, Continue</a></li>
<li><a href="/">No, Go Back</a></li></ul>
<ul class="works index group">{blurb(work)}</ul>"""


def meta(work):
    def row(kind, label, names):
        return "" if not names else (
            f'<dt class="{kind} tags">{label}:</dt><dd class="{kind} tags"><ul class="commas">'
            + "".join(f"<li>{tag(n)}</li>" for n in names) + "</ul></dd>"
        )
    kudos = work["guest_kudos"] + len(work["kudos"])
    status = "Completed" if work["complete"] else "Updated"
    dates = "" if len(work["chapters"]) == 1 and work["complete"] else \
        f'<dt class="status">{status}:</dt><dd class="status">{work["updated"]}</dd>'
    return f"""<dl class="work meta group">
{row("rating", "Rating", [work["rating"]])}{row("warning", "Archive Warning", work["warnings"])}
{row("category", "Category", work["categories"])}{row("fandom", "Fandom", work["fandoms"])}
{row("relationship", "Relationship", work["relationships"])}{row("character", "Character", work["characters"])}
{row("freeform", "Additional Tags", work["freeforms"])}
<dt class="language">Language:</dt><dd class="language" lang="en">{e(work["language"])}</dd>
<dt class="stats">Stats:</dt><dd class="stats"><dl class="stats">
<dt class="published">Published:</dt><dd class="published">{work["published"]}</dd>{dates}
<dt class="words">Words:</dt><dd class="words">{figure(words(work))}</dd>
<dt class="chapters">Chapters:</dt><dd class="chapters">{len(work["chapters"])}/{total(work)}</dd>
<dt class="comments">Comments:</dt><dd class="comments">{len(work["comments"])}</dd>
<dt class="kudos">Kudos:</dt><dd class="kudos">{figure(kudos)}</dd>
<dt class="hits">Hits:</dt><dd class="hits">{figure(work["hits"])}</dd></dl></dd></dl>"""


def comment_form(work, token, pseuds):
    if len(pseuds) > 1:
        control = '<select name="comment[pseud_id]" id="comment_pseud_id">' + "".join(
            f'<option value="{number}"{" selected" if i == 0 else ""}>{e(name)}</option>'
            for i, (name, number) in enumerate(pseuds)) + "</select>"
    else:
        control = f'<input type="hidden" name="comment[pseud_id]" value="{pseuds[0][1]}">'
    held = '<p class="notice">This work\'s creator reviews comments before they appear.</p>' if work["moderated"] else ""
    return f"""<div id="add_comment_placeholder"><div id="add_comment">
<div class="post comment" id="comment_form_for_{work['id']}">
<form class="new_comment" id="comment_for_{work['id']}" action="/works/{work['id']}/comments" accept-charset="UTF-8" method="post">
<input type="hidden" name="authenticity_token" value="{e(token)}">
<fieldset><legend>Post Comment</legend>{held}<h4 class="heading">Comment as {control}</h4>
<textarea name="comment[comment_content]" id="comment_content_for_{work['id']}" class="comment_form"></textarea>
<p class="submit actions"><input type="submit" name="commit" value="Comment"></p></fieldset></form></div></div></div>"""


def posted(at):
    when = datetime.datetime.fromtimestamp(at, datetime.timezone.utc)
    return (f'<span class="posted datetime"><abbr class="day" title="{when:%A}">{when:%a}</abbr> '
            f'<span class="date">{when:%d}</span> <abbr class="month" title="{when:%B}">{when:%b}</abbr> '
            f'<span class="year">{when:%Y}</span> <span class="time">{when:%I:%M%p}</span> '
            '<abbr class="timezone" title="UTC">UTC</abbr></span>')


def paragraphs(text):
    return "".join(f"<p>{e(part)}</p>" for part in re.split(r"(?:\r?\n){2,}", text))


def comments(work, page, per_page):
    # A comment that waits for the creator's review is in nobody else's thread.
    roots = [c for c in work["comments"] if c["parent"] is None and not work["moderated"]]
    shown = roots[(page - 1) * per_page:page * per_page]
    listing = "".join(
        f"""<li class="{'odd' if i % 2 else 'even'} comment group" id="comment_{c['id']}" role="article">
<h4 class="heading byline"><a href="/users/{e(c['author'])}/pseuds/{e(c['pseud'])}">{e(c['pseud'])}</a>
<span class="parent"> on Chapter 1</span> {posted(c['at'])}</h4>
<div class="icon"></div><blockquote class="userstuff">{paragraphs(c['text'])}</blockquote>
<h5 class="landmark heading">Comment Actions</h5>
<ul class="actions" id="navigation_for_comment_{c['id']}"><li><a href="/comments/{c['id']}">Thread</a></li></ul></li>"""
        for i, c in enumerate(shown)
    )
    return f'<div id="comments_placeholder"><h3 class="landmark heading">Comments</h3><ol class="thread">{listing}</ol></div>'


def work_page(work, *, token, reader, pseuds, show_comments, page, comment_flash):
    kudos_line = "".join(f'<a href="/users/{e(name)}">{e(name)}</a> ' for name in work["kudos"])
    lock = '<img alt="(Restricted)" title="Restricted" src="/images/lockblue.png">' if work["restricted"] else ""
    chapters = "".join(
        f'<div class="chapter" id="chapter-{i}"><h3 class="title">Chapter {i}: {e(c["title"])}</h3>'
        f'<div class="userstuff module" role="article">{c["html"]}</div></div>'
        for i, c in enumerate(work["chapters"], 1)
    )
    slug = "".join(c if c.isalnum() else "_" for c in work["title"])[:20]
    menu = "".join(f'<li><a href="/downloads/{work["id"]}/{slug}.{kind.lower()}?updated_at=1">{kind}</a></li>'
                   for kind in ("AZW3", "EPUB", "MOBI", "PDF", "HTML"))
    forms = ""
    if reader:
        forms = f"""<form class="new_subscription" id="new_subscription" action="/users/{e(reader)}/subscriptions" method="post">
<input type="hidden" name="authenticity_token" value="{e(token)}"><input type="hidden" name="subscription[subscribable_id]" value="{work['id']}">
<input type="hidden" name="subscription[subscribable_type]" value="Work"><input type="submit" value="Subscribe"></form>
<div id="bookmark-form"><form class="new_bookmark" action="/works/{work['id']}/bookmarks" method="post">
<input type="hidden" name="authenticity_token" value="{e(token)}"><textarea name="bookmark[bookmarker_notes]"></textarea>
<input type="hidden" name="bookmark[pseud_id]" value="{pseuds[0][1]}"><input type="submit" value="Create"></form></div>"""
    return f"""<div class="work"><ul class="work navigation actions" role="menu">
<li class="download" aria-haspopup="true"><a href="#">Download</a><ul class="expandable secondary">{menu}</ul></li></ul>
<div class="wrapper">{meta(work)}</div>
<div id="workskin"><div class="preface group"><h2 class="title heading">{e(work['title'])} {lock}</h2>
<h3 class="byline heading">{byline(work)}</h3>
<div class="summary module"><h3 class="heading">Summary:</h3><blockquote class="userstuff"><p>{e(work['summary'])}</p></blockquote></div></div>
<div id="chapters" role="article">{chapters}</div></div></div>
{forms}
<div id="feedback" class="feedback"><h3 class="landmark heading">Actions</h3>
<form id="new_kudo" class="new_kudo" action="/kudos" method="post"><input type="hidden" name="authenticity_token" value="{e(token)}">
<input type="hidden" name="kudo[commentable_id]" value="{work['id']}"><input type="submit" value="Kudos ♥" id="kudo_submit"></form>
<div id="kudos"><p class="kudos">{kudos_line}and {work['guest_kudos']} guests left kudos on this work!</p></div>
{comment_flash}{comment_form(work, token, pseuds) if reader else ''}
{comments(work, page, 20) if show_comments else ''}</div>"""


def epub(work):
    """The file AO3 makes: a preface with the work's tags, one file per chapter, an afterword."""
    head = '<?xml version="1.0" encoding="utf-8"?>\n<html xmlns="http://www.w3.org/1999/xhtml"><head><title>{}</title></head><body class="calibre">{}</body></html>'
    url = f"https://archiveofourown.org/works/{work['id']}"

    def row(label, names):
        return f'<dt class="calibre1">{label}:</dt><dd>{", ".join(tag(n) for n in names)}</dd>' if names else ""

    status = f'{"Completed" if work["complete"] else "Updated"}: {work["updated"]}\n' if len(work["chapters"]) > 1 else ""
    preface = f"""<div id="preface"><h2 class="toc-heading">Preface</h2>
<p class="message"><b>{e(work['title'])}</b><br/>Posted originally on the Made-up Archive at <a href="{url}">{url}</a>.</p>
<div class="meta"><dl class="tags">{row("Rating", [work["rating"]])}{row("Archive Warning", work["warnings"])}
{row("Category", work["categories"])}{row("Fandom", work["fandoms"])}{row("Relationship", work["relationships"])}
{row("Character", work["characters"])}{row("Additional Tags", work["freeforms"])}
<dt>Language:</dt><dd>{e(work["language"])}</dd>
<dt>Stats:</dt><dd>Published: {work["published"]} {status}Words: {figure(words(work))} Chapters: {len(work["chapters"])}/{total(work)}</dd></dl>
<h1>{e(work['title'])}</h1><div class="byline">by <a rel="author" href="https://archiveofourown.org/users/{e(work['author'])}/pseuds/{e(work['author'])}">{e(work['author'])}</a></div>
<p>Summary</p><blockquote class="userstuff"><p>{e(work['summary'])}</p></blockquote></div></div>"""
    files = [("preface", "Preface", preface)]
    for number, part in enumerate(work["chapters"], 1):
        name = f"Chapter {number}: {part['title']}"
        files.append((f"chapter{number}", name,
                      f'<div id="chapters"><div class="meta group"><h2 class="toc-heading">{e(name)}</h2></div>'
                      f'<div class="userstuff">{part["html"]}</div></div>'))
    files.append(("afterword", "Afterword", '<div id="afterword"><h2 class="toc-heading">Afterword</h2>'
                  f'<p class="message">Please <a href="{url}/comments/new">drop by the archive and comment</a>.</p></div>'))
    manifest = "".join(f'<item id="{i}" href="{i}.xhtml" media-type="application/xhtml+xml"/>' for i, _, _ in files)
    spine = "".join(f'<itemref idref="{i}"/>' for i, _, _ in files)
    points = "".join(f'<navPoint id="n{n}" playOrder="{n}"><navLabel><text>{e(t)}</text></navLabel><content src="{i}.xhtml"/></navPoint>'
                     for n, (i, t, _) in enumerate(files, 1))
    # Every tag of the work, the rating too: that's where the app learns it.
    tags = [work["rating"], *(t for kind in ("warnings", "categories", "fandoms", "relationships", "characters", "freeforms")
                              for t in work[kind])]
    subjects = "".join(f"<dc:subject>{e(t)}</dc:subject>" for t in tags)
    package = f"""<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/" xmlns:opf="http://www.idpf.org/2007/opf">
<dc:identifier id="uid">made-up-{work['id']}</dc:identifier><dc:title>{e(work['title'])}</dc:title>
<dc:creator opf:role="aut">{e(work['author'])}</dc:creator><dc:language>en</dc:language>
<dc:publisher>Made-up Archive</dc:publisher><dc:description>&lt;p&gt;{e(e(work['summary']))}&lt;/p&gt;</dc:description>
{subjects}</metadata>
<manifest><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>{manifest}</manifest>
<spine toc="ncx">{spine}</spine></package>"""
    ncx = f"""<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head><meta name="dtb:uid" content="made-up-{work['id']}"/></head>
<docTitle><text>{e(work['title'])}</text></docTitle><navMap>{points}</navMap></ncx>"""
    container = """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>
<rootfile full-path="content.opf" media-type="application/oebps-package+xml"/></rootfiles></container>"""
    out = io.BytesIO()
    with zipfile.ZipFile(out, "w") as archive:
        archive.writestr(zipfile.ZipInfo("mimetype"), "application/epub+zip", zipfile.ZIP_STORED)
        for name, text in [("META-INF/container.xml", container), ("content.opf", package), ("toc.ncx", ncx)] + [
            (f"{i}.xhtml", head.format(e(t), body)) for i, t, body in files
        ]:
            # The date is fixed, because AO3 keeps the file it made until the work changes.
            archive.writestr(zipfile.ZipInfo(name), text, zipfile.ZIP_DEFLATED)
    return out.getvalue()


MAINTENANCE = """<!DOCTYPE html><html><head><title>Request temporarily denied.</title></head><body>
<h2>The archive is down for maintenance.</h2><p>Made up for a test.</p></body></html>"""
