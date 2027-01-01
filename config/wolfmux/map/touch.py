"""One Touch ID signature in place of the word of `teamctl map confirm`, or of the human's terminal
for one settings change.

The Mac app holds a key that only the Secure Enclave can use, and only with a finger on the
sensor. teamctl makes everything the key signs and checks the signature itself: "the app says yes"
is worth nothing, because any program of the same user can say it.

    challenge()  the list, its text and a one-time number, for the app to show and sign
    accept()     raises Refused unless the signature is good; a number works for one try only
    signed_item()   checks the same signature once more, for one answer, just before it is sent
    stored_key() the public key and its date, from the one place that only an administrator can write
    ask_test(), take_test()   one touch that changes nothing, after the key was set up
    ask_change(), take_change(), spend()   the same for one settings change (lib/settings-proof.sh)

The first signed line says what the signature is for, so one for a list is none for a setting.
The Mac app has the public key stored by one fixed command behind the administrator window of macOS
(TouchSetup.swift). Nothing here writes it, moves its place or takes a key from anywhere else.
The touch does not protect against other programs that run under your account. The prompt and the
text show the same short code, and answers() and changes() list all that was ever accepted.
"""

import base64
import binascii
import contextlib
import fcntl
import hashlib
import hmac
import json
import os
import re
import secrets
import stat
import subprocess
import sys
import time
import unicodedata

PURPOSE = "wolfmux map: send this answer list as the human"
SETTINGS_PURPOSE = "wolfmux settings: change this one setting as the human"
TEST_PURPOSE = "wolfmux touch id: a test that changes nothing"
KEY_PURPOSE = "wolfmux settings: this key of this provider"
LIFE = 120
CLOCK_SLACK = 5
SENDING = 600  # How long after its end a signed list may still be sent, one answer after another.
FILE_LIMIT = 2 * 1024 * 1024
LOG_LIMIT = 64 * 1024 * 1024
MAX_ITEMS = 20
OPENSSL = "/usr/bin/openssl"  # Never searched for: a program in PATH could say "Verified OK".
OPENSSL_SECONDS = 10

LIST_ID = re.compile(r"[A-Za-z0-9_-]{22,64}")
# The one DER form of an uncompressed P-256 public key: this head, then 64 bytes.
P256_HEAD = bytes.fromhex("3059301306072a8648ce3d020106082a8648ce3d03010703420004")
P256_LENGTH = len(P256_HEAD) + 64
SIGNATURE_LIMIT = 72

# Fixed: no argument, variable or setting leads anywhere else, and there is no second place.
KEY_PARENT = "/Library/Application Support"
KEY_FOLDER = "Wolfmux"
KEY_OWNER = 0
KEY_LIMIT = 4096
TEST_FILE = "test.json"
ANSWERS_FILE = "answers.jsonl"
USED_FILE = "settings.jsonl"
USED_WAIT = 10


class Refused(Exception):
    """Nothing is sent. The text is shown to the person."""


# --- what is signed -----------------------------------------------------------------------------

def _canonical(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":"))


def digest(body):
    return hashlib.sha256(body.encode()).hexdigest()


def message(data, list_id, body_digest, number, ends):
    """The bytes the key signs. Touch.swift builds the same ones."""
    return "\n".join([PURPOSE, "v1", f"data {data}", f"list {list_id}", f"digest {body_digest}",
                      f"number {number}", f"ends {ends}", ""]).encode()


def _base32(content, length):
    return base64.b32encode(hashlib.sha256(content).digest()).decode()[:length]


def short_code(signed):
    """Stands in the prompt and beside the list, so that a person can see they belong together."""
    text = _base32(signed, 6)
    return f"{text[:3]}-{text[3:]}"


def key_name(public):
    """80 bits of the key's digest: long enough that no other key can be made to match it."""
    text = _base32(_key_bytes(public), 16)
    return "-".join(text[at:at + 4] for at in range(0, 16, 4))


# --- which answers stand alone ------------------------------------------------------------------

