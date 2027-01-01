#!/bin/bash
# The app's sheet for one signed act: real signing code, a stand-in for teamctl, a software key. Never a finger.
set -euo pipefail
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
if [ "$(uname -s)" != Darwin ] || ! command -v swiftc >/dev/null; then
  echo "  skip  the app needs macOS and swiftc"; exit 0
fi
[ "${1:-}" = --built ] || "$REPO/config/wolfmux/map/app/build.sh" --check
PYTHONPATH="$REPO/config/wolfmux/map:$REPO/tests/map" exec python3 -B - "$REPO" <<'PY'
import base64, json, os, re, shlex, subprocess, sys, tempfile
from pathlib import Path

import key_place

repo = Path(sys.argv[1])
build = repo / "config/wolfmux/map/app/build"


def openssl(*arguments):
    return subprocess.run(["/usr/bin/openssl", *map(str, arguments)], check=True, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL).stdout


def new_key(file):
    file.with_suffix(".sec1").write_bytes(openssl("ecparam", "-genkey", "-noout", "-name", "prime256v1"))
    file.write_bytes(openssl("pkcs8", "-topk8", "-nocrypt", "-in", file.with_suffix(".sec1")))
    return base64.b64encode(openssl("ec", "-in", file, "-pubout", "-outform", "DER")).decode()


