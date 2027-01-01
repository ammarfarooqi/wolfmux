import assert from 'node:assert/strict';
import test from 'node:test';
import { parcelEventBatch, parcelEvents, parcelQuestionEvents, parcelView, waitingMessage } from './parcel-line-model.mjs';
import { attentionTotal } from './questions.mjs';

const task = (key, status, extra = {}) => ({ key, id: key.split('/').at(-1), project: key.split('/')[0],
  status, title: key, ...extra });

test('five stops use counts, focus previews on requests, and group waits by agent', () => {
  const plain = task('a/t1', 'open');
  const wait = task('a/t2', 'open', { questions: [{ id: 'm3' }, { id: 'm4' }], approval_since: 'today' });
  const data = { tasks: [plain, wait], counts: { open: 2, in_progress: 0, blocked: 0, review: 0, closed: 1203 },
    agent_approvals: [{ agent: 'a/team/worker', task: wait.key }, { agent: 'a/team/lead' }], unavailable: [] };
  const attention = {
    ready: true,
    alertsAt: '2027-01-01T08:00:00Z',
    rows: [
      { key: 'm3', project: 'a', asker: 'team.worker', task: 't2', since: '2027-01-01T06:00:00Z' },
      { key: 'm4', project: 'b', asker: 'lead', since: '2027-01-01T04:00:00Z' },
    ],
    alerts: [
      { kind: 'approval', team: 'a/team', agent: 'a/team/worker', text: 'Approval A4 pending', since: '2027-01-01T05:00:00Z' },
      { kind: 'lead_down', team: 'a/team', agent: 'a/team/lead', text: 'Lead is down' },
    ],
    total: attentionTotal(2, 2),
  };
  const now = Date.parse('2027-01-01T08:00:10Z');
  const view = parcelView(data, { attention, now });
  assert.deepEqual(view.stops.map(({ label }) => label), ['Arriving', 'In progress', 'In review', 'Blocked', 'Done']);
  assert.deepEqual(view.stops[0].tasks.map(({ key }) => key), [wait.key, plain.key]);
  assert.equal(view.stops.at(-1).count, 1203);
  assert.equal(view.waitingTotal, attention.total);
  assert.deepEqual(view.waits.map(({ kind }) => kind), ['question', 'approval', 'question', 'lead_down']);
  const scoped = parcelView(data, { attention, team: 'a/team', agent: 'a/team/worker', now });
  assert.equal(scoped.waitingTotal, 2);
  assert.deepEqual(scoped.waits.map(({ kind }) => kind), ['approval', 'question']);
  assert.equal(parcelView(data).waitingReady, false);
  assert.equal(parcelView(data).waitingTotal, null);
});

test('live events describe a single observed move and newly arriving tasks', () => {
  const before = { tasks: [task('a/t1', 'open'), task('a/t2', 'blocked'), task('b/t3', 'in_progress')],
    unavailable: ['c'], done: { page: 1 } };
  const after = { tasks: [task('a/t1', 'in_progress'), task('a/t2', 'in_progress'), task('b/t3', 'closed'),
    task('a/t4', 'open'), task('c/t5', 'open'), task('a/t6', 'closed')], unavailable: [], done: { page: 1 } };
  assert.deepEqual(parcelEvents(before, after).map(({ type, key }) => [type, key]), [
    ['courier.pickup', 'a/t1'], ['courier.return', 'a/t2'], ['chest.coins', 'b/t3'], ['whale.deliver', 'a/t4'],
  ]);
  assert.deepEqual(parcelEvents(after, after), []);
  assert.deepEqual(parcelEvents(null, after), []);
  assert.deepEqual(parcelEvents(before, { ...after, done: { page: 2 } }), []);
});

test('only newly observed questions ring the bell', () => {
  const first = { waitingReady: true, waits: [{ kind: 'question', key: 'one', project: 'a', id: 'm1' }] };
  const second = { waitingReady: true, waits: [...first.waits, { kind: 'question', key: 'two', project: 'a', id: 'm2' }] };
  assert.deepEqual(parcelQuestionEvents(first, second).map(({ type, key }) => [type, key]), [['bell.question', 'a/m2']]);
  assert.deepEqual(parcelQuestionEvents(second, second), []);
  assert.deepEqual(parcelQuestionEvents({ ...first, waitingReady: false }, second), []);
});

test('a burst has one summary and no animation or sound events', () => {
  const events = Array.from({ length: 4 }, (_, index) => ({ key: 'a/t' + index, type: 'chest.coins' }));
  assert.deepEqual(parcelEventBatch(events), { effects: [], activity: [{ type: 'summary', count: 4 }] });
  assert.deepEqual(parcelEventBatch(events.slice(1)), { effects: events.slice(1), activity: events.slice(1) });
});

test('an empty waiting table requires a fresh alerts sample', () => {
  const data = { tasks: [], counts: {} };
  const attention = { rows: [], alerts: [], total: 0, ready: true, alertsAt: '2027-01-01T08:00:00Z' };
  const after = (elapsed) => parcelView(data, { attention, now: Date.parse(attention.alertsAt) + elapsed * 1000 });
  assert.equal(waitingMessage(after(60)), 'Nothing waits for you');
  assert.equal(waitingMessage(after(61)), 'Alerts last read 1 min ago');
  assert.equal(waitingMessage(parcelView(data)), 'Waiting requests are not known yet');
});
