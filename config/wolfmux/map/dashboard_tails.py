"""Read the tails of transcripts already selected by the dashboard."""

import os
import stat
import sys


TAIL_LINES = 400
BLOCK_SIZE = 64 * 1024


def tail_start(fd, size):
    """Find the last 400 lines without accumulating the tail in memory."""
    remaining = TAIL_LINES
    end = size
    while end:
        start = max(0, end - BLOCK_SIZE)
        block = os.pread(fd, end - start, start)
        if len(block) != end - start:
            raise OSError("Transcript shrank while finding its tail")
        if end == size:
            block = block.removesuffix(b"\n")
        newlines = block.count(b"\n")
        if newlines >= remaining:
            boundary = len(block)
            for _ in range(remaining):
                boundary = block.rfind(b"\n", 0, boundary)
            return start + boundary + 1
        remaining -= newlines
        end = start
    return 0


def stream_tail(path, output):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK)
    except PermissionError:
        # The old reader can still describe an unreadable file's write time.
        try:
            info = os.stat(path)
            stamp = info.st_mtime_ns // 1_000_000_000 if stat.S_ISREG(info.st_mode) else None
            return stamp, False
        except OSError:
            return None, False
    except OSError:
        return None, False

    try:
        info = os.fstat(fd)
        if not stat.S_ISREG(info.st_mode):
            return None, False
        offset = tail_start(fd, info.st_size)
        output.write(b"L")
        while offset < info.st_size:
            block = os.pread(fd, min(BLOCK_SIZE, info.st_size - offset), offset)
            if not block:
                return None, False
            output.write(block.replace(b"\n", b"\nL"))
            offset += len(block)

        # Never report a timestamp for an unlinked or replaced transcript.
        current = os.stat(path)
        if (current.st_dev, current.st_ino) != (info.st_dev, info.st_ino):
            return None, False
        return current.st_mtime_ns // 1_000_000_000, True
    except OSError:
        return None, False
    finally:
        os.close(fd)


def main():
    # S opens a transcript, L prefixes each raw line, and E marks its resulting
    # timestamp and whether the sample is usable. Payload cannot forge a tag.
    output = sys.stdout.buffer
    fields = iter(sys.stdin.buffer.read().split(b"\0"))
    for slot, family, path in zip(fields, fields, fields):
        output.write(b"S" + slot + (b"\tcodex\n" if family == b"codex" else b"\tclaude\n"))
        stamp, complete = stream_tail(path, output)
        timestamp = b"" if stamp is None else str(stamp).encode("ascii")
        output.write(b"\nE" + (b"1" if complete else b"0") + b"\t" + timestamp + b"\n")


if __name__ == "__main__":
    main()
