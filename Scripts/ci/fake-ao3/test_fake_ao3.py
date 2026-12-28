"""The made-up AO3 is as strict as it says: without that, a green integration test would mean little."""

import http.client
import io
import json
import pathlib
import re
import ssl
import subprocess
import sys
import tempfile
import unittest
import urllib.parse
import zipfile

sys.path.insert(0, str(pathlib.Path(__file__).parent))
import server  # noqa: E402

NAME = "archiveofourown.org"


class Browser:
    """Keeps cookies and follows nothing by itself."""

    def __init__(self, port, trust):
        self.port, self.trust, self.jar = port, trust, {}

    def ask(self, method, path, form=None, headers=None, cookies=None):
        line = http.client.HTTPSConnection("127.0.0.1", self.port, context=self.trust, timeout=5)
        line._context.check_hostname = False
        sent = {"Host": NAME, "Cookie": "; ".join(f"{k}={v}" for k, v in (cookies or self.jar).items()), **(headers or {})}
        body = urllib.parse.urlencode(form) if form is not None else None
        if body is not None:
            sent["Content-Type"] = "application/x-www-form-urlencoded"
        line.request(method, path, body, sent)
        answer = line.getresponse()
        data = answer.read()
        for value in answer.headers.get_all("Set-Cookie") or []:
            name, _, rest = value.partition("=")
            self.jar[name] = rest.partition(";")[0]
            if "max-age=0" in rest:
                del self.jar[name]
        line.close()
        self.location, self.headers = answer.headers.get("Location"), answer.headers
        return answer.status, data if answer.headers.get("Content-Type") == "application/epub+zip" else data.decode(errors="replace")

    def token(self, page):
        return re.search(r'name="csrf-token" content="([^"]+)"', page)[1]

    def sign_in(self, name="quill_tester", password="correct horse 1!"):
        _, page = self.ask("GET", "/users/login")
        return self.ask("POST", "/users/login", {
            "authenticity_token": self.token(page), "user[login]": name, "user[password]": password,
            "user[remember_me]": "1"})


