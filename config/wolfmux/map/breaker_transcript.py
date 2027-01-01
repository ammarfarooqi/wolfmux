"""Incremental, local-only facts from complete agent transcript records."""

from __future__ import annotations

import hashlib
import json
import os
import re
import tempfile
from collections import Counter, OrderedDict
from dataclasses import asdict, dataclass, field
from datetime import datetime
from pathlib import Path

from steps import CODEX_COMMANDS, _is_main_thread, _is_own_file, _transcript_signature


WINDOW_SECONDS = 600
COMMAND_WINDOW_SECONDS = 180
REPEAT_LIMIT = 10
ERROR_LIMIT = 6
SIGNALS = ('repeat_command', 'repeat_error', 'tokens')
MAX_READ_BYTES = 1024 * 1024
MAX_ROW_BYTES = 8 * 1024 * 1024
MAX_CACHED = 512
MAX_USAGE_IDS = 256
MAX_ACTIVITY_IDS = 4096
CURSOR_VERSION = 2
CLAUDE_USAGE = ('input_tokens', 'output_tokens', 'cache_read_input_tokens', 'cache_creation_input_tokens')
_EXEC_HEADER = re.compile(
    r'^Chunk ID: [a-zA-Z0-9]+\nWall time: [0-9.]+ seconds\n'
    r'(?P<status>Process exited with code -?[0-9]+)\n'
    r'(?:Original token count: [0-9]+\n)?(?:Final output|Output):\n'
)
_OPEN_FLAGS = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC


def _object(value):
    return value if isinstance(value, dict) else {}


def _number(value):
    return type(value) is int and value >= 0


def _timestamp(value):
    if not isinstance(value, str):
        return None
    try:
        parsed = datetime.fromisoformat(value.replace('Z', '+00:00'))
        return parsed.timestamp() if parsed.tzinfo is not None else None
    except (ValueError, OverflowError, OSError):
        return None


def _fingerprint(value):
    packed = json.dumps(value, sort_keys=True, ensure_ascii=True)
    return hashlib.sha256(packed.encode('ascii')).hexdigest()


@dataclass
class Cursor:
    signature: tuple = ()
    offset: int = 0
    more: bool = True
    discard: bool = False
    skipped: bool = False
    unsupported: bool = False
    latest: float | None = None
    calls: dict = field(default_factory=dict)
    results: dict = field(default_factory=dict)
    errors: dict = field(default_factory=dict)
    usage: dict = field(default_factory=dict)
    tokens_at: float | None = None
    total_tokens: int | None = None
    cache_tokens: int | None = None


def empty_sample():
    return {**dict.fromkeys((*SIGNALS, 'errors', 'observed_at', 'tokens_at', 'total_tokens', 'cache_tokens')),
            'partial': False}


def _claude_usage(message):
    usage = _object(message.get('usage'))
    if not all(_number(usage.get(field, 0)) for field in CLAUDE_USAGE):
        return None
    if not all(field in usage for field in CLAUDE_USAGE[:2]):
        return None
    return sum(usage.get(field, 0) for field in CLAUDE_USAGE), usage.get('cache_read_input_tokens', 0)


def _record_usage(cursor, key, at, amount):
    if amount is None:
        return
    previous = cursor.usage.get(key)
    if previous is not None and at < previous[0]:
        return
    if previous is None and cursor.tokens_at is not None and at < cursor.tokens_at:
        # An older replay may belong to an ID that has already aged out.
        cursor.skipped = True
        return
    old_total, old_cached = previous[1:] if previous is not None else (0, 0)
    total, cached = amount
    cursor.total_tokens = (cursor.total_tokens or 0) + total - old_total
    cursor.cache_tokens = (cursor.cache_tokens or 0) + cached - old_cached
    cursor.tokens_at = max(at, cursor.tokens_at) if cursor.tokens_at is not None else at
    cursor.usage.pop(key, None)
    cursor.usage[key] = (at, total, cached)
    if len(cursor.usage) > MAX_USAGE_IDS:
        cursor.usage.pop(next(iter(cursor.usage)))


def _record_result(cursor, call_id, at, output, *, error=False):
    if not isinstance(call_id, str):
        return
    key = _fingerprint(call_id)
    call = cursor.calls.get(key)
    if call is None and not error:
        return
    fingerprint = _fingerprint(output)
    if call is not None:
        cursor.results.setdefault(key, (at, _fingerprint((call[1], fingerprint, error))))
    if error:
        cursor.errors.setdefault(key, (at, fingerprint))