# Whole stems anywhere in a word, and short ones only where a word starts ("reproduce" is no "prod").
_RISKY = re.compile(
    r"production|proddb|credential|password|passwd|passphrase|secret|token|payment|delet"
    r"|\b(?:prod(?!uc)|prd|live\b|deploy|releas|publish|rollout|roll out|migrat"
    r"|remov|drop|destroy|purg|wip(?:e|ing)|eras|truncat|overwrit|reset|revok|rotat"
    # a branch name or a path counts as many words here, so the gaps are wide
    r"|git (?:\w+ ){0,12}push|and push|push (?:\w+ ){0,12}(?:origin|upstream|git ?hub|main|master)\b"
    r"|merg\w* (?:\w+ ){0,12}(?:pr ?\d*|prs|pull requests?)\b|(?:pr ?\d*|prs|pull requests?) (?:\w+ ){0,12}merg"
    r"|merg\w* \d+\b|(?:fast forward\w*|land(?:s|ed|ing)?) (?:\w+ ){0,12}(?:main|master)\b"
    r"|(?:main|master) (?:\w+ ){0,12}fast forward"
    r"|merg\w* (?:\w+ ){0,12}(?:to|into|on|in|onto|with) (?:\w+ ){0,3}(?:main|master)\b"
    r"|force push|push (?:f|force)\b|rm\b|unlink|nuk(?:e|ing)|format the|clean ?up|kill|terminat|shut ?down|disabl|env\b"
    r"|pay|paid|money|spend|spent|cost|charg|bill|invoic|purchas|buy|bought|refund|transfer|subscri|credit"
    r"|api ?key|private key|ssh key|access key|signing key|login|sudo|root\b"
    r"|eur\b|usd\b|dollar|euro\b|euros\b)"
    r"|[$€£¥]"
)


def _plain(text):
    text = unicodedata.normalize("NFKC", text)
    text = "".join(char for char in text if unicodedata.category(char) != "Cf")
    text = re.sub(r"(?<=[a-z])(?=[A-Z])", " ", text)
    return re.sub(r"[\W_]+", lambda gap: "".join(c for c in gap[0] if c in "$€£¥") or " ", text).casefold()


def _mixes_alphabets(text):
    """A word such as "tоken" with a Cyrillic o looks like one of ours and is not found by it."""
    for word in re.findall(r"[^\W\d_]+", text):
        names = {unicodedata.name(char, "?").split()[0] for char in word if char.isalpha()}
        if "LATIN" in names and names & {"CYRILLIC", "GREEK", "ARMENIAN", "CHEROKEE"}:
            return True
    return False


# Where an ask comes from says nothing about what it asks: a team may be called "release".
_PLACES = {"id", "root", "project", "team", "agent", "asker", "role", "task", "mark", "since"}


def _texts(value):
    if isinstance(value, str):
        yield value
    elif isinstance(value, dict):
        for name, part in value.items():
            if name not in _PLACES:
                yield from _texts(part)
    elif isinstance(value, (list, tuple)):
        for part in value:
            yield from _texts(part)


def stands_alone(item, *, high=False):
    """Production, money, deleting and credentials get their own list and touch. Words can be left
    out by whoever wrote the ask, so a mark can raise the risk and nothing can lower it. Give it the
    texts the person will read (title and reason as they are in the store now), not only the list's."""
    if high or item.get("risk") == "high":
        return True
    return any(_RISKY.search(_plain(text)) or _mixes_alphabets(text) for text in _texts(item))


def split(items):
    """The lists to prepare: all plain answers in one, then each risky one by itself."""
    plain = [item for item in items if not stands_alone(item)]
    return ([plain] if plain else []) + [[item] for item in items if stands_alone(item)]


# --- files --------------------------------------------------------------------------------------