class FakeAO3(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.folder = tempfile.TemporaryDirectory()
        here = pathlib.Path(__file__).parent
        subprocess.run([str(here / "make-certificate.sh"), cls.folder.name], check=True)
        cls.servers = server.serve(f"{cls.folder.name}/leaf.pem", f"{cls.folder.name}/leaf.key", 0)
        cls.trust = ssl.create_default_context(cafile=f"{cls.folder.name}/ca.pem")
        cls.trust.check_hostname = False

    @classmethod
    def tearDownClass(cls):
        for one in cls.servers:
            one.shutdown()
            one.server_close()
        cls.folder.cleanup()

    def setUp(self):
        server.ARCHIVE.reset()
        self.browser = Browser(self.servers[0].server_port, self.trust)
        # Its own thread writes each request to stderr; keep the test output readable.
        server.Handler.log_message = lambda *_: None

    def test_the_certificate_is_good_for_ao3s_names_and_no_others(self):
        text = subprocess.run(["openssl", "x509", "-in", f"{self.folder.name}/leaf.pem", "-noout", "-text"],
                              check=True, capture_output=True, text=True).stdout
        self.assertIn("DNS:archiveofourown.org, DNS:*.archiveofourown.org", text)
        self.assertFalse(pathlib.Path(self.folder.name, "ca.key").exists())

    def test_signing_in_needs_the_right_password_and_the_right_token(self):
        status, page = self.browser.sign_in(password="wrong")
        self.assertEqual(status, 200)
        self.assertIn('class="flash error"', page)
        self.assertIn('class="logged-out"', page)
        _, page = self.browser.ask("GET", "/users/login")
        status, _ = self.browser.ask("POST", "/users/login", {
            "authenticity_token": "made up", "user[login]": "quill_tester", "user[password]": "correct horse 1!"})
        self.assertEqual(status, 422)
        status, _ = self.browser.sign_in()
        self.assertEqual((status, self.browser.location), (302, f"https://{NAME}/"))
        _, page = self.browser.ask("GET", "/")
        self.assertIn('class="logged-in"', page)
        self.assertIn('href="/users/quill_tester"', page)

    def test_a_work_in_chapters_answers_with_its_first_chapter(self):
        self.assertEqual(self.browser.ask("GET", "/works/910001")[0], 302)
        self.assertTrue(self.browser.location.endswith("/works/910001/chapters/91000101"), self.browser.location)
        self.assertIn('id="workskin"', self.browser.ask("GET", "/works/910001/chapters/91000101")[1])
        self.assertEqual(self.browser.ask("GET", "/works/910001/chapters/91000104")[0], 404)
        # Agreeing to adult content is remembered by a cookie and not by the address.
        self.assertEqual(self.browser.ask("GET", "/works/910009?view_adult=true")[0], 302)
        chapter = "/works/910009/chapters/91000901"
        self.assertTrue(self.browser.location.endswith(chapter))
        self.assertIn('id="workskin"', self.browser.ask("GET", chapter)[1])
        del self.browser.jar["view_adult"]
        self.assertIn("could have adult content", self.browser.ask("GET", chapter)[1])

    def test_passwords_never_reach_the_record(self):
        self.browser.sign_in()
        self.assertNotIn("correct horse", json.dumps(server.ARCHIVE.requests))

    def test_a_remembered_reader_survives_a_lost_session_and_not_an_ended_one(self):
        self.browser.sign_in()
        self.assertEqual(self.browser.jar["user_credentials"], "1")
        del self.browser.jar["_otwarchive_session"]
        self.assertIn("logged-in", self.browser.ask("GET", "/")[1])
        server.ARCHIVE.change({"end_sessions": True})
        self.assertIn("logged-out", self.browser.ask("GET", "/")[1])
        self.assertNotIn("user_credentials", self.browser.jar)

    def test_a_reader_has_a_page_and_keeps_the_private_ones(self):
        self.browser.sign_in()
        for path, words in (("", 'class="user home"'), ("/profile", 'class="user home profile"'),
                            ("/inbox", "My Inbox (0 comments, 0 unread)"),
                            ("/subscriptions", '<dl class="subscription index group">')):
            status, page = self.browser.ask("GET", "/users/quill_tester" + path)
            self.assertEqual((status, words in page), (200, True), path)
            self.assertNotIn("unknown", server.ARCHIVE.requests[-1])
        self.assertIn('src="/images/skins/iconsets/default/icon_user.png"', self.browser.ask("GET", "/users/quill_tester")[1])
        self.assertIn("PNG", self.browser.ask("GET", "/images/skins/iconsets/default/icon_user.png")[1])
        self.assertNotIn("unknown", server.ARCHIVE.requests[-1])
        self.assertEqual(self.browser.ask("GET", "/users/two_pens")[0], 200)
        self.assertEqual(self.browser.ask("GET", "/users/two_pens/inbox")[0], 302)
        self.assertTrue(self.browser.location.endswith("/users/quill_tester"))
        self.assertEqual(self.browser.ask("GET", "/users/nobody")[0], 404)
        self.assertTrue(server.ARCHIVE.requests[-1]["unknown"])
        guest = Browser(self.servers[0].server_port, self.trust)
        guest.ask("GET", "/users/quill_tester/subscriptions")
        self.assertTrue(guest.location.endswith("/users/login"))

    def test_only_the_remember_me_cookie_brings_a_reader_back(self):
        self.browser.sign_in()
        del self.browser.jar["_otwarchive_session"], self.browser.jar["remember_user_token"]
        self.assertIn("logged-out", self.browser.ask("GET", "/")[1])

    def test_a_session_without_its_second_cookie_is_ended(self):
        self.browser.sign_in()
        del self.browser.jar["user_credentials"], self.browser.jar["remember_user_token"]
        self.assertEqual(self.browser.ask("GET", "/works/910005")[0], 302)
        self.assertEqual(self.browser.location, f"https://{NAME}/lost_cookie")
        self.assertIn("logged-out", self.browser.ask("GET", "/lost_cookie")[1])
        self.assertFalse(server.ARCHIVE.requests[-1].get("unknown"))

    def test_search_hides_members_works_from_guests(self):
        _, page = self.browser.ask("GET", "/works/search?work_search%5Bquery%5D=lamp")
        self.assertNotIn("Lamp Guild", page)
        self.browser.sign_in()
        _, page = self.browser.ask("GET", "/works/search?work_search%5Bquery%5D=guild")
        self.assertIn("Lamp Guild", page)

    def test_search_comes_in_pages_and_can_find_nothing(self):
        _, first = self.browser.ask("GET", "/works/search?work_search%5Bquery%5D=harbour")
        _, second = self.browser.ask("GET", "/works/search?work_search%5Bquery%5D=harbour&page=2")
        self.assertIn("5 Found", first)
        self.assertEqual((first.count('role="article"'), second.count('role="article"')), (3, 2))
        self.assertNotIn(" Found", self.browser.ask("GET", "/works/search?work_search%5Bquery%5D=zeppelin")[1])

    def find(self, **fields):
        query = urllib.parse.urlencode({f"work_search[{k}]": v for k, v in fields.items()})
        page = self.browser.ask("GET", f"/works/search?{query}")[1]
        return [int(n) for n in re.findall(r'<li id="work_(\d+)"', page)]

    def test_search_answers_the_fields_of_the_form(self):
        self.assertEqual(self.find(rating_ids="13"), [910004, 910009])
        self.assertEqual(self.find(complete="F"), [910003])
        self.assertEqual(self.find(creators="saltmarsh"), [910001, 910002])
        self.assertEqual(self.find(creators="saltmarsh", excluded_tag_names="Ledgers,Tea"), [910001])
        self.assertEqual(self.find(freeform_names="ledgers, found family"), [910002])
        self.assertEqual(self.find(word_count="> 6000"), [910001])
        self.assertEqual(self.find(word_count="nonsense"), [])
        self.assertNotIn("ignoredFields", server.ARCHIVE.requests[-1])

    def test_the_update_check_asks_for_several_works_at_once(self):
        ask = "/works/search?" + urllib.parse.urlencode({
            "work_search[query]": "(id:910002 OR id:910003) AND revised_at:>=2026-12-01",
            "work_search[sort_column]": "revised_at", "work_search[sort_direction]": "desc"})
        server.ARCHIVE.change({"add_chapter": 910003})
        _, page = self.browser.ask("GET", ask)
        self.assertEqual(re.findall(r'<li id="work_(\d+)"', page), ["910003", "910002"])
        self.assertIn('<dd class="chapters">3/?</dd>', page)
        self.assertNotIn("ignoredFields", server.ARCHIVE.requests[-1])
        _, page = self.browser.ask("GET", ask.replace("2026-12-01", "2026-12-06"))
        self.assertEqual(re.findall(r'<li id="work_(\d+)"', page), ["910003"])

    def test_a_search_may_ask_for_one_rating_or_another(self):
        for query, expected in (("(rating_ids:13 OR rating_ids:9)", ["910004", "910008", "910009"]),
                                ("harbour (rating_ids:11 OR rating_ids:9)", ["910003"]),
                                ("bramblewick -rating_ids:13", ["910003", "910006"])):
            _, page = self.browser.ask("GET", "/works/search?" + urllib.parse.urlencode({"work_search[query]": query}))
            self.assertEqual(re.findall(r'<li id="work_(\d+)"', page), expected, query)
            self.assertNotIn("ignoredFields", server.ARCHIVE.requests[-1])
        self.browser.ask("GET", "/works/search?" + urllib.parse.urlencode({"work_search[query]": "tea -category_ids:21"}))
        self.assertEqual(server.ARCHIVE.requests[-1]["ignoredFields"], ["-category_ids:21"])

    def test_a_search_field_this_archive_does_not_know_goes_on_record(self):
        self.find(title="ledger", moon_phase="full")
        self.assertEqual(server.ARCHIVE.requests[-1]["ignoredFields"], ["moon_phase"])

    def test_it_says_which_run_it_belongs_to(self):
        server.ARCHIVE.marker = "run-12"
        self.assertEqual(json.loads(self.browser.ask("GET", "/__fake__/hello")[1]), {"marker": "run-12"})
        self.assertEqual(server.ARCHIVE.requests, [])

    def test_adult_and_members_works_are_kept_back(self):
        self.assertIn("could have adult content", self.browser.ask("GET", "/works/910004")[1])
        self.assertIn('id="workskin"', self.browser.ask("GET", "/works/910004?view_adult=true")[1])
        status, _ = self.browser.ask("GET", "/works/910005")
        self.assertEqual(status, 302)
        self.assertIn("/users/login", self.browser.location)
        self.assertEqual(self.browser.ask("GET", "/downloads/910005/work.epub")[0], 302)

    def test_kudos_count_once_and_need_the_token(self):
        self.browser.sign_in()
        _, page = self.browser.ask("GET", "/works/910001?view_full_work=true")
        form = {"kudo[commentable_id]": "910001", "kudo[commentable_type]": "Work"}
        self.assertEqual(self.browser.ask("POST", "/kudos.js", form)[0], 422)
        form["authenticity_token"] = self.browser.token(page)
        self.assertEqual(self.browser.ask("POST", "/kudos.js", form)[0], 201)
        status, text = self.browser.ask("POST", "/kudos.js", form)
        self.assertEqual(status, 422)
        self.assertIn("already left kudos", text)
        self.assertEqual(server.ARCHIVE.world["works"][910001]["kudos"], ["quill_tester"])

    def test_the_comment_notice_needs_the_new_cookie(self):
        self.browser.sign_in()
        _, page = self.browser.ask("GET", "/works/910001?view_full_work=true")
        before = dict(self.browser.jar)
        status, _ = self.browser.ask("POST", "/works/910001/comments", {
            "authenticity_token": self.browser.token(page), "comment[comment_content]": "Lovely tally.",
            "comment[pseud_id]": "7001"})
        self.assertEqual(status, 302)
        self.assertNotEqual(before["_otwarchive_session"], self.browser.jar["_otwarchive_session"])
        where = urllib.parse.urlsplit(self.browser.location)
        path = f"{where.path}?{where.query}"
        self.assertNotIn("comment_notice", self.browser.ask("GET", path, cookies=before)[1])
        page = self.browser.ask("GET", path)[1]
        self.assertIn("comment_notice", page)
        self.assertIn("Lovely tally.", page)
        self.assertNotIn("comment_notice", self.browser.ask("GET", path)[1])

    def test_a_comment_that_waits_for_review_is_not_in_the_thread(self):
        self.browser.sign_in()
        for work, shown in ((910002, True), (910006, False)):
            _, page = self.browser.ask("GET", f"/works/{work}?view_full_work=true")
            self.browser.ask("POST", f"/works/{work}/comments", {
                "authenticity_token": self.browser.token(page), "comment[pseud_id]": "7001",
                "comment[comment_content]": "One.\r\n\r\nTwo."})
            self.assertEqual(server.ARCHIVE.world["works"][work]["comments"][0]["author"], "quill_tester")
            _, page = self.browser.ask("GET", f"/works/{work}?show_comments=true&view_full_work=true")
            self.assertEqual("<p>One.</p><p>Two.</p>" in page, shown)

    def test_a_lost_answer_still_leaves_the_comment(self):
        self.browser.sign_in()
        _, page = self.browser.ask("GET", "/works/910001?view_full_work=true")
        server.ARCHIVE.faults.append({"method": "POST", "path": "/comments$", "kind": "lose-answer", "times": 1})
        with self.assertRaises((http.client.HTTPException, ConnectionError, ssl.SSLError)):
            self.browser.ask("POST", "/works/910001/comments", {
                "authenticity_token": self.browser.token(page), "comment[comment_content]": "Heard you.",
                "comment[pseud_id]": "7001"})
        self.assertEqual([c["text"] for c in server.ARCHIVE.world["works"][910001]["comments"]], ["Heard you."])
        page = self.browser.ask("GET", "/works/910001?show_comments=true&view_full_work=true")[1]
        self.assertIn("Heard you.", page)
        self.assertRegex(page, r'<span class="time">\d\d:\d\d[AP]M</span>')

    def test_a_comment_under_someone_elses_pseud_is_refused(self):
        self.browser.sign_in()
        _, page = self.browser.ask("GET", "/works/910001?view_full_work=true")
        _, page = self.browser.ask("POST", "/works/910001/comments", {
            "authenticity_token": self.browser.token(page), "comment[comment_content]": "Hello", "comment[pseud_id]": "7002"})
        self.assertIn('id="error"', page)
        self.assertEqual(server.ARCHIVE.world["works"][910001]["comments"], [])

    def test_the_epub_is_whole(self):
        status, data = self.browser.ask("GET", "/downloads/910001/work.epub")
        self.assertEqual(status, 200)
        with zipfile.ZipFile(io.BytesIO(data)) as book:
            self.assertEqual(book.infolist()[0].filename, "mimetype")
            self.assertIsNone(book.testzip())
            self.assertIn(b"https://archiveofourown.org/works/910001", book.read("preface.xhtml"))
            self.assertIn(b"Chapter 3, paragraph 26", book.read("chapter3.xhtml"))
            import xml.dom.minidom
            for name in book.namelist()[1:]:
                xml.dom.minidom.parseString(book.read(name))
            self.assertIn(b"<dc:subject>General Audiences</dc:subject>", book.read("content.opf"))
        self.assertEqual(self.browser.ask("GET", "/downloads/910001/work.epub")[1], data, "the same file every time")

    def test_faults_come_in_order_and_run_out(self):
        for kind in ("maintenance", "rate-limit", "error"):
            server.ARCHIVE.faults.append({"path": "^/works/", "kind": kind, "times": 1})
        got = [self.browser.ask("GET", "/works/910001?view_full_work=true")[0] for _ in range(4)]
        self.assertEqual(got, [503, 429, 500, 200])
        server.ARCHIVE.faults.append({"path": "^/works/", "kind": "error", "times": 9})
        self.browser.ask("GET", "/__fake__/recover")
        self.assertEqual(self.browser.ask("GET", "/works/910001?view_full_work=true")[0], 200)

    def test_a_dropped_download_is_short(self):
        server.ARCHIVE.faults.append({"path": "epub$", "kind": "drop", "times": 1})
        with self.assertRaises((http.client.IncompleteRead, ConnectionError, ssl.SSLError)):
            self.browser.ask("GET", "/downloads/910001/work.epub")

    def test_an_address_ao3_does_not_have_is_put_on_record(self):
        self.assertEqual(self.browser.ask("GET", "/works/910001/secret")[0], 404)
        self.assertTrue(server.ARCHIVE.requests[-1]["unknown"])
        self.assertEqual(self.browser.ask("POST", "/works/910001")[0], 404)
        self.browser.ask("GET", "/favicon.ico")
        self.assertFalse(server.ARCHIVE.requests[-1]["unknown"])

    def test_the_summary_covers_the_whole_run(self):
        server.ARCHIVE.tally.clear()
        for work in (910001, 910002):
            self.browser.ask("GET", f"/works/{work}?view_full_work=true")
        server.ARCHIVE.reset()
        self.browser.ask("GET", "/secret")
        server.ARCHIVE.faults.append({"path": "^/works/", "kind": "maintenance", "times": 1})
        self.browser.ask("GET", "/works/910001?view_full_work=true")
        self.assertEqual(self.browser.ask("GET", "/__fake__/summary")[1].splitlines(), [
            "    1 GET  /secret 404 unknown", "    2 GET  /works/N 200", "    1 GET  /works/N 503 maintenance"])

    def test_changes_between_visits(self):
        server.ARCHIVE.change({"add_chapter": 910003})
        self.assertIn('<dd class="chapters">3/?</dd>', self.browser.ask("GET", "/works/910003?view_full_work=true")[1])
        server.ARCHIVE.change({"delete_work": 910002})
        self.assertEqual(self.browser.ask("GET", "/works/910002")[0], 404)
        server.ARCHIVE.change({"keep_for": 1})
        self.browser.ask("GET", "/works/search?work_search%5Bquery%5D=tally")
        self.assertEqual(self.browser.headers["Cache-Control"], "max-age=1, public")


if __name__ == "__main__":
    unittest.main()
