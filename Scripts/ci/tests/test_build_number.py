"""Scripts/ci/build_number.py: python3 -m unittest discover -s Scripts/ci/tests"""
import pathlib
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import build_number  # noqa: E402


class Numbers(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.folder = folder.name
        self.git("init", "-q", "-b", "trunk")
        for key, value in (("user.name", "t"), ("user.email", "t@example.invalid")):
            self.git("config", key, value)

    def git(self, *arguments):
        return build_number.git(*arguments, cwd=self.folder)

    def commit(self, name):
        pathlib.Path(self.folder, name).write_text(name)
        self.git("add", "-A")
        self.git("commit", "-qm", name)

    def number(self, commit="HEAD"):
        return build_number.number(commit, "trunk", cwd=self.folder)

    def test_one_line_of_numbers(self):
        self.commit("a")
        self.commit("b")
        self.assertEqual(self.number(), "2")
        self.git("checkout", "-qb", "private")
        self.commit("c")
        self.commit("d")
        self.assertEqual(self.number(), "2.2")  # two commits ahead of trunk commit number 2
        self.git("checkout", "-q", "trunk")
        self.git("merge", "-q", "--squash", "private")
        self.git("commit", "-qm", "landed as one commit")
        self.assertEqual(self.number(), "3")  # higher than every build before it
        self.assertEqual(self.number("private"), "2.2")  # and the old build keeps its number
        self.git("checkout", "-qb", "feature")
        self.commit("e")
        self.git("checkout", "-q", "trunk")
        self.git("merge", "-q", "--no-ff", "-m", "merge", "feature")
        self.assertEqual(self.number(), "5")  # a merge counts the branch's commits, as before
        versions = [tuple(map(int, n.split("."))) for n in ("2", "2.2", "3", "5")]
        self.assertEqual(versions, sorted(versions))

    def test_without_the_trunk_it_is_the_count(self):
        self.commit("a")
        self.assertEqual(build_number.number("HEAD", "origin/nowhere", cwd=self.folder), "1")


if __name__ == "__main__":
    unittest.main()
