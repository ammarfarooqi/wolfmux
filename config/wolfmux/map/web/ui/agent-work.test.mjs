import assert from 'node:assert/strict';
import test from 'node:test';
import { createAgentWorkPoller, workHistory } from './agent-work.mjs';

const newest = '2026-12-29T11:02:00Z';
const older = '2026-12-29T11:00:00Z';
const command = (at) => ({ kind: 'running', text: 'Running a command', at });

test('a run of generic commands uses the age of the newest step', () => {
  assert.deepEqual(workHistory([command(newest), ...Array.from({ length: 4 }, () => command(older))]), [
    { kind: 'running', text: 'Ran 5 commands', at: newest, result: null },
  ]);
});

test('tests, edits and file names stay separate from surrounding commands', () => {
  const edit = { kind: 'editing', text: 'Editing harbor.py', at: older };
  const tests = { kind: 'testing', text: 'Running tests', at: older, result: 'passed' };
  const steps = workHistory([command(newest), command(older), tests, edit, command(older)]);
  assert.deepEqual(steps.map(({ text }) => text), ['Ran 2 commands', 'Running tests', 'Editing harbor.py', 'Running a command']);
  assert.equal(steps[1].result, 'passed');
});

const agent = 'harbor/lead';
const settle = () => new Promise((resolve) => setImmediate(resolve));

test('a cold 503 retries after 250 ms without reporting work unavailable', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout', 'setInterval'] });
  const answer = { agent, at: newest };
  let requests = 0;
  const updates = [];
  const poller = createAgentWorkPoller(async () => {
    requests += 1;
    if (requests === 1) throw new Error('503');
    return answer;
  }, () => updates.push(poller.current(agent)));
  t.after(() => poller.dispose());
  poller.follow(agent, true);
  await settle();
  assert.deepEqual(updates, []);
  assert.equal(poller.current(agent).failed, false);
  t.mock.timers.tick(249);
  assert.equal(requests, 1);
  t.mock.timers.tick(1);
  await settle();
  assert.equal(requests, 2);
  assert.equal(poller.current(agent).answer, answer);
  assert.equal(updates.length, 1);
  t.mock.timers.tick(250);
  assert.equal(requests, 2);
});

test('eight quick retries precede the unavailable state and ordinary polling', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout', 'setInterval'] });
  let requests = 0;
  const poller = createAgentWorkPoller(async () => {
    requests += 1;
    throw new Error('503');
  }, () => {});
  t.after(() => poller.dispose());
  poller.follow(agent, true);
  await settle();
  for (let retry = 1; retry <= 8; retry += 1) {
    assert.equal(poller.current(agent).failed, false);
    t.mock.timers.tick(250);
    await settle();
    assert.equal(requests, retry + 1);
  }
  assert.equal(poller.current(agent).failed, true);
  t.mock.timers.tick(2999);
  assert.equal(requests, 9);
  t.mock.timers.tick(1);
  await settle();
  assert.equal(requests, 10);
});

test('pausing, changing agent and disposing cancel scheduled quick retries', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout', 'setInterval'] });
  const requests = [];
  const poller = createAgentWorkPoller(async (id) => {
    requests.push(id);
    throw new Error('503');
  }, () => {});
  t.after(() => poller.dispose());
  poller.follow(agent, true);
  await settle();
  poller.follow(agent, false);
  t.mock.timers.tick(250);
  assert.deepEqual(requests, [agent]);
  poller.follow(agent, true);
  await settle();
  poller.follow('harbor/mapper', true);
  await settle();
  t.mock.timers.tick(250);
  await settle();
  assert.deepEqual(requests, [agent, agent, 'harbor/mapper', 'harbor/mapper']);
  poller.dispose();
  t.mock.timers.tick(1000);
  assert.equal(requests.length, 4);
});

test('a pending quick request does not overlap and cached answers keep their old behavior', async (t) => {
  t.mock.timers.enable({ apis: ['setTimeout', 'setInterval'] });
  const answer = { agent, at: newest };
  let requests = 0;
  let release;
  const poller = createAgentWorkPoller(async () => {
    requests += 1;
    if (requests === 2) return new Promise((resolve) => { release = resolve; });
    throw new Error('503');
  }, () => {});
  t.after(() => poller.dispose());
  poller.follow(agent, true);
  await settle();
  t.mock.timers.tick(250);
  t.mock.timers.tick(3500);
  assert.equal(requests, 2);
  release(answer);
  await settle();
  t.mock.timers.tick(3000);
  await settle();
  assert.equal(poller.current(agent).answer, answer);
  assert.equal(poller.current(agent).failed, true);
  t.mock.timers.tick(250);
  assert.equal(requests, 3);
});
