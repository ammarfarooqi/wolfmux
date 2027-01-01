#!/bin/bash
# The Mac app's side of a touch for one agent's terminal, off screen and in a throwaway folder: the sheet, the
# prompt's words, what ends them, and the signature (checked by touch.py). A software key signs; no prompt.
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
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

from key_place import KeyPlace
import term_touch

repo = Path(sys.argv[1])
build = repo / "config/wolfmux/map/app/build"


def openssl(*arguments):
    return subprocess.run(["/usr/bin/openssl", *map(str, arguments)], check=True, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL).stdout


with tempfile.TemporaryDirectory(dir="/private/tmp", prefix="map-") as root:
    data, key = Path(root), Path(root) / "key.pem"
    (data / "map").mkdir(mode=0o700)
    raw = openssl("ecparam", "-genkey", "-noout", "-name", "prime256v1")
    (data / "sec1").write_bytes(raw)
    key.write_bytes(openssl("pkcs8", "-topk8", "-nocrypt", "-in", data / "sec1"))
    KeyPlace(data).use().store(base64.b64encode(openssl("ec", "-in", key, "-pubout", "-outform", "DER")).decode())

    rights = term_touch.TouchRights(lambda: data)
    target = term_touch.Target("made/map/reader", "made-up", "%1", "1", "now")
    asked = rights.prepare(target, "read", "t" * 43, rights.drop_question())
    (data / "question.json").write_text(json.dumps(asked))
    done = subprocess.run([build / "map-check", "--terminal-touch", data], capture_output=True, text=True, timeout=120)
    assert done.returncode == 0 and "all checks passed" in done.stdout, (done.stdout, done.stderr)
    shutil.copy(data / "sheet.png", build / "terminal-touch.png")
    print("  pass  one press, one click, one touch; Lock, a locked screen, sleep and Not Now send nothing")

    plan, turn = rights.take(asked["id"], (data / "signature").read_text())
    rights.give(plan, turn)
    assert rights.collect("t" * 43)["touch"] == {"agent": "made/map/reader", "access": "read"}
    print("  pass  the server takes the app's signature, for that agent and to read only")
PY
