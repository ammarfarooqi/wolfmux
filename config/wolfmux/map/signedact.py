"""One signature of the Mac app for one act: the part that is the same for every kind of act.

A Family names what differs: the first signed line of each act, its limits, its two files. teamact.py is the one
for a whole team, mapact.py the one for every other write from the Map. teamctl makes the body that is signed,
this file checks the signature with the one key of touch.py. Nothing here starts, stops or changes anything.

    ask()       the body and its text, with a one-time number, for the app to show and sign
    take()      raises Refused unless the signature is good; the question is gone whatever comes out
    checked()   the same signature once more, under the team's lock, just before the act
    begin()     uses the number up, holds the limits and writes the act down, before it is done
    finish()    what came of it
    state()     done, partly, failed, running, not known ("unknown"), open or none, for one request
    standing_act()  read-only: a signature that was kept, checked again until an end that is signed in its body

The record lies outside the team's own folder: deleting the team does not delete it.
"""

from dataclasses import dataclass, field
import fcntl
import hmac
import json
import os
import secrets
import stat
import subprocess
import sys
import time
from typing import Callable, Mapping

import touch
from touch import Refused

ACTING = 600  # How long after its end a signed act may still wait for the team's lock.
LOCK_WAIT = 10
STATES = ("done", "failed", "partly", "unknown")
BODY = {"v": int, "act": str, "root": str, "team": str, "values": dict, "alone": bool, "text": str}
PROOF = {"id": str, "body": str, "number": str, "ends": int, "key": str, "signature": str}


def _clock(at):
    return time.strftime("%Y-%m-%d at %H:%M", time.localtime(at))


def _lines(folder, log_file):
    text = touch._read(folder, log_file, touch.LOG_LIMIT) or ""
    found = []
    for line in text.split("\n"):
        if not line:
            continue
        try:
            found.append(touch._parsed(line, log_file, {"at": int, "id": str, "state": str}))
        except Refused:
            found.append({"at": 0, "id": "", "state": "unreadable"})
    return found


def _started(pid):
    """When the process started, as ps says it. "" when it does not run."""
    done = subprocess.run(["/bin/ps", "-o", "lstart=", "-p", str(int(pid))], stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, env={"LC_ALL": "C", "TZ": "UTC"}, check=False)
    return done.stdout.decode("ascii", "replace").strip()


def _now_of(lines, request):
    """The state of one request, from its first line and its last."""
    mine = [line for line in lines if line["id"] == request]
    if not mine:
        return {"state": "none"}
    last, first = mine[-1], mine[0]
    if last["state"] != "begun":
        return {"state": last["state"], "why": str(last.get("why", ""))}
    runs = isinstance(first.get("pid"), int) and _started(first["pid"]) == first.get("started") != ""
    return {"state": "running" if runs else "unknown"}


def _begun(lines):
    return [line for line in lines if line["state"] == "begun"]


def _unknown(lines, root, team):
    """The last act on this team, when nobody knows what came of it."""
    mine = [line for line in _begun(lines) if line.get("root") == root and line.get("team") == team]
    return mine[-1] if mine and _now_of(lines, mine[-1]["id"])["state"] == "unknown" else None