@contextlib.contextmanager
def _folder(data):
    path = os.path.join(data, "map", "touch")
    os.makedirs(os.path.dirname(path), 0o700, exist_ok=True)
    with contextlib.suppress(FileExistsError):
        os.mkdir(path, 0o700)
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        info = os.fstat(fd)
        if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
            raise Refused("the folder of the Touch ID key is not private to you")
        yield fd
    finally:
        os.close(fd)


def _read(folder, name, limit=FILE_LIMIT):
    """The text of a private plain file, or None when there is none."""
    try:
        fd = os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
    except FileNotFoundError:
        return None
    except OSError as error:
        raise Refused(f"{name} is not a plain file") from error
    with os.fdopen(fd, "rb") as source:
        info = os.fstat(source.fileno())
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1:
            raise Refused(f"{name} is not a plain file")
        if info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
            raise Refused(f"{name} is not private to you")
        content = source.read(limit + 1)
    if len(content) > limit:
        raise Refused(f"{name} is too large")
    try:
        return content.decode()
    except UnicodeDecodeError as error:
        raise Refused(f"{name} cannot be read") from error


def _write(folder, name, value):
    part = f".{secrets.token_hex(8)}.part"
    fd = os.open(part, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder)
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as target:
            target.write(_canonical(value) + "\n")
            target.flush()
            os.fsync(target.fileno())
        os.rename(part, name, src_dir_fd=folder, dst_dir_fd=folder)
    except BaseException:
        with contextlib.suppress(FileNotFoundError):
            os.unlink(part, dir_fd=folder)
        raise


def _parsed(text, name, fields):
    try:
        value = json.loads(text)
    except ValueError as error:
        raise Refused(f"{name} cannot be read") from error
    if not isinstance(value, dict) or any(type(value.get(key)) is not kind for key, kind in fields.items()):
        raise Refused(f"{name} cannot be read")
    return value


def _take(folder, name):
    """Read a file and remove it. Of several at once only one gets it: each moves it to a name of
    its own first."""
    mine = f".{secrets.token_hex(8)}.used"
    try:
        os.rename(name, mine, src_dir_fd=folder, dst_dir_fd=folder)
    except FileNotFoundError:
        return None
    try:
        return _read(folder, mine)
    finally:
        os.unlink(mine, dir_fd=folder)


# --- the key ------------------------------------------------------------------------------------

def _key_bytes(public):
    try:
        content = base64.b64decode(public, validate=True)
    except (ValueError, binascii.Error) as error:
        raise Refused("this is not a key of the Mac app") from error
    if len(content) != P256_LENGTH or not content.startswith(P256_HEAD):
        raise Refused("this is not a key of the Mac app")
    return content


def _pem(content):
    lines = base64.encodebytes(content).decode()
    return f"-----BEGIN PUBLIC KEY-----\n{lines}-----END PUBLIC KEY-----\n"


def _openssl(arguments, given=b"", fds=()):
    try:
        done = subprocess.run([OPENSSL, *arguments], input=given, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
                              env={"PATH": "/usr/bin:/bin"}, timeout=OPENSSL_SECONDS, check=False, pass_fds=fds)
    except (OSError, subprocess.TimeoutExpired) as error:
        raise Refused(f"{OPENSSL} could not check the signature") from error
    return done.returncode, done.stdout


@contextlib.contextmanager
def _in_pipe(content):
    """The number of a pipe that holds these few bytes. No other program can change them, unlike a file."""
    out, into = os.pipe()
    try:
        try:
            os.write(into, content)
        finally:
            os.close(into)
        yield out
    finally:
        os.close(out)


def _is_signed(public, signed, signature):
    try:
        content = base64.b64decode(signature.strip(), validate=True)
    except (ValueError, binascii.Error):
        return False
    if not 0 < len(content) <= SIGNATURE_LIMIT:
        return False
    with _in_pipe(_pem(_key_bytes(public)).encode("ascii")) as key, _in_pipe(content) as proof:
        code, said = _openssl(["dgst", "-sha256", "-verify", f"/dev/fd/{key}", "-signature", f"/dev/fd/{proof}"],
                              signed, (key, proof))
    return code == 0 and said.strip() == b"Verified OK"


