#!/usr/bin/env python3
"""A made-up AO3 for the integration tests: the app's own code talks to it over HTTPS under AO3's name.

  server.py --cert leaf.pem --key leaf.key [--port 443] [--marker <word>]

Scripts/ci/run-integration.sh points AO3's names at this machine, makes a certificate the simulator trusts, and
starts this. So the app runs unchanged: its real sessions, cookies, redirects, pacing and parsers, none stubbed.

It holds the app to what AO3 does, as otwarchive's code has it, where a lenient stand-in would hide a bug:
  - a write needs the session's own authenticity token, or it is refused (422);
  - a signed-in session that comes without the cookie `user_credentials` is ended and sent to /lost_cookie;
  - signing in and commenting replace the session cookie, and the notice about a comment is only on the page fetched
    with the new cookie, so a client that drops cookies on a redirect never sees it;
  - adult works answer with a notice until asked with view_adult=true, members' works send guests to the sign-in page;
  - a second kudos is refused, and an address that isn't part of AO3 here answers 404 and is put on record.

Tests steer it under /__fake__/ (hello, reset, requests, summary, world, fail, recover, change). Only those
addresses are not AO3's. `hello` answers with the run's own marker, so a test knows it talks to this server and no other.
"""

import argparse
import collections
import datetime
import json
import re
import secrets
import socket
import ssl
import sys
import threading
import urllib.parse
from http import cookies
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

import pages
import world

SESSION = "_otwarchive_session"
CREDENTIALS = "user_credentials"  # says only that someone is signed in: its value is 1
ADULT = "view_adult"
REMEMBER = "remember_user_token"  # brings back a reader whose session is gone


class Archive:
    """All state, behind one lock: the app may send several requests at once."""

    def __init__(self):
        self.lock = threading.RLock()
        self.marker = "made-up"
        self.tally = collections.Counter()  # of the whole run: (method, address without numbers, status) -> times
        self.reset()

    def reset(self):
        with self.lock:
            self.world = world.fresh()
            self.sessions = {}  # cookie value -> {"reader", "token", "flash"}
            self.remembered = {}  # remember-me value -> reader
            self.requests = []
            self.faults = []
            self.keep_for = 600  # seconds that a guest may keep a page of search results, as on AO3

    def new_session(self, reader=None, flash=None):
        value = secrets.token_hex(24)
        self.sessions[value] = {"reader": reader, "token": secrets.token_urlsafe(32), "flash": flash}
        return value

    def change(self, what):
        """What happens on AO3 between two visits: a new chapter, a deleted work, sessions that ran out, and how long a
        page may be kept."""
        works = self.world["works"]
        if "add_chapter" in what:
            work = works[what["add_chapter"]]
            number = len(work["chapters"]) + 1
            work["chapters"].append(world.chapter(number, f"Added {number}", 22))
            work["updated"] = datetime.datetime.now(datetime.timezone.utc).strftime("%Y-%m-%d")
        elif "delete_work" in what:
            del works[what["delete_work"]]
        elif what.get("end_sessions"):
            self.sessions.clear()
            self.remembered.clear()
        elif "keep_for" in what:
            self.keep_for = int(what["keep_for"])
        else:
            raise ValueError(f"unknown change: {what}")


