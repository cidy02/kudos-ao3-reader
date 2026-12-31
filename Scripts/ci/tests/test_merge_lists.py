"""Scripts/ci/merge_lists.py: python3 -m unittest discover -s Scripts/ci/tests"""
import json
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parents[1]))
import merge_lists  # noqa: E402


def entry(file, line, reason="too long", rule="file_length"):
    return {"text": "struct A {", "violation": {"location": {"file": file, "line": line, "character": 1},
                                                 "ruleIdentifier": rule, "reason": reason}}


def baseline(*entries):
    return json.dumps(list(entries), separators=(",", ":")).replace("/", "\\/")


class Lists(unittest.TestCase):
    def test_lint_baseline_takes_both_sides(self):
        a, b, c, d = entry("k/A.swift", 1), entry("k/B.swift", 2), entry("k/C.swift", 3), entry("k/A.swift", 1, "longer")
        merged = json.loads(merge_lists.lint_baseline(baseline(a, b), baseline(d, b), baseline(a, b, c)))
        self.assertEqual(merged, [d, b, c])  # ours replaced a by d, theirs added c; sorted by file and line
        # What both sides dropped stays dropped, and nothing appears that neither side had.
        self.assertEqual(json.loads(merge_lists.lint_baseline(baseline(a, b), baseline(b), baseline(b))), [b])
        self.assertEqual(json.loads(merge_lists.lint_baseline(baseline(a, b), baseline(a), baseline(a, b))), [a])

    def test_lint_baseline_is_written_as_swiftlint_writes_it(self):
        text = baseline(entry("k/A.swift", 1), entry("k/B.swift", 2))
        self.assertEqual(merge_lists.lint_baseline(text, text, text), text)
        self.assertIn("k\\/A.swift", text)

    def test_tests(self):
        head = "# a\n# b\n"
        merged = merge_lists.test_list(head + "T/A/a()\nT/A/b()\n", head + "T/A/a()\nT/A/b()\nT/A/c()\n",
                                       head + "T/A/a()\nT/A/ab()\n")
        self.assertEqual(merged, head + "T/A/a()\nT/A/ab()\nT/A/c()\n")  # b went on one side, ab and c came
        merged = merge_lists.test_list("T/A/a()\n", "T/A/a()  only on the Mac\n", "T/A/a()\nT/A/z()\n")
        self.assertEqual(merged, "T/A/a()  only on the Mac\nT/A/z()\n")
        with self.assertRaises(ValueError):
            merge_lists.test_list("T/A/a()\n", "T/A/a()  one reason\n", "T/A/a()  another\n")
        with self.assertRaises(ValueError):
            merge_lists.test_list("", "T/A/a()\nT/A/a()\n", "")

    def test_warning_counts(self):
        merged = json.loads(merge_lists.warning_counts('{"a": 2, "b": 1}', '{"a": 3, "b": 1}', '{"a": 2, "c": 1}'))
        self.assertEqual(merged, {"a": 3, "c": 1})  # b went on one side
        merged = json.loads(merge_lists.warning_counts('{"a": 2}', '{"a": 3}', '{"a": 4}'))
        self.assertEqual(merged, {"a": 5})  # one more here, two more there

    def test_as_git_calls_it(self):
        with tempfile.TemporaryDirectory() as folder:
            names = [str(pathlib.Path(folder) / n) for n in ("o", "a", "b")]
            for name, text in zip(names, ("T/A/a()\n", "T/A/a()\nT/A/b()\n", "T/A/a()\nT/A/c()\n")):
                pathlib.Path(name).write_text(text)
            self.assertEqual(merge_lists.main([*names, "Scripts/ci/tests.txt"]), 0)
            self.assertEqual(pathlib.Path(names[1]).read_text(), "T/A/a()\nT/A/b()\nT/A/c()\n")
            pathlib.Path(names[2]).write_text("{not json")
            self.assertEqual(merge_lists.main([*names, ".swiftlint-baseline.json"]), 1)
            self.assertEqual(pathlib.Path(names[1]).read_text(), "T/A/a()\nT/A/b()\nT/A/c()\n")  # left alone
            self.assertEqual(merge_lists.main([*names, "README.md"]), 64)


if __name__ == "__main__":
    unittest.main()
