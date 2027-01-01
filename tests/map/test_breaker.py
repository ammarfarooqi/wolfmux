import json
import os
import subprocess
import sys
import tempfile
import unittest
from collections import OrderedDict
from datetime import datetime, timezone
from pathlib import Path
from unittest.mock import patch

WOLFMUX = Path(__file__).resolve().parents[2] / 'config' / 'wolfmux'
LIB = WOLFMUX / 'lib'
sys.path.insert(0, str(WOLFMUX / 'map'))

from breaker import triggers
from breaker_settings import agent_settings, settings_for
from breaker_state import BreakerState
from breaker_transcript import inspect_transcript, read_cursor, save_cursor


NOW = 1_800_000_000


def row(kind, *, seconds_ago=0, **fields):
    timestamp = datetime.fromtimestamp(NOW - seconds_ago, timezone.utc).isoformat()
    return {'type': kind, 'timestamp': timestamp, **fields}


def assistant(call_id, command='private command', *, seconds_ago=0):
    call = {'type': 'tool_use', 'id': call_id, 'name': 'Bash', 'input': {'command': command}}
    return row('assistant', seconds_ago=seconds_ago, message={'id': call_id, 'content': [call],
                                     'usage': {'input_tokens': 3, 'output_tokens': 2,
                                               'cache_read_input_tokens': 4, 'cache_creation_input_tokens': 1}})


def claude_result(call_id, content='private result', *, error=False, seconds_ago=0):
    result = {'type': 'tool_result', 'tool_use_id': call_id, 'is_error': error, 'content': content}
    return row('user', seconds_ago=seconds_ago, message={'content': [result]})


def write_rows(path, records, mode='w'):
    with path.open(mode) as stream:
        for record in records:
            stream.write(json.dumps(record) + '\n')


class BreakerSignalsTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name) / 'session.jsonl'

    def inspect(self, provider, rows):
        write_rows(self.path, rows)
        return inspect_transcript(self.path, provider, now=NOW)

    def test_claude_requires_same_completed_command_and_error_results(self):
        records = []
        for index in range(10):
            call_id = f'call-{index}'
            records.extend([assistant(call_id), assistant(call_id), claude_result(call_id)])
        records.extend(claude_result(f'error-{index}', error=True) for index in range(6))

        sample = self.inspect('claude', records)
        self.assertEqual(sample['tokens'], 60)
        self.assertEqual(sample['cache_tokens'], 40)
        self.assertEqual(sample['repeat_command'], 10)
        self.assertEqual(sample['repeat_error'], 6)
        self.assertEqual(sample['errors'], 6)
        self.assertEqual(sample['observed_at'], NOW)
        self.assertNotIn('private', json.dumps(sample))
        self.assertEqual({item['signal'] for item in triggers(sample, {'tokens': 59})},
                         {'repeat_command', 'repeat_error', 'tokens'})

    def test_polling_with_changing_results_and_distinct_errors_does_not_warn(self):
        records = []
        for index in range(12):
            call_id = f'call-{index}'
            records.extend([assistant(call_id), claude_result(call_id, content=str(index), error=True)])
            records.append(assistant(f'unfinished-{index}'))
        sample = self.inspect('claude', records)
        self.assertEqual(sample['repeat_command'], 1)
        self.assertEqual(sample['repeat_error'], 1)
        self.assertEqual(sample['errors'], 12)
        self.assertEqual(triggers(sample, {}), [])

    def test_same_result_once_a_minute_is_polling_but_a_three_minute_burst_warns(self):
        for interval, found in ((60, False), (20, True)):
            with self.subTest(interval=interval):
                records = []
                for index in range(10):
                    call_id = f'poll-{index}'
                    seconds_ago = (9 - index) * interval
                    records.extend([assistant(call_id, 'gh run view', seconds_ago=seconds_ago),
                                    claude_result(call_id, seconds_ago=seconds_ago)])
                warnings = triggers(self.inspect('claude', records), {})
                self.assertEqual(any(item['signal'] == 'repeat_command' for item in warnings), found)

    def test_an_oversized_record_leaves_subsequent_counts_partly_known(self):
        oversized = row('user', message={'content': 'x' * 1200})
        write_rows(self.path, [assistant('one'), oversized, assistant('two'), claude_result('two')])
        cache = OrderedDict()
        with patch('breaker_transcript.MAX_ROW_BYTES', 600):
            for _ in range(16):
                sample = inspect_transcript(self.path, 'claude', now=NOW, cache=cache, byte_limit=400)
        self.assertTrue(sample['partial'])
        self.assertEqual(sample['tokens'], 12)
        self.assertEqual(sample['repeat_command'], 1)

    def test_running_usage_total_survives_pruning_and_updates_recent_duplicates(self):
        write_rows(self.path, [assistant(f'message-{n}') for n in range(20)])
        cache = OrderedDict()
        with patch('breaker_transcript.MAX_USAGE_IDS', 4):
            sample = inspect_transcript(self.path, 'claude', now=NOW, cache=cache)
            self.assertEqual(sample['tokens'], 120)
            self.assertEqual(len(next(iter(cache.values())).usage), 4)
            file = self.path.with_name('usage-cursor.json')
            save_cursor(file, cache)
            duplicate = assistant('message-19')
            duplicate['message']['usage']['output_tokens'] = 7
            write_rows(self.path, [duplicate, assistant('new')], mode='a')
            sample = inspect_transcript(self.path, 'claude', now=NOW, cache=read_cursor(file))
        self.assertEqual(sample['tokens'], 131)

    def test_codex_uses_provider_totals_and_stable_completed_result(self):
        records = [row('session_meta', payload={})]
        for index in range(10):
            call = {'type': 'function_call', 'name': 'exec_command', 'call_id': str(index),
                    'arguments': json.dumps({'cmd': 'private command'})}
            result = {'type': 'function_call_output', 'call_id': str(index),
                      'output': f'Chunk ID: chunk{index}\nWall time: 0.{index} seconds\n'
                                'Process exited with code 0\nFinal output:\nprivate result\n'}
            records.extend([row('response_item', payload=call), row('response_item', payload=result)])
        totals = {'total_tokens': 90, 'cached_input_tokens': 20}
        records.append(row('event_msg', payload={'type': 'token_count', 'info': {'total_token_usage': totals}}))
        sample = self.inspect('codex', records)
        self.assertEqual(sample['tokens'], 70)
        self.assertEqual(sample['cache_tokens'], 20)
        self.assertEqual(sample['total_tokens'], 90)
        self.assertEqual(sample['repeat_command'], 10)
        self.assertIsNone(sample['errors'])
        self.assertEqual([finding['signal'] for finding in triggers(sample, {'tokens': 70})], ['repeat_command'])

    def test_old_results_are_outside_the_ten_minute_window(self):
        sample = self.inspect('claude', [claude_result('call', error=True, seconds_ago=601)])
        self.assertEqual(sample['errors'], 0)
        self.assertEqual(sample['observed_at'], NOW - 601)
        self.assertIsNone(sample['tokens'])

    def test_scan_catches_up_over_16_mib_and_persisted_cursor_reads_only_the_append(self):
        filler = row('user', message={'content': 'x' * (512 * 1024)})
        write_rows(self.path, [assistant('one'), *[filler] * 33])
        cache = OrderedDict()
        first = inspect_transcript(self.path, 'claude', now=NOW, cache=cache)
        self.assertGreater(self.path.stat().st_size, 16 * 1024 * 1024)
        self.assertIsNone(first['tokens'])
        for _ in range(40):
            sample = inspect_transcript(self.path, 'claude', now=NOW, cache=cache)
            if sample['tokens'] is not None:
                break
        self.assertEqual(sample['tokens'], 6)
        cursor_file = self.path.with_name('cursor.json')
        save_cursor(cursor_file, cache)
        self.assertNotIn('private', cursor_file.read_text())
        end = self.path.stat().st_size
        write_rows(self.path, [assistant('one'), assistant('two')], mode='a')
        with patch('breaker_transcript.os.pread', wraps=os.pread) as pread:
            updated = inspect_transcript(self.path, 'claude', now=NOW, cache=read_cursor(cursor_file))
        self.assertEqual(updated['tokens'], 12)
        self.assertEqual([call.args[2] for call in pread.call_args_list], [end])

    def test_missing_or_unsupported_source_is_unknown(self):
        sample = self.inspect('other', [row('assistant')])
        self.assertIsNone(sample['observed_at'])
        self.assertIsNone(sample['repeat_command'])


