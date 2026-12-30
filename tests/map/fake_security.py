#!/usr/bin/python3
"""In place of /usr/bin/security in the COPY of the tree that test_settings_key.py makes. It never touches a
Keychain: its items are in chain.json beside it. "mode" there says how a write goes wrong."""

import json
import os
from pathlib import Path
import re
import shlex
import subprocess
import sys

HERE = Path(__file__).resolve().parent
CHAIN = HERE / "chain.json"
PLACES = ("/private/tmp", "/private/var/tmp")


def save(chain):
    CHAIN.write_text(json.dumps(chain))


def store(chain, line):
    given = shlex.split(line)
    named = {flag: given[given.index(flag) + 1] for flag in ("-s", "-a", "-l", "-w")}
    secret = named["-w"]
    chain["seen_in_ps"] = chain.get("seen_in_ps", False) or secret.encode() in arguments_of_all()
    chain["seen_in_files"] = [str(file) for place in (*PLACES, chain["temporary"]) for file in Path(place).glob("*")
                              if is_plain(file) and secret.encode() in file.read_bytes()]
    if chain.get("mode") == "refuse":
        return
    items = [item for item in chain["items"] if (item["service"], item["account"]) != (named["-s"], named["-a"])]
    if chain.get("mode") != "lose":
        items.append({"service": named["-s"], "account": named["-a"], "label": named["-l"], "changed": "20270101000000Z",
                      "key": secret if chain.get("mode") != "other" else "someone-elses-key"})
    chain["items"] = items


def arguments_of_all():
    """The arguments of every process. The checks of a task run in a sandbox that starts no set-uid program, and ps is
    one; pgrep is not, and shows the same arguments (-a: also those of the processes above this one)."""
    try:
        return subprocess.run(["/bin/ps", "-Aww", "-o", "args="], stdout=subprocess.PIPE, check=True).stdout
    except PermissionError:
        return subprocess.run(["/usr/bin/pgrep", "-afl", "."], stdout=subprocess.PIPE, check=True).stdout


def is_plain(file):
    try:
        with open(file, "rb"):
            return file.is_file() and not file.is_symlink() and file.stat().st_size < 1_000_000
    except OSError:
        return False


def main(arguments):
    chain = json.loads(CHAIN.read_text())
    chain.setdefault("calls", []).append(arguments)
    chain.setdefault("environments", []).append(dict(os.environ))  # what every child of teamctl gets
    status = 0
    if arguments == ["-i"]:
        for line in sys.stdin.read().splitlines():
            chain.setdefault("lines", []).append(re.sub(r" -w .*", " -w (key)", line))
            store(chain, line)
    else:
        named = dict(zip(arguments[1::2], arguments[2::2]))
        found = [item for item in chain["items"] if item["service"] == named["-s"] and named.get("-a", item["account"]) == item["account"]]
        if chain.get("mode") == "locked":
            status = 36
        elif not found:
            status = 44
        elif arguments[0] == "delete-generic-password":
            if chain.get("mode") != "refuse":
                chain["items"].remove(found[0])
        elif arguments[-1] == "-w":
            print(found[0]["key"])
        else:
            print('keychain: "/made/up"\nclass: "genp"\nattributes:')
            print(f'    "acct"<blob>="{found[0]["account"]}"')
            print(f'    "mdat"<timedate>=0x00  "{found[0]["changed"]}\\000"')
            chain["reads"] = chain.get("reads", 0) + 1
            if chain["reads"] == chain.get("swap_after"): # another program changes the item between two reads
                chain["items"] = chain["swap"]
    save(chain)
    return status


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
