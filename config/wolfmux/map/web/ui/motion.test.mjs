import test from 'node:test';
import assert from 'node:assert/strict';
import { agentWorkSignal, motionEvent } from './motion.mjs';

const now = '2026-12-29T11:00:00.000Z';
const at = (seconds) => new Date(Date.parse(now) - seconds * 1000).toISOString();
const people = new Map([
  ['demo/alpha-fixes/lead', { team: { id: 'demo/alpha-fixes', name: 'alpha-fixes' }, agent: { role: 'lead', kind: 'lead' } }],
  ['demo/cto/lead', { team: { id: 'demo/cto', name: 'cto', is_hub: true }, agent: { role: 'lead', kind: 'lead' } }],
]);

test('motion event uses the feed title, what and task with plain participant names', () => {
  const event = motionEvent({
    at: now, from: 'demo/alpha-fixes/lead', to: 'demo/cto/lead', title: 'Build passed',
    what: 'answer', task: 't12', subject: 'Re: Answer: t12 Build passed',
  }, (id) => people.get(id));
  assert.match(event.clock, /^\d{2}:\d{2}$/);
  assert.equal(event.route, 'alpha-fixes lead → cto lead');
  assert.equal(event.what, 'answer');
  assert.equal(event.title, 'Build passed');
  assert.equal(event.task, 't12');
});

test('human CTO wording and missing endpoint and task values remain readable', () => {
  const resolve = (id) => people.get(id);
  const direct = motionEvent({ from: 'human', to: 'demo/cto/lead', subject: 'Re: Fwd: [m13] Open the chart' }, resolve);
  assert.equal(direct.route, 'you → your CTO');
  assert.equal(direct.title, 'Open the chart');
  assert.equal(direct.what, 'message');
  const old = motionEvent({ from: 'demo/wharf/reader', to: null }, resolve);
  assert.equal(old.route, 'wharf reader');
  assert.equal(old.to, undefined);
  assert.equal(old.task, null);
  assert.equal(motionEvent({ from: null, to: 'demo/wharf/reader' }, resolve).route, 'to wharf reader');
  assert.equal(motionEvent({ from: 'wolfmux', to: 'demo/wharf/reader' }, resolve).route, 'Wolfmux → wharf reader');
});

test('typed events use a plain action and keep the team only where it identifies the person', () => {
  const from = 'demo/alpha-fixes/lead';
  const to = 'demo/alpha-fixes/reader';
  const resolve = (id) => people.get(id);
  assert.equal(motionEvent({ kind: 'message', from, to }, resolve).route, 'alpha-fixes lead → reader');
  assert.equal(motionEvent({ kind: 'task_assigned', from, to }, resolve).route, 'alpha-fixes lead gave reader a task');
  assert.equal(motionEvent({ kind: 'task_delivered', from: to, to: from }, resolve).route, 'alpha-fixes reader delivered');
  assert.equal(motionEvent({ kind: 'task_accepted', from, to }, resolve).route, 'alpha-fixes lead accepted reader’s work');
  assert.equal(motionEvent({ kind: 'task_blocked', from: null, to }, resolve).route, 'alpha-fixes reader is blocked');
  assert.equal(motionEvent({ kind: 'task_unblocked', from, to }, resolve).route, 'reader can go on');
  const rotation = motionEvent({ kind: 'agent_rotated', from, title: 'Began a fresh conversation' }, resolve);
  assert.equal(rotation.route, 'alpha-fixes lead began a fresh conversation');
  assert.equal(rotation.showTitle, false);
});

test('agent work signal uses writes and only says has a task for an in-progress task', () => {
  const agent = { state: 'running', tasks: [] };
  assert.equal(agentWorkSignal({ ...agent, wrote_at: at(12) }, now, 'working').label, 'Working: wrote 12 s ago');
  assert.equal(agentWorkSignal({ ...agent, wrote_at: at(360) }, now, 'quiet').label, 'Quiet: last wrote 6 min ago');
  assert.equal(agentWorkSignal({
    ...agent, wrote_at: at(360), tasks: [{ status: 'in_progress' }],
  }, now, 'quiet').label, 'Has a task, last wrote 6 min ago');
  assert.equal(agentWorkSignal({ ...agent, wrote_at: at(660) }, now, 'still').label, 'Asleep: last wrote 11 min ago');
  assert.equal(agentWorkSignal(agent, now, 'asleep').label, 'Last write not known');
  assert.equal(agentWorkSignal({ ...agent, state: null }, now, 'stopped').label, 'State not known yet');
  assert.equal(agentWorkSignal({ ...agent, state: 'stopped' }, now, 'working').label, 'Stopped');
});
