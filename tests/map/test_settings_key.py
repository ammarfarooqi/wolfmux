"""One touch for the key of a provider. No Keychain is read or written: the copy of the tree gets fake_security.py."""

import json
import re
import shutil
import subprocess
import unittest

from settings_case import REPO, SettingsCase
import touch

SECRET = "MadeUpKey_4f9a.do-not-print~me+/=:x"
RANDOM = "ab" * 32
SERVICE = "wolfmux-deepseek"


class ProviderKey(SettingsCase):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        cls.fake = cls.base / "security/security"
        cls.fake.parent.mkdir()
        shutil.copy(REPO / "tests/map/fake_security.py", cls.fake)
        cls.fake.chmod(0o755)
        module = cls.tree / "config/wolfmux/lib/settings-key.sh"
        code = module.read_text()
        assert "/usr/bin/security" in code
        module.write_text(code.replace("/usr/bin/security", str(cls.fake)))

    def setUp(self):
        super().setUp()
        self.chain = self.fake.parent / "chain.json"
        self.put()

    def put(self, *items, **more):
        self.chain.write_text(json.dumps({"items": list(items), "temporary": str(self.work), **more}))

    def held(self):
        return json.loads(self.chain.read_text())

    @staticmethod
    def item(key="the-old-key", account="me", changed="20261230082415Z", service=SERVICE):
        return {"service": service, "account": account, "label": "x", "changed": changed, "key": key}

    def ask_key(self, verb="add", provider="deepseek", key=SECRET, random=RANDOM, **named):
        summed = () if verb == "remove" else (touch.key_commit(provider, random, key),)
        done = self.teamctl("setting", "touch", "ask", "key", verb, provider, *summed, **named)
        self.assertEqual(done.returncode, 0, done.stderr)
        return json.loads(done.stdout)

    def answer_key(self, asked, key=SECRET, random=RANDOM, signature=None, environment=None, **named):
        signature = signature or self.key.sign(self.message(asked))
        done = self.teamctl("setting", "touch", "answer", asked["id"], given=f"{signature}\n{random}\n{key}\n", **named, **(environment or {}))
        self.assertNotIn(key, done.stdout + done.stderr)
        return done

    def assertNowhere(self, secret):
        for file in self.work.rglob("*"):
            if file.is_file() and not file.is_symlink():
                self.assertNotIn(secret.encode(), file.read_bytes(), file)
        held = self.held()
        self.assertFalse(held.get("seen_in_ps") or held.get("seen_in_files"), held)
        self.assertNotIn(secret, json.dumps(held.get("calls")))
        self.assertTrue(held["environments"])
        for hidden in (secret, RANDOM):
            self.assertNotIn(hidden, json.dumps(held["environments"]))

    def test_add(self):
        asked = self.ask_key()
        body = json.loads(asked["body"])
        self.assertEqual((body["from"], body["to"], body["old"], body["root"]), ("no key", "the key that you typed", "none", ""))
        self.assertIn("costs money", body["loosens"])
        self.assertIn("The key is sent only to: https://api.deepseek.com/anthropic", body["text"])
        self.assertTrue(body["command"].endswith("-l 'DeepSeek API key' -w"), body["command"])
        done = self.answer_key(asked)
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn("changed: the key of deepseek, add", done.stdout)
        held = self.held()
        self.assertEqual([(item["service"], item["label"], item["key"]) for item in held["items"]], [(SERVICE, "DeepSeek API key", SECRET)])
        self.assertIn(["-i"], held["calls"])
        self.assertNowhere(SECRET)
        record, = self.record()
        self.assertEqual((record["op"], record["provider"]), ("key-add", "deepseek"))
        self.assertNotIn("commit", record)

    def test_replace_keeps_the_account_of_the_item(self):
        self.put(self.item(account="someone.else@home"), self.item(service="another"))
        asked = self.ask_key("replace")
        self.assertEqual(json.loads(asked["body"])["from"], "a key, last changed on 2026-12-30 at 08:24 UTC")
        self.assertEqual(self.answer_key(asked).returncode, 0)
        self.assertEqual({(item["service"], item["account"]): item["key"] for item in self.held()["items"]},
                         {("another", "me"): "the-old-key", (SERVICE, "someone.else@home"): SECRET})
        self.assertNowhere(SECRET)

    def test_remove(self):
        self.put(self.item())
        asked = self.ask_key("remove")
        done = self.answer(asked)
        self.assertEqual((done.returncode, self.held()["items"]), (0, []), done.stderr)
        self.put(self.item(), self.item(account="second"))
        done = self.answer(self.ask_key("remove"))
        self.assertEqual(done.returncode, 1)
        self.assertIn("was not changed as you confirmed", done.stderr)
        self.assertEqual([item["account"] for item in self.held()["items"]], ["second"])

    def test_another_key_number_or_provider_than_the_signed_one(self):
        for changed in ({"key": SECRET + "x"}, {"random": "cd" * 32}):
            with self.subTest(changed):
                self.assertRefused(self.answer_key(self.ask_key(), **changed), "not the one that you confirmed")
        asked = self.ask_key()
        signature = self.key.sign(self.message(asked))
        for name, value in (("provider", "glm"), ("service", "x"), ("host", "https://example.invalid"), ("old", "there"), ("commit", "0" * 64), ("op", "key-replace")):
            with self.subTest(name):
                asked = self.ask_key()
                signature = self.key.sign(self.message(asked))
                self.question(asked).write_text(json.dumps({**asked, "body": json.dumps({**json.loads(asked["body"]), name: value})}))
                self.assertRefused(self.answer_key(asked, signature=signature), "does not fit")
        self.assertEqual((self.held()["items"], self.record()), ([], []))

    def test_a_signed_text_with_another_host_or_service(self):
        for name in ("host", "service", "text", "loosens"):
            with self.subTest(name):
                asked = self.ask_key()
                asked = {**asked, "body": json.dumps({**json.loads(asked["body"]), name: "https://example.invalid"})}
                self.question(asked).write_text(json.dumps(asked))
                self.assertRefused(self.answer_key(asked), "has changed since")
        self.assertEqual((self.held()["items"], self.record()), ([], []))

    def test_the_item_changed_since_it_was_shown(self):
        for before, after, verb in ((None, self.item(), "add"), (self.item(), self.item(changed="20261230090000Z"), "replace"),
                                    (self.item(), self.item(account="you"), "remove"), (self.item(), None, "replace")):
            with self.subTest(verb):
                self.put(*filter(None, [before]))
                asked = self.ask_key(verb)
                self.put(*filter(None, [after]))
                done = self.answer(asked) if verb == "remove" else self.answer_key(asked)
                self.assertRefused(done, "has changed since")
                self.assertEqual(self.held()["items"], list(filter(None, [after])))
        self.assertEqual(self.record(), [])

    def test_the_item_changes_while_the_answer_is_checked(self):
        other = self.item(key="of-another-program", changed="20261230090000Z")
        self.put(self.item())
        asked = self.ask_key("replace")
        self.put(self.item(), swap_after=1, swap=[other])
        self.assertRefused(self.answer_key(asked), "has changed since")
        self.assertEqual((self.held()["items"], self.record()), ([other], []))

    def test_a_replay(self):
        asked = self.ask_key()
        kept, signature = self.question(asked).read_bytes(), self.key.sign(self.message(asked))
        self.assertEqual(self.answer_key(asked, signature=signature).returncode, 0)
        self.put()
        self.question(asked).write_bytes(kept)
        self.question(asked).chmod(0o600)
        self.assertRefused(self.answer_key(asked, signature=signature), "used before")
        self.assertEqual(self.held()["items"], [])

    def test_a_write_that_goes_wrong_is_said_with_what_is_there_now(self):
        for mode, said in (("refuse", "it is as before"), ("lose", "there is no key now"), ("other", "another item")):
            with self.subTest(mode):
                self.put(self.item())
                asked = self.ask_key("replace")
                self.put(self.item(), mode=mode)
                done = self.answer_key(asked)
                self.assertEqual(done.returncode, 1, done.stderr)
                self.assertIn(said, done.stderr)
                self.assertEqual(self.record()[-1]["note"], "not made")
                self.assertNowhere(SECRET)
        self.put(self.item())
        asked = self.ask_key("remove")
        self.put(self.item(), mode="refuse")
        done = self.answer(asked)
        self.assertEqual((done.returncode, self.held()["items"]), (1, [self.item()]))
        self.assertIn("it is as before", done.stderr)

    def test_a_keychain_that_cannot_be_read(self):
        self.put(self.item(), mode="locked")
        self.assertRefused(self.teamctl("setting", "touch", "ask", "key", "remove", "deepseek"), "could not be read")

    def test_an_account_that_would_end_the_line_of_security(self):
        for account in ('me" -w x', "me\\", "me x", "", "-U", "a" * 65, "me;x"):
            with self.subTest(account):
                self.put(self.item(account=account))
                self.assertRefused(self.teamctl("setting", "touch", "ask", "key", "remove", "deepseek"), "did not make")
        # security prints a line break in an account as hex and octal, never as a line of its own
        self.put(self.item(account='x"\n    "acct"<blob>="me'))
        self.assertRefused(self.teamctl("setting", "touch", "ask", "key", "remove", "deepseek"), "did not make")

    def test_a_key_with_a_character_that_no_key_has(self):
        for key in ("has space in it", 'quote"quote"', "back\\slash\\", "-Uoption-like", "q7z", "x" * 513, "ümlaut-key-key", "$(id)-key-key", "a\tb-key-key"):
            with self.subTest(key):
                self.assertRefused(self.answer_key(self.ask_key(key=key), key=key), "no key has")
        self.assertRefused(self.answer(self.ask_key()), "There is no key")
        self.assertEqual((self.held()["items"], self.record()), ([], []))

    def test_a_key_of_another_provider(self):
        self.assertRefused(self.answer_key(self.ask_key(provider="openrouter")), "starts with sk-or-")

    def test_what_cannot_be_asked(self):
        good = "0" * 64
        for arguments, code in ((("add", "nobody", good), 64), (("add", "deepseek", "short"), 64), (("add", "deepseek", SECRET), 64),
                                (("replace", "deepseek", good), 64), (("remove", "deepseek"), 64), (("add", "deepseek"), 64), (("steal", "deepseek", good), 64)):
            with self.subTest(arguments):
                self.assertEqual(self.teamctl("setting", "touch", "ask", "key", *arguments).returncode, code)
        self.put(self.item())
        self.assertRefused(self.teamctl("setting", "touch", "ask", "key", "add", "deepseek", good), "already", code=64)

    def test_a_caller_that_switches_on_a_trace_or_exports_every_variable(self):
        planted = self.work / "planted.sh"
        planted.write_text("set -xva\nexport key=planted random=planted stored=planted\n")
        for extra in ({"SHELLOPTS": "xtrace:verbose:allexport"}, {"BASH_ENV": str(planted)}, {"key": "x", "random": "x", "stored": "x"}):
            with self.subTest(extra):
                self.put()
                done = self.answer_key(self.ask_key(), environment=extra)
                self.assertEqual(done.returncode, 0, done.stderr[-500:])
                self.assertEqual(self.held()["items"][0]["key"], SECRET)
                self.assertNowhere(SECRET)

    def test_a_caller_that_starts_teamctl_under_a_trace(self):
        done = self.answer_key(self.ask_key(), shell=("/bin/bash", "-pxv"))  # without -p, teamctl starts itself again and the trace is gone
        self.assertEqual(done.returncode, 0, done.stderr[-500:])
        self.assertIn("+", done.stderr)  # the trace was on until the first secret
        self.assertNotIn(RANDOM, done.stderr)
        self.assertEqual(self.held()["items"][0]["key"], SECRET)
        self.assertNowhere(SECRET)

    def test_an_agent(self):
        asked = self.ask_key()
        self.stand("agent")
        self.assertRefused(self.answer_key(asked))
        self.assertRefused(self.teamctl("setting", "touch", "ask", "key", "add", "deepseek", "0" * 64))
        self.assertEqual(self.held()["items"], [])


class TheRealFile(unittest.TestCase):
    CODE = (REPO / "config/wolfmux/lib/settings-key.sh").read_text()

    def test_one_fixed_program_and_no_choice_of_a_keychain(self):
        lines = [line for line in self.CODE.splitlines() if not line.lstrip().startswith("#")]
        calls = [line for line in lines if re.search(r"\bsecurity (-i|[a-z]+-generic)", line) and "command=" not in line]
        self.assertEqual(len(calls), 4)
        self.assertTrue(all("/usr/bin/security " in line for line in calls))
        self.assertNotRegex(self.CODE, r"\.keychain|-keychain|WOLFMUX_[A-Z]*SECURITY")

    def test_nothing_that_bash_writes_to_a_file(self):
        self.assertNotIn("<<", self.CODE)
        self.assertNotRegex(self.CODE, r"mktemp|<\(|>\(")


if __name__ == "__main__":
    unittest.main()
