#!/usr/bin/env python3
"""record.py: run a command in a pseudo-terminal and write an asciicast v2 file.

    record.py OUT.cast COLS ROWS -- command args...

Nothing is typed by hand: the command is the script, and the cast holds exactly what it printed,
with the real timing. Standard library only.
"""
import fcntl, json, os, pty, select, signal, struct, sys, termios, time


def main():
    out, cols, rows = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
    cmd = sys.argv[sys.argv.index("--") + 1:]
    env = dict(os.environ, TERM="xterm-256color", COLUMNS=str(cols), LINES=str(rows), PS1="$ ")
    pid, fd = pty.fork()
    if pid == 0:
        os.execvpe(cmd[0], cmd, env)
    fcntl.ioctl(fd, termios.TIOCSWINSZ, struct.pack("HHHH", rows, cols, 0, 0))
    start = time.time()
    stop = []

    def on_term(signum, frame):
        stop.append(signum)

    signal.signal(signal.SIGTERM, on_term)
    signal.signal(signal.SIGINT, on_term)
    signal.signal(signal.SIGHUP, on_term)
    header = {"version": 2, "width": cols, "height": rows, "timestamp": int(start),
              "env": {"TERM": "xterm-256color", "SHELL": "/bin/bash"}}
    with open(out, "w") as f:
        f.write(json.dumps(header) + "\n")
        buf = b""
        while not stop:
            r, _, _ = select.select([fd], [], [], 0.5)
            if fd in r:
                try:
                    data = os.read(fd, 4096)
                except OSError:
                    break
                if not data:
                    break
                buf += data
                try:
                    text, buf = buf.decode("utf-8"), b""
                except UnicodeDecodeError:
                    if len(buf) < 8:
                        continue
                    text, buf = buf.decode("utf-8", "replace"), b""
                f.write(json.dumps([round(time.time() - start, 4), "o", text]) + "\n")
                f.flush()
    if stop:
        try:
            os.kill(pid, signal.SIGTERM)
        except OSError:
            pass
    try:
        os.close(fd)   # the viewer gets SIGHUP / EIO; nobody reads the pty any more
    except OSError:
        pass
    deadline, status = time.time() + 3, 1
    while True:
        r, st = os.waitpid(pid, os.WNOHANG)
        if r:
            status = st
            break
        if time.time() > deadline:   # a viewer that will not end: kill it, the cast is already written
            try:
                os.kill(pid, signal.SIGKILL)
            except OSError:
                pass
            _, status = os.waitpid(pid, 0)
            break
        time.sleep(0.1)
    sys.exit(os.WEXITSTATUS(status) if os.WIFEXITED(status) else 1)


if __name__ == "__main__":
    main()
