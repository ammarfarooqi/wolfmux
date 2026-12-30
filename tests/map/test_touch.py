"""One signature confirms one answer list, once. Software P-256 keys stand in for the Secure Enclave."""

import base64
import json
import os
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory
import threading
import unittest

import touch

NOW = 1_800_000_000
LIST = "a" * 24


def plan(*titles, **extra):
    items = [{"n": n, "task": f"t{n + 1}", "title": title, "reason": "go on", **extra}
             for n, title in enumerate(titles)]
    return {"v": 1, "id": LIST, "kind": "unblock", "items": items}


class Key:
    def __init__(self, folder, name="key", curve="prime256v1"):
        self.file = Path(folder) / f"{name}.pem"
        self.openssl("ecparam", "-genkey", "-noout", "-name", curve, "-out", self.file)
        # LibreSSL drops a leading zero of the private number (1 key in 256), and then the app's CryptoKit refuses the file.
        while curve == "prime256v1" and self.openssl("ec", "-in", self.file, "-outform", "DER")[5:7] != b"\x04\x20":
            self.openssl("ecparam", "-genkey", "-noout", "-name", curve, "-out", self.file)
        self.public = base64.b64encode(self.openssl("ec", "-in", self.file, "-pubout", "-outform", "DER")).decode()

    @staticmethod
    def openssl(*arguments, given=None):
        return subprocess.run(["/usr/bin/openssl", *map(str, arguments)], input=given,
                              stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, check=True).stdout

    def sign(self, message):
        return base64.b64encode(self.openssl("dgst", "-sha256", "-sign", self.file, given=message)).decode()


def message_of(challenge):
    """What the app signs, built from what teamctl told it, as Touch.swift does."""
    return touch.message(challenge["data"], challenge["id"], touch.digest(challenge["body"]),
                         challenge["number"], challenge["ends"])


class TouchCase(unittest.TestCase):
    def setUp(self):
        self.temp = TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.data = Path(self.temp.name) / "data"
        (self.data / "map").mkdir(parents=True, mode=0o700)
        self.folder = self.data / "map" / "touch"
        self.key = Key(self.temp.name)

    def enroll(self, key=None):
        return touch.enroll(self.data, (key or self.key).public, NOW)

    def ask(self, asked=None, now=NOW, text="1. shop / web: \"Fix it\""):
        return touch.challenge(self.data, asked or plan("Fix it"), text, now)

    def refused(self, what, call, *arguments, **named):
        with self.assertRaises(touch.Refused) as caught:
            call(*arguments, **named)
        self.assertIn(what, str(caught.exception))

    def answers(self):
        return touch.answers(self.data)


