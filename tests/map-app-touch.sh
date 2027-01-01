#!/bin/bash
# The Mac app's side of a touch, off screen in a throwaway home: the native list, the message it signs
# (checked by touch.py), and a real key that is made and never used. A software key signs; no prompt.
# Needs macOS and swiftc. Uses the map-check that tests/map-app.sh builds, or builds it.
set -eu
REPO="$(cd "$(dirname "$0")/.." && pwd -P)"
if [ "$(uname -s)" != Darwin ] || ! command -v swiftc >/dev/null 2>&1; then
  echo "  skip  the Mac app needs macOS and swiftc"
  exit 0
fi
[ "${1:-}" = --built ] || bash "$REPO/config/wolfmux/map/app/build.sh" --check >/dev/null
PYTHONPATH="$REPO/config/wolfmux/map:$REPO/tests/map" python3 -B - "$REPO" <<'PY'
import base64
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

import key_place
import touch

repo = Path(sys.argv[1])
build = repo / "config/wolfmux/map/app/build"


def openssl(*arguments):
    return subprocess.run(["/usr/bin/openssl", *map(str, arguments)], check=True, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL).stdout


def new_key(file):
    raw = openssl("ecparam", "-genkey", "-noout", "-name", "prime256v1")
    file.with_suffix(".sec1").write_bytes(raw)
    file.write_bytes(openssl("pkcs8", "-topk8", "-nocrypt", "-in", file.with_suffix(".sec1")))
    return base64.b64encode(openssl("ec", "-in", file, "-pubout", "-outform", "DER")).decode()


def plan(letter, *titles):
    return {"id": letter * 24, "items": [{"n": n, "title": title} for n, title in enumerate(titles)]}


def check(*arguments):
    done = subprocess.run([build / "map-check", *arguments], capture_output=True, text=True, timeout=90)
    assert done.returncode == 0, (done.stdout, done.stderr)
    return done.stdout


