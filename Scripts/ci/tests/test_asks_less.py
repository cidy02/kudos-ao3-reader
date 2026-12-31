"""asks_less.py: what a change lets CI ask less. Run with the others: python3 -m unittest discover -s Scripts/ci/tests"""
import json
import pathlib
import subprocess
import sys
import tempfile
import unittest

SCRIPT = pathlib.Path(__file__).resolve().parents[1] / "asks_less.py"


def lint(*severities):
    return json.dumps([{"text": f"line {n}", "violation": {"severity": s}} for n, s in enumerate(severities)])


class AsksLess(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = pathlib.Path(folder.name)
        self.git("init", "-q")
        self.write("Scripts/ci/tests.txt", "# how\nT/A/one()\nT/A/two()\n")
        self.write("Scripts/ci/skips-allowed.txt", "T/A/two()\n")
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
        self.write("Scripts/ci/skips-allowed.txt", "T/A/two()\nT/A/one()\n")
        self.assertIn("T/A/one()", self.ask()[1])

    def test_only_lint_errors_count(self):
        self.write(".swiftlint-baseline.json", lint("error", "warning", "warning", "warning"))
        self.assertEqual(self.ask()[0], 0)
        self.write(".swiftlint-baseline.json", lint("error", "error"))
        self.assertIn("1 more known lint errors", self.ask()[1])


if __name__ == "__main__":
    unittest.main()
