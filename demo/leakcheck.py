#!/usr/bin/env python3
"""leakcheck.py: fail when a cast (or any text file) shows a name that must not be on screen.

    leakcheck.py FILE...          check; exit 1 on a hit
    leakcheck.py --self-test      plant one leak of each kind in a made-up cast; every one must be found

The values are read at run time from the machine (account name, home folder, host names) and
are never written into the repo. Text is checked three ways, because colour codes and cursor
moves can split a word: as it is, with escape codes removed, and with escape codes and all
white space removed. For a .cast file only the output events are checked (their text, joined).
Standard library only.
"""
import json, os, re, subprocess, sys, tempfile

# Words that must not show are kept OUT of the repo: one per line in the file named by the
# environment variable LEAKWORDS_FILE. A line starting with "w:" is matched as a whole word only.
# A full check with a missing or empty file FAILS. --generic checks only /Users/<not demo> and emails.
STATIC, WORD = [], []


def load_words(path):
    global STATIC, WORD
    STATIC, WORD = [], []
    if not path or not os.path.exists(path):
        return False
    for l in open(path).read().split("\n"):
        l = l.strip().lower()
        if l.startswith("w:"):
            WORD.append(l[2:])
        elif l:
            STATIC.append(l)
    return bool(STATIC or WORD)


HOMEPAT = re.compile(r"/Users/(?!demo\b)[^\s/]+")
EMAIL = re.compile(r"[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)+")
ANSI = re.compile(r"\x1b\[[0-9;?<=>!]*[ -/]*[@-~]|\x1b\][^\x07\x1b]*(\x07|\x1b\\)|\x1b[()][A-Za-z0-9]|\x1b[=>MNOP78cDEHZ]")


def sh(*cmd):
    try:
        return subprocess.run(cmd, capture_output=True, text=True, timeout=5).stdout.strip()
    except Exception:
        return ""


def runtime_values():
    vals = {}
    home = os.path.expanduser("~")
    vals["account name"] = os.environ.get("USER") or sh("id", "-un")
    vals["real home path"] = home
    for k, cmd in (("hostname", ["hostname"]), ("hostname -s", ["hostname", "-s"]),
                   ("ComputerName", ["scutil", "--get", "ComputerName"]),
                   ("LocalHostName", ["scutil", "--get", "LocalHostName"])):
        v = sh(*cmd)
        if v:
            vals[k] = v
    return {k: v for k, v in vals.items() if v and len(v) >= 3}


def text_of(path):
    raw = open(path, errors="replace").read()
    if path.endswith(".cast"):
        out = []
        for line in raw.splitlines()[1:]:
            try:
                e = json.loads(line)
            except ValueError:
                continue
            if len(e) >= 3 and e[1] == "o":
                out.append(e[2])
        return "".join(out)
    return raw


def findings(text, vals):
    forms = {"as is": text, "codes removed": ANSI.sub("", text)}
    forms["codes and white space removed"] = re.sub(r"\s+", "", forms["codes removed"])
    # box borders and wrapped lines: drop the drawing characters too
    forms["codes, borders and white space removed"] = re.sub(r"[\u2500-\u257f|]", "", forms["codes and white space removed"])
    hits = []
    for form, t in forms.items():
        low = t.lower()
        for label, v in vals.items():
            probe = v.lower() if form in ("as is", "codes removed") else re.sub(r"\s+", "", v.lower())
            if probe in low:
                hits.append((label, form))
        for w in STATIC:
            if w in low:
                hits.append(("word '%s'" % w, form))
        for w in WORD:
            if re.search(r"\b%s\b" % w, low):
                hits.append(("word '%s'" % w, form))
        if HOMEPAT.search(forms["codes removed"]):
            hits.append(("a home folder other than /Users/demo", form))
        if EMAIL.search(t if form in ("as is", "codes removed") else forms["codes removed"]):
            hits.append(("an email address", form))
    return sorted(set(hits))


def check(path, vals):
    try:
        text = text_of(path)
    except OSError as e:
        print("LEAK  %s: cannot read (%s)" % (path, e.__class__.__name__))
        return False
    if not text.strip():
        print("LEAK  %s: empty: nothing was recorded" % path)
        return False
    hits = findings(text, vals)
    for label, form in hits:
        print("LEAK  %s: %s (%s)" % (path, label, form))
    if not hits:
        print("clean %s" % path)
    return not hits


def self_test(vals):
    ok = True
    cases = dict(vals)
    cases["an email address"] = "someone@example.org"
    load_words(None)
    STATIC.append("zebra-secret"); WORD.append("quokka")
    cases["a listed word"] = "zebra-secret"
    cases["a listed whole word"] = "quokka"
    for label, planted in cases.items():
        # split the planted text with a colour code in the middle, the way a terminal can
        mid = max(1, len(planted) // 2)
        split = planted[:mid] + "\x1b[1m" + planted[mid:]
        for body in (planted, split):
            with tempfile.NamedTemporaryFile("w", suffix=".cast", delete=False) as f:
                f.write(json.dumps({"version": 2, "width": 80, "height": 24}) + "\n")
                f.write(json.dumps([0.1, "o", "line before " + body + " line after\r\n"]) + "\n")
            found = bool(findings(text_of(f.name), vals if label in vals else {}))
            os.unlink(f.name)
            print("self-test %-16s %-14s %s" % (label, "split" if body is split else "plain", "found" if found else "MISSED"))
            ok = ok and found
    # and a clean cast must pass
    with tempfile.NamedTemporaryFile("w", suffix=".cast", delete=False) as f:
        f.write(json.dumps({"version": 2, "width": 80, "height": 24}) + "\n")
        f.write(json.dumps([0.1, "o", "verify passed: t1 in /Users/demo/.wolfmux\r\n"]) + "\n")
    clean = not findings(text_of(f.name), vals)
    os.unlink(f.name)
    print("self-test clean cast            %s" % ("passes" if clean else "WRONGLY FLAGGED"))
    return ok and clean


def main():
    args = sys.argv[1:]
    generic = "--generic" in args
    args = [a for a in args if a != "--generic"]
    vals = {} if generic else runtime_values()
    if args == ["--self-test"]:
        sys.exit(0 if self_test(runtime_values()) else 1)
    if not args:
        sys.exit("usage: leakcheck.py [--generic] FILE... | --self-test")
    if not generic and not load_words(os.environ.get("LEAKWORDS_FILE")):
        sys.exit("FAIL: LEAKWORDS_FILE is missing or empty: the full leak check cannot run")
    ok = all([check(p, vals) for p in args])
    sys.exit(0 if ok else 1)


if __name__ == "__main__":
    main()
