"""An answer list of the map that one touch confirms: `teamctl map touch` (lib/map-touch.sh).

    touch_lists.py list <data>                 what waits first, to show and to sign; {"none": true} if nothing
    touch_lists.py answer <data> <id> <teamctl>   signature on stdin; sends the list, one answer after another
    touch_lists.py question <data>             a checked item on stdin; prints the question as the store compares it

It runs under the system's own python3 with -I. Nothing here is the proof: each answer goes to a process of
its own with the signed list and the signature, and that process checks them again (touch.signed_item).
"""

import contextlib
import ctypes
import errno
import fcntl
import hashlib
import io
import json
import os
import secrets
import sqlite3
import sys
import time

sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))  # -I leaves it out

import asks
import confirm
import touch

COLUMNS = 60  # Narrower than the sheet at its smallest: a line that wraps there would lose its bar.
ALL_ROWS = 10 ** 9
LOCK_SECONDS = 5
EXCHANGE = 2  # RENAME_SWAP of macOS and RENAME_EXCHANGE of Linux
EXIT_REFUSED = 77


@contextlib.contextmanager
def _lists(data):
    """The folder of the lists, with the lock that the map server takes for every look and write."""
    folder = confirm.open_folder(data)
    try:
        end = time.monotonic() + LOCK_SECONDS
        while True:
            try:
                fcntl.flock(folder, fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= end:
                    raise touch.Refused("the map is using the lists: try again") from None
                time.sleep(0.05)
        yield folder
    finally:
        os.close(folder)


def _read(folder, list_id):
    """(the list as its file has it, the same checked), or None when it does not wait or cannot be used."""
    if any(confirm.exists(folder, f"{list_id}.{end}") for end in ("taken", "result.json", "dropped")):
        return None
    try:
        content = confirm.read_file(folder, f"{list_id}.json")
        plan = confirm.parse_list(content, list_id)
    except (confirm.Refused, FileNotFoundError):
        return None
    return None if confirm.expired(plan) else (json.loads(content), plan)


def _waiting(folder):
    names = [name[:-len(".json")] for name in os.listdir(folder) if name.endswith(".json")]
    found = [pair for name in names if confirm.LIST_ID.fullmatch(name) and (pair := _read(folder, name))]
    return sorted(found, key=lambda pair: (pair[0]["created"], pair[0]["id"]))


# --- what the store says now --------------------------------------------------------------------

def _with_store(data, plan):
    """The list as the terminal would show it, and for each question the digest of its stored bytes."""
    if not all(confirm.known_project(data, item) for item in plan["items"]):
        raise touch.Refused("the list names a project that this Mac's Wolfmux does not know")
    items, seen = [], []
    for item in plan["items"]:
        if plan["kind"] == "answer":
            now, problem = confirm.answer_problem(data, item, shown=True)
        else:
            now, problem = confirm.item_problem(data, item)
        seen.append(_bytes_digest(now["shown"]) if now and "shown" in now else "")
        items.append({**(confirm.with_outcome(item, *problem) if problem else item), "_task": now})
    return {**plan, "items": items}, seen


def _bytes_digest(shown):
    return hashlib.sha256(shown.encode()).hexdigest()


def _is_risky(raw, item):
    """`raw` as the page wrote it, `item` with the texts that the person reads."""
    now = item["_task"] or {}
    texts = [now.get(name) for name in ("title", "subject", "body", "card", "default_text")]
    if "notes" in now:
        texts.append(confirm.blocked_reason(now["notes"], now["since"]))
    return touch.stands_alone({"list": raw, "now": texts})


def _risky(raw, plan):
    return [_is_risky(one, item) for one, item in zip(raw["items"], plan["items"])]


# --- one list becomes several -------------------------------------------------------------------

def _swap(folder, one, other):
    """Both names change places in one step. FileNotFoundError when one of them is gone."""
    library = ctypes.CDLL(None, use_errno=True)
    call = library.renameatx_np if sys.platform == "darwin" else library.renameat2
    call.argtypes = [ctypes.c_int, ctypes.c_char_p, ctypes.c_int, ctypes.c_char_p, ctypes.c_uint]
    if call(folder, one.encode(), folder, other.encode(), EXCHANGE) != 0:
        code = ctypes.get_errno()
        if code == errno.ENOENT:
            raise FileNotFoundError(other)
        raise OSError(code, os.strerror(code))


def _write(folder, name, plan):
    fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=folder)
    with os.fdopen(fd, "w", encoding="utf-8") as target:
        json.dump(plan, target)
        target.flush()
        os.fsync(target.fileno())


def _child_id(list_id):
    """Sorts after the first list, so the page still sees its own list first."""
    return f"{list_id[:51]}-{secrets.token_hex(6)}"


def _split(folder, raw, risky):
    """Each risky answer gets a list of its own; the first list keeps the rest. All new lists are written
    before the first one changes: after a stop an answer may stand in two lists, never in none. The first
    list changes by a swap, which fails when a terminal has taken it: it is never brought back."""
    groups = [[item for item, alone in zip(raw["items"], risky) if not alone]]
    groups = [group for group in groups if group] + [[item] for item, alone in zip(raw["items"], risky) if alone]
    first, *others = [{**raw, "items": [{**item, "n": place} for place, item in enumerate(group)]} for group in groups]
    pending, made = f".{secrets.token_hex(8)}.split", []
    try:
        for part in others:
            child = {**part, "id": _child_id(raw["id"])}
            hidden = f'.{child["id"]}.part'
            _write(folder, hidden, child)
            os.rename(hidden, f'{child["id"]}.json', src_dir_fd=folder, dst_dir_fd=folder)
            made.append(child["id"])
        _write(folder, pending, first)
        _swap(folder, pending, f'{raw["id"]}.json')
    except BaseException:
        for child in made:
            confirm.remove(folder, f"{child}.json")
        raise
    finally:
        confirm.remove(folder, pending)


