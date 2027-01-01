import assert from 'node:assert/strict';
import { afterEach, test } from 'node:test';

const fresh = () => import(`./act.mjs?${Math.random()}`);
const app = (postMessage) => { globalThis.webkit = { messageHandlers: { mapAct: { postMessage } } }; };
const REQUEST = { act: 'task-close', project: 'p1', team: 'garden', wish: { task: 't1' } };

afterEach(() => { delete globalThis.webkit; });

test('a plain browser has no act and sends nothing', async () => {
  const { act, canAct, refreshActs } = await fresh();
  await refreshActs();
  assert.equal(canAct('task-close'), false);
  assert.equal(await act(REQUEST), 'off');
});

test('only what the app says is on can be used, and nothing before it has answered', async () => {
  app(async (body) => (body === 'on' ? ['task-close', 7] : 'done'));
  const { canAct, refreshActs } = await fresh();
  assert.equal(canAct('task-close'), false);
  await refreshActs();
  assert.equal(canAct('task-close'), true);
  assert.equal(canAct('agent-hire'), false);
});

test('an app that fails or answers oddly switches everything off', async () => {
  for (const answer of [async () => { throw new Error('no'); }, async () => 'task-close', async () => null]) {
    app(async () => ['task-close']);
    const { canAct, refreshActs } = await fresh();
    await refreshActs();
    app(answer);
    await refreshActs();
    assert.equal(canAct('task-close'), false);
  }
});

test('the app gets exactly four fields, whatever else the caller holds', async () => {
  const sent = [];
  app(async (body) => { sent.push(body); return 'cancelled'; });
  const { act } = await fresh();
  assert.equal(await act({ ...REQUEST, folder: '/etc', text: 'sign this' }), 'cancelled');
  assert.deepEqual(sent, [REQUEST]);
});

test('a strange word or a broken answer is "unknown", never "done"', async () => {
  const { act } = await fresh();
  app(async () => '<b>done</b>');
  assert.equal(await act(REQUEST), 'unknown');
  app(async () => { throw new Error('gone'); });
  assert.equal(await act(REQUEST), 'unknown');
});
