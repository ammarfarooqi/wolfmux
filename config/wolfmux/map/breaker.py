"""Read-only Runaway check projection for the Map."""

import sqlite3
from collections import OrderedDict
from threading import Lock
from time import monotonic, time

from breaker_settings import agent_settings, settings_for
from breaker_state import BreakerState, MAX_WARNING_ATTEMPTS
from breaker_transcript import (COMMAND_WINDOW_SECONDS, ERROR_LIMIT, REPEAT_LIMIT, SIGNALS, WINDOW_SECONDS, empty_sample,
                                inspect_transcript)
from steps import _UUID, _root, _search


def triggers(sample, settings):
    limits = {'repeat_command': REPEAT_LIMIT, 'repeat_error': ERROR_LIMIT, 'tokens': settings.get('tokens')}
    result = []
    for signal, limit in limits.items():
        amount = sample.get(signal)
        if amount is None or not limit:
            continue
        if (signal == 'tokens' and amount > limit) or (signal != 'tokens' and amount >= limit):
            result.append({'signal': signal, 'count': amount, 'limit': limit,
                           'observed_at': sample['tokens_at' if signal == 'tokens' else 'observed_at']})
    return result


def inspect_agent(record, *, now, cache=None):
    family, session = record.get('family'), record.get('session_id')
    if family not in ('claude', 'codex') or not isinstance(session, str) or not _UUID.fullmatch(session):
        return empty_sample()
    root = _root(family)
    try:
        path = _search((root, session), family)
        if path is not None:
            return inspect_transcript(path, family, now=now, root=root, cache=cache)
    except OSError:
        pass
    return empty_sample()


def _incidents(project_state):
    try:
        return {(row['team'], row['role'], row['session'], row['signal']): row
                for row in BreakerState(project_state).rows()}
    except (OSError, sqlite3.Error):
        return {}


def _stages(persisted, current):
    findings = {finding['signal']: finding for finding in current}
    for signal, incident in persisted.items():
        phase = incident['phase']
        if phase == 'reset':
            findings.pop(signal, None)
        elif signal in findings and phase in ('detected', 'sending', 'warn'):
            if phase == 'warn':
                label = 'Lead warned'
            elif phase == 'sending' or incident.get('attempts', 0) >= MAX_WARNING_ATTEMPTS:
                label = 'Warning delivery not confirmed'
            else:
                label = 'Warning pending'
            findings[signal].update(id=incident['id'], stage_label=label)
    return list(findings.values())


class BreakerRead:
    def __init__(self):
        self.cache = OrderedDict()
        self.lock = Lock()
        self.latest = None
        self.last_read = float('-inf')

    def collect(self, records, states=None):
        # Two open dialogs share a reading. Nothing schedules this work.
        with self.lock:
            if self.latest is None or monotonic() - self.last_read >= 5:
                self.latest = self._collect(records, states or {})
                self.last_read = monotonic()
            return self.latest

    def _collect(self, records, states):
        now = time()
        agents = []
        team_settings, agent_options, incidents = {}, {}, {}
        for agent_id, record in records.items():
            sample = inspect_agent(record, now=now, cache=self.cache)
            team_id = agent_id.rsplit('/', 1)[0]
            if team_id not in team_settings:
                team_settings[team_id] = settings_for(record['_state_dir'])
            options = agent_options[agent_id] = agent_settings(team_settings[team_id], record['role'])
            project = record['_project']
            if project not in incidents:
                incidents[project] = _incidents(record['_store'].parent)
            prefix = (record['_team'], record['role'], record.get('session_id'))
            persisted = {signal: incidents[project][(*prefix, signal)] for signal in SIGNALS
                         if (*prefix, signal) in incidents[project]}
            agents.append({'agent': agent_id, 'state': states.get(agent_id), **sample,
                           'findings': _stages(persisted, triggers(sample, options))})
        scope_options = {key: {name: team[name] for name in ('tokens', 'enabled')} for key, team in team_settings.items()}
        return {'sampled_at': now, 'window_seconds': WINDOW_SECONDS,
                'command_window_seconds': COMMAND_WINDOW_SECONDS, 'agents': agents,
                'settings': {**scope_options, **agent_options}}


def agent_states(projects):
    return {agent['id']: agent['state'] for project in projects for team in project['teams']
            for agent in team['agents']}