def _only_root_writes(fd, kind):
    info = os.fstat(fd)
    return kind(info.st_mode) and info.st_uid == KEY_OWNER and not stat.S_IMODE(info.st_mode) & 0o022


def _open_part(name, folder=None):
    """A folder of the key's place. None when it is not there."""
    try:
        fd = os.open(name, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW, dir_fd=folder)
    except FileNotFoundError:
        return None
    except OSError as error:
        raise Refused("the place of the Touch ID key is not a plain folder") from error
    if not _only_root_writes(fd, stat.S_ISDIR):
        os.close(fd)
        raise Refused("the place of the Touch ID key can be changed without an administrator")
    return fd


def _open_key(folder, name):
    try:
        return os.open(name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=folder)
    except FileNotFoundError:
        return None
    except OSError as error:
        raise Refused("the Touch ID key is not a plain file") from error


def _key_file():
    """The text and the date of this user's key file, or None. Every step is checked on what is open."""
    parent = _open_part(KEY_PARENT)
    if parent is None:
        return None
    try:
        folder = _open_part(KEY_FOLDER, parent)
    finally:
        os.close(parent)
    if folder is None:
        return None
    try:
        fd = _open_key(folder, f"touch-{os.getuid()}.json")
    finally:
        os.close(folder)
    if fd is None:
        return None
    if not _only_root_writes(fd, stat.S_ISREG) or os.fstat(fd).st_nlink != 1:
        os.close(fd)
        raise Refused("the Touch ID key can be changed without an administrator")
    with os.fdopen(fd, "rb") as source:
        return source.read(KEY_LIMIT + 1), int(os.fstat(fd).st_mtime)


def stored_key():
    """{"key", "name", "since"} of the key that was set up, or None. Read anew each time."""
    found = _key_file()
    if found is None:
        return None
    content, since = found
    try:
        text = content.decode("ascii")
    except UnicodeDecodeError as error:
        raise Refused("the Touch ID key cannot be read") from error
    if len(content) > KEY_LIMIT:
        raise Refused("the Touch ID key cannot be read")
    public = _parsed(text, "the Touch ID key", {"v": int, "key": str})["key"]
    _key_bytes(public)
    return {"key": public, "name": key_name(public), "since": since}


def _enrolled():
    stored = stored_key()
    if stored is None:
        raise Refused("Touch ID is not set up")
    return stored["key"]


# --- one test touch -----------------------------------------------------------------------------

def test_message(data, number, ends):
    """The bytes of the test touch. TouchSetup.swift builds the same ones."""
    return "\n".join([TEST_PURPOSE, "v1", f"data {data}", f"number {number}", f"ends {ends}", ""]).encode()


def ask_test(data, now):
    asked = {"v": 1, "data": _place(data), "number": secrets.token_hex(32), "ends": int(now) + LIFE,
             "key": key_name(_enrolled())}
    with _folder(data) as folder:
        _write(folder, TEST_FILE, asked)
    return asked


def take_test(data, signature, now):
    """Return only when the stored key signed the last test, in time. The number is used up either way."""
    with _folder(data) as folder:
        text = _take(folder, TEST_FILE)
    if text is None:
        raise Refused("there is no open test: start it again in the app")
    asked = _parsed(text, TEST_FILE, {"number": str, "ends": int, "key": str})
    if not asked["ends"] - LIFE - CLOCK_SLACK <= now <= asked["ends"]:
        raise Refused("the test touch is too old: start it again in the app")
    public = _enrolled()
    signed = test_message(_place(data), asked["number"], asked["ends"])
    if not hmac.compare_digest(asked["key"], key_name(public)) or not _is_signed(public, signed, signature):
        raise Refused("the signature does not fit the key that was set up")
    return "the key works"


# --- one list -----------------------------------------------------------------------------------

