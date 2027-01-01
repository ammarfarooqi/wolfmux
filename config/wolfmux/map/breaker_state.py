"""Local warnings and reset receipts. The Map reads them without writing."""

import os
import sqlite3
from contextlib import contextmanager
from pathlib import Path
from uuid import uuid4


MAX_WARNING_ATTEMPTS = 3
WARNING_RETRY_SECONDS = 30
WARNING_COOLDOWN_SECONDS = 3600

_SCHEMA = """
CREATE TABLE IF NOT EXISTS incidents (
    id TEXT UNIQUE NOT NULL,
    team TEXT NOT NULL, role TEXT NOT NULL, session TEXT NOT NULL, lane TEXT NOT NULL,
    signal TEXT NOT NULL, phase TEXT NOT NULL, pending TEXT, phase_at REAL NOT NULL,
    count INTEGER NOT NULL, threshold INTEGER NOT NULL, observed_at REAL NOT NULL,
    attempts INTEGER NOT NULL DEFAULT 0, retry_after REAL NOT NULL DEFAULT 0,
    PRIMARY KEY (team, role, session, lane, signal)
);
CREATE TABLE IF NOT EXISTS reset_receipts (
    request TEXT PRIMARY KEY, team TEXT NOT NULL, role TEXT NOT NULL, incident TEXT NOT NULL
);
CREATE TABLE IF NOT EXISTS warning_claims (
    team TEXT NOT NULL, role TEXT NOT NULL, signal TEXT NOT NULL, at REAL NOT NULL,
    PRIMARY KEY (team, role, signal)
);
"""


class BreakerState:
    def __init__(self, project_state):
        self.path = Path(project_state) / 'breaker.sqlite3'

    @contextmanager
    def _connection(self, *, write=False):
        if self.path.is_symlink():
            raise OSError('Unreadable runaway check state')
        if write and not self.path.exists():
            try:
                os.close(os.open(self.path, os.O_CREAT | os.O_EXCL | os.O_WRONLY | os.O_NOFOLLOW, 0o600))
            except FileExistsError:
                pass
        mode = 'rwc' if write else 'ro'
        db = sqlite3.connect(f'{self.path.absolute().as_uri()}?mode={mode}', uri=True, timeout=1)
        db.row_factory = sqlite3.Row
        try:
            if write:
                db.executescript(_SCHEMA)
                db.execute('BEGIN IMMEDIATE')
                columns = {row['name'] for row in db.execute('PRAGMA table_info(incidents)')}
                if 'attempts' not in columns:
                    db.execute('ALTER TABLE incidents ADD COLUMN attempts INTEGER NOT NULL DEFAULT 0')
                if 'retry_after' not in columns:
                    db.execute('ALTER TABLE incidents ADD COLUMN retry_after REAL NOT NULL DEFAULT 0')
            with db:
                yield db
        finally:
            db.close()

    def rows(self):
        if not self.path.is_file():
            return []
        with self._connection() as db:
            return [dict(row) for row in db.execute('SELECT * FROM incidents')]

    def read(self, team, role, incident):
        if not self.path.is_file():
            return None
        with self._connection() as db:
            row = db.execute('SELECT * FROM incidents WHERE team=? AND role=? AND id=?',
                             (team, role, incident)).fetchone()
            return dict(row) if row else None

    def reset(self, team, role, incident, request, now, *, expected):
        with self._connection(write=True) as db:
            row = db.execute('SELECT * FROM incidents WHERE team=? AND role=? AND id=?',
                             (team, role, incident)).fetchone()
            if row is None or row['phase'] == 'reset' or dict(row) != expected:
                return False
            db.execute("UPDATE incidents SET phase='reset', pending=NULL, phase_at=? WHERE id=?", (now, incident))
            db.execute('INSERT INTO reset_receipts VALUES (?, ?, ?, ?)', (request, team, role, incident))
            return True

    def reset_came(self, team, role, incident, request):
        if not self.path.is_file():
            return False
        with self._connection() as db:
            return db.execute('SELECT 1 FROM reset_receipts WHERE request=? AND team=? AND role=? AND incident=?',
                              (request, team, role, incident)).fetchone() is not None

    def plan(self, identity, findings, now, *, known=frozenset()):
        if not findings and not self.path.exists():
            return []
        team, role, session, lane = identity
        result = []
        active = {row['signal'] for row in findings}
        with self._connection(write=True) as db:
            db.execute('DELETE FROM incidents WHERE team=? AND role=? AND (session<>? OR lane<>?)', identity)
            db.executemany('DELETE FROM incidents WHERE team=? AND role=? AND session=? AND lane=? AND signal=?',
                           ((*identity, signal) for signal in known - active))
            for finding in findings:
                signal = finding['signal']
                if self._recently_claimed(db, team, role, signal, now):
                    continue
                row = db.execute('SELECT * FROM incidents WHERE team=? AND role=? AND session=? AND lane=? AND signal=?',
                                 (*identity, signal)).fetchone()
                numbers = (finding['count'], finding['limit'], finding['observed_at'])
                if row is None:
                    incident = uuid4().hex
                    db.execute("""
                        INSERT INTO incidents
                        (id, team, role, session, lane, signal, phase, pending, phase_at,
                         count, threshold, observed_at, attempts, retry_after)
                        VALUES (?, ?, ?, ?, ?, ?, 'detected', 'warn', ?, ?, ?, ?, 1, ?)
                    """, (incident, *identity, signal, now, *numbers, now + WARNING_RETRY_SECONDS))
                elif row['phase'] == 'detected' and row['attempts'] < MAX_WARNING_ATTEMPTS and now >= row['retry_after']:
                    incident = row['id']
                    retry_after = now + WARNING_RETRY_SECONDS * 2 ** row['attempts']
                    db.execute("""UPDATE incidents SET count=?, threshold=?, observed_at=?,
                                  attempts=attempts+1, retry_after=? WHERE id=?""", (*numbers, retry_after, incident))
                else:
                    continue
                result.append({**finding, 'id': incident})
        return result

    @staticmethod
    def _recently_claimed(db, team, role, signal, now):
        previous = db.execute('SELECT at FROM warning_claims WHERE team=? AND role=? AND signal=?',
                              (team, role, signal)).fetchone()
        return previous is not None and now - previous['at'] < WARNING_COOLDOWN_SECONDS

    def claim(self, incident, now):
        """Commit permission for one send before contacting either store backend."""
        with self._connection(write=True) as db:
            row = db.execute('SELECT * FROM incidents WHERE id=?', (incident,)).fetchone()
            if row is None or row['phase'] != 'detected' or row['pending'] != 'warn':
                return False
            scope = row['team'], row['role'], row['signal']
            if self._recently_claimed(db, *scope, now):
                return False
            db.execute("UPDATE incidents SET phase='sending', pending=NULL, phase_at=? WHERE id=?", (now, incident))
            db.execute('INSERT OR REPLACE INTO warning_claims VALUES (?, ?, ?, ?)', (*scope, now))
            return True

    def finish(self, incident, now):
        with self._connection(write=True) as db:
            changed = db.execute("""UPDATE incidents SET phase='warn', pending=NULL, phase_at=?
                                  WHERE id=? AND phase='sending'""", (now, incident))
            return changed.rowcount == 1
