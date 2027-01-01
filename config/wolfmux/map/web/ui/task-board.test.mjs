import assert from 'node:assert/strict';
import test from 'node:test';
import { boardPath, createTaskBoardReader } from './task-board.mjs';

const first = { tasks: [{ key: 'a/t1', status: 'open' }, { key: 'b/t1', status: 'blocked' }], done: { page: 1 } };
const latest = { tasks: [{ key: 'a/t1', status: 'review' }, { key: 'c/t1', status: 'open' }], done: { page: 1 } };

test('encodes the shared scope, filters, history page and exact task lookup', () => {
  const path = boardPath({ team: 'a/dock', agent: 'a/dock/lead', search: 'a & b', needs: true, page: 2 });
  assert.deepEqual(Object.fromEntries(new URL(path, 'http://localhost').searchParams), {
    team: 'a/dock', agent: 'a/dock/lead', search: 'a & b', needs: '1', page: '2',
  });
  assert.equal(boardPath({ task: 'a/t1' }), '/api/board?task=a%2Ft1');
});

test('polls on demand, preserves the latest observation on error, and stops on close', async () => {
  const requests = [], updates = [];
  let failure = false;
  let data = first;
  const board = createTaskBoardReader(async (path) => {
    requests.push(path);
    if (failure) throw new Error('Disconnected');
    if (path.includes('task=')) return { task: latest.tasks[0] };
    return data;
  }, (update) => updates.push(update), { interval: 60_000 });
  await board.open({ team: 'a/dock' });
  assert.equal(updates.at(-1).board, first);
  assert.equal(updates.at(-1).previous, undefined);
  data = latest;
  await board.refresh();
  assert.equal(updates.at(-1).board, latest);
  assert.equal(updates.at(-1).previous, first);
  failure = true;
  await board.refresh();
  assert.equal(updates.at(-1).board, latest);
  assert.equal(updates.at(-1).connection, 'stale');
  failure = false;
  assert.deepEqual(await board.detail('a/t1'), latest.tasks[0]);
  await board.setFilters({ search: 'x', page: 2 });
  assert.equal(requests.at(-1), '/api/board?team=a%2Fdock&search=x&page=2');
  assert.equal(updates.at(-1).previous, undefined);
  board.close();
  await board.refresh();
  assert.equal(requests.length, 5);
});

test('drops an older reply when someone switches the scope before it arrives', async () => {
  const pending = [], updates = [];
  const board = createTaskBoardReader((path, signal) => new Promise((resolve) =>
    pending.push({ path, signal, resolve })
  ), (update) => updates.push(update), { interval: 60_000 });
  try {
    const all = board.open();
    const agent = board.open({ agent: 'a/dock/lead' });
    assert.equal(pending[0].signal.aborted, true);
    pending[1].resolve(latest);
    await agent;
    pending[0].resolve(first);
    await all;
    assert.equal(updates.at(-1).board, latest);
  } finally {
    board.close();
  }
});

test('a missing team or agent stops polling until another scope opens', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout'] });
  const visibility = Object.assign(new EventTarget(), { hidden: false });
  const requests = [], updates = [];
  const board = createTaskBoardReader(async (path) => {
    requests.push(path);
    if (path.includes('team=') || path.includes('agent=')) throw Object.assign(new Error('HTTP 404'), { status: 404 });
    return first;
  }, (update) => updates.push(update), { visibility });
  try {
    for (const [index, scope] of [{ team: 'a/dock' }, { agent: 'a/dock/lead' }].entries()) {
      await board.open(scope);
      assert.equal(updates.at(-1).connection, 'gone');
      t.mock.timers.tick(8000);
      visibility.dispatchEvent(new Event('visibilitychange'));
      await board.refresh();
      assert.equal(requests.length, index * 2 + 1);
      await board.open();
      assert.equal(updates.at(-1).connection, 'live');
      assert.equal(updates.at(-1).board, first);
    }
  } finally {
    board.close();
  }
});

test('hidden tabs abort the current poll, skip new polls, and refresh on return', async () => {
  const visibility = Object.assign(new EventTarget(), { hidden: false });
  const pending = [], updates = [];
  const board = createTaskBoardReader((path, signal) => new Promise((resolve) =>
    pending.push({ path, signal, resolve })
  ), (update) => updates.push(update), { interval: 10, visibility });
  function hide(value) {
    visibility.hidden = value;
    visibility.dispatchEvent(new Event('visibilitychange'));
  }
  try {
    const reading = board.open();
    assert.equal(pending.length, 1);
    hide(true);
    assert.equal(pending[0].signal.aborted, true);
    pending[0].resolve(first);
    await reading;
    await board.refresh();
    await board.setFilters({ team: 'a/dock' });
    assert.deepEqual(updates, []);
    assert.equal(pending.length, 1);
    hide(false);
    assert.equal(pending.length, 2);
    assert.equal(pending[1].path, '/api/board?team=a%2Fdock');
    pending[1].resolve(latest);
    await Promise.resolve();
    assert.equal(updates.at(-1).board, latest);
  } finally {
    board.close();
  }
  hide(true);
  hide(false);
  assert.equal(pending.length, 2);
});
