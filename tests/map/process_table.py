"""Stands in for /bin/ps in the map's suites: the real process table, read from the kernel.

The checks of a task run in a sandbox in which macOS starts no set-uid program, and /bin/ps is one. Only
there the suites use this; elsewhere the proofs ask the real ps (`program`). This
answers the few questions that the map's proofs ask, from the same table and in the same words. It makes
nothing up: what it cannot answer ends with an error, and a proof that gets no answer says no.

Only a suite can put it in place: `place` in a module it has loaded, `into` in a copy of the library that
it made. No environment variable, argument or file makes the installed Wolfmux use it.
"""

from __future__ import annotations

import ctypes
from pathlib import Path
import shlex
import stat
import struct
import subprocess
import sys
import time

_TIMES, _TIMES_SIZE = 3, 136  # PROC_PIDTBSDINFO, struct proc_bsdinfo
_SHORT, _SHORT_SIZE = 13, 64  # PROC_PIDT_SHORTBSDINFO, which also answers for other users' processes
_TERMINAL_AT, _START_AT = 108, 120
_NO_TERMINAL = 0xFFFFFFFF


PS = "/bin/ps"


def ps_starts():
    """Whether this process may start the real ps."""
    try:
        return subprocess.run([PS, "-o", "pid=", "-p", "1"], stdout=subprocess.DEVNULL).returncode == 0
    except PermissionError:
        return False


def program(folder):
    """What the proofs ask: the real ps where it starts, and only elsewhere the stand-in."""
    return PS if ps_starts() else place(folder)


def place(folder):
    """An executable in this folder that takes the arguments of ps."""
    standin = Path(folder) / "process-table"
    standin.write_text(f"#!/bin/sh\nexec {shlex.quote(sys.executable)} -I -S -B {shlex.quote(__file__)} \"$@\"\n")
    standin.chmod(0o755)
    return str(standin)


def into(library, asked):
    """Let the proofs in this copy of the library ask this program. Nothing else in them changes."""
    for name, old, new in (
        ("common.sh", "\n_wm_fixed WM_PS ps || true\n", f"\nWM_PS={shlex.quote(asked)}\n"),
        ("operator.sh", 'ctl="$(/bin/ps -o tty= ', f'ctl="$({shlex.quote(asked)} -o tty= '),
    ):
        path = Path(library) / "lib" / name
        text = path.read_text(encoding="utf-8")
        if text.count(old) != 1:
            raise AssertionError(f"lib/{name} asks for the process table in another way now")
        path.write_text(text.replace(old, new), encoding="utf-8")


def _info(libproc, pid, kind, size):
    buffer = ctypes.create_string_buffer(size)
    found = libproc.proc_pidinfo(pid, kind, ctypes.c_uint64(0), buffer, size)
    return buffer.raw if found == size else None


def _started(libproc, pid):
    raw = _info(libproc, pid, _TIMES, _TIMES_SIZE)
    return raw and time.strftime("%a %b %e %T %Y", time.localtime(struct.unpack_from("Q", raw, _START_AT)[0]))


def _terminal(libproc, pid):
    raw = _info(libproc, pid, _TIMES, _TIMES_SIZE)
    if raw is None:
        return None
    device = struct.unpack_from("I", raw, _TERMINAL_AT)[0]
    if device in (0, _NO_TERMINAL):
        return "??"
    devname = ctypes.CDLL(None).devname
    devname.restype, devname.argtypes = ctypes.c_char_p, (ctypes.c_int32, ctypes.c_uint16)
    return devname(ctypes.c_int32(device).value, stat.S_IFCHR).decode("ascii")


def _parents(libproc):
    pids = (ctypes.c_int * 65536)()
    count = libproc.proc_listallpids(pids, ctypes.sizeof(pids))
    for pid in pids[:max(count, 0)]:
        raw = _info(libproc, pid, _SHORT, _SHORT_SIZE)
        if raw is not None:
            yield "{} {}".format(*struct.unpack_from("II", raw))


def main(arguments):
    libproc = ctypes.CDLL("/usr/lib/libproc.dylib")
    if arguments == ["-axo", "pid=,ppid="]:
        lines = list(_parents(libproc))
    elif len(arguments) == 4 and arguments[0] == "-o" and arguments[2] == "-p" and arguments[3].isdecimal():
        ask = {"lstart=": _started, "tty=": _terminal}.get(arguments[1])
        if ask is None:
            return 64
        lines = [line for line in (ask(libproc, int(arguments[3])),) if line]
    else:
        return 64
    print("\n".join(lines), end="\n" if lines else "")
    return 0 if lines else 1


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