def _checked(plan):
    if not isinstance(plan.get("id"), str) or not LIST_ID.fullmatch(plan["id"]):
        raise Refused("the list cannot be read")
    items = plan.get("items")
    if not isinstance(items, list) or not 0 < len(items) <= MAX_ITEMS:
        raise Refused("the list cannot be read")
    if len(items) > 1 and any(stands_alone(item) for item in items):
        raise Refused("production, money, deleting or a credential must be confirmed on its own")
    return items


def _is_showable(text):
    """No hidden characters, and no gap that pushes an answer out of sight."""
    if re.search(r"\n(?:[^\S\n]*\n){3}", text):
        return False
    return bool(text.strip()) and not any(
        unicodedata.category(char) in ("Cc", "Cf", "Cs", "Co", "Cn", "Zl", "Zp") for char in text if char != "\n")


def _place(data):
    place = os.path.realpath(data)
    if not place.isprintable():
        raise Refused("the data folder has a name that cannot be signed")
    return place


def challenge(data, plan, text, now, human="human", seen=()):
    """What the app gets. `plan` is the whole list as stored, `text` what the person will read:
    the signature covers both, the name that the answers are sent under, and `seen`: for each question
    the digest of all that the store compares when it takes the answer. A new challenge for a list ends the one before it."""
    items = _checked(plan)
    if not _is_showable(text):
        raise Refused("the text of the list has characters that cannot be shown")
    asked = {"v": 1, "id": plan["id"], "data": _place(data), "number": secrets.token_hex(32),
             "ends": int(now) + LIFE, "body": _canonical({"count": len(items), "human": human, "list": plan, "seen": list(seen), "text": text})}
    with _folder(data) as folder:
        public = _enrolled()
        asked = {**asked, "key": key_name(public)}
        _write(folder, f"open-{plan['id']}.json", asked)
    return asked


def accept(data, plan, signature, now):
    """Return only when the enrolled key signed exactly this list, in time and for the first time.
    What comes back is the proof for signed_item(): the signed parts and the signature, no "yes".
    `plan` is the list the caller holds and will send. Whatever comes out, the number is used up."""
    items = _checked(plan)
    with _folder(data) as folder:
        name = f"open-{plan['id']}.json"
        text = _take(folder, name)
        if text is None:
            raise Refused("there is no open question for this list: open it again in the app")
        asked = _parsed(text, name, {"id": str, "number": str, "ends": int, "body": str, "key": str})
        body = _parsed(asked["body"], name, {"count": int, "list": dict, "text": str})
        public = _enrolled()
        if not asked["ends"] - LIFE - CLOCK_SLACK <= now <= asked["ends"]:
            raise Refused("the touch is too old: open the list again in the app")
        if asked["id"] != plan["id"] or _canonical(body["list"]) != _canonical(plan) or body["count"] != len(items):
            raise Refused("the list has changed since it was shown")
        signed = message(_place(data), plan["id"], digest(asked["body"]), asked["number"], asked["ends"])
        if not hmac.compare_digest(asked["key"], key_name(public)) or not _is_signed(public, signed, signature):
            raise Refused("the signature does not fit this list and the key that was set up")
        _write_down(folder, {"v": 1, "at": int(now), "id": plan["id"], "code": short_code(signed),
                             "count": len(items), "key": asked["key"], "text": body["text"]})
    return {**{name: asked[name] for name in ("id", "body", "number", "ends", "key")}, "signature": signature.strip()}


