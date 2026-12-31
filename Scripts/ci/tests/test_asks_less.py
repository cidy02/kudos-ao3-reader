"""asks_less.py: what a change lets CI ask less. Run with the others: python3 -m unittest discover -s Scripts/ci/tests"""
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "asks_less.py"


def lint(*severities, rule="file_length"):
    return json.dumps([{"text": f"line {n}", "violation": {"severity": s, "ruleIdentifier": rule, "location": {"file": "A.swift"}}}
                       for n, s in enumerate(severities)])


class AsksLess(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = pathlib.Path(folder.name)
        self.git("init", "-q")
        self.write("Scripts/ci/tests.txt", "# how\nT/A/one()\nT/A/two()\n")
        self.write("Scripts/ci/skips-allowed.txt", "T/A/two()  needs a Mac\n")
        self.write("Scripts/ci/compiler-warnings.json", '{"A.swift: old": 1}')
        self.write("K.xcodeproj/project.pbxproj", "A = 1;\n")
        self.write(".swiftlint-baseline.json", lint("error", "warning"))
        self.git("add", "-A")
        self.git("-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "before")

    def git(self, *arguments):
        subprocess.run(["git", *arguments], cwd=self.folder, check=True, capture_output=True)

    def write(self, name, text):
        path = self.folder / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text)

    def ask(self):
        done = subprocess.run([sys.executable, SCRIPT, "HEAD", "--fail"], cwd=self.folder, capture_output=True, text=True,
                              env={"PATH": "/usr/bin:/bin:/usr/local/bin"})
        return done.returncode, done.stdout

    def test_nothing_changed(self):
        self.assertEqual(self.ask()[0], 0)

    def test_a_test_that_goes_is_named(self):
        self.write("Scripts/ci/tests.txt", "T/A/two()\n")
        answer, said = self.ask()
        self.assertEqual(answer, 1)
        self.assertIn("1 tests are gone: T/A/one()", said)

    def test_a_new_excuse_is_named(self):
        self.write("Scripts/ci/skips-allowed.txt", "T/A/two()  needs a Mac\nT/A/one()  why\n")
        self.assertIn("1 more tests may be skipped or fail as a known issue: T/A/one()", self.ask()[1])
        self.write("Scripts/ci/skips-allowed.txt", "T/A/two()  known issue: broken\n")
        self.assertIn("1 tests that could be skipped may now fail: T/A/two()", self.ask()[1])

    def test_a_test_that_is_not_built(self):
        for text in ("T/A/one()  only on the Mac\nT/A/two()\n", "T/A/one()\nT/A/two()\nT/A/three()  later\n"):
            self.write("Scripts/ci/tests.txt", text)
            self.assertIn("1 tests aren't built: ", self.ask()[1])

    def test_one_mistake_for_another(self):
        self.write(".swiftlint-baseline.json", lint("error", rule="force_cast"))
        self.assertIn("1 more known lint errors: force_cast in A.swift", self.ask()[1])
        self.write(".swiftlint-baseline.json", lint("error"))
        self.write("Scripts/ci/compiler-warnings.json", '{"A.swift: new": 1}')
        self.assertIn("1 more known compiler warnings: A.swift: new", self.ask()[1])

    def test_a_setting_is_named(self):
        for name in ("osv-scanner.toml", "kudos-mail-core/ffi/Cargo.toml", "kudos-mail-core/deny.toml", "kudos-mail-core/.cargo/config.toml", ".gitleaksignore",
                     "editor-core/package.json", "KudosTests/.swiftlint.yml", ".shellcheckrc", "Scripts/check-invariants.sh",
                     "Scripts/ci/gate.py", ".github/workflows/ci.yml"):
            self.write(name, "x")
            self.git("add", "-N", name)
            answer, said = self.ask()
            self.assertEqual(answer, 1, name)
            self.assertIn(name, said)
            self.git("rm", "-q", "--cached", name)
            (self.folder / name).unlink()
        for setting in ("SWIFT_SUPPRESS_WARNINGS = YES", "SWIFT_STRICT_CONCURRENCY = minimal", "CLANG_WARN_X = NO"):
            self.write("K.xcodeproj/project.pbxproj", f"A = 1;\n{setting};\n")
            self.assertIn(setting, self.ask()[1])
        self.write("K.xcodeproj/project.pbxproj", "A = 2;\n")
        self.write("App.swift", "x")
        self.assertEqual(self.ask()[0], 0)

    def test_a_check_is_told_to_look_away(self):
        self.write("A.swift", "// swiftlint:disable:next force_cast\nlet a = 1\n")
        self.write("kudos-mail-core/tests/a.rs", "#[test]\nfn a() {}\n")
        self.git("add", "-A")
        self.git("-c", "user.name=t", "-c", "user.email=t@example.invalid", "commit", "-qm", "more")
        self.write("A.swift", "let a = 1\n// swiftlint:disable:next force_cast\n")  # it only moved
        self.assertEqual(self.ask()[0], 0)
        self.write("A.swift", "// swiftlint:disable:next force_cast\nlet a = 1\n// swiftlint:disable file_length\n")
        self.assertIn("1 more places in the code tell a check to look away: // swiftlint:disable file_length (A.swift)", self.ask()[1])
        self.write("A.swift", "// swiftlint:disable:next force_cast\nlet a = 1\n")
        self.write("kudos-mail-core/tests/a.rs", "#[test]\n#[ignore]\nfn a() {}\n")
        self.assertIn("#[ignore] (kudos-mail-core/tests/a.rs)", self.ask()[1])
        (self.folder / "kudos-mail-core/tests/a.rs").unlink()
        self.assertIn("1 test files of the editor or the mail core are gone", self.ask()[1])

    def test_nothing_to_compare_with(self):
        done = subprocess.run([sys.executable, SCRIPT, "0" * 40], cwd=self.folder, capture_output=True, text=True)
        self.assertEqual(done.returncode, 64)

    def test_only_lint_errors_count(self):
        self.write(".swiftlint-baseline.json", lint("error", "warning", "warning", "warning"))
        self.assertEqual(self.ask()[0], 0)
        self.write(".swiftlint-baseline.json", lint("error", "error"))
        self.assertIn("1 more known lint errors", self.ask()[1])


if __name__ == "__main__":
    unittest.main()