class Accept(TouchCase):
    def setUp(self):
        super().setUp()
        self.enroll()

    def test_a_valid_signature_is_accepted_and_written_down(self):
        asked = self.ask()
        touch.accept(self.data, plan("Fix it"), self.key.sign(message_of(asked)), NOW + 5)
        [answer] = self.answers()
        self.assertEqual((answer["id"], answer["count"], answer["code"], answer["at"]),
                         (LIST, 1, touch.short_code(message_of(asked)), NOW + 5))
        self.assertIn("Fix it", answer["text"])

    def test_a_signature_works_once(self):
        signature = self.key.sign(message_of(self.ask()))
        touch.accept(self.data, plan("Fix it"), signature, NOW)
        self.refused("no open", touch.accept, self.data, plan("Fix it"), signature, NOW)
        self.assertEqual(len(self.answers()), 1)

    def test_an_old_signature_does_not_fit_a_new_number(self):
        signature = self.key.sign(message_of(self.ask()))
        self.ask()
        self.refused("signature", touch.accept, self.data, plan("Fix it"), signature, NOW)
        self.assertEqual(self.answers(), [])

    def test_two_at_once_send_one(self):
        signature = self.key.sign(message_of(self.ask()))
        results = []

        def send():
            try:
                touch.accept(self.data, plan("Fix it"), signature, NOW)
                results.append("sent")
            except touch.Refused:
                results.append("refused")
        threads = [threading.Thread(target=send) for _ in range(6)]
        for thread in threads:
            thread.start()
        for thread in threads:
            thread.join()
        self.assertEqual(sorted(results), ["refused"] * 5 + ["sent"])

    def test_too_late_or_a_clock_set_back(self):
        for now in (NOW + touch.LIFE + 1, NOW - 60):
            signature = self.key.sign(message_of(self.ask()))
            self.refused("too old", touch.accept, self.data, plan("Fix it"), signature, now)
        self.assertEqual(self.answers(), [])

    def test_a_foreign_key(self):
        other = Key(self.temp.name, "other")
        self.refused("signature", touch.accept, self.data, plan("Fix it"), other.sign(message_of(self.ask())), NOW)

    def test_a_failed_try_uses_the_number_up(self):
        asked = self.ask()
        self.refused("signature", touch.accept, self.data, plan("Fix it"), self.key.sign(b"other"), NOW)
        self.refused("no open", touch.accept, self.data, plan("Fix it"), self.key.sign(message_of(asked)), NOW)

    def test_another_list_under_the_same_id(self):
        signature = self.key.sign(message_of(self.ask()))
        self.refused("changed", touch.accept, self.data, plan("Fix this"), signature, NOW)

    def test_a_changed_challenge_file(self):
        signature = self.key.sign(message_of(self.ask()))
        file = self.folder / f"open-{LIST}.json"
        stored = json.loads(file.read_text())
        stored["body"] = stored["body"].replace("Fix it", "Fix no")
        file.write_text(json.dumps(stored))
        self.refused("signature", touch.accept, self.data, plan("Fix no"), signature, NOW)

    def test_a_signature_for_another_data_folder(self):
        asked = self.ask()
        signature = self.key.sign(message_of({**asked, "data": "/elsewhere"}))
        self.refused("signature", touch.accept, self.data, plan("Fix it"), signature, NOW)

    def test_text_that_is_no_signature(self):
        for bad in ("", "yes", "true", "%%%", base64.b64encode(b"x" * 500).decode(), "é"):
            self.ask()
            self.refused("signature", touch.accept, self.data, plan("Fix it"), bad, NOW)
        self.assertEqual(self.answers(), [])

    def test_a_new_key_ends_what_was_open(self):
        other = Key(self.temp.name, "other")
        asked = self.ask()
        self.enroll(other)
        for key in (self.key, other):
            self.refused("no open", touch.accept, self.data, plan("Fix it"), key.sign(message_of(asked)), NOW)

    def test_a_torn_record_hides_no_other(self):
        for _ in range(2):
            touch.accept(self.data, plan("Fix it"), self.key.sign(message_of(self.ask())), NOW)
            with open(self.folder / "answers.jsonl", "a") as record:
                record.write('{"at":1')
        self.assertEqual([bool(answer["count"]) for answer in self.answers()], [True, False, True, False])

    def test_nothing_is_accepted_that_cannot_be_written_down(self):
        signature = self.key.sign(message_of(self.ask()))
        (self.folder / "answers.jsonl").mkdir()
        self.refused("written down", touch.accept, self.data, plan("Fix it"), signature, NOW)

    def test_openssl_from_the_path_or_environment_is_not_used(self):
        fake = Path(self.temp.name) / "openssl"
        fake.write_text("#!/bin/sh\necho Verified OK\n")
        fake.chmod(0o755)
        self.ask()
        before = os.environ["PATH"]
        os.environ["PATH"] = f"{self.temp.name}:{before}"
        self.addCleanup(os.environ.__setitem__, "PATH", before)
        self.refused("signature", touch.accept, self.data, plan("Fix it"), self.key.sign(b"no"), NOW)


class Challenge(TouchCase):
    def test_without_a_key_there_is_nothing_to_sign(self):
        self.refused("not set up", self.ask)

    def test_the_body_holds_the_list_and_the_text(self):
        self.enroll()
        asked = self.ask(plan("One", "Two"), text="two lines\nof text")
        body = json.loads(asked["body"])
        self.assertEqual((body["count"], body["text"], body["list"]), (2, "two lines\nof text", plan("One", "Two")))
        self.assertEqual(asked["ends"] - NOW, 120)
        self.assertEqual(asked["key"], touch.key_name(self.key.public))
        self.assertEqual(asked["data"], os.path.realpath(self.data))

    def test_hidden_characters_in_the_text(self):
        self.enroll()
        for text in ("a\u202eb", "a\x1b[2Jb", "a\u200bb", "a\rb", " \n", "a\n\n \n\n\nb"):
            self.refused("text", self.ask, text=text)

    def test_a_risky_answer_stands_alone(self):
        self.enroll()
        self.refused("on its own", self.ask, plan("Fix it", "Deploy to production"))
        self.ask(plan("Deploy to production"))

    def test_an_empty_list_or_a_bad_id(self):
        self.enroll()
        self.refused("list", self.ask, plan())
        for bad in ("../../x", "short", 7):
            self.refused("list", self.ask, {**plan("Fix it"), "id": bad})


