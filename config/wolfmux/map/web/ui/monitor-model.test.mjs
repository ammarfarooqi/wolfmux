import assert from 'node:assert/strict';
import { test } from 'node:test';
import { agentRows, contextTokens, groupRows, projectName, visibleRows, CONTEXT_HIGH } from './monitor-model.mjs';

const task = (id, status, title = 'Title ' + id) => ({ id, status, title });
const agent = (role, over = {}) => ({
  id: 'p/alpha/' + role, role, kind: 'worker', state: 'running', model: 'sonnet', model_label: 'Sonnet 5.6',
  engine: 'claude', branch: 'ai/' + role, context_percent: 40, context_text: '80k/200k 40%', cpu_percent: 1,
  rss_kb: 1024, wrote_at: '2027-01-01T10:00:00Z', tasks: [], approval: null, doing: null, ...over,
});
const snapshot = (...agents) => ({ projects: [{ id: 'p', teams: [{ id: 'p/alpha', name: 'alpha', agents }] }] });
const roles = (rows) => rows.map((row) => row.role);

test('one row per agent of every team, with the task in progress first', () => {
  const rows = agentRows({ projects: [
    { id: 'p', teams: [{ name: 'alpha', agents: [agent('a', { tasks: [task('t1', 'open'), task('t2', 'in_progress')] })] }] },
    { id: 'q', teams: [{ name: 'beta', agents: [agent('b', { id: 'q/beta/b' })] }] },
  ] });
  assert.deepEqual(roles(rows), ['a', 'b']);
  assert.deepEqual([rows[0].project, rows[0].team, rows[0].task.id, rows[0].openCount], ['p', 'alpha', 't2', 2]);
  assert.equal(rows[1].task, null);
});

test('no snapshot or an empty one gives no rows', () => {
  assert.deepEqual(agentRows(undefined), []);
  assert.deepEqual(agentRows({ projects: [] }), []);
});

const NOW = Date.parse('2027-01-01T10:00:00Z');

test('worst first is the trouble of running agents: blocked, waiting, context high, not writing', () => {
  const snap = snapshot(
    agent('fine'),
    agent('quiet', { wrote_at: '2027-01-01T09:00:00Z', tasks: [task('t1', 'in_progress')] }),
    agent('full', { context_percent: CONTEXT_HIGH + 1 }),
    agent('waiting'),
    agent('permit', { approval: { since: null } }),
    agent('stuck', { tasks: [task('t3', 'blocked')] }),
    agent('dead', { state: 'stopped', context_percent: 99, tasks: [task('t2', 'open')] }),
  );
  snap.trouble = [{ kind: 'human_ask', agent: 'p/alpha/waiting' }];
  const groups = groupRows(agentRows(snap, NOW), {});
  assert.deepEqual(roles(groups.running), ['stuck', 'permit', 'waiting', 'full', 'quiet', 'fine']);
  assert.deepEqual(groups.running.map((row) => row.reasons[0] ?? ''),
    ['Blocked', 'Waits on a person', 'Waits on you', 'Context high', '15 min without writing', '']);
  assert.deepEqual(roles(groups.stoppedWithWork), ['dead']);
  assert.deepEqual(groups.stoppedWithWork[0].reasons, []);
  assert.deepEqual(groups.stopped, []);
});

test('context at the limit and a short silence are no trouble', () => {
  const [row] = agentRows(snapshot(agent('a', { context_percent: CONTEXT_HIGH, wrote_at: '2027-01-01T09:50:00Z',
    tasks: [task('t1', 'in_progress')] })), NOW);
  assert.deepEqual(row.reasons, []);
});

test('a project is named without its folder letters', () => {
  assert.equal(projectName('home-4e7270'), 'home');
  assert.equal(projectName('resume-editor-agent-6d17c9'), 'resume-editor-agent');
  assert.equal(projectName('default'), 'default');
});

test('unknown values sort last and are never made up', () => {
  const rows = agentRows(snapshot(
    agent('unknown', { context_percent: null, context_text: null, cpu_percent: null, rss_kb: null, wrote_at: null, state: null }),
    agent('high', { context_percent: 60, rss_kb: 9000, cpu_percent: 50, wrote_at: '2027-01-01T09:00:00Z' }),
    agent('low', { context_percent: 10, rss_kb: 10, cpu_percent: 2, wrote_at: '2027-01-01T11:00:00Z' }),
  ));
  for (const sort of ['context', 'memory', 'cpu']) {
    assert.deepEqual(roles(visibleRows(rows, { sort })), ['high', 'low', 'unknown'], sort);
  }
  assert.deepEqual(roles(visibleRows(rows, { sort: 'write' })), ['high', 'low', 'unknown']);
  assert.deepEqual(roles(visibleRows(rows, { sort: 'name' })), ['high', 'low', 'unknown']);
  assert.equal(rows[0].state, 'unknown');
});

test('filters by team, engine, problem and search words', () => {
  const rows = agentRows(snapshot(
    agent('a', { engine: 'codex', model_label: 'GPT-6 Astra' }),
    agent('b', { state: 'stopped', tasks: [task('t9', 'open', 'Fix the gate')] }),
    agent('c', { state: 'stopped' }),
  ));
  assert.deepEqual(roles(visibleRows(rows, { engine: 'codex' })), ['a']);
  assert.deepEqual(roles(visibleRows(rows, { attention: true })), ['b']);
  assert.deepEqual(roles(visibleRows(rows, { query: 'gate alpha' })), ['b']);
  assert.deepEqual(roles(visibleRows(rows, { query: 'astra' })), ['a']);
  assert.deepEqual(roles(visibleRows(rows, { team: 'p/beta' })), []);
});

test('context tokens are the dashboard reading, or nothing', () => {
  assert.equal(contextTokens('137k/276k 49%'), '137k of 276k tokens');
  assert.equal(contextTokens('142k 71%'), '142k tokens');
  assert.equal(contextTokens('137214/276000 49%'), '137k of 276k tokens');
  assert.equal(contextTokens('42100'), '42k tokens');
  assert.equal(contextTokens(null), null);
  assert.equal(contextTokens('-'), null);
});

test('a state that is not known is a problem: ranked before the healthy and kept by the filter', () => {
  const rows = agentRows(snapshot(agent('fine'), agent('lost', { state: null })), NOW);
  assert.deepEqual(rows.find((row) => row.role === 'lost').reasons, ['State not known']);
  assert.deepEqual(roles(visibleRows(rows, { sort: 'worst' })), ['lost', 'fine']);
  assert.deepEqual(roles(visibleRows(rows, { attention: true })), ['lost']);
});

test('15 minutes without writing is no trouble while the process uses the CPU, and is still said', () => {
  const quiet = { wrote_at: '2027-01-01T09:00:00Z', tasks: [task('t1', 'in_progress')] };
  const [busy, still, unread] = agentRows(snapshot(agent('busy', { ...quiet, cpu_percent: 80 }),
    agent('still', { ...quiet, cpu_percent: 0.4 }), agent('unread', { ...quiet, cpu_percent: null })), NOW);
  assert.deepEqual([busy.reasons, busy.notes], [[], ['15 min without writing']]);
  assert.deepEqual([still.reasons, still.notes], [['15 min without writing'], []]);
  assert.deepEqual(unread.reasons, ['15 min without writing']);
});