ARCHIVE = Archive()


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    server_version = "MadeUpArchive"
    sys_version = ""

    def log_message(self, form, *arguments):
        sys.stderr.write(f"{datetime.datetime.now():%H:%M:%S} {form % arguments}\n")

    def do_GET(self):
        self.handle_request("GET")

    def do_POST(self):
        self.handle_request("POST")

    def handle_request(self, method):
        length = int(self.headers.get("Content-Length") or 0)
        body = self.rfile.read(length)
        url = urllib.parse.urlsplit(self.path)
        self.query = {k: v[-1] for k, v in urllib.parse.parse_qs(url.query, keep_blank_values=True).items()}
        jar = cookies.SimpleCookie()
        try:
            jar.load(self.headers.get("Cookie") or "")
        except cookies.CookieError:
            pass
        self.cookies = {name: morsel.value for name, morsel in jar.items()}
        self.loses_answer = False
        self.session, self.set_cookies = None, []  # one connection may carry several requests
        with ARCHIVE.lock:
            if url.path.startswith("/__fake__/"):
                return self.control(url.path, body)
            form = dict(urllib.parse.parse_qsl(body.decode("utf-8", "replace"), keep_blank_values=True))
            self.record = {
                "method": method, "path": url.path, "query": self.query, "host": self.headers.get("Host"),
                "userAgent": self.headers.get("User-Agent"), "cookies": sorted(self.cookies),
                "form": {k: ("(hidden)" if "password" in k else v) for k, v in form.items()},
                "at": datetime.datetime.now().timestamp(), "status": 0, "signedInAs": None,
            }
            ARCHIVE.requests.append(self.record)
            try:
                if self.fault(method, url.path):
                    return None
                self.open_session()
                if self.lost_its_cookie(url.path):
                    self.replace_session(None)
                    return self.redirect("/lost_cookie")
                self.record["signedInAs"] = self.session["reader"]
                return self.route(method, url.path, form)
            finally:
                note = " " + self.record["fault"] if "fault" in self.record else " unknown" if self.record.get("unknown") else ""
                ARCHIVE.tally[method, re.sub(r"\d+", "N", url.path), f"{self.record['status']}{note}"] += 1

    # Sessions

    def open_session(self):
        """The session this cookie belongs to; a remembered reader gets a new one, everybody else a guest's."""
        value = self.cookies.get(SESSION)
        if value not in ARCHIVE.sessions:
            value = ARCHIVE.new_session(ARCHIVE.remembered.get(self.cookies.get(REMEMBER)))
            self.give_session(value)
        self.session_value = value
        self.session = ARCHIVE.sessions[value]

    def lost_its_cookie(self, path):
        """`logout_if_not_user_credentials`, which the sign-in pages and the hit counter don't have."""
        return (self.session["reader"] and CREDENTIALS not in self.cookies
                and path != "/users/login" and not path.endswith("/hit_count.json"))

    def name_reader(self):
        """`ensure_user_credentials`, after every answer."""
        if self.session["reader"] and CREDENTIALS not in self.cookies:
            self.set_cookies.append(f"{CREDENTIALS}=1; path=/; max-age=31536000")
        elif not self.session["reader"] and CREDENTIALS in self.cookies:
            self.set_cookies.append(f"{CREDENTIALS}=; path=/; max-age=0")

    def give_session(self, value):
        self.set_cookies.append(f"{SESSION}={value}; path=/; secure; HttpOnly; SameSite=Lax")

    def replace_session(self, reader, flash=None):
        """Rails writes the session anew; the old cookie never learns of the notice."""
        value = ARCHIVE.new_session(reader, flash)
        self.give_session(value)
        self.session_value, self.session = value, ARCHIVE.sessions[value]

    def right_token(self, form):
        token = form.get("authenticity_token") or self.headers.get("X-CSRF-Token")
        return token == self.session["token"]

    # Answers

    def send(self, status, body, kind="text/html; charset=utf-8", headers=()):
        data = body if isinstance(body, bytes) else body.encode()
        self.record["status"] = status
        if self.loses_answer:
            return self.hang_up()
        if self.session:
            self.name_reader()
        self.send_response(status)
        self.send_header("Content-Type", kind)
        self.send_header("Content-Length", str(len(data)))
        for cookie in self.set_cookies:
            self.send_header("Set-Cookie", cookie)
        for name, value in headers:
            self.send_header(name, value)
        self.end_headers()
        self.wfile.write(data)
        return None

    def hang_up(self):
        self.close_connection = True
        self.connection.shutdown(socket.SHUT_RDWR)

    def page(self, body, status=200, main_class="", title="Made-up Archive", cacheable=False):
        notice = self.session["flash"] or (None, None)
        self.session["flash"] = None  # a notice is shown once
        top = pages.flash(*notice) if notice[0] in ("notice", "error", "alert") else ""
        text = pages.layout(body, token=self.session["token"], reader=self.session["reader"], flash=top,
                            main_class=main_class, title=title)
        cache = f"max-age={ARCHIVE.keep_for}, public" if cacheable and not self.session["reader"] else "max-age=0, private, must-revalidate"
        self.send(status, text, headers=[("Cache-Control", cache)])

    def redirect(self, path):
        self.send(302, f'<html><body>You are being <a href="{path}">redirected</a>.</body></html>',
                  headers=[("Location", f"https://{self.headers.get('Host')}{path}")])

    def missing(self):
        self.page('<h2 class="heading">Error 404</h2><p>The page you were looking for doesn\'t exist.</p>', 404)

    def refused_token(self):
        self.send(422, "<html><body><h1>The change you wanted was rejected.</h1></body></html>")

    # Faults

    def fault(self, method, path):
        for fault in ARCHIVE.faults:
            if fault["times"] > 0 and fault.get("method", method) == method and re.search(fault["path"], path):
                fault["times"] -= 1
                break
        else:
            return False
        kind = fault["kind"]
        if kind == "slow":
            import time
            ARCHIVE.lock.release()
            time.sleep(fault["seconds"])
            ARCHIVE.lock.acquire()
            return False
        self.record["fault"] = kind
        if kind == "lose-answer":  # AO3 does what was asked, and the line goes dead before it can say so
            self.loses_answer = True
            return False
        self.record["status"] = -1
        if kind == "maintenance":
            self.send(503, pages.MAINTENANCE)
        elif kind == "rate-limit":
            self.send(429, "Retry later", "text/plain", [("Retry-After", str(fault.get("seconds", 1)))])
        elif kind == "error":
            self.send(500, "<html><body>Something went wrong.</body></html>")
        elif kind == "drop":  # the answer breaks off: half of it, then the line goes dead
            self.send_response(200)
            self.send_header("Content-Type", "application/epub+zip")
            self.send_header("Content-Length", "200000")
            self.end_headers()
            self.wfile.write(b"PK" + b"\0" * 5000)
            self.wfile.flush()
            self.hang_up()
        else:
            raise ValueError(f"unknown fault: {kind}")
        return True

    # AO3's addresses

    ROUTES = [
        ("GET", r"/", "home"),
        ("GET", r"/lost_cookie", "lost_cookie"),
        ("GET", r"/images/skins/iconsets/default/icon_user\.png", "show_icon"),
        ("GET", r"/users/login", "login_form"),
        ("POST", r"/users/login", "log_in"),
        ("GET", r"/users/(\w+)", "show_reader"),
        ("GET", r"/users/(\w+)/profile", "show_reader"),
        ("GET", r"/users/(\w+)/inbox", "show_inbox"),
        ("GET", r"/users/(\w+)/subscriptions", "show_subscriptions"),
        ("GET", r"/works/search", "search"),
        ("GET", r"/works/(\d+)", "show_work"),
        ("GET", r"/works/(\d+)/chapters/(\d+)", "show_work"),
        ("GET", r"/works/(\d+)/navigate", "navigate"),
        ("GET", r"/downloads/(\d+)/[^/]+\.epub", "download"),
        ("POST", r"/kudos\.js", "give_kudos"),
        ("POST", r"/works/(\d+)/comments", "comment"),
        ("GET", r"/token_dispenser\.json", "dispense_token"),
        ("POST", r"/works/(\d+)/hit_count\.json", "count_hit"),
    ]

    def route(self, method, path, form):
        for wanted, pattern, name in self.ROUTES:
            match = re.fullmatch(pattern, path)
            if match and wanted == method:
                arguments = [int(group) if group.isdigit() else group for group in match.groups()]
                return getattr(self, name)(*arguments, **({"form": form} if method == "POST" else {}))
        # A web view may look for the site's icon by itself; nothing of the app's asked for it.
        self.record["unknown"] = not re.match(r"/(favicon\.ico|apple-touch-icon)", path)
        return self.missing()

    def home(self):
        self.page('<h2 class="heading">A made-up archive</h2>', main_class="home")

    def lost_cookie(self):
        self.page('<h2 class="heading">Your cookie went missing</h2><p>Please sign in again.</p>', main_class="home-lost_cookie")

    def login_form(self):
        if self.session["reader"]:
            return self.redirect(f"/users/{self.session['reader']}")
        return self.page(pages.login(self.session["token"]), main_class="sessions-new")

    def log_in(self, form):
        if not self.right_token(form):
            return self.refused_token()
        name = (form.get("user[login]") or "").strip()
        reader = ARCHIVE.world["readers"].get(name)
        if reader is None or reader["password"] != form.get("user[password]"):
            return self.page(pages.login(
                self.session["token"], "The user name or password you entered is wrong in this made-up archive."
            ), main_class="sessions-create")
        self.replace_session(name, ("notice", "Signed in to the made-up archive."))
        if form.get("user[remember_me]") == "1":
            value = secrets.token_hex(20)
            ARCHIVE.remembered[value] = name
            self.set_cookies.append(f"{REMEMBER}={value}; path=/; max-age=1209600; secure; HttpOnly")
        return self.redirect("/")

    def show_icon(self):
        self.send(200, pages.ICON, "image/png", [("Cache-Control", "max-age=600, public")])

    def show_reader(self, name):
        reader = ARCHIVE.world["readers"].get(name)
        if reader is None:
            self.record["unknown"] = True  # no test asks for anybody else, so the app made this address up
            return self.missing()
        profile = self.path.partition("?")[0].endswith("/profile")
        self.page((pages.profile if profile else pages.dashboard)(name, reader["pseuds"]),
                  main_class="profile-show" if profile else "users-show")

    def show_inbox(self, name):
        self.only_for(name, pages.inbox())

    def show_subscriptions(self, name):
        self.only_for(name, pages.subscriptions())

    def only_for(self, name, body):
        if self.session["reader"] == name:
            return self.page(body)
        self.session["flash"] = ("error", "This page is only for the reader whose it is.")
        self.redirect(f"/users/{self.session['reader']}" if self.session["reader"] else "/users/login")

    def visible(self, work):
        return self.session["reader"] or not work["restricted"]

    def search(self):
        """AO3's search form: every field the app sends has to be one this understands, or it goes on record."""
        asked = {k[len("work_search["):-1]: v for k, v in self.query.items() if k.startswith("work_search[")}
        column, direction = asked.pop("sort_column", None), asked.pop("sort_direction", "desc")
        unknown = sorted(set(asked) - set(world.SEARCH_FIELDS))
        guesses = world.unknown_syntax(asked.get("query", ""))
        if column and column not in world.SORTS:
            guesses.append(f"sort_column={column}")
        if unknown or guesses:
            self.record["ignoredFields"] = unknown + guesses
        found = [w for w in ARCHIVE.world["works"].values() if self.visible(w)
                 and all(world.SEARCH_FIELDS[field](w, value) for field, value in asked.items() if field not in unknown)]
        if column in world.SORTS:
            found.sort(key=world.SORTS[column], reverse=direction == "desc")
        page = int(self.query.get("page") or 1)
        said = " ".join(asked.get(k, "") for k in ("query", "title")).strip()
        return self.page(pages.search_results(found, said, page, 3), main_class="works-search",
                         title="Search Results", cacheable=True)

    def find(self, identifier):
        work = ARCHIVE.world["works"].get(identifier)
        if work is None:
            self.missing()
        elif not self.visible(work):
            self.replace_session(None, ("error", "This work is only for signed-in readers of the made-up archive."))
            self.redirect("/users/login?restricted=true")
        else:
            return work
        return None

    def show_work(self, identifier, chapter=None):
        """Agreeing to adult content is a cookie. A work in chapters answers with its first chapter's address, which
        says nothing of the agreement, so whoever doesn't keep that cookie gets the notice there."""
        work = self.find(identifier)
        if work is None:
            return None
        if chapter is not None and not 1 <= chapter - identifier * 100 <= len(work["chapters"]):
            return self.missing()
        if self.query.get("view_adult"):
            self.set_cookies.append(f"{ADULT}=true; path=/")
        elif work["adult"] and ADULT not in self.cookies:
            return self.page(pages.adult_notice(work), main_class="works-show")
        if chapter is None and len(work["chapters"]) > 1 and not self.query.get("view_full_work"):
            return self.redirect(f"/works/{identifier}/chapters/{identifier}01")
        reader = self.session["reader"]
        pseuds = ARCHIVE.world["readers"][reader]["pseuds"] if reader else []
        notice = self.session.get("flash")
        comment_flash = pages.flash(*notice) if notice and notice[0].startswith("comment_") else ""
        return self.page(pages.work_page(
            work, token=self.session["token"], reader=reader, pseuds=pseuds,
            show_comments=self.query.get("show_comments") == "true", page=int(self.query.get("page") or 1),
            comment_flash=comment_flash,
        ), main_class="works-show", title=work["title"])

    def navigate(self, identifier):
        work = self.find(identifier)
        if work is None:
            return None
        items = "".join(
            f'<li><a href="/works/{identifier}/chapters/{identifier}{n:02}">{n}. {pages.e(c["title"])}</a>'
            f' <span class="datetime">(2026-11-{n:02})</span></li>' for n, c in enumerate(work["chapters"], 1))
        return self.page(f'<h2 class="heading">Chapter Index for <a href="/works/{identifier}">{pages.e(work["title"])}</a></h2>'
                         f'<ol class="chapter index group" role="navigation">{items}</ol>', main_class="works-navigate")

    def download(self, identifier):
        work = self.find(identifier)
        if work is None:
            return None
        return self.send(200, pages.epub(work), "application/epub+zip",
                         [("Content-Disposition", f'attachment; filename="{identifier}.epub"')])

    def give_kudos(self, form):
        if not self.right_token(form):
            return self.refused_token()
        work = ARCHIVE.world["works"].get(int(form.get("kudo[commentable_id]") or 0))
        if work is None or form.get("kudo[commentable_type]") != "Work":
            return self.send(404, "{}", "application/json")
        name = self.session["reader"]
        if name is None:
            work["guest_kudos"] += 1
        elif name in work["kudos"]:
            return self.send(422, json.dumps({"errors": {"user": ["You have already left kudos here."]}}), "application/json")
        else:
            work["kudos"].append(name)
        return self.send(201, "$j('#kudos_message').addClass('notice').text('Thank you for leaving kudos!');",
                         "text/javascript; charset=utf-8")

    def comment(self, identifier, form):
        if not self.right_token(form):
            return self.refused_token()
        work = self.find(identifier)
        if work is None:
            return None
        reader = self.session["reader"]
        own = {str(number): name for name, number in ARCHIVE.world["readers"][reader]["pseuds"]} if reader else {}
        pseud = own.get(form.get("comment[pseud_id]") or "")
        text = (form.get("comment[comment_content]") or "").strip()
        if pseud is None or not text:
            why = "Comment can't be blank." if not text else "Please enter your name and email."
            return self.page(f'<div id="error" class="error"><h4>Sorry! We couldn\'t save this comment because:</h4><ul><li>{why}</li></ul></div>')
        number = ARCHIVE.world["next_comment"]
        ARCHIVE.world["next_comment"] += 1
        work["comments"].append({"id": number, "author": reader, "pseud": pseud, "text": text, "parent": None,
                                 "at": datetime.datetime.now(datetime.timezone.utc).timestamp()})
        later = " It will appear once the work's creator has approved it." if work["moderated"] else ""
        self.replace_session(reader, ("comment_notice", "Comment created!" + later))
        return self.redirect(f"/works/{identifier}?show_comments=true&view_adult=true&view_full_work=true")

    def dispense_token(self):
        return self.send(200, json.dumps({"token": self.session["token"]}), "application/json")

    def count_hit(self, identifier, form):
        if not self.right_token(form):
            return self.refused_token()
        work = ARCHIVE.world["works"].get(identifier)
        if work is None:
            return self.send(404, "{}", "application/json")
        work["hits"] += 1
        return self.send(200, "{}", "application/json")

    # The tests' own addresses

    def control(self, path, body):
        self.record = {}
        answer = {}
        if path == "/__fake__/hello":
            answer = {"marker": ARCHIVE.marker}
        elif path == "/__fake__/reset":
            ARCHIVE.reset()
        elif path == "/__fake__/requests":
            answer = {"requests": ARCHIVE.requests}
        elif path == "/__fake__/world":
            answer = {"works": list(ARCHIVE.world["works"].values())}
        elif path == "/__fake__/summary":  # for a person to read, over the whole run
            lines = [f"{times:5} {method:4} {where} {status}\n"
                     for (method, where, status), times in sorted(ARCHIVE.tally.items(), key=lambda i: (i[0][1], i[0]))]
            return self.send(200, "".join(lines), "text/plain; charset=utf-8")
        elif path == "/__fake__/fail":
            ARCHIVE.faults.append({"times": 1, **json.loads(body)})
        elif path == "/__fake__/recover":
            ARCHIVE.faults.clear()
        elif path == "/__fake__/change":
            ARCHIVE.change(json.loads(body))
        else:
            return self.send(404, "{}", "application/json")
        return self.send(200, json.dumps(answer), "application/json")