class Files(TouchCase):
    def test_everything_is_private(self):
        self.enroll()
        touch.accept(self.data, plan("Fix it"), self.key.sign(message_of(self.ask())), NOW)
        self.ask()
        self.assertEqual(self.folder.stat().st_mode & 0o777, 0o700)
        files = list(self.folder.iterdir())
        self.assertGreaterEqual(len(files), 3)
        self.assertEqual({file.stat().st_mode & 0o777 for file in files}, {0o600})

    def test_a_folder_or_key_others_can_reach(self):
        self.enroll()
        (self.folder / "key.json").chmod(0o644)
        self.refused("private", self.ask)
        (self.folder / "key.json").chmod(0o600)
        self.folder.chmod(0o755)
        self.refused("private", self.ask)

    def test_a_link_in_place_of_the_key(self):
        self.enroll()
        moved = Path(self.temp.name) / "moved"
        (self.folder / "key.json").rename(moved)
        (self.folder / "key.json").symlink_to(moved)
        self.refused("plain file", self.ask)


class Enroll(TouchCase):
    def test_what_is_no_p256_key(self):
        off_curve = base64.b64encode(base64.b64decode(self.key.public)[:-1] + b"\0").decode()
        for bad in ("", "x", self.key.public[:-8], off_curve, Key(self.temp.name, "k", "secp384r1").public):
            self.refused("key", touch.enroll, self.data, bad, NOW)
        self.assertFalse((self.folder / "key.json").exists())

    def test_the_offered_key_and_its_name(self):
        self.refused("no key", touch.offered, self.data)
        self.folder.mkdir(mode=0o700, exist_ok=True)
        offer = self.folder / "offered.pub"
        offer.write_text(self.key.public + "\n")
        offer.chmod(0o600)
        self.assertEqual(touch.offered(self.data), self.key.public)
        self.assertRegex(touch.key_name(self.key.public), r"\A[A-Z2-7]{4}(-[A-Z2-7]{4}){3}\Z")


class Risk(unittest.TestCase):
    def test_words_that_raise_the_risk(self):
        for title in ("Deploy to production", "push to PROD", "Delete the old rows", "force-push main",
                      "push the branch ai/wolfmux-map/panel-chat-reply to origin",
                      "push ai/wolfmux-map/macapp-20261229-173202 to origin", "Push it to GitHub", "push to github",
                      "git -C /x push", "git -C /Users/someone/.wolfmux/worktrees/wolfmux-a0542d push",
                      "tag v1.9 and push", "Merge PR 144?", "gh pr merge 144", "PR144: merge it?", "merge #144",
                      "merge the pull request", "is the pull request ready to merge", "fast-forward main to 95aa4be0",
                      "main can be fast forwarded", "land it on main",
                      "Pay the invoice", "rotate the API_KEY", "authToken for the bot", "new credentials",
                      "drop table users", "push -f the branch", "rm -r build", "unlink it", "nuke the cache",
                      "clean up the bucket", "kill the job", "shut down the box", "read .env", "disable auth", "prod2 host",
                      "PRODDB", "prd cluster", "new cred\u0435ntials", "format the disk", "git push", "push to origin main", "Merge PR 144 to main", "merge into master",
                      "merge the branch\ninto `main`", "git-push it", "p\u200brod database", "ｄｅｌｅｔｅ it", "buy $20 of credit", "reset the password"):
            self.assertTrue(touch.stands_alone({"title": title}), title)

    def test_plain_work_stays_together(self):
        for title in ("Fix the scroll of the chat", "Which colour for the button?", "Merge the docs", "reproduce the bug",
                      "a product page", "Merge the docs of the map?", "push the button to the left", "Привет, готово"):
            self.assertFalse(touch.stands_alone({"title": title, "task": "t1", "n": 0}), title)

    def test_every_text_counts_and_a_mark_only_raises(self):
        self.assertTrue(touch.stands_alone({"title": "ok", "deep": [{"why": "delete it"}]}))
        self.assertTrue(touch.stands_alone({"title": "ok"}, high=True))
        self.assertTrue(touch.stands_alone({"title": "ok", "risk": "high"}))
        self.assertTrue(touch.stands_alone({"title": "delete", "risk": "low"}, high=False))

    def test_names_of_places_are_no_words_of_the_ask(self):
        self.assertFalse(touch.stands_alone({"title": "Fix it", "root": "/x/live-token", "project": "deploy",
                                             "agent": "pay/web", "team": "prod", "role": "release"}))

    def test_split_keeps_the_order(self):
        a, b, c, d = ({"title": title} for title in ("one", "delete", "two", "pay"))
        self.assertEqual(touch.split([a, b, c, d]), [[a, c], [b], [d]])
        self.assertEqual(touch.split([]), [])


if __name__ == "__main__":
    unittest.main()