def _observe_claude(row, at, cursor):
    message = _object(row.get('message'))
    role = row.get('type')
    if role == 'assistant' and isinstance(message.get('id'), str):
        _record_usage(cursor, _fingerprint(message['id']), at, _claude_usage(message))
    for item in message.get('content') if isinstance(message.get('content'), list) else ():
        if not isinstance(item, dict):
            continue
        if role == 'assistant' and item.get('type') == 'tool_use' and item.get('name') == 'Bash':
            command, call_id = _object(item.get('input')).get('command'), item.get('id')
            if isinstance(command, str) and isinstance(call_id, str):
                cursor.calls.setdefault(_fingerprint(call_id), (at, _fingerprint(command)))
        if role == 'user' and item.get('type') == 'tool_result' and 'content' in item:
            _record_result(cursor, item.get('tool_use_id'), at, item['content'], error=item.get('is_error') is True)


def _codex_result(output):
    if isinstance(output, str):
        header = _EXEC_HEADER.match(output)
        if header:
            return header.group('status'), output[header.end():]
    return output


def _observe_codex(row, at, cursor):
    payload = _object(row.get('payload'))
    kind = payload.get('type')
    if row.get('type') == 'event_msg' and kind == 'token_count':
        counters = _object(_object(payload.get('info')).get('total_token_usage'))
        total, cached = counters.get('total_tokens'), counters.get('cached_input_tokens')
        if _number(total) and (cursor.tokens_at is None or at >= cursor.tokens_at):
            cursor.tokens_at, cursor.total_tokens = at, total
            cursor.cache_tokens = cached if _number(cached) and cached <= total else None
    if row.get('type') != 'response_item':
        return
    if kind == 'function_call_output' and 'output' in payload:
        _record_result(cursor, payload.get('call_id'), at, _codex_result(payload['output']))
    if kind != 'function_call':
        return
    name, call_id, arguments = payload.get('name'), payload.get('call_id'), payload.get('arguments')
    if not all(isinstance(value, str) for value in (name, call_id, arguments)) or name not in CODEX_COMMANDS:
        return
    try:
        args = _object(json.loads(arguments))
    except (ValueError, RecursionError):
        return
    command = args.get('cmd', args.get('command'))
    if isinstance(command, str) or isinstance(command, list) and all(isinstance(arg, str) for arg in command):
        cursor.calls.setdefault(_fingerprint(call_id), (at, _fingerprint(command)))


def _forget_old(cursor):
    for field, window in (('calls', WINDOW_SECONDS), ('results', COMMAND_WINDOW_SECONDS), ('errors', WINDOW_SECONDS)):
        recent_than = cursor.latest - window
        recent = {key: entry for key, entry in getattr(cursor, field).items() if entry[0] >= recent_than}
        if len(recent) > MAX_ACTIVITY_IDS:
            cursor.skipped = True
            recent = dict(list(recent.items())[-MAX_ACTIVITY_IDS:])
        setattr(cursor, field, recent)


def _advance(cursor, handle, size, family, byte_limit):
    start = cursor.offset
    part = os.pread(handle, min(size - start, byte_limit), start)
    if cursor.discard:
        newline = part.find(b'\n')
        if newline < 0:
            cursor.offset += len(part)
            cursor.more = cursor.offset < size
            return
        part = part[newline + 1:]
        start += newline + 1
        cursor.discard = False
    if b'\n' not in part and start + len(part) < size:
        maximum = max(byte_limit, MAX_ROW_BYTES)
        part += os.pread(handle, min(size - start, maximum) - len(part), start + len(part))
        if b'\n' not in part and start + len(part) < size:
            cursor.offset = start + len(part)
            cursor.unsupported = start == 0 and family == 'codex'
            cursor.more = not cursor.unsupported
            cursor.skipped = cursor.discard = True
            return
    last_newline = part.rfind(b'\n')
    cursor.offset = start + last_newline + 1
    cursor.more = start + len(part) < size
    if last_newline < 0:
        return
    if start == 0 and family == 'codex' and not _is_main_thread(part):
        cursor.unsupported = True
        cursor.more = False
        return
    observe = _observe_claude if family == 'claude' else _observe_codex
    for line in part[:last_newline].split(b'\n'):
        if not line.strip():
            continue
        try:
            row = json.loads(line)
        except (ValueError, RecursionError):
            cursor.skipped = True
            continue
        if not isinstance(row, dict):
            cursor.skipped = True
            continue
        at = _timestamp(row.get('timestamp'))
        if at is None or row.get('isSidechain'):
            continue
        cursor.latest = max(cursor.latest, at) if cursor.latest is not None else at
        observe(row, at, cursor)
    if cursor.latest is not None:
        _forget_old(cursor)


