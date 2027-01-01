"""Private commands used by the agent hook and shared signed reset handler."""

import argparse
import json
import re
import sqlite3
import sys
from math import isfinite
from pathlib import Path
from time import time

from breaker import SIGNALS, inspect_agent, triggers
from breaker_settings import agent_settings, local_object, settings_for
from breaker_state import BreakerState
from breaker_transcript import read_cursor, save_cursor


def _cache_progress(cache):
    if not cache:
        return None
    key, cursor = next(reversed(cache.items()))
    return key, cursor.signature, cursor.offset, cursor.more, cursor.discard


def _scan(args, state, now):
    team = settings_for(args.state)
    if not team['enabled']:
        return []
    record = local_object(Path(args.state) / 'agents' / f'{args.role}.json') or {}
    if record.get('role') != args.role or record.get('session_id') != args.session:
        return []
    cursor_path = Path(args.state) / 'run' / args.role / 'breaker-cursor.json'
    cache = read_cursor(cursor_path)
    before = _cache_progress(cache)
    sample = inspect_agent(record, now=now, cache=cache)
    if _cache_progress(cache) != before:
        try:
            save_cursor(cursor_path, cache)
        except OSError:
            pass
    settings = agent_settings(team, args.role)
    identity = args.team, args.role, args.session, args.lane
    known = {signal for signal in SIGNALS if sample.get(signal) is not None}
    return state.plan(identity, triggers(sample, settings), now, known=known)


def _public_incident(row):
    if row['signal'] not in SIGNALS or row['phase'] not in ('detected', 'sending', 'warn', 'reset'):
        raise ValueError('Unreadable incident')
    if not all(type(row[key]) is int and row[key] >= 0 for key in ('count', 'threshold')):
        raise ValueError('Unreadable incident numbers')
    if not all(type(row[key]) in (int, float) and isfinite(row[key]) for key in ('phase_at', 'observed_at')):
        raise ValueError('Unreadable incident time')
    return {key: row[key] for key in ('id', 'team', 'role', 'phase', 'pending', 'phase_at', 'signal',
                                     'count', 'threshold', 'observed_at')}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('project')
    commands = parser.add_subparsers(dest='command', required=True)
    scan = commands.add_parser('scan')
    for field in ('state', 'team', 'role', 'session', 'lane'):
        scan.add_argument(field)
    commands.add_parser('finish').add_argument('incident')
    commands.add_parser('claim').add_argument('incident')
    for name in ('read', 'reset', 'reset-came'):
        command = commands.add_parser(name)
        command.add_argument('team')
        command.add_argument('role')
        command.add_argument('incident')
        if name != 'read':
            command.add_argument('request')
    args = parser.parse_args()
    role, incident, request = (getattr(args, field, '') for field in ('role', 'incident', 'request'))
    if role and not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9-]{0,31}', role):
        return 2
    if incident and not re.fullmatch(r'[0-9a-f]{32}', incident):
        return 2
    if request and not re.fullmatch(r'[A-Za-z0-9_-]{1,128}', request):
        return 2
    now = time()
    state = BreakerState(args.project)
    try:
        if args.command == 'scan':
            print(json.dumps(_scan(args, state, now)))
        elif args.command == 'finish':
            return 0 if state.finish(incident, now) else 1
        elif args.command == 'claim':
            return 0 if state.claim(incident, now) else 1
        elif args.command == 'reset-came':
            if not request or not state.reset_came(args.team, role, incident, request):
                return 1
            print('done')
        else:
            row = state.read(args.team, role, incident)
            if not row or row['phase'] == 'reset':
                return 1
            if args.command == 'read':
                print(json.dumps(_public_incident(row)))
            elif not request or _public_incident(row) != json.load(sys.stdin):
                return 1
            elif not state.reset(args.team, role, incident, request, now, expected=row):
                return 1
    except (ValueError, sqlite3.Error, OSError, TypeError, RecursionError):
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
