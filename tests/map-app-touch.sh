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
PYTHONPATH="$REPO/config/wolfmux/map" python3 -B - "$REPO" <<'PY'
import base64
import json
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import time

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
    teamctl.write_text("#!/bin/bash\nexport PYTHONPATH={}\nexec /usr/bin/python3 -B {} \"$@\"\n".format(
        shlex.quote(str(repo / "config/wolfmux/map")), shlex.quote(str(repo / "tests/map/touch_teamctl.py"))))
    teamctl.chmod(0o755)
    waiting, picture = data / "waiting.json", build / "touch.png"

    def sheet(signer, *lists):
        waiting.write_text(json.dumps(lists))
        return check("--touch", home, signer, picture)

    public = new_key(key)
    said = sheet(key, plan("a", "Fix it"))
    assert "Touch ID is not set up" in said and "prompt" not in said, said
    print("  pass  without an enrolled key the app says so and asks for nothing")

    touch.enroll(data, public, time.time())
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
        assert touch.key_name(touch.offered(data)) == name, said
        assert "refused " in said, said
        assert {file.stat().st_mode & 0o777 for file in (data / "map/touch").iterdir()} == {0o600}
        print("  pass  a real key is made and offered, and signs nothing without a touch (no prompt)")
PY