with tempfile.TemporaryDirectory(dir="/private/tmp", prefix="map-") as root:
    home = Path(root) / "home"
    data = home / ".wolfmux"
    for folder in (data, home / "bin", home / ".config/wolfmux/map"):
        folder.mkdir(parents=True)
    (home / ".config/wolfmux/map/server.py").write_text("")
    teamctl = home / "bin/teamctl"
    teamctl.write_text("#!/bin/bash\nexport PYTHONPATH={} TOUCH_TEST_PLACE={}\nexec /usr/bin/python3 -B {} \"$@\"\n".format(
        shlex.quote(f'{repo / "config/wolfmux/map"}:{repo / "tests/map"}'), shlex.quote(root), shlex.quote(str(repo / "tests/map/act_teamctl.py"))))
    teamctl.chmod(0o755)
    key, other = Path(root) / "key.pem", Path(root) / "other.pem"
    key_place.KeyPlace(root).use().store(new_key(key))
    new_key(other)
    NOTE = {"act": "example-note", "project": "p", "team": "garden", "wish": {"note": "x"}}
    FOUND = {"act": "team-found", "project": None, "team": "roses", "wish": {"purpose": "Grow roses"}}
    END = {"act": "team-end", "project": "p", "team": "roses", "wish": {}}

    def calls():
        return [json.loads(line) for line in (data / "calls.jsonl").read_text().splitlines()]

    def verbs():
        return [line[1] for line in calls()]

    def sheet(request, *steps, signer=key, picture="act.png", **mode):
        for name in ("calls.jsonl", "acts.jsonl", "teams.jsonl"):
            for file in data.rglob(name):
                file.unlink()
        (data / "calls.jsonl").write_text("")
        (data / "mode.json").write_text(json.dumps(mode))
        done = subprocess.run([build / "map-check", "--act", home, signer, build / picture, json.dumps(request), *steps],
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, timeout=60)
        assert done.returncode == 0, done.stdout
        return done.stdout

    def passed(text):
        print(f"  pass  {text}", flush=True)

    said = sheet(NOTE, "picture", "other", "confirm", text="Write a note ü 🐺\n  <b> \"yes\" \\")
    code = re.search(r"code (\S+) held true ready true", said)
    assert code and f"prompt do this one act as you. Code {code[1]}\n" in said and "🐺" in said and "<b>" in said, said
    assert "other busy" in said and "The note is written." in said and said.endswith("word done\n"), said
    assert verbs() == ["ask", "answer"] and calls()[0][3] == {k: NOTE[k] for k in ("project", "team", "wish")}, calls()
    passed("the whole text and one code, a second without the button, one touch, one word; another request changes nothing")

    said = sheet(NOTE, "close")
    assert said.endswith("word cancelled\n") and verbs() == ["ask"] and "prompt" not in said, said
    said = sheet(NOTE, "no-finger", "confirm")
    assert said.count("prompt ") == 2 and said.endswith("word done\n") and verbs() == ["ask", "answer"], said
    passed("closing the sheet does nothing; a missed touch sends nothing and can be tried again")

    said = sheet(NOTE, "confirm", signer=other)
    assert "Nothing was done." in said and said.endswith("word refused\n") and verbs() == ["ask", "answer"], said
    passed("the signature of another key is refused")

    said = sheet(NOTE, "confirm", "end", "confirm", text="line\n" * 200 + "the end")
    assert said.index("ready false") < said.index("prompt ") and said.count("prompt ") == 1 and said.endswith("word done\n"), said
    passed("a long text can be confirmed only after its end was on screen")

    said = sheet(NOTE, "confirm", late=80)
    assert verbs() == ["ask", "ask", "answer"] and said.endswith("word done\n"), said
    said = sheet(NOTE, "confirm", late=80, changes=True)
    assert verbs() == ["ask", "ask"] and "prompt" not in said and "This has changed. Read it again." in said, said
    passed("an old question is asked again, and a changed one must be read again")

    for mode, word, asked in (({"refuses": 77}, "refused", ["ask", "answer"]), ({"refuses": 64}, "refused", ["ask", "answer", "state"]),
                              ({"word": "partly"}, "partly", ["ask", "answer", "state"]), ({"word": "failed"}, "failed", ["ask", "answer", "state"]),
                              ({"dies": True}, "unknown", ["ask", "answer", "state"])):
        said = sheet(NOTE, "confirm", **mode)
        assert said.endswith(f"word {word}\n") and verbs() == asked, (mode, said, verbs())
    assert "does not know how it ended" in said, said
    passed("refused, partly, failed and unknown come from the record of teamctl, and nothing is sent twice")

    for lies in ({"act": "task-close"}, {"data": "/"}, {"v": 2}, {"number": "x\nends 1"}, {"body": "{}"},
                 {"body": json.dumps({"v": 1, "act": "example-note", "team": "roses", "text": "x"})}):
        said = sheet(NOTE, "confirm", lies=lies)
        assert "prompt" not in said and said.endswith("word refused\n"), (lies, said)
    passed("an answer about another act, team or data folder is never shown for a touch")

    capture = {"nativeCapture": {"recipient": {"root": "/made/up", "project": "Display name",
                                               "projectID": "up-123456", "team": "garden"},
                                 "line": "Draft line", "note": "A note 🐺\nSecond line"}}
    said = sheet(capture, "confirm", text="Draft line\nA note 🐺\nSecond line", done_text="m1")
    assert "A note 🐺" in said and "Sent to the garden lead (m1)." in said and said.endswith("word done\n"), said
    assert calls()[0] == ["act", "ask", "capture-send", {"project": "up-123456", "team": "garden", "wish": {
        "role": "lead", "line": "Draft line", "note": "A note 🐺\nSecond line", "picture": None}}], calls()
    for step in ("quit", "quit-signing"):
        said = sheet(capture, step)
        assert said.endswith("word cancelled\n") and verbs() == ["ask"], said
    said = sheet(capture, "quit-running", answer_delay=30)
    assert "quit deferred while teamctl runs" in said and "Delivery is unconfirmed." in said, said
    assert said.endswith("word unknown\n") and verbs() == ["ask", "answer"], said
    passed("Quit cancels a waiting capture; a stuck send stops at the deadline with unconfirmed delivery")
    capture["nativeCapture"]["recipient"]["root"] = "/another/project"
    said = sheet(capture, "confirm")
    assert "different project" in said and "prompt" not in said and verbs() == ["ask"], said
    passed("native capture carries the reviewed text to one chosen lead and refuses a different project")

    said = sheet(END, "confirm", "tick:lead", "picture", "confirm", "tick:docs", "confirm", picture="act-end.png", people=["lead", "docs"])
    shown = re.findall(r"ready (true|false) ticks \[(.*?)\]", said)
    assert all((ready == "true") == (ticks == "lead=1 docs=1") for ready, ticks in shown) and said.count("prompt ") == 1, said
    codes = re.findall(r"code (\S+)", said)
    assert len(set(codes)) == 3 and f"prompt end this team as you. Code {codes[-1]}\n" in said and said.endswith("word done\n"), said
    assert [line[3]["people"] for line in calls() if line[1] == "ask"] == [[], ["lead"], ["lead", "docs"]], calls()
    said = sheet(END, "tick:lead", "tick:lead", "confirm", people=["lead"])
    assert "prompt" not in said and said.endswith("word cancelled\n"), said
    passed("a team with somebody at work ends only with a tick for each, and each tick is a new code")

    said = sheet(FOUND, "confirm")
    assert "prompt start this team as you." in said and "Grow roses" in said and said.endswith("word done\n"), said
    assert calls()[0][3] == {"folder": "/made/up", "team": "roses", "purpose": "Grow roses"}, calls()
    assert "not a request" in sheet({**FOUND, "wish": {"purpose": "x", "folder": "/"}})
    passed("a new team in the folder that the person chose, never one from the page")
PY