def signed_item(data, proof, place, now):
    """Answer number `place` of a signed list, with the signature checked again: whoever sends it takes
    everything from here. Whether it was sent before is for the store to say, in the change itself."""
    kinds = {"id": str, "body": str, "number": str, "ends": int, "key": str, "signature": str}
    proof = _parsed(proof, "the proof", kinds)
    with _folder(data) as folder:
        public = _enrolled()
    if not proof["ends"] - LIFE - CLOCK_SLACK <= now <= proof["ends"] + SENDING:
        raise Refused("the touch is too old: prepare the list again")
    signed = message(_place(data), proof["id"], digest(proof["body"]), proof["number"], proof["ends"])
    if not hmac.compare_digest(proof["key"], key_name(public)) or not _is_signed(public, signed, proof["signature"]):
        raise Refused("the signature does not fit this list and the key that was set up")
    body = _parsed(proof["body"], "the list", {"count": int, "human": str, "list": dict, "seen": list, "text": str})
    items = _checked(body["list"])
    if body["list"]["id"] != proof["id"] or not re.fullmatch(r"[0-9]{1,2}", place) or int(place) >= len(items):
        raise Refused("the list has no such answer")
    seen = body["seen"][int(place)] if len(body["seen"]) == len(items) else ""
    return {"kind": body["list"].get("kind"), "human": body["human"], "code": short_code(signed), "seen": seen,
            "item": items[int(place)]}


# --- the record ---------------------------------------------------------------------------------

def _write_down(folder, answer):
    """Before anything is sent: an answer that cannot be listed later is not given."""
    try:
        fd = os.open(ANSWERS_FILE, os.O_WRONLY | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW, 0o600, dir_fd=folder)
        with os.fdopen(fd, "wb") as target:
            # A line of its own even after a record that a full disk cut short.
            line = ("\n" + _canonical(answer) + "\n").encode()
            if os.write(target.fileno(), line) != len(line):
                raise OSError("short write")
            os.fsync(target.fileno())
    except OSError as error:
        raise Refused("the answer could not be written down, so nothing was sent") from error


def answers(data):
    """Every list accepted by touch, oldest first. A record that cannot be read has count 0."""
    with _folder(data) as folder:
        text = _read(folder, ANSWERS_FILE, LOG_LIMIT) or ""
    return [_answer(line) for line in text.split("\n") if line]


def _answer(line):
    try:
        return _parsed(line, ANSWERS_FILE, {"at": int, "id": str, "code": str, "count": int, "text": str})
    except Refused:
        return {"at": 0, "id": "", "code": "?", "count": 0, "text": "(this record cannot be read)"}


# --- one settings change ------------------------------------------------------------------------

# What the window and the sheet show, in every kind of change: from, to, for whom, what it loosens, and the
# command that does the same in the terminal. "text" is the whole sheet.
SHOWN = ("from", "to", "for", "loosens", "command")
# Every kind of change has these fields too, and no others. None stands for "not set", which is not "".
_TEXT, _VALUE, _NOTHING = (str,), (str, type(None)), (type(None),)
_WHERE = {"root": _TEXT, "team": _TEXT}
_SETTING = {**_WHERE, "scope": _TEXT, "name": _TEXT, "old": _VALUE, "now": _TEXT, "source": _TEXT}
_KEY = {**_WHERE, "provider": _TEXT, "service": _TEXT, "host": _TEXT, "old": _TEXT}
CHANGES = {
    "set": {**_SETTING, "new": _TEXT},
    "unset": {**_SETTING, "new": _NOTHING},
    "preset": {**_WHERE, "name": _TEXT, "changes": (list,)},
    "agent-model": {**_WHERE, "role": _TEXT, "created_at": _TEXT, "workdir": _TEXT, "old": _TEXT, "new": _TEXT,
                    "when": _TEXT},
    "key-add": {**_KEY, "commit": _TEXT},
    "key-replace": {**_KEY, "commit": _TEXT},
    "key-remove": _KEY,
}
VALUE_LIMIT = 2000
CHANGE_ID = re.compile(r"[A-Za-z0-9_-]{22}")


def key_commit(provider, random, key):
    """What is signed in place of a provider's key. Each part has its length in front, so none can lend to the next."""
    parts = [part.encode() for part in (KEY_PURPOSE, provider, random, key)]
    return hashlib.sha256(b"".join(b"%d:%s" % (len(part), part) for part in parts)).hexdigest()


def _key_fits(provider, commit, given):
    random, key, end = given.split("\n")
    if end or not hmac.compare_digest(key_commit(provider, random, key), commit):
        raise Refused("the key is another one")