class BreakerWarningsTest(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.path = Path(folder.name)
        self.state = BreakerState(self.path)
        self.identity = ('team', 'worker', 'session', '%4|20|1')
        self.findings = [{'signal': 'tokens', 'count': 90, 'limit': 70, 'observed_at': NOW}]

    def test_failed_warning_retries_and_stops_after_success(self):
        first, = self.state.plan(self.identity, self.findings, NOW)
        restarted = BreakerState(self.path)
        self.assertEqual(restarted.plan(self.identity, self.findings, NOW + 29), [])
        second, = restarted.plan(self.identity, self.findings, NOW + 30)
        self.assertEqual(second['id'], first['id'])
        self.assertTrue(restarted.claim(second['id'], NOW + 30))
        self.assertTrue(restarted.finish(second['id'], NOW + 31))
        self.assertEqual(self.state.plan(self.identity, self.findings, NOW + 600), [])

    def test_three_failed_attempts_end_retries_until_the_trigger_clears(self):
        notices = [self.state.plan(self.identity, self.findings, NOW + seconds) for seconds in (0, 30, 90, 1000)]
        self.assertEqual(list(map(len, notices)), [1, 1, 1, 0])
        self.state.plan(self.identity, [], NOW + 1100, known={'tokens'})
        new, = self.state.plan(self.identity, self.findings, NOW + 1101)
        self.assertNotEqual(new['id'], notices[0][0]['id'])

    def test_reset_came_is_bound_to_the_request_and_survives_incident_expiry(self):
        action, = self.state.plan(self.identity, self.findings, NOW)
        key = 'team', 'worker', action['id']
        before = self.state.read(*key)
        self.assertTrue(self.state.claim(action['id'], NOW))
        self.state.finish(action['id'], NOW + 1)
        self.assertFalse(self.state.reset(*key, 'old', NOW + 2, expected=before))
        self.assertTrue(self.state.reset(*key, 'signed', NOW + 2, expected=self.state.read(*key)))
        self.assertEqual(self.state.plan(self.identity, self.findings, NOW + 3), [])
        self.state.plan(self.identity, [], NOW + 4, known={'tokens'})
        self.assertIsNone(self.state.read(*key))
        self.assertTrue(self.state.reset_came(*key, 'signed'))
        self.assertFalse(self.state.reset_came(*key, 'old'))

    def test_sent_warning_stays_claimed_if_marking_delivery_fails(self):
        action, = self.state.plan(self.identity, self.findings, NOW)
        self.assertTrue(self.state.claim(action['id'], NOW))
        restarted = BreakerState(self.path)
        self.assertFalse(restarted.claim(action['id'], NOW + 30))
        self.assertEqual(restarted.plan(self.identity, self.findings, NOW + 90), [])
        self.assertEqual(restarted.read('team', 'worker', action['id'])['phase'], 'sending')

    def test_oscillating_counts_or_a_restarted_agent_cannot_warn_twice_in_an_hour(self):
        action, = self.state.plan(self.identity, self.findings, NOW)
        self.assertTrue(self.state.claim(action['id'], NOW))
        self.assertTrue(self.state.finish(action['id'], NOW + 1))
        self.state.plan(self.identity, [], NOW + 100, known={'tokens'})
        self.assertEqual(self.state.plan(self.identity, self.findings, NOW + 101), [])
        new_session = ('team', 'worker', 'second-session', '%9|58|1')
        self.assertEqual(self.state.plan(new_session, self.findings, NOW + 3599), [])
        new, = self.state.plan(new_session, self.findings, NOW + 3600)
        self.assertTrue(self.state.claim(new['id'], NOW + 3600))

    def test_warning_cooldown_is_per_agent_and_rule(self):
        action, = self.state.plan(self.identity, self.findings, NOW)
        self.assertTrue(self.state.claim(action['id'], NOW))
        errors = [{'signal': 'repeat_error', 'count': 6, 'limit': 6, 'observed_at': NOW}]
        separate_rule, = self.state.plan(self.identity, self.findings + errors, NOW + 1)
        self.assertEqual(separate_rule['signal'], 'repeat_error')
        self.assertTrue(self.state.claim(separate_rule['id'], NOW + 1))
        other_agent = ('team', 'other-worker', *self.identity[2:])
        separate_agent, = self.state.plan(other_agent, self.findings, NOW + 1)
        self.assertTrue(self.state.claim(separate_agent['id'], NOW + 1))

    def test_old_team_and_missing_gate_are_off_and_agent_may_disable_a_limit(self):
        metadata = self.path / 'meta.json'
        metadata.write_text(json.dumps({'policy_breaker_token_limit': '100',
                                        'policy_breaker_agent_limits': 'worker=0',
                                        'policy_breaker_action': 'stop'}))
        self.assertFalse(settings_for(self.path)['enabled'])
        self.assertEqual(agent_settings(settings_for(self.path), 'worker')['tokens'], 0)
        self.assertEqual(agent_settings(settings_for(self.path), 'other')['tokens'], 100)
        metadata.write_text(json.dumps({'policy_breaker_check': 'on'}))
        self.assertFalse(settings_for(self.path)['enabled'])
        (self.path / 'breaker-enabled').touch()
        self.assertTrue(settings_for(self.path)['enabled'])

    def test_off_hook_neither_reads_input_nor_launches_a_command(self):
        run = self.path / 'run' / 'worker'
        run.mkdir(parents=True)
        script = r'''
            set -eu
            source "$1"
            source "$3"
            WOLFMUX_RUN_DIR="$2"
            hook_input() { echo "read"; }
            _breaker_detach() { echo "launch $*"; }
            now_epoch() { echo "clock"; }
            breaker_hook PostToolUse
            breaker_hook Stop
            : >"${WOLFMUX_RUN_DIR%/run/*}/breaker-enabled"
            /bin/mkdir "${WOLFMUX_RUN_DIR%/run/*}/.lock"
            printf '%s\n' "$$" >"${WOLFMUX_RUN_DIR%/run/*}/.lock/pid"
            breaker_hook Stop
            /bin/rm -r "${WOLFMUX_RUN_DIR%/run/*}/.lock"
            breaker_hook Stop
        '''
        shell = LIB / 'breaker.sh'
        result = subprocess.run(['/bin/bash', '-c', script, 'test', str(shell), str(run),
                                 str(shell.with_name('registry.sh'))],
                                capture_output=True, check=True, text=True)
        self.assertEqual(result.stdout.splitlines(), ['launch claude read Stop'])
        self.assertEqual(result.stderr, '')

    def test_team_lock_try_returns_without_sleeping_or_replacing_the_holder(self):
        script = r'''
            set -eu
            source "$1"
            STATE_DIR="$2"
            /bin/mkdir "$STATE_DIR/.lock"
            printf '%s\n' "$$" >"$STATE_DIR/.lock/pid"
            sleep() { exit 42; }
            teamctl_on_exit() { lock_release; }
            if lock_try_acquire; then exit 1; fi
            test "$(/bin/cat "$STATE_DIR/.lock/pid")" = "$$"
            test -z "$LOCK_HELD"
            /bin/rm "$STATE_DIR/.lock/pid"
            /bin/rmdir "$STATE_DIR/.lock"
            lock_try_acquire
            test "$LOCK_HELD" = "$STATE_DIR/.lock"
            lock_release
            test ! -e "$STATE_DIR/.lock"
        '''
        shell = LIB / 'registry.sh'
        subprocess.run(['/bin/bash', '-c', script, 'test', str(shell), str(self.path)],
                       capture_output=True, check=True, text=True)

    def test_breaker_queues_and_recovers_a_killed_team_lock_holder(self):
        lock = self.path / '.lock'
        lock.mkdir()
        holder = subprocess.Popen(['/bin/sleep', '60'])
        try:
            (lock / 'pid').write_text(f'{holder.pid}\n')
        finally:
            holder.kill()
            holder.wait(timeout=5)
        self.assertTrue(lock.is_dir())
        (self.path / 'breaker-enabled').touch()
        script = r'''
            set -eu
            source "$1/registry.sh"
            source "$1/breaker.sh"
            STATE_DIR="$2" WOLFMUX_RUN_DIR="$2/run/worker"
            sleep() { exit 42; }
            teamctl_on_exit() { lock_release; }
            _breaker_can_queue
            lock_try_acquire
            test "$(/bin/cat "$STATE_DIR/.lock/pid")" = "$$"
            lock_release
            test ! -e "$STATE_DIR/.lock"
        '''
        lib = LIB
        subprocess.run(['/bin/bash', '-c', script, 'test', str(lib), str(self.path)],
                       capture_output=True, check=True, text=True, timeout=5)

    def test_lock_without_a_pid_is_recoverable_after_its_initialization_grace(self):
        lock = self.path / '.lock'
        lock.mkdir()
        os.utime(lock, (100, 100))
        script = r'''
            set -eu
            source "$1"
            STATE_DIR="$2"
            now_epoch() { echo "$clock"; }
            sleep() { exit 42; }
            teamctl_on_exit() { lock_release; }
            clock=101
            if lock_try_acquire; then exit 1; fi
            test -d "$STATE_DIR/.lock"
            clock=105
            lock_try_acquire
            test "$(/bin/cat "$STATE_DIR/.lock/pid")" = "$$"
            lock_release
            test ! -e "$STATE_DIR/.lock"
        '''
        registry = LIB / 'registry.sh'
        subprocess.run(['/bin/bash', '-c', script, 'test', str(registry), str(self.path)],
                       capture_output=True, check=True, text=True, timeout=5)

    def test_warning_claim_precedes_store_write_when_delivery_ack_is_lost(self):
        (self.path / 'breaker-enabled').touch()
        script = r'''
            set -eu
            source "$1"
            STATE_DIR="$2" TEAM=team WOLFMUX_LEAD_ROLE=lead
            team_identity() { echo team.lead; }
            event_log() { :; }
            _breaker_python() {
                echo "$1"
                if [ "$1" = claim ] && [ ! -f "$STATE_DIR/claimed" ]; then
                    : >"$STATE_DIR/claimed"
                    return 0
                fi
                return 1
            }
            store_msg_create() { echo sent >&2; echo m42; }
            item='incident|tokens|90|70'
            _breaker_warn worker "$item"
            _breaker_warn worker "$item"
        '''
        shell = LIB / 'breaker.sh'
        result = subprocess.run(['/bin/bash', '-c', script, 'test', str(shell), str(self.path)],
                                capture_output=True, check=True, text=True)
        self.assertEqual(result.stdout.splitlines(), ['claim', 'finish', 'claim'])
        self.assertEqual(result.stderr.splitlines(), ['sent'])