with tempfile.TemporaryDirectory(dir="/private/tmp", prefix="map-") as root:
    home, key, other = Path(root) / "home", Path(root) / "key.pem", Path(root) / "other.pem"
    data = home / ".wolfmux"
    (data / "map").mkdir(parents=True, mode=0o700)
    (home / "bin").mkdir()
    (home / ".config/wolfmux/map").mkdir(parents=True)
    (home / ".config/wolfmux/map/server.py").write_text("")
    teamctl = home / "bin/teamctl"
    teamctl.write_text("#!/bin/bash\nexport PYTHONPATH={} TOUCH_TEST_PLACE={}\nexec /usr/bin/python3 -B {} \"$@\"\n".format(
        shlex.quote(f'{repo / "config/wolfmux/map"}:{repo / "tests/map"}'), shlex.quote(root), shlex.quote(str(repo / "tests/map/touch_teamctl.py"))))
    teamctl.chmod(0o755)
    place = key_place.KeyPlace(root).use()
    waiting, picture = data / "waiting.json", build / "touch.png"

    def sheet(signer, *lists):
        waiting.write_text(json.dumps(lists))
        return check("--touch", home, signer, picture)

    public = new_key(key)
    said = sheet(key, plan("a", "Fix it"))
    assert "Touch ID is not set up" in said and "prompt" not in said, said
    print("  pass  without an enrolled key the app says so and asks for nothing")

    place.store(public)
    said = sheet(key, plan("a", "Fix it ü 🐺", 'Say "yes" \\ to / <b>'), plan("b", "Deploy to production"))
    first, second = touch.answers(data)
    assert said.count("prompt ") == 2 and [first["count"], second["count"]] == [2, 1], said
    assert "🐺" in first["text"] and "Deploy" not in first["text"], first
    assert f'code {first["code"]}\n' in said and f'prompt send 2 answers as you. Code {first["code"]}\n' in said, said
    assert f'prompt send 1 answer as you. Code {second["code"]}\n' in said and first["code"] != second["code"], said
    assert 'end "Sent 1."' in said, said
    print("  pass  each list gets its own touch, and the prompt, the list and the record show one code")

    new_key(other)
    said = sheet(other, plan("c", "Which colour for the button? Blue, like the links.", "Merge the docs of the map? Yes."))
    assert "does not fit" in said and "teamctl map confirm" in said and len(touch.answers(data)) == 2, said
    assert len(json.loads(waiting.read_text())) == 1
    print("  pass  a foreign key sends nothing, and the app names the word in the terminal")

    said = sheet(key, {**plan("d", "Fix it"), "breaks": True})
    assert "2. failed" in said and "Some answers may have been sent" in said and "teamctl map confirm" not in said, said
    assert "after a page look: still there" in said, said
    print("  pass  a send that stops in the middle is not called unsent, and the page cannot clear that")

    said = sheet(key, plan("e", *[f"Line {n}" for n in range(15)], "Fix it" + "\n      | " * 200 + "the end"))
    assert said.index("held until the end is seen") < said.index("prompt ") and 'end "Sent 16."' in said, said
    print("  pass  a long list can be confirmed only after its end was on screen")

    # --- the setup, with a fake in place of the administrator window ---
    def setup(signer, step):
        said = check("--touch-setup", home, signer, place.folder, step)
        return said, dict(line.split(" ", 1) for line in said.splitlines())

    name, new_name = touch.key_name(public), touch.key_name(new_key(other))
    place.file.unlink()
    (data / "map/touch/key.json").write_text(json.dumps({"v": 1, "key": public, "enrolled": 1}))
    for step in ("no", "cancel"):
        said, told = setup(key, step)
        assert told["before"] == "none" and told["after"] == "none since 0" and told["discard"] == name, said
        assert told["says"] == '"Cancelled. Nothing was changed."' and told["windows"] == str(int(step == "cancel")), said
        assert list(place.folder.iterdir()) == [], said
    print("  pass  a cancelled question or window stores nothing, and the old file of the user counts for nothing")

    said, told = setup(key, "ok")
    assert "macOS asks for your administrator password once, to store this Mac's Touch ID key." in told["ask"].replace("\\'", "'") and name in told["ask"], said
    assert told["says"] == '"Touch ID works."' and told["after"] == f"{name} since {touch.stored_key()['since']}", said
    assert touch.stored_key()["key"] == public and place.file.stat().st_mode & 0o777 == 0o644, said
    assert place.folder.stat().st_mode & 0o777 == 0o755 and list(place.folder.iterdir()) == [place.file], said
    folder, file = "'/Library/Application Support/Wolfmux'", f"'/Library/Application Support/Wolfmux/touch-{os.getuid()}.json"
    assert told["root"].split(" && ") == [
        f"/bin/mkdir -p -m 0755 {folder}", f"/bin/test ! -L {folder}", f"/usr/sbin/chown root:wheel {folder}",
        f"/bin/chmod -N {folder}", f"/bin/chmod 0755 {folder}", f"/bin/rm -f {file}.new'",
        f"""/usr/bin/printf %s '{{"v":1,"key":"{public}"}}' > {file}.new'""", f"/usr/sbin/chown root:wheel {file}.new'",
        f"/bin/chmod -N {file}.new'", f"/bin/chmod 0644 {file}.new'", f"/bin/mv -fh {file}.new' {file}'"], said
    print("  pass  one fixed root command stores the key; teamctl reads it back and one test touch proves it")

    for step in ("cancel", "broken"):
        said, told = setup(other, step)
        assert told["before"] == name and told["after"].startswith(name) and touch.stored_key()["key"] == public, said
    said, told = setup(other, "ok")
    assert told["before"] == name and told["after"].startswith(new_name) and told["says"] == '"Touch ID works."', said
    print("  pass  a new key takes the old one's place through the same window, and a cancel keeps the old one")

    said, told = setup(key, "otherkey")
    assert "Do not touch the sensor" in told["says"], said
    said, told = setup(key, "badtouch")
    assert "the test touch did not work" in told["says"] and "does not fit" in told["says"], said
    print("  pass  another key in the place gets no touch, and a bad test touch is said")

    said, told = setup(other, "broken")
    assert "macOS did not run the command." in told["says"] and "not stored" in told["says"] and "still in place" in told["says"], said
    assert told["discard"] == new_name, said
    said, told = setup(other, "nothing")
    assert "is not the one this app made" in told["says"] and touch.stored_key()["key"] == public, said
    said, told = setup(other, "unreadable")
    assert "No answer." in told["says"] and "may be stored" in told["says"] and "discard" not in told, said
    said, told = setup(key, "notheld")
    assert "Replace Key" in told["reading"], said
    said, told = setup(key, "notouch")
    assert "the test touch did not work. No touch." in told["says"], said
    said, told = setup(key, "wrongtest")
    assert "Do not touch the sensor" in told["says"], said
    said, told = setup(key, "twice")
    assert told["windows"] == "1" and told["says"] == '"Touch ID works."', said
    assert f"in place of {name}" in told["ask"], said
    print("  pass  every failure says what happened to the key, and two clicks open one window")

    for step, words in (("keep", "Nothing was changed"), ("stays", "still there")):
        said, told = setup(key, step)
        assert words in told["says"] and told["after"].startswith(name) and touch.stored_key()["key"] == public, said
    said, told = setup(key, "remove")
    assert told["root"] == f"/bin/rm -f {file}'" and told["after"] == "none since 0", said
    assert told["says"] == '"The key is removed."' and touch.stored_key() is None, said
    print("  pass  the key is removed through the same window")

    sources = "".join(path.read_text() for path in (repo / "config/wolfmux/map/app/Sources").glob("*.swift"))
    assert sources.count("with administrator privileges") == 1 and sources.count(".window.run(") == 2
    assert sources.count(".setUp()") == sources.count(".remove()") == 1  # The two buttons of the Settings window.
    print("  pass  only the two buttons of the Settings window lead to the administrator window")

    shutil.rmtree(data / "map/touch")
    # Behind a locked screen macOS makes no key that asks for a finger (-25308).
    is_locked = b"<key>CGSSessionScreenIsLocked</key>" in subprocess.run(
        ["/usr/sbin/ioreg", "-n", "Root", "-d1", "-a"], stdout=subprocess.PIPE).stdout
    said = "" if is_locked else check("--touch-key", home)
    if is_locked:
        print("  skip  NOT TESTED: the real key, because the screen is locked. Run this again after unlocking")
    elif said == "not ready\n":
        print("  skip  this Mac has no usable Touch ID right now")
    else:
        name = said.splitlines()[0].removeprefix("name ")
        assert touch.key_name(said.splitlines()[1].removeprefix("public ")) == name, said
        assert "refused " in said, said
        assert {file.stat().st_mode & 0o777 for file in (data / "map/touch").iterdir()} == {0o600}
        print("  pass  a real key is made, and signs nothing without a touch (no prompt)")
PY