def settings_message(data, change_id, body_digest, number, ends):
    """The bytes the key signs for one settings change. The app builds the same ones."""
    return "\n".join([SETTINGS_PURPOSE, "v1", f"data {data}", f"change {change_id}", f"digest {body_digest}",
                      f"number {number}", f"ends {ends}", ""]).encode()


def _one_line(value):
    return value is None or (value.isprintable() and len(value) <= VALUE_LIMIT)


def _checked_change(change):
    fields = CHANGES.get(change.get("op")) if isinstance(change, dict) else None
    if fields is None or set(change) != {"op", "text", *SHOWN, *fields} or not isinstance(change["text"], str):
        raise Refused("the change cannot be read")
    if any(not isinstance(change[name], kinds) for name, kinds in {**dict.fromkeys(SHOWN, _TEXT), **fields}.items()):
        raise Refused("the change cannot be read")
    values = [value for name, value in change.items() if name != "text" and isinstance(value, str)]
    for one in change.get("changes", []):
        if not isinstance(one, dict) or set(one) != {"name", "old", "new"} or not isinstance(one["name"], str) \
                or not all(isinstance(one[name], _VALUE) for name in ("old", "new")):
            raise Refused("the change cannot be read")
        values += one.values()
    if not all(_one_line(value) for value in values):
        raise Refused("the change has a value that cannot be shown on one line")
    if not _is_showable(change["text"]):
        raise Refused("the text of the change has characters that cannot be shown")
    return change


def ask_change(data, change, now):
    """What the app gets to show and to sign. Nothing is changed by asking."""
    if stored_key() is None:  # nothing can be signed: only to show, and nothing is written
        return {"v": 1, "id": "", "data": _place(data), "number": "", "ends": 0, "key": "", "body": _canonical(_checked_change(change))}
    asked = {"v": 1, "id": secrets.token_urlsafe(16), "data": _place(data), "number": secrets.token_hex(32),
             "ends": int(now) + LIFE, "body": _canonical(_checked_change(change))}
    with _folder(data) as folder:
        asked = {**asked, "key": key_name(_enrolled())}
        _clear_old_changes(folder, now)
        _write(folder, f"change-{asked['id']}.json", asked)
    return asked


def _clear_old_changes(folder, now):
    for name in os.listdir(folder):
        if name.startswith("change-"):
            with contextlib.suppress(FileNotFoundError):
                if os.stat(name, dir_fd=folder, follow_symlinks=False).st_mtime < now - 2 * LIFE:
                    os.unlink(name, dir_fd=folder)


def take_change(data, change_id, signature, now):
    """The change that the enrolled key signed, in time. The question is gone whatever comes out.
    The caller compares the old value and then calls spend(), which refuses a number used before."""
    if not CHANGE_ID.fullmatch(change_id):
        raise Refused("there is no such question")
    with _folder(data) as folder:
        name = f"change-{change_id}.json"
        text = _take(folder, name)
        if text is None:
            raise Refused("there is no open question for this change: choose it again in the app")
        asked = _parsed(text, name, {"id": str, "number": str, "ends": int, "body": str, "key": str})
        public = _enrolled()
    if not asked["ends"] - LIFE - CLOCK_SLACK <= now <= asked["ends"]:
        raise Refused("the touch is too old: choose the change again in the app")
    signed = settings_message(_place(data), change_id, digest(asked["body"]), asked["number"], asked["ends"])
    if not hmac.compare_digest(asked["key"], key_name(public)) or not _is_signed(public, signed, signature):
        raise Refused("the signature does not fit this change and the key that was set up")
    try:
        change = _checked_change(json.loads(asked["body"]))
    except ValueError as error:
        raise Refused("the change cannot be read") from error
    return {"code": short_code(signed), "key": asked["key"], "number": asked["number"], "change": change}