class _Log:
    """The record, held by a kernel lock: whoever counts also writes, and nobody in between."""

    def __init__(self, folder, name):
        self._folder = folder
        self._name = name

    def __enter__(self):
        flags = os.O_RDWR | os.O_CREAT | os.O_APPEND | os.O_NOFOLLOW | os.O_NONBLOCK
        try:
            self._fd = os.open(self._name, flags, 0o600, dir_fd=self._folder)
        except OSError as error:
            raise Refused("the record of the acts cannot be written, so nothing was done") from error
        try:
            info = os.fstat(self._fd)
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or stat.S_IMODE(info.st_mode) & 0o077:
                raise Refused("the record of the acts is not private to you")
            self._lock()
        except BaseException:
            os.close(self._fd)
            raise
        return self

    def __exit__(self, *_):
        os.close(self._fd)

    def _lock(self):
        end = time.monotonic() + LOCK_WAIT
        while True:
            try:
                return fcntl.flock(self._fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except OSError as error:
                if time.monotonic() >= end:
                    raise Refused("another act is being written down, so nothing was done") from error
                time.sleep(0.05)

    def append(self, line):
        touch._append(self._fd, line)


@dataclass(frozen=True)
class Family:
    purposes: Mapping[str, str]  # act: the first signed line
    limits: Mapping[str, tuple]  # act: (at most so many, in so many seconds), ...
    open_file: str
    log_file: str
    unlock_signs: tuple = ()  # Only these may ever be signed by an open unlock, and only without "alone".
    shared: tuple = ()  # Limits of all acts of one project together.
    standing: Mapping[str, int] = field(default_factory=dict)  # act: the longest time a kept signature may hold
    unticked: Callable[[dict], list] = lambda body: []
    logged: Callable[[dict], dict] = lambda values: dict(values)

    def message(self, act, data, request, body_digest, number, ends):
        """The bytes the key signs. ActQuestion.swift builds the same ones."""
        return "\n".join([self.purposes[act], "v1", f"data {data}", f"request {request}", f"digest {body_digest}",
                          f"number {number}", f"ends {ends}", ""]).encode()

    def checked_body(self, body):
        if not isinstance(body, dict) or set(body) != set(BODY) or body["v"] != 1 \
                or any(type(body[name]) is not kind for name, kind in BODY.items()) or body["act"] not in self.purposes:
            raise Refused("the request cannot be read")
        if not touch._is_showable(body["text"]):
            raise Refused("the text has characters that cannot be shown")
        if not body["root"].startswith("/") or not body["root"].isprintable() or not body["team"].isprintable():
            raise Refused("the project or the team has a name that cannot be shown")
        if body["act"] not in self.unlock_signs and not body["alone"]:
            raise Refused("this act needs a finger of its own")
        if "until" in body["values"] and (type(body["values"]["until"]) is not int or body["act"] not in self.standing):
            raise Refused("this signature cannot hold after the press")
        return body

    def _signed(self, data, proof):
        body = self.checked_body(touch._parsed(proof["body"], "the request", BODY))
        return body, self.message(body["act"], touch._place(data), proof["id"], touch.digest(proof["body"]),
                             proof["number"], proof["ends"])

    def ask(self, data, body, now):
        """What the app shows and signs. Only the question is written. It ends the one before it."""
        body = self.checked_body(body)
        until = body["values"].get("until")
        if until is not None and not now < until <= int(now) + self.standing[body["act"]]:
            raise Refused("the end of this is too far away or over")
        with touch._folder(data) as folder:
            before = _unknown(_lines(folder, self.log_file), body["root"], body["team"])
            if before:
                body = self.checked_body({**body, "text": "What came of the last request for this team is not known. "
                                                      f"It began {_clock(before['at'])}. Look at the team first.\n\n{body['text']}"})
            asked = {"v": 1, "id": secrets.token_hex(16), "act": body["act"], "data": touch._place(data),
                     "number": secrets.token_hex(32), "ends": int(now) + touch.LIFE, "body": touch._canonical(body),
                     "key": touch.key_name(touch._enrolled())}
            touch._write(folder, self.open_file, asked)
        return {**asked, "alone": body["alone"], "tick": self.unticked(body)}

    def _is_good(self, data, proof, now, until):
        public = touch._enrolled()
        if not proof["ends"] - touch.LIFE - touch.CLOCK_SLACK <= now <= until:
            raise Refused("the touch is too old: open it again in the app")
        body, signed = self._signed(data, proof)
        if not hmac.compare_digest(proof["key"], touch.key_name(public)) or not touch._is_signed(public, signed, proof["signature"]):
            raise Refused("the signature does not fit this request and the key that was set up")
        if self.unticked(body):
            raise Refused("somebody may be typing in this team: tick that first")
        return {"id": proof["id"], "code": touch.short_code(signed), "body": body}

    def take(self, data, request, signature, now):
        """The proof, when the enrolled key signed the open question in time. What comes back is no "yes":
        checked() and begin() look at the signature again."""
        with touch._folder(data) as folder:
            text = touch._read(folder, self.open_file)
            asked = touch._parsed(text, self.open_file, {"id": str, "number": str, "ends": int, "body": str, "key": str}) if text else None
            if asked is None or not hmac.compare_digest(asked["id"].encode(), request.encode("utf-8", "replace")):
                raise Refused("there is no open question for this request: open it again in the app")
            if touch._take(folder, self.open_file) != text:
                raise Refused("another question was opened meanwhile: open it again in the app")
        proof = {**{name: asked[name] for name in ("id", "body", "number", "ends", "key")}, "signature": signature.strip()}
        self._is_good(data, proof, now, proof["ends"])
        return proof

    def checked(self, data, proof, now):
        """{"id", "code", "body"}: the caller takes all that it does from here."""
        proof = touch._parsed(proof, "the proof", PROOF)
        return self._is_good(data, proof, now, proof["ends"] + ACTING)

    def being_done(self, data, proof, act, now):
        """checked(), for exactly this act, and only between begin() and finish()."""
        good = self.checked(data, proof, now)
        number = touch._parsed(proof, "the proof", PROOF)["number"]
        if good["body"]["act"] != act:
            raise Refused("the signature is for something else")
        with touch._folder(data) as folder:
            lines = _lines(folder, self.log_file)
        if not any(line["id"] == good["id"] and line.get("number") == number for line in _begun(lines)) \
                or _now_of(lines, good["id"])["state"] != "running":
            raise Refused("this act is not being done now")
        return good

    def standing_act(self, data, proof, act, now):
        """What a kept signature still allows, or Refused. Nothing is used up and nothing is written. The caller
        looks at what it was signed for (the same process, the same receiver) and whether it was used: not here."""
        proof = touch._parsed(proof, "the kept signature", PROOF)
        good = self._is_good(data, proof, proof["ends"], proof["ends"])
        body = good["body"]
        until = body["values"].get("until")
        if body["act"] != act or until is None:
            raise Refused("the kept signature is for something else")
        if not proof["ends"] - touch.LIFE - touch.CLOCK_SLACK <= now < until <= proof["ends"] + self.standing[act]:
            raise Refused("the time of the kept signature is over")
        with touch._folder(data) as folder:
            lines = _lines(folder, self.log_file)
        if not any(line["id"] == good["id"] and line.get("number") == proof["number"] for line in _begun(lines)):
            raise Refused("the kept signature was never used for an act")
        if _now_of(lines, good["id"])["state"] not in ("done", "partly", "running"):
            raise Refused("the act of the kept signature did not come about, or nobody knows")
        return {"id": good["id"], "act": act, "root": body["root"], "team": body["team"],
                "values": body["values"], "until": until, "ends": proof["ends"]}

    def begin(self, data, proof, pid, now):
        """Write the act down before it is done. Of two with one number, one gets through."""
        good = self.checked(data, proof, now)
        body, number = good["body"], touch._parsed(proof, "the proof", PROOF)["number"]
        with touch._folder(data) as folder, _Log(folder, self.log_file) as log:
            lines = _lines(folder, self.log_file)
            begun = _begun(lines)
            if any(line["id"] == good["id"] or line.get("number") == number for line in begun):
                raise Refused("this touch was used before")
            same_act = [line for line in begun if line.get("act") == body["act"]]
            same_root = [line for line in begun if line.get("root") == body["root"]]
            for counted, limits in ((same_act, self.limits[body["act"]]), (same_root, self.shared)):
                for most, seconds in limits:
                    if sum(line["at"] > now - seconds for line in counted) >= most:
                        raise Refused(f"that was at most {most} in {seconds} seconds: wait a little")
            if any(line.get("root") == body["root"] and _now_of(lines, line["id"])["state"] == "running" for line in begun[-50:]):
                raise Refused("another request for this project is still being done")
            log.append({"v": 1, "at": int(now), "id": good["id"], "code": good["code"], "state": "begun", "act": body["act"],
                        "root": body["root"], "team": body["team"], "number": number, "values": self.logged(body["values"]),
                        "pid": int(pid), "started": _started(pid)})
        return good

    def finish(self, data, request, state_word, why, now):
        """One of STATES, with the reason. Only after a begun one."""
        if state_word not in STATES:
            raise Refused("there is no such state")
        with touch._folder(data) as folder, _Log(folder, self.log_file) as log:
            if _now_of(_lines(folder, self.log_file), request)["state"] == "none":
                raise Refused("there is no such request")
            log.append({"v": 1, "at": int(now), "id": request, "state": state_word, "why": why[:2000]})

    def state(self, data, request):
        with touch._folder(data) as folder:
            said = _now_of(_lines(folder, self.log_file), request)
            text = touch._read(folder, self.open_file) if said["state"] == "none" else None
        if text and touch._parsed(text, self.open_file, {"id": str})["id"] == request:
            return {"state": "open"}
        return said


def command_line(commands):
    """main() for a table of commands: 0 and what it said, or 1 and one sentence on stderr."""
    def main(verb, data, *rest):
        try:
            said = commands[verb](data, time.time(), *rest)
        except Refused as why:
            print(why, file=sys.stderr)
            return 1
        except (OSError, ValueError, TypeError, KeyError, RecursionError):
            print("the request could not be checked", file=sys.stderr)
            return 1
        if said:
            print(said)
        return 0
    return main