# --- the steps ----------------------------------------------------------------------------------

def list_first(data):
    try:
        with _lists(data) as folder:
            for _ in range(confirm.MAX_ITEMS * 4):
                pairs = _waiting(folder)
                if not pairs:
                    break
                asked = _ask(folder, data, *pairs[0])
                if asked:
                    return asked
    except FileNotFoundError:
        pass
    return {"none": True}


def _ask(folder, data, raw, plan):
    """The question for one list, or None when the lists have changed and must be read again."""
    plan, seen = _with_store(data, plan)
    if all(item["state"] != "waiting" for item in plan["items"]):  # Nothing would be sent: no touch for that.
        if confirm.take_file(folder, raw["id"]) is not None:
            confirm.finish(folder, plan, "finished")
        return None
    risky = _risky(raw, plan)
    if len(risky) > 1 and any(risky):
        with contextlib.suppress(FileNotFoundError):  # A terminal has it now.
            _split(folder, raw, risky)
        return None
    text = io.StringIO()
    with contextlib.redirect_stdout(text):
        confirm.show(plan, COLUMNS, ALL_ROWS)
    return touch.challenge(data, raw, text.getvalue().rstrip("\n"), time.time(), asks.human_name(), seen)


def answer(data, list_id, teamctl, signature):
    if not confirm.LIST_ID.fullmatch(list_id):
        raise touch.Refused("there is no such list")
    try:
        with _lists(data) as folder:
            plan, proof = _accepted(folder, data, list_id, signature)
    except FileNotFoundError as error:
        raise touch.Refused("this list is no longer waiting") from error
    except confirm.Refused as error:
        raise touch.Refused(f"this list cannot be used: {error}") from error

    def send(_teamctl, _data, item):
        noun = confirm.NOUNS[plan["kind"]]
        # Only the place of the answer is an argument. All else comes out of the signed list.
        code, problem = confirm.run_command(item, proof, noun, [teamctl, "map", "touch", "item", str(item["n"])])
        outcome = confirm.answer_outcome if plan["kind"] == "answer" else confirm.unblock_outcome
        if problem is None and code == EXIT_REFUSED:
            return "failed", code, "Refused: the touch does not count for this. Nothing was changed."
        return problem or outcome(code)

    try:
        return confirm.run(data, teamctl, plan, send)
    except confirm.Refused as error:  # only before the first answer
        raise touch.Refused(f"this list cannot be used: {error}") from error


def _accepted(folder, data, list_id, signature):
    """The number is used up, the list is taken, and both are the same. Nothing is sent yet."""
    pair = _read(folder, list_id)
    if pair is None:
        raise touch.Refused("this list is no longer waiting")
    raw, plan = pair
    now, _ = _with_store(data, plan)
    if len(raw["items"]) > 1 and any(_risky(raw, now)):
        raise touch.Refused("the list has changed since it was shown: open it again")
    proof = touch.accept(data, raw, signature, time.time())
    content = confirm.take_file(folder, list_id)
    if content is None:
        raise touch.Refused("a terminal has taken this list")
    taken = confirm.parse_list(content, list_id)
    if json.loads(content) != raw:
        confirm.finish(folder, taken, "refused")
        raise touch.Refused("the list has changed since it was shown")
    return confirm.checked_now(folder, data, taken, os.getpid()), json.dumps(proof)


def question(data, checked):
    """(exit code, the bytes): only the question that was signed, whole, and still open."""
    now, problem = confirm.answer_problem(data, checked["item"], shown=True)
    if problem:
        print(problem[2], file=sys.stderr)
        return problem[1], ""
    if not checked["seen"] or _bytes_digest(now["shown"]) != checked["seen"]:
        print("The question is not the one that was signed. Nothing was sent.", file=sys.stderr)
        return 65, ""
    return 0, now["shown"]


def main(verb, data, *rest):
    try:
        if verb == "list":
            print(json.dumps(list_first(data)))
            return 0
        if verb == "answer":
            return answer(data, *rest, sys.stdin.read(1024))
        if verb == "question":
            code, shown = question(data, json.loads(sys.stdin.read(touch.FILE_LIMIT)))
            sys.stdout.write(shown)
            return code
    except (touch.Refused, confirm.Refused) as why:
        print(f"{why}. Nothing was sent.", file=sys.stderr)
        return EXIT_REFUSED
    except (OSError, ValueError, KeyError, TypeError, sqlite3.Error) as error:
        # Only the kind of error: its text may hold what was signed.
        print(f"the list could not be used ({type(error).__name__}). Look at the map.", file=sys.stderr)
        return 1
    raise SystemExit(f"touch_lists.py: unknown step {verb}")


if __name__ == "__main__":
    sys.exit(main(*sys.argv[1:]))