def spend(data, taken, now):
    """Use the number up and write the change down, before it is made. This is its record."""
    change = {name: value for name, value in _checked_change(taken["change"]).items() if name not in ("text", "commit", *SHOWN)}
    record = {"v": 1, "at": int(now), "code": taken["code"], "key": taken["key"], "number": taken["number"], **change}
    with _folder(data) as folder, _used(folder) as used:
        if taken["number"].encode() in _whole(used):
            raise Refused("this touch was used before")
        _append(used, record)


def note(data, number, text, now):
    """What came of a change after its number was used."""
    with _folder(data) as folder, _used(folder) as used:
        _append(used, {"v": 1, "at": int(now), "about": number, "note": text})


@contextlib.contextmanager
def _used(folder):
    """The list of used numbers, held by a kernel lock. It is always the innermost lock."""
    flags = os.O_RDWR | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW | os.O_NONBLOCK
    try:
        fd = os.open(USED_FILE, flags, 0o600, dir_fd=folder)
    except OSError as error:
        raise Refused(f"{USED_FILE} is not a plain file") from error
    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.getuid() \
                or stat.S_IMODE(info.st_mode) & 0o077:
            raise Refused(f"{USED_FILE} is not private to you")
        _lock(fd)
        yield fd
    finally:
        os.close(fd)


def _lock(fd):
    end = time.monotonic() + USED_WAIT
    while True:
        try:
            return fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except OSError as error:
            if time.monotonic() >= end:
                raise Refused("another change is being written, so nothing was changed") from error
            time.sleep(0.05)


def _whole(fd):
    if os.fstat(fd).st_size > LOG_LIMIT:
        raise Refused(f"{USED_FILE} is too large")
    content = b""
    while part := os.pread(fd, 1024 * 1024, len(content)):
        content += part
    return content


def _append(fd, record):
    line = ("\n" + _canonical(record) + "\n").encode()
    try:
        if os.write(fd, line) != len(line):
            raise OSError("short write")
        os.fsync(fd)
    except OSError as error:
        raise Refused("the change could not be written down, so nothing was changed") from error


def changes(data):
    """Every change accepted by touch, oldest first. A line that cannot be read is said, not left out."""
    with _folder(data) as folder:
        text = _read(folder, USED_FILE, LOG_LIMIT) or ""
    return [_change(line) for line in text.split("\n") if line]


def _change(line):
    try:
        return _parsed(line, USED_FILE, {"at": int})
    except Refused:
        return {"at": 0, "code": "?", "note": "(this record cannot be read)"}


# --- for lib/settings-proof.sh ------------------------------------------------------------------

COMMANDS = {
    "ask": lambda data, now: _canonical(ask_change(data, json.loads(sys.stdin.read(FILE_LIMIT)), now)),
    "take": lambda data, now, change_id: _canonical(take_change(data, change_id, sys.stdin.read(1024), now)),
    "key-fits": lambda data, now, provider, commit: _key_fits(provider, commit, sys.stdin.read(4096)),
    "spend": lambda data, now: spend(data, json.loads(sys.stdin.read(FILE_LIMIT)), now),
    "note": lambda data, now, number, text: note(data, number, text, now),
    "log": lambda data, now: "\n".join(_canonical(line) for line in changes(data)),
    "item": lambda data, now, place: _canonical(signed_item(data, sys.stdin.read(FILE_LIMIT), place, now)),
    "answers": lambda data, now: "\n".join(_canonical(line) for line in answers(data)),
    "key": lambda data, now: _canonical(stored_key() or {"none": True}),
    "test": lambda data, now: _canonical(ask_test(data, now)),
    "tested": lambda data, now: take_test(data, sys.stdin.read(1024), now),
}


def main(verb, data, *rest):
    try:
        said = COMMANDS[verb](data, time.time(), *rest)
    except Refused as why:
        print(why, file=sys.stderr)
        return 1
    except (OSError, ValueError, TypeError, KeyError):
        # Never the content: it may hold what the person typed.
        print("the touch could not be checked", file=sys.stderr)
        return 1
    if said:
        print(said)
    return 0


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
