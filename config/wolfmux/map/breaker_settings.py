"""The circuit breaker options recorded by Wolfmux's signed team settings."""

import json
import os
import re
import stat
from pathlib import Path


MAX_TOKENS = 1_000_000_000_000
_LIMIT = re.compile(r'0|[1-9][0-9]{0,12}')
_ROLE = re.compile(r'[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,30}[a-zA-Z0-9])?')


def local_object(path):
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK | os.O_CLOEXEC
    try:
        with os.fdopen(os.open(path, flags), 'rb') as stream:
            info = os.fstat(stream.fileno())
            if not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_size > 1024 * 1024:
                return None
            value = json.load(stream)
    except (OSError, ValueError, RecursionError):
        return None
    return value if isinstance(value, dict) else None


def token_limit(value):
    if isinstance(value, str) and _LIMIT.fullmatch(value) and int(value) <= MAX_TOKENS:
        return int(value)
    return None


def role_limits(value):
    if value == 'off':
        return {}
    if not isinstance(value, str) or not value or len(value) > 1000:
        return None
    result = {}
    for item in value.split(','):
        role, _, limit = item.partition('=')
        tokens = token_limit(limit)
        if not _ROLE.fullmatch(role) or role in result or tokens is None:
            return None
        result[role] = tokens
    return result


def settings_for(state_dir):
    metadata = local_object(Path(state_dir) / 'meta.json') or {}
    tokens = token_limit(metadata.get('policy_breaker_token_limit', '0'))
    agents = role_limits(metadata.get('policy_breaker_agent_limits', 'off'))
    return {'tokens': tokens or 0, 'agents': agents or {},
            'enabled': metadata.get('policy_breaker_check') == 'on' and (Path(state_dir) / 'breaker-enabled').is_file()}


def agent_settings(team, role):
    limit = team['agents'].get(role)
    return {'tokens': team['tokens'] if limit is None else limit,
            'enabled': team['enabled'], 'inherited': limit is None}
