"""The scripts that decide whether a run is green, on runs that must not be.

    python3 -m unittest discover -s Scripts/ci/tests
"""

import contextlib
import io
import json
import os
import pathlib
import plistlib
import struct
import subprocess
import sys
import tempfile
import unittest
import zipfile
from unittest import mock

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE.parent))
sys.dont_write_bytecode = True

import attempts  # noqa: E402
import check_ipa  # noqa: E402
import compiler_warnings  # noqa: E402
import gate  # noqa: E402
import plan  # noqa: E402
import results  # noqa: E402
import test_list  # noqa: E402

COMMIT = "c" * 40


def run(function, *arguments):
    """What a command answered and said."""
    said = io.StringIO()
    with contextlib.redirect_stdout(said), contextlib.redirect_stderr(said):
        answer = function(*arguments)
    return answer, said.getvalue()


class Folder(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = pathlib.Path(folder.name)

    def write(self, name, content):
        path = self.folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(content if isinstance(content, str) else json.dumps(content))
        return str(path)


def case(name, result="Passed", *children):
    return {"nodeType": "Test Case", "nodeIdentifier": name, "name": name, "result": result,
            "durationInSeconds": 0.5, "children": list(children)}


def bundle(*cases, name="KudosTests"):
    return {"testNodes": [{"nodeType": "Test Plan", "children": [
        {"nodeType": "Unit test bundle", "name": name, "children": [
            {"nodeType": "Test Suite", "name": "S", "children": list(cases)}]}]}]}


class Collecting(Folder):
    def collect(self, document, log="", exit_code=0):
        arguments = results.argparse.Namespace(
            job="1", commit=COMMIT, tests=self.write("tests.json", document), log=self.write("x.log", log),
            exit=exit_code, listed=None, out=str(self.folder / "results-1.json"), crash_reports=str(self.folder))
        return run(results.collect, arguments)

    def test_all_passed(self):
        self.assertEqual(self.collect(bundle(case("S/a()"), case("S/b()")))[0], 0)

    def test_a_failure_with_its_reason(self):
        failure = {"nodeType": "Failure Message", "name": "Expectation failed: 1 == 2"}
        answer, said = self.collect(bundle(case("S/a()"), case("S/b()", "Failed", failure)), exit_code=65)
        self.assertEqual(answer, 1)
        self.assertIn("KudosTests/S/b(): Failed. Expectation failed: 1 == 2", said)

    def test_a_failure_that_xcode_ends_well_with(self):
        self.assertEqual(self.collect(bundle(case("S/b()", "Failed")))[0], 1)

    def test_an_answer_nobody_knows_counts_as_failed(self):
        self.assertEqual(self.collect(bundle(case("S/b()", "Mixed")))[0], 1)

    def test_passed_only_the_second_time(self):
        self.assertEqual(self.collect(bundle(case("S/b()", "Failed"), case("S/b()")))[0], 1)
        self.assertEqual(self.collect(bundle(case("S/b()"), case("S/b()", "Failed")))[0], 1)
        self.assertEqual(self.collect(bundle(case("S/b()", "Skipped"), case("S/b()", "Failed")))[0], 1)

    def test_nothing_ran(self):
        self.assertEqual(self.collect(bundle())[0], 1)
        self.assertEqual(self.collect({})[0], 1)

    def test_the_process_died(self):
        log = "Restarting after unexpected exit, crash, or test timeout in S/b(); summary will include totals"
        self.assertEqual(self.collect(bundle(case("S/a()")), log)[0], 1)
        report = {"exception": {"type": "EXC_BREAKPOINT"}, "asi": {"libswiftCore.dylib": ["Kudos/A.swift:7: Fatal error"]},
                  "usedImages": [{"name": "Kudos"}, {}], "faultingThread": 1, "threads": [{"frames": []}, {"frames": [
                      {"imageIndex": 0, "symbol": "a()"}, {"imageIndex": 1, "imageOffset": 255}, {"imageIndex": 9}]}]}
        self.write("Kudos-1.ips", '{"app_name": "Kudos"}\n' + json.dumps(report))
        self.write("Kudos-2.ips", "cut short")
        self.write("Kudos-3.ips", "{}\n" + "[" * 100_000)
        self.write("Other-1.ips", "{}\n{}")
        (self.folder / "Kudos-4.ips").mkdir()
        (self.folder / "Kudos-5.ips").symlink_to(self.folder / "gone")
        answer, said = self.collect(bundle(case("S/a()")), log + "\n::warning::Fatal error: planted ##[debug] by B::b()")
        self.assertEqual(answer, 1)
        self.assertIn("Kudos-1.ips: EXC_BREAKPOINT. Kudos/A.swift:7: Fatal error\n    Kudos  a()\n    ?  0xff\n    ?  0x0\n", said)
        self.assertIn("Kudos-2.ips can't be read", said)
        self.assertIn("Kudos-3.ips can't be read", said)
        self.assertIn("\n warning::Fatal error: planted  debug] by B::b()\n", said)
        self.assertNotIn("Other", said)

    def test_the_newest_crashes_are_told(self):
        for age in range(5):
            os.utime(self.write(f"Kudos-{age}.ips", "cut short"), (1e9 - age, 1e9 - age))
        said = self.collect(bundle(case("S/a()")), "Test crashed")[1]
        self.assertEqual([age for age in range(5) if f"Kudos-{age}.ips" in said], [0, 1, 2])

    def test_xcodebuild_failed_and_no_test_did(self):
        self.assertEqual(self.collect(bundle(case("S/a()")), exit_code=70)[0], 1)


class Verifying(Folder):
    TESTS = {f"KudosTests/S/{name}()": {"result": "Passed", "seconds": 1} for name in "abc"}

    def setUp(self):
        super().setUp()
        self.reports = {
            "rest": self.report("rest", ["KudosTests/S/a()", "KudosTests/S/b()"], listed=sorted(self.TESTS)),
            "1": self.report("1", ["KudosTests/S/c()"]),
        }
        self.list, self.skips = "\n".join(self.TESTS), ""

    def report(self, job, names, **more):
        return {"job": job, "commit": COMMIT, "xcodebuild": 0, "crashes": [],
                "tests": {name: dict(self.TESTS[name]) for name in names}, **more}

    def verify(self):
        for job, report in self.reports.items():
            self.write(f"reports/{job}/results-{job}.json", report)
        return run(results.verify, results.argparse.Namespace(
            reports=str(self.folder / "reports"), jobs=["rest", "1"], commit=COMMIT, summary=None,
            list=self.write("tests.txt", self.list), skips=self.write("skips.txt", self.skips)))

    def refuses(self, words):
        answer, said = self.verify()
        self.assertEqual(answer, 1, said)
        self.assertIn(words, said)

    def test_everything_ran(self):
        answer, said = self.verify()
        self.assertEqual(answer, 0, said)
        self.assertIn("3 tests exist (3 should), 3 ran: 3 passed", said)

    def test_a_share_is_missing(self):
        del self.reports["1"]
        self.refuses("the job 1 left no results")

    def test_a_test_never_ran(self):
        del self.reports["rest"]["tests"]["KudosTests/S/b()"]
        self.refuses("never ran: KudosTests/S/b()")

    def test_a_test_disappeared(self):
        self.list += "\nKudosTests/S/d()"
        self.refuses("KudosTests/S/d() is in")

    def test_one_disappeared_and_another_came(self):
        self.list = self.list.replace("S/b()", "S/d()")
        self.refuses("KudosTests/S/d() is in")
        self.refuses("KudosTests/S/b() isn't in")

    def test_a_test_that_ci_does_not_build(self):
        self.list += "\nKudosTests/S/d()  only for the Mac"
        self.assertEqual(self.verify()[0], 0)
        self.list = self.list.replace("S/c()", "S/c()  only for the Mac")
        self.refuses("KudosTests/S/c() is built now")

    def test_a_skip_nobody_allowed(self):
        self.reports["1"]["tests"]["KudosTests/S/c()"]["result"] = "Skipped"
        self.refuses("skipped without being allowed to: KudosTests/S/c()")
        self.skips = "KudosTests/S/c()  needs a file that only the owner has\n"
        self.assertEqual(self.verify()[0], 0)

    def test_a_known_issue_needs_a_reason_too(self):
        self.reports["1"]["tests"]["KudosTests/S/c()"]["result"] = "Expected Failure"
        self.refuses("failed as a known issue without being allowed to: KudosTests/S/c()")
        self.skips = "KudosTests/S/c()  known issue: the simulator can't do it\n"
        self.assertEqual(self.verify()[0], 0)
        self.reports["1"]["tests"]["KudosTests/S/c()"]["result"] = "Skipped"
        self.refuses("skipped without being allowed to: KudosTests/S/c()")
        self.reports["1"]["tests"]["KudosTests/S/c()"]["result"] = "Expected Failure"
        self.skips = "KudosTests/S/c()  needs a file that only the owner has\n"
        self.refuses("failed as a known issue without being allowed to: KudosTests/S/c()")

    def test_a_skip_that_is_no_longer_needed(self):
        self.skips = "KudosTests/S/c()  was slow\n"
        self.refuses("KudosTests/S/c() passes now")

    def test_a_skip_that_is_allowed_for_a_test_that_is_gone(self):
        self.skips = "KudosTests/S/z()  was slow\n"
        self.refuses("names a test that doesn't exist")

    def test_a_skip_needs_a_reason(self):
        self.skips = "KudosTests/S/c()\n"
        with self.assertRaises(SystemExit):
            self.verify()

    def test_a_failure(self):
        self.reports["1"]["tests"]["KudosTests/S/c()"]["result"] = "Failed"
        self.refuses("Failed: KudosTests/S/c()")

    def test_another_commit(self):
        self.reports["1"]["commit"] = "d" * 40
        self.refuses("1 tested ddd")

    def test_a_crash_and_a_bad_end(self):
        self.reports["1"]["crashes"] = ["Restarting after unexpected exit"]
        self.refuses("the test process stopped")
        self.reports["1"].update(crashes=[], xcodebuild=65)
        self.refuses("xcodebuild ended with 65")

    def test_nobody_listed_the_tests(self):
        del self.reports["rest"]["listed"]
        self.refuses("no job listed the tests that exist")

    def test_a_list_that_says_nothing(self):
        for text in ("", "# only this", "KudosTests/S/a()\nKudosTests/S/a()"):
            self.list = text
            with self.assertRaises(SystemExit):
                self.verify()


class TheListOfTests(Folder):
    SOURCE = """
import Testing
extension Together { @Suite("A { name") struct Some {
    /* @Test func inAComment() {} /* and } */ */
    @Test func plain() { let brace = "}\\("{" + "x")"; func inside(_ a: Int) {} }
    @Test(arguments: [1, 2].map { $0 * 2 }) @MainActor
    func values(_ one: Int, by scale: (Int, Int) -> Int = { $0 * $1 }) async throws {}
    func helper() { #expect(text.contains(/["{]/)) }
#if WHO_KNOWS
    @MainActor @Test(.disabled("}")) func behind() {}
#endif
} }
@Test func `on its own`() {}
final class Older: XCTestCase { func testOne() { let raw = #""}"#; _ = raw }; func helper() {} }
struct NotOlder { func testNothing() {} }
"""
    NAMES = ["Older/testOne()", "Together/Some/behind()", "Together/Some/plain()", "Together/Some/values(_:by:)",
             "`on its own`()"]

    def setUp(self):
        super().setUp()
        self.write("KudosTests/Some.swift", self.SOURCE)
        self.write("KudosUITests/Screen.swift", "class Screen: XCTestCase { func testEvening() throws {} }")
        self.write("Scripts/ci/x", "")
        self.names = [f"KudosTests/{name}" for name in self.NAMES] + ["KudosUITests/Screen/testEvening()"]

    def ask(self, command):
        return run(test_list.main, [command], self.folder)

    def test_every_test_is_found(self):
        self.assertEqual(sorted(test_list.in_source(self.folder)), self.names)

    def test_write_then_check(self):
        self.assertEqual(self.ask("write")[0], 0)
        self.assertEqual(self.ask("check"), (0, "6 tests, all in Scripts/ci/tests.txt\n"))
        path = self.folder / "Scripts/ci/tests.txt"
        path.write_text(path.read_text().replace("behind()", "behind()  nobody knows"))
        self.assertEqual(self.ask("write")[0], 0)
        self.assertIn("behind()  nobody knows\n", path.read_text())

    def test_one_goes_and_another_comes(self):
        self.ask("write")
        self.write("KudosTests/Some.swift", self.SOURCE.replace("plain", "other"))
        answer, said = self.ask("check")
        self.assertEqual(answer, 1)
        self.assertIn("KudosTests/Some.swift:5: KudosTests/Together/Some/other() isn't in", said)
        self.assertIn("names a test that is gone: KudosTests/Together/Some/plain()", said)

    def find(self, source, more="class Base: XCTestCase {}\nclass Between: Base {}"):
        self.write("KudosTests/Some.swift", source)
        self.write("KudosTests/More.swift", more)
        return sorted(name.removeprefix("KudosTests/") for name in test_list.in_source(self.folder)
                      if name.startswith("KudosTests/"))

    def test_unusual_swift(self):
        for source, name in (
            ("@Test(arguments: x) func a(_ w: Dictionary<String, Int>, by n:String) {}", "a(_:by:)"),
            ("@Test func a(@Some(1, 2) x: Int = b < c ? 1 : 2, `in` y: @escaping (Int, Int) -> Void) {}", "a(x:in:)"),
            ("@Test func a<T: Some>(_ t: T) where T: Other {}", "a(_:)"),
            ("struct `My suite` { @Test func `default`() {} }", "`My suite`/default()"),
            ("extension A.B where C == D { @Test func a() { let r = #/\n \" { /#; _ = r } }", "A/B/a()"),
            ("struct S {\n#if X\n @Test func a() { if a {\n#else\n @Test func a() { if b {\n#endif\n} } }", "S/a()"),
            ("#if X\nstruct S: P {\n#elseif Y\nstruct S: Q {\n#else\nstruct S {\n#endif\n@Test func a() {} }", "S/a()"),
            ("import struct Foundation.URL\nstruct S { @Test func a() {} }", "S/a()"),
            ("import  struct Foundation.URL\nimport\tclass B.C\nstruct S { @Test func a() {} }", "S/a()"),
            ("struct S { static let k = Kind.class\n static let n = 1\n @Test func a() {} }", "S/a()"),
            ("struct S { @Test func `says \"hi\" // {`() {} }", "S/`says \"hi\" // {`()"),
            ("extension A { struct `v1.2 import` { @Test func a() {} } }", "A/`v1.2 import`/a()"),
        ):
            self.assertEqual(self.find(source), [name], source)

    def test_the_older_kind_of_test(self):
        for source in ("class C: XCTestCase { func testA() {} }", "final class C: Between { func testA() {} }",
                       "class C: Between {}\nextension C { func testA() async throws {}; func testHelper(_ a: Int) {} }"):
            self.assertEqual(self.find(source), ["C/testA()"], source)
        for source in ("class C: Other { func testA() {} }", "class C: Other<Base> { func testA() {} }",
                       "class C: Base { private func testA() {}; static func testB() {}; class func testC() {} }",
                       "class C: Base { fileprivate final func testA() {} }"):
            self.assertEqual(self.find(source), [], source)
        self.assertEqual(self.find("class `My tests`: Base { private var a: Int?\n func testA() {} }"), ["`My tests`/testA()"])
        self.assertEqual(self.find("class C: Outer.Base { func testA() {} }", "extension Outer { class Base: XCTestCase {} }"),
                         ["C/testA()"])
        self.assertEqual(self.find("#if X\nclass C: Between {\n#else\nclass C: Other {\n#endif\n}",
                                   "class Base: XCTestCase { func testA() {} }\nclass Between: Base {}\nclass Other: Base {}"),
                         ["Base/testA()", "Between/testA()", "C/testA()", "Other/testA()"])
        self.assertEqual(self.find("class C: Between { func testB() {} }\nextension Base { func testA() {} }"),
                         ["Base/testA()", "Between/testA()", "C/testA()", "C/testB()"])

    def test_two_tests_with_one_name(self):
        for source in ("struct S { @Test func a(_ x: Int) {}; @Test func a(_ x: String) {} }",
                       "@Test func a() {}\n#if X\n@Test func a() {}\n#endif"):
            with self.assertRaises(SystemExit) as stop:
                self.find(source)
            self.assertIn("another name", str(stop.exception))
        with self.assertRaises(SystemExit):  # two files, so two different #ifs, though both stand first in theirs
            self.find("#if X\n@Test func a(_ x: Int) {}\n#endif", "#if Y\n#else\n@Test func a(_ x: String) {}\n#endif")

    def test_a_file_that_makes_no_sense(self):
        for text in ("struct A {", "}", '"abc', "/* never ends", "#endif"):
            self.write("KudosTests/Some.swift", text)
            with self.assertRaises(SystemExit):
                self.ask("check")


class Judging(unittest.TestCase):
    JOBS = gate.ALWAYS + [name for names in gate.PLANNED.values() for name in names]

    def judge(self, plan_says=None, **changed):
        needs = {name: {"result": "success", "outputs": {}} for name in self.JOBS}
        needs["plan"]["outputs"] = plan_says or {group: "true" for group in gate.PLANNED}
        for name, result in changed.items():
            needs[name.replace("_", "-")]["result"] = result
        return gate.judge(needs)[0]

    def test_all_good(self):
        self.assertEqual(self.judge(), [])

    def test_any_job_that_did_not_succeed(self):
        for name in self.JOBS:
            for result in ("failure", "cancelled", "skipped", ""):
                self.assertNotEqual(self.judge(**{name.replace("-", "_"): result}), [], f"{name} {result}")

    def test_skipped_only_as_planned(self):
        quiet = {"mac": "false", "release": "false", "android": "false"}
        skipped = {name.replace("-", "_"): "skipped" for names in gate.PLANNED.values() for name in names}
        self.assertEqual(self.judge(quiet, **skipped), [])
        self.assertNotEqual(self.judge(quiet, **{**skipped, "test": "failure"}), [])
        self.assertNotEqual(self.judge(quiet, checks="skipped"), [])

    def test_a_plan_that_says_nothing(self):
        self.assertNotEqual(self.judge({"mac": "", "release": "", "android": ""}), [])
        self.assertNotEqual(self.judge({"release": "false", "android": "false"}, test="skipped"), [])

    def test_a_job_that_is_gone_or_unknown(self):
        needs = {name: {"result": "success"} for name in self.JOBS if name != "test"}
        needs["plan"]["outputs"] = {group: "true" for group in gate.PLANNED}
        self.assertIn("test: missing", gate.judge(needs)[0])
        self.assertNotEqual(gate.judge({**needs, "test": {"result": "success"}, "new": {"result": "success"}})[0], [])
        self.assertNotEqual(gate.judge({})[0], [])

    def test_the_workflow_waits_for_every_job(self):
        """`needs` of the last job names each job of ci.yml, except the one that comes after it."""
        text = (HERE.parents[2] / ".github/workflows/ci.yml").read_text()
        body = text.split("\njobs:\n", 1)[1]
        jobs = set(gate.re.findall(r"(?m)^  ([a-z][a-z-]*):$", body))
        self.assertEqual(jobs - {"passed", "deliver"}, set(self.JOBS))
        waited = gate.re.search(r"(?ms)^  passed:\n.*?^    needs: \[(.*?)\]", body)[1]
        self.assertEqual({name.strip() for name in waited.replace("\n", " ").split(",")}, set(self.JOBS))


class EarlierAttempts(unittest.TestCase):
    def test_only_a_job_that_ran_and_failed_counts(self):
        def job(name, conclusion, *steps):
            return {"name": name, "conclusion": conclusion, "run_attempt": 1,
                    "steps": [{"name": step, "conclusion": "failure"} for step in steps]}
        jobs = [job("Tests (1)", "cancelled"), job("Tests (rest)", "failure", "Run the tests", "Keep"), job("Build", "success"),
                job("CI passed", "failure", "Every job that had to run did"), {**job("Android", "skipped"), "steps": None}]
        hung = {"name": "Integration", "conclusion": "cancelled", "run_attempt": 2,
                "steps": [{"name": "Set up", "conclusion": "success"}, {"name": "Run the tests", "conclusion": "cancelled"}]}
        self.assertEqual(list(attempts.failures([*jobs, hung])), [
            'attempt 1: Tests (rest) failed at "Run the tests", "Keep"',
            'attempt 2: Integration was stopped in "Run the tests"'])

    def test_it_never_fails_the_run(self):
        for answer in (FileNotFoundError(), subprocess.TimeoutExpired("gh", 60), mock.Mock(stdout='{"jobs": null}')):
            with mock.patch.dict(os.environ, {"GITHUB_REPOSITORY": "a/b", "GITHUB_RUN_ID": "1", "GITHUB_RUN_ATTEMPT": "2"}), \
                    mock.patch.object(attempts.subprocess, "run", side_effect=[answer]):
                code, said = run(attempts.main)
            self.assertEqual(code, 0)
            self.assertIn("can't be read", said)
            self.assertNotIn("No earlier attempt", said)


class Planning(Folder):
    def test_what_changed_paths_need(self):
        self.assertEqual(plan.decide(["TASKS.md", "docs/CI.md", "Design/a.html"]), (False, False))
        self.assertEqual(plan.decide(["android/app/src/main/A.kt"]), (False, True))
        self.assertEqual(plan.decide(["android/app/src/test/resources/cross-platform/a.json"]), (True, True))
        for path in ("kudos-ao3-reader/A.swift", "KudosTests/notes.md", "Scripts/ci/gate.py", "docs/tool.py",
                     ".github/workflows/ci.yml", "kudos-ao3-reader/Legal/ThirdPartyNotices.txt", "new-folder/a"):
            self.assertTrue(plan.decide([path])[0], path)

    def git(self, *arguments):
        return subprocess.run(["git", "-C", str(self.folder), "-c", "user.name=T", "-c", "user.email=t@example.com",
                               "-c", "commit.gpgsign=false", *arguments],
                              check=True, capture_output=True, text=True).stdout.strip()

    def commit(self, *paths):
        for path in paths:
            self.write(path, path + str(self.count))
        self.count += 1
        self.git("add", "-A")
        self.git("commit", "-qm", " ".join(paths))
        return self.git("rev-parse", "HEAD")

    def setUp(self):
        super().setUp()
        self.count = 0
        self.asked, self.newest, self.on_branch, self.their_branch = [], 100, False, None
        self.git("init", "-q", "-b", "main")

    def plan(self, green, event="push", ref="refs/heads/claude/work-ci", base=""):
        """Runs the whole script in a repository of its own, with these commits as the ones that passed."""
        def answer(*command):
            if command[0] != "gh":
                return subprocess.run(command, check=True, capture_output=True, text=True, cwd=self.folder).stdout
            if green is None:
                raise subprocess.CalledProcessError(1, command)
            self.asked.append(command[2])
            if "/workflows/" in command[2]:
                only = command[2].split("per_page=100")[1]
                return json.dumps({"workflow_runs": [
                    {"id": i, "head_sha": sha, **({"head_branch": self.their_branch} if self.their_branch else {})}
                    for i, (sha, _) in enumerate(green)
                    if not only or only == f"&head_sha={sha}" or (self.on_branch and only.startswith("&branch="))
                ][:None if only else self.newest]})
            jobs = green[int(command[2].split("/runs/")[1].split("/")[0])][1]
            return json.dumps({"jobs": [{"name": n.removesuffix("!"), "conclusion": "failure" if n.endswith("!") else
                                         "success"} for n in jobs]})
        out = self.folder.parent / f"{self.folder.name}.out"
        self.addCleanup(lambda: out.unlink(missing_ok=True))
        out.write_text("")
        with mock.patch.object(plan, "sh", answer), mock.patch.dict(os.environ, {
                "GITHUB_EVENT_NAME": event, "GITHUB_REPOSITORY": "a/b", "GITHUB_REF": ref, "GITHUB_BASE_REF": base,
                "GITHUB_OUTPUT": str(out)}):
            run(plan.main)
        said = dict(line.split("=") for line in out.read_text().split())
        self.also = {name: said.pop(name) for name in ("linux_only", "tested")}
        return said

    PASSED = ["CI passed", "Build for iPhone"]
    HANDED_OUT = [*PASSED, "Release builds", "Installable build"]
    REDESIGN = "refs/heads/claude/kudos-iphone-redesign-74f213"

    def test_prose_after_a_broken_push_still_builds(self):
        commits = [self.commit("App.swift"), self.commit("App2.swift"), self.commit("NOTES.md")]
        self.assertEqual(self.plan([(commits[1], self.PASSED)])["mac"], "false")
        self.assertEqual(self.plan([(commits[0], self.PASSED)])["mac"], "true")
        # The lint-only CI of before proves nothing, and neither does a commit of another branch.
        self.assertEqual(self.plan([(commits[1], ["Lint & format"])])["mac"], "true")
        self.assertEqual(self.plan([("f" * 40, self.PASSED)])["mac"], "true")
        self.assertEqual(self.plan([(commits[1], self.PASSED)], event="schedule")["mac"], "true")

    def test_with_nothing_to_compare_everything_runs(self):
        self.commit("App.swift")
        everything = {"mac": "true", "android": "true", "release": "false", "deliver": "false"}
        self.assertEqual(self.plan([]), everything)
        self.assertEqual(self.plan(None), everything)  # GitHub didn't answer

    def test_android_is_left_out_only_while_it_is_on_hold_and_unchanged(self):
        self.commit("App.swift", "android/A.kt")
        with mock.patch.object(plan, "ANDROID_ON_HOLD", self.git("rev-parse", "HEAD:android")):
            for green in ([], None):
                self.assertEqual(self.plan(green),
                                 {"mac": "true", "android": "false", "release": "false", "deliver": "false"})
            passed = self.commit("App2.swift")
            self.commit("android/B.kt")
            for green in ([], None, [(passed, self.PASSED)]):
                self.assertEqual(self.plan(green)["android"], "true")
            self.git("rm", "-rqf", "android")
            self.git("commit", "-qm", "no Android")
            self.assertEqual(self.plan([])["android"], "true")

    def test_a_merge_of_a_branch_that_passed_builds_what_that_branch_did_not(self):
        released = self.commit("App.swift")
        self.git("checkout", "-qb", "work")
        work = self.commit("App2.swift")
        green = [(work, self.PASSED), (released, self.HANDED_OUT)]
        for merge in (["--ff-only"], ["--no-ff", "-m", "merge"]):
            self.git("checkout", "-qB", "main", released)
            self.git("merge", "-q", *merge, "work")
            for ref in ("refs/heads/main", self.REDESIGN):
                self.assertEqual(self.plan(green, ref=ref),
                                 {"mac": "true", "android": "false", "release": "true", "deliver": "true"})
        self.assertEqual(self.plan(green)["mac"], "false")
        built = self.git("rev-parse", "HEAD")
        self.commit("TASKS.md")
        handed_out = self.plan([(built, self.HANDED_OUT), *green], ref=self.REDESIGN)
        self.assertEqual((handed_out["release"], handed_out["deliver"]), ("false", "false"))
        # Its installable build failed or never came. The tests it passed still count, so a note after it goes through
        # no Mac job again, and the build that is owed is made.
        tested = [*self.PASSED, "Release builds"]
        for jobs in ([*tested, "Installable build!"], tested):
            self.assertEqual(self.plan([(built, jobs)], ref=self.REDESIGN),
                             {"mac": "false", "android": "false", "release": "false", "deliver": "true"})
            self.assertEqual(self.plan([(built, jobs)])["mac"], "false")

    def test_a_green_run_that_is_not_among_the_newest(self):
        passed = self.commit("App.swift")
        green = [(passed, self.PASSED)]
        self.newest = 0
        self.assertEqual(self.plan(green)["mac"], "false")  # the same commit, from another branch
        self.commit("TASKS.md")
        self.assertEqual(self.plan(green)["mac"], "true")
        self.on_branch = True
        self.assertEqual(self.plan(green)["mac"], "false")
        self.assertIn("&branch=claude%2Fwork-ci", " ".join(self.asked))

    def test_a_build_is_looked_for_only_where_one_is_handed_out(self):
        passed = self.commit("App.swift")
        many = [(passed, [*self.PASSED, "Release builds"])] * 9
        self.plan(many)
        self.assertEqual(sum("/jobs?" in question for question in self.asked), 1)
        self.plan(many, ref=self.REDESIGN)
        self.assertEqual(sum("/jobs?" in question for question in self.asked), 10)
        self.asked.clear()
        self.plan([(passed, ["CI passed!"])] * 90)
        self.assertEqual(sum("/jobs?" in question for question in self.asked), 40)
        self.asked.clear()
        self.their_branch = "claude/work"  # its runs never had a Mac
        self.plan([(passed, ["CI passed (Linux only)"])] * 90)
        self.assertEqual(sum("/jobs?" in question for question in self.asked), 0)

    def test_a_change_that_is_taken_back_gets_a_build(self):
        first = self.commit("App.swift")
        self.commit("App2.swift")
        bad = self.git("rev-parse", "HEAD")
        self.git("revert", "--no-edit", "HEAD")
        both = [(bad, self.HANDED_OUT), (first, self.HANDED_OUT)]
        for green in (both, both[::-1]):
            self.assertEqual(self.plan(green, ref=self.REDESIGN),
                             {"mac": "false", "android": "false", "release": "false", "deliver": "true"})
        self.commit("TASKS.md")
        self.assertEqual(self.plan(both, ref=self.REDESIGN)["deliver"], "true")

    def test_after_a_candidate_landed_one_build_is_made_and_not_one_for_every_note(self):
        candidate = self.commit("App.swift")
        tested = (candidate, [*self.PASSED, "Release builds"])
        self.assertEqual(self.plan([tested], ref=self.REDESIGN)["deliver"], "true")
        self.assertEqual(self.also, {"linux_only": "false", "tested": "0"})
        handed_out = (candidate, ["CI passed", "Installable build"])  # that push: its tests were spared
        for note in ("TASKS.md", "NOTES.md"):
            self.commit(note)
            for green in ([handed_out, tested], [tested, handed_out]):
                self.assertEqual(self.plan(green, ref=self.REDESIGN),
                                 {"mac": "false", "android": "false", "release": "false", "deliver": "false"})
        self.commit("App2.swift")
        self.assertEqual(self.plan([handed_out, tested], ref=self.REDESIGN)["deliver"], "true")
        self.assertEqual(self.also["tested"], "")

    def test_the_closest_green_commit_counts(self):
        far = self.commit("App.swift")
        close = self.commit("App2.swift")
        self.commit("TASKS.md")
        self.assertEqual(self.plan([(far, self.PASSED), (close, self.PASSED)])["mac"], "false")
        self.assertEqual(self.also["tested"], "1")

    def test_hosted_macs_only_where_they_add_something(self):
        self.git("checkout", "-qb", "claude/kudos-iphone-redesign-74f213")
        tip = self.commit("App.swift")
        self.git("update-ref", "refs/remotes/origin/claude/kudos-iphone-redesign-74f213", tip)
        self.git("checkout", "-qb", "work")
        work = self.commit("App2.swift")
        linux_only = {"mac": "false", "android": "false", "release": "false", "deliver": "false"}
        # An ordinary branch asks GitHub for no Mac, whatever passed before and even when GitHub doesn't answer.
        for green in ([], None, [(tip, self.HANDED_OUT)]):
            self.assertEqual(self.plan(green, ref="refs/heads/claude/work"), linux_only)
            self.assertEqual(self.also, {"linux_only": "true", "tested": ""})
        # Its name can ask for them, and so do a landing candidate, the trunk and a pull request.
        self.assertEqual(self.plan([], ref="refs/heads/claude/work-ci")["mac"], "true")
        self.assertEqual(self.plan([], ref="refs/heads/landing/work"),
                         {"mac": "true", "android": "true", "release": "true", "deliver": "false"})
        self.assertEqual(self.plan([], ref=self.REDESIGN)["deliver"], "true")
        self.assertEqual(self.plan([], event="pull_request", ref="refs/pull/1/merge", base="main")["mac"], "true")
        # A run that passed on Linux alone tested nothing on a Mac: prose after it doesn't spare the Macs.
        self.commit("NOTES.md")
        for name in ("CI passed", "CI passed (Linux only)"):
            self.assertEqual(self.plan([(work, [name])], ref="refs/heads/claude/work-ci")["mac"], "true")
        self.assertEqual(self.plan([(work, self.PASSED)], ref="refs/heads/claude/work-ci")["mac"], "false")
        # The same commit, tested as a candidate and then pushed on to the trunk, isn't tested twice.
        candidate = self.git("rev-parse", "HEAD")
        again = self.plan([(candidate, [*self.PASSED, "Release builds"])], ref=self.REDESIGN)
        self.assertEqual((again["mac"], again["release"], again["deliver"]), ("false", "false", "true"))
        # Android is asked for on Linux only when the branch changed it.
        self.commit("android/A.kt")
        self.assertEqual(self.plan([], ref="refs/heads/claude/work")["android"], "true")

    def test_a_pull_request_answers_for_the_branch_it_goes_into(self):
        good = self.commit("App.swift")
        self.commit("Broken.swift")
        self.commit("NOTES.md")
        into = {"event": "pull_request", "ref": "refs/pull/1/merge"}
        self.assertEqual(self.plan([(good, self.PASSED)], base="claude/other", **into)["mac"], "true")
        self.assertEqual(self.plan([(good, self.PASSED)], base="main", **into)["release"], "true")


class Warnings(Folder):
    def check(self, log, baseline, command="check"):
        self.write("KudosTests/A.swift", "")
        log = log.replace("ROOT", str(self.folder.resolve()))
        with mock.patch.object(sys, "argv", ["x", command, self.write("build.log", log), str(self.folder),
                                             "--baseline", self.write("known.json", baseline)]):
            return run(compiler_warnings.main)[0]

    def test_new_known_and_unfinished(self):
        done = "** TEST BUILD SUCCEEDED **\n"
        line = "ROOT/KudosTests/A.swift:{}:1: warning: 'f' was deprecated\n"
        known = {"KudosTests/A.swift: 'f' was deprecated": 1}
        self.assertEqual(self.check(done, {}), 0)
        self.assertEqual(self.check(line.format(3) + done, {}), 1)
        self.assertEqual(self.check(line.format(3) + line.format(3) + done, known), 0)
        self.assertEqual(self.check(line.format(3) + line.format(9) + done, known), 1)
        self.assertEqual(self.check("/elsewhere/B.swift:1:1: warning: x\n" + done, {}), 0)
        self.assertEqual(self.check("", {}), 1)
        # Lines that nobody recognises any more aren't all fixed at once.
        self.assertEqual(self.check("/elsewhere/A.swift:3:1: warning: 'f' was deprecated\n" + done, known), 1)

    def test_the_last_warnings_can_be_fixed(self):
        done = "** TEST BUILD SUCCEEDED **\n"
        self.assertEqual(self.check(done, {"KudosTests/A.swift: 'f' was deprecated": 1}, "write"), 0)
        self.assertEqual(json.loads((self.folder / "known.json").read_text()), {})

    def test_inside_a_macro(self):
        inside = ("macro expansion #expect:1:22: warning: 'f' was deprecated\n"
                  "`- ROOT/KudosTests/A.swift:3:17: note: expanded code originates here\n** TEST BUILD SUCCEEDED **\n")
        self.assertEqual(self.check(inside, {}), 1)
        self.assertEqual(self.check(inside, {"KudosTests/A.swift: 'f' was deprecated (inside #expect)": 1}), 0)
        self.assertEqual(self.check(inside.replace("ROOT", "/elsewhere"), {}), 0)


class TheFinishedApp(Folder):
    PROJECT = """
		A = {
			buildSettings = {
				IPHONEOS_DEPLOYMENT_TARGET = 26.5;
				MARKETING_VERSION = 1.0;
				PRODUCT_BUNDLE_IDENTIFIER = "$(KUDOS_BUNDLE_ID)";
			};
		B = {
			buildSettings = {
				IPHONEOS_DEPLOYMENT_TARGET = 27.0;
				MARKETING_VERSION = 9.0;
			};
"""

    @staticmethod
    def program(processor, made_for):
        return struct.pack("<IiiIIIII", 0xFEEDFACF, processor, 0, 2, 1, 24, 0, 0) + struct.pack(
            "<IIIIII", check_ipa.BUILD_VERSION, 24, made_for, 0, 0, 0)

    @staticmethod
    def wrapped(wide, *programs):
        """Programs in one file, each for its own processor, as `lipo` writes them."""
        entry, start = (">iiQQII", b"\xca\xfe\xba\xbf") if wide else (">iiIII", b"\xca\xfe\xba\xbe")
        at = 8 + len(programs) * struct.calcsize(entry)
        head, body = start + struct.pack(">I", len(programs)), b""
        for program in programs:
            head += struct.pack(entry, check_ipa.ARM64, 0, at + len(body), len(program), 14, *([0] if wide else []))
            body += program
        return head + body

    WIDGETS = {"CFBundleIdentifier": "com.cidy02.Kudos.KudosWidgets", "CFBundleExecutable": "KudosWidgets"}

    def look(self, info=None, built_for=(check_ipa.ARM64, check_ipa.IPHONE), extra=(), without=None, widgets=None):
        plist = {"CFBundleIdentifier": "com.cidy02.Kudos", "CFBundleVersion": "4481", "CFBundleExecutable": "Kudos",
                 "CFBundleShortVersionString": "1.0", "MinimumOSVersion": "26.5", "KudosBuildCommit": COMMIT[:9]}
        plist.update(info or {})
        path = self.folder / "Kudos.ipa"
        with zipfile.ZipFile(path, "w") as ipa:
            ipa.writestr("Payload/Kudos.app/Info.plist", plistlib.dumps(plist))
            ipa.writestr("Payload/Kudos.app/Kudos", self.program(*built_for))
            versions = {key: plist[key] for key in ("CFBundleVersion", "CFBundleShortVersionString")}
            versions.update(widgets or self.WIDGETS)
            program = "Payload/Kudos.app/PlugIns/KudosWidgets.appex/KudosWidgets"
            if program not in extra:
                ipa.writestr(program, self.program(check_ipa.ARM64, check_ipa.IPHONE))
            for part in check_ipa.WHOLE:
                name = "Payload/Kudos.app/" + part
                if name not in extra and part != without:
                    ipa.writestr(name, plistlib.dumps(versions) if part.endswith(".plist") else "x")
            for name in extra:
                ipa.writestr(name, extra[name] if isinstance(extra, dict) else "x")
        return check_ipa.look(path, COMMIT, "4481", self.PROJECT)[1]

    def test_the_app(self):
        self.assertEqual(self.look(), [])

    def test_a_part_that_got_lost(self):
        for part in check_ipa.WHOLE:
            self.assertEqual(self.look(without=part), [f"{part} is missing"])
        for widgets in ({"CFBundleExecutable": "Other"}, {"CFBundleIdentifier": "com.example"}):
            self.assertEqual(len(self.look(widgets={**self.WIDGETS, **widgets})), 1, widgets)

    def test_the_widgets_pictures_are_not_the_apps(self):
        elsewhere = "Payload/Kudos.app/PlugIns/KudosWidgets.appex/"
        for part in check_ipa.WHOLE:
            self.assertEqual(self.look(extra=[elsewhere + part], without=part), [f"{part} is missing"])

    def test_an_empty_part(self):
        for part in ("Assets.car", "editor.js", "ThirdPartyNotices.txt"):
            self.assertEqual(self.look(extra={"Payload/Kudos.app/" + part: ""}), [f"{part} is empty"])

    def test_what_must_not_go_out(self):
        for info in ({"KudosBuildCommit": "d" * 9}, {"KudosBuildCommit": ""}, {"CFBundleVersion": "1"},
                     {"MinimumOSVersion": "27.0"}, {"CFBundleShortVersionString": "9.0"},
                     {"CFBundleIdentifier": "com.example"}):
            self.assertEqual(len(self.look(info)), 1, info)
        self.assertEqual(len(self.look(built_for=(check_ipa.ARM64, 7))), 1)
        for name in ("Payload/Kudos.app/embedded.mobileprovision", "Payload/Kudos.app/AuthKey_1.p8",
                     "Payload/Kudos.app/PlugIns/KudosTests.xctest/Info.plist", "notes.txt"):
            self.assertNotEqual(self.look(extra=[name]), [], name)

    def test_the_parts_of_the_app(self):
        widgets = "Payload/Kudos.app/PlugIns/KudosWidgets.appex/"
        phone, simulator = (self.program(check_ipa.ARM64, made_for) for made_for in (check_ipa.IPHONE, 7))
        versions = {"CFBundleVersion": "4481", "CFBundleShortVersionString": "1.0", **self.WIDGETS}
        good = {widgets + "KudosWidgets": phone, widgets + "Info.plist": plistlib.dumps(versions)}
        self.assertEqual(self.look(extra=good), [])
        self.assertEqual(len(self.look(extra={**good, widgets + "KudosWidgets": simulator})), 1)
        self.assertEqual(len(self.look(extra={"Payload/Kudos.app/Frameworks/a.framework/a": simulator})), 1)
        library = "Payload/Kudos.app/Frameworks/a.framework/a"
        for wide in (False, True):
            self.assertEqual(self.look(extra={library: self.wrapped(wide, phone)}), [])
            for programs in ([phone, simulator], [phone, self.program(0x01000007, 7)], [], [phone[:20]], [b"x" * 60]):
                self.assertEqual(len(self.look(extra={library: self.wrapped(wide, *programs)})), 1, programs)
        self.assertEqual(len(self.look(extra={library: phone[:40]})), 1)
        endless = struct.pack("<IiiIIIII", 0xFEEDFACF, check_ipa.ARM64, 0, 2, 2**32 - 1, 24, 0, 0) + bytes(64)
        older = struct.pack("<IiiIIII", 0xFEEDFACE, 12, 9, 2, 0, 0, 0)
        for odd in (self.wrapped(False, phone + bytes(100))[:-50], endless, older):
            self.assertEqual(len(self.look(extra={library: odd})), 1, odd)
        old = plistlib.dumps({**versions, "CFBundleVersion": "1"})
        self.assertEqual(len(self.look(extra={**good, widgets + "Info.plist": old})), 1)
        self.assertEqual(len(self.look(extra={"Payload/Kudos.app/Kudos.debug.dylib": phone})), 1)


class TheMacApp(Folder):
    """build-mac-app.sh with a pretended Xcode and `codesign`, and the project's real settings."""
    MAY = """[Key] com.apple.security.app-sandbox
[Key] com.apple.security.files.bookmarks.app-scope
[Key] com.apple.security.network.client
[Key] com.apple.security.files.user-selected.read-write"""

    def build(self, may=MAY, signature="CodeDirectory v=20500 flags=0x10002(adhoc,runtime)\nSignature=adhoc", at_the_end="exit 0"):
        tools = self.folder / "tools"
        self.write("tools/xcodebuild", f'#!/bin/bash\nmkdir -p "{self.folder}/derived/Build/Products/Release/Kudos.app"\n')
        self.write("may.txt", may)
        self.write("signature.txt", signature)
        self.write("tools/codesign", f"""#!/bin/bash
if [ "$2" = --entitlements ]; then cat "{self.folder}/may.txt"; else cat "{self.folder}/signature.txt"; fi
{at_the_end}
""")
        for tool in tools.iterdir():
            tool.chmod(0o755)
        done = subprocess.run(
            [HERE.parent / "build-mac-app.sh", self.folder / "out"], capture_output=True, text=True, check=False,
            env={**os.environ, "PATH": f"{tools}:{os.environ['PATH']}", "RUNNER_TEMP": str(self.folder)})
        return done.returncode, done.stdout + done.stderr

    def test_a_good_app(self):
        answer, said = self.build()
        self.assertEqual(answer, 0, said)
        self.assertEqual(self.build(signature="flags=0x10000(runtime)\nAuthority=Developer ID Application")[0], 0)

    def test_an_app_that_may_do_the_wrong_things(self):
        for wrong in ({"may": ""}, {"may": self.MAY + "\n[Key] com.apple.security.get-task-allow"},
                      {"may": self.MAY.replace("app-sandbox", "x")}, {"signature": "flags=0x2(adhoc)\nSignature=adhoc"}):
            answer, said = self.build(**wrong)
            self.assertEqual(answer, 1, said)
            self.assertIn("may do more, or less", said)

    def test_the_look_is_cut_short(self):
        # The one who asks is stopped, after its first heading and before it could complain.
        answer, said = self.build(at_the_end='kill -9 "$PPID"')
        self.assertIn("== codesign -d --entitlements", said)
        self.assertNotIn("FAIL", said)
        self.assertEqual(answer, 1, said)
        self.assertIn("stopped halfway", said)

    def test_a_look_that_does_not_say_it_is_done(self):
        # The same script beside a checker that answers "fine" without having come to its end.
        script = self.folder / "copy/Scripts/ci/build-mac-app.sh"
        for last, wanted in (("check-macos-release-entitlements: OK", 0), ("Signature=adhoc", 1)):
            self.build()
            self.write(script.relative_to(self.folder), (HERE.parent / "build-mac-app.sh").read_text())
            checker = pathlib.Path(self.write("copy/Scripts/check-macos-release-entitlements.sh",
                                              f"#!/bin/sh\necho '== codesign a'\necho '== codesign b'\necho '{last}'\n"))
            for file in (script, checker):
                file.chmod(0o755)
            done = subprocess.run([script, self.folder / "out"], capture_output=True, text=True, check=False, env={
                **os.environ, "PATH": f"{self.folder}/tools:{os.environ['PATH']}", "RUNNER_TEMP": str(self.folder)})
            self.assertEqual(done.returncode, wanted, done.stdout + done.stderr)

    def test_only_ci_accepts_a_signature_for_this_mac(self):
        self.build()
        done = subprocess.run(
            [HERE.parents[1] / "check-macos-release-entitlements.sh", self.folder / "derived/Build/Products/Release/Kudos.app"],
            capture_output=True, text=True, check=False,
            env={**os.environ, "PATH": f"{self.folder}/tools:{os.environ['PATH']}"})
        self.assertEqual(done.returncode, 1)
        self.assertIn("still ad-hoc signed", done.stderr + done.stdout)


if __name__ == "__main__":
    unittest.main()