def _read(path, family, root, cache, byte_limit):
    key = (path, family)
    info = os.lstat(path)
    if not _is_own_file(info, root, path):
        return None
    signature = _transcript_signature(info)
    cursor = cache.get(key)
    if cursor is not None and cursor.signature == signature and not cursor.more:
        cache.move_to_end(key)
        return cursor
    handle = os.open(path, _OPEN_FLAGS)
    try:
        actual = os.fstat(handle)
        if not _is_own_file(actual, root, path):
            return None
        signature = _transcript_signature(actual)
        # A replacement, shrink, or same-size edit invalidates the old prefix.
        if (cursor is None or cursor.signature[:2] != signature[:2] or actual.st_size < cursor.signature[2]
                or actual.st_size == cursor.signature[2] and signature != cursor.signature):
            cursor = Cursor()
        cursor.signature = signature
        _advance(cursor, handle, actual.st_size, family, byte_limit)
    finally:
        os.close(handle)
    cache[key] = cursor
    cache.move_to_end(key)
    if len(cache) > MAX_CACHED:
        cache.popitem(last=False)
    return cursor


def inspect_transcript(path, family, *, now, root=None, cache=None, byte_limit=MAX_READ_BYTES):
    sample = empty_sample()
    if family not in ('claude', 'codex'):
        return sample
    try:
        cursor = _read(os.fspath(path), family, root or Path(path).parent,
                       cache if cache is not None else OrderedDict(), byte_limit)
    except (OSError, ValueError, OverflowError, RecursionError, TypeError):
        return sample
    if cursor is None or cursor.latest is None or cursor.unsupported:
        return sample
    sample['observed_at'] = cursor.latest
    if cursor.more:
        return sample
    total, cached = cursor.total_tokens, cursor.cache_tokens
    commands = Counter(key for at, key in cursor.results.values() if now - COMMAND_WINDOW_SECONDS <= at <= now)
    sample.update(tokens_at=cursor.tokens_at, total_tokens=total, cache_tokens=cached, partial=cursor.skipped,
                  tokens=total - cached if cached is not None else None,
                  repeat_command=max(commands.values(), default=0))
    if family == 'claude':
        failures = Counter(key for at, key in cursor.errors.values() if now - WINDOW_SECONDS <= at <= now)
        sample.update(repeat_error=max(failures.values(), default=0), errors=sum(failures.values()))
    return sample


def read_cursor(file):
    """The cursor contains offsets, counts and hashes, never transcript text."""
    try:
        with os.fdopen(os.open(file, _OPEN_FLAGS), 'rb') as stream:
            info = os.fstat(stream.fileno())
            if not _is_own_file(info, Path(file).parent, file) or info.st_size > 16 * 1024 * 1024:
                return OrderedDict()
            payload = json.load(stream)
        if payload['v'] != CURSOR_VERSION:
            return OrderedDict()
        key = tuple(payload['key'])
        fields = payload['cursor']
        fields['signature'] = tuple(fields['signature'])
        if len(key) == 2 and len(fields['signature']) == 5 and _number(fields['offset']):
            return OrderedDict(((key, Cursor(**fields)),))
    except (OSError, ValueError, TypeError, KeyError, RecursionError):
        pass
    return OrderedDict()


def save_cursor(file, cache):
    if not cache:
        return
    key, cursor = next(reversed(cache.items()))
    payload = {'v': CURSOR_VERSION, 'key': key, 'cursor': asdict(cursor)}
    # A same-directory atomic replacement preserves the prior cursor on failure.
    with tempfile.NamedTemporaryFile(mode='w', dir=Path(file).parent, delete=False) as stream:
        temporary = Path(stream.name)
        try:
            json.dump(payload, stream, separators=(',', ':'))
            stream.flush()
            os.replace(temporary, file)
        finally:
            temporary.unlink(missing_ok=True)