class Server(ThreadingHTTPServer):
    daemon_threads = True
    allow_reuse_address = True
    request_queue_size = 64

    def __init__(self, address, family, context):
        self.address_family = family
        self.context = context
        super().__init__(address, Handler)

    def finish_request(self, request, client_address):
        # The handshake belongs to the connection's own thread: a slow or refused one can't hold up the others.
        request.settimeout(60)
        try:
            with self.context.wrap_socket(request, server_side=True) as secure:
                self.RequestHandlerClass(secure, client_address, self)
        except (ssl.SSLError, OSError) as error:
            sys.stderr.write(f"connection ended: {error}\n")


def serve(cert, key, port):
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
    context.load_cert_chain(cert, key)
    servers = [Server(("127.0.0.1", port), socket.AF_INET, context)]
    try:
        servers.append(Server(("::1", servers[0].server_port), socket.AF_INET6, context))
    except OSError as error:
        sys.stderr.write(f"no IPv6 here: {error}\n")
    for server in servers:
        threading.Thread(target=server.serve_forever, daemon=True).start()
    return servers


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--cert", required=True)
    parser.add_argument("--key", required=True)
    parser.add_argument("--port", type=int, default=443)
    parser.add_argument("--marker", default="made-up", help="what /__fake__/hello answers")
    options = parser.parse_args()
    ARCHIVE.marker = options.marker
    serve(options.cert, options.key, options.port)
    print(f"made-up archive on port {options.port}", flush=True)
    threading.Event().wait()
