import os
import stat
import tempfile
import unittest
from pathlib import Path

import hire_templates as templates

KINDS = ["builder", "reviewer", "tester", "designer", "reader", "writer"]


class TemplatesTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.folder = Path(self.tmp.name) / "map-hire"
        self.addCleanup(self.tmp.cleanup)

    def test_six_defaults_in_order_each_with_a_class(self):
        found = templates.load(self.folder)
        self.assertEqual([t["kind"] for t in found], KINDS)
        for item in found:
            self.assertTrue(item["text"].strip())
            self.assertIn(item["class"], {"code", "review", "mechanical", "design", "reading", "writing"})
            self.assertFalse(item["edited"])
        self.assertFalse(self.folder.exists(), "reading creates nothing")

    def test_save_is_private_and_read_back_then_reset(self):
        templates.save(self.folder, "builder", "Mine.\nSecond line.")
        path = self.folder / "builder.md"
        self.assertEqual(stat.S_IMODE(self.folder.stat().st_mode), 0o700)
        self.assertEqual(stat.S_IMODE(path.stat().st_mode), 0o600)
        builder = templates.load(self.folder)[0]
        self.assertEqual((builder["text"], builder["edited"]), ("Mine.\nSecond line.", True))
        templates.reset(self.folder, "builder")
        templates.reset(self.folder, "builder")
        self.assertFalse(templates.load(self.folder)[0]["edited"])

    def test_refuses_unknown_kind_oversize_and_hidden_characters(self):
        for kind, text in [("../x", "a"), ("builder", "a" * (16 * 1024 + 1)),
                           ("builder", "a‮b"), ("builder", "a\x1b[31m"), ("builder", "  ")]:
            with self.assertRaises(templates.Refused, msg=repr((kind, text[:10]))):
                templates.save(self.folder, kind, text)
        self.assertFalse(self.folder.exists())

    def test_one_rule_for_hidden_characters(self):
        for ch in ("\u2028", "\u2029", "\u202e", "\u200b", "\x1b", "\t", "\r", "\ud800", "\ue000"):
            self.assertTrue(templates.hidden("a" + ch + "b"), repr(ch))
        self.assertFalse(templates.hidden("a\nb é 漢 🐺"))
        self.assertTrue(templates.hidden("a\nb", lines=False))

    def test_unusable_files_fall_back_to_the_default_and_say_so(self):
        self.folder.mkdir(0o700)
        (self.folder / "builder.md").write_bytes(b"\xff\xfe")
        (self.folder / "reviewer.md").write_text("x" * (16 * 1024 + 1))
        os.symlink("/etc/hosts", self.folder / "tester.md")
        found = templates.load(self.folder)
        for item in found[:3]:
            self.assertFalse(item["edited"])
            self.assertTrue(item["unreadable"])
        self.assertNotIn("localhost", found[2]["text"])


if __name__ == "__main__":
    unittest.main()
