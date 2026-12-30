import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createPlayback, letterText } from './playback.js';

const at = '2026-12-29T12:00:00Z';
const kinds = [
  'message', 'task_assigned', 'task_claimed', 'task_delivered', 'task_accepted',
  'task_reopened', 'task_blocked', 'task_unblocked', 'agent_started', 'agent_stopped', 'agent_rotated',
];

function fixture(kind = 'message', n = 1) {
  return {
    key: `sample/entry/${n}`, at, kind, from: 'sample/birch/worker', to: 'sample/harbour/lead',
    ref: 't18', task: 't18', what: 'task', title: 'Review the sample',
  };
}

function harness(reduced = false) {
  const played = [];
  const cancelled = [];
  const playback = createPlayback({
    startAt: 0, reduced, invalidate() {},
    play(event, replay) {
      let complete;
      const done = new Promise((resolve) => { complete = resolve; });
      played.push({ event, replay, complete });
      return { done, cancel: () => { cancelled.push(event.key); complete(); } };
    },
  });
  return { playback, played, cancelled };
}

test('all kinds and every entry in a burst play in feed order', async () => {
  const { playback, played } = harness();
  const events = Array.from({ length: 75 }, (_, i) => fixture(kinds[i % kinds.length], i));
  assert.deepEqual(playback.accept(events, 2), events);
  assert.deepEqual(playback.accept(events, 3), []);
  let count = 0;
  while (count < events.length) {
    playback.tick(100, Date.parse(at));
    assert.ok(playback.active.size <= 6);
    for (const item of played.slice(count)) item.complete();
    count = played.length;
    await Promise.resolve();
  }
  assert.deepEqual(played.map(({ event }) => event), events);
});

test('quiet playback reuses only recent events, spaces them, and yields to a live one', async () => {
  const { playback, played, cancelled } = harness();
  const first = fixture('message');
  playback.setRecent([{ ...fixture('message', 0), at: '2026-12-29T11:00:00Z' }, first, fixture('message', 2)]);
  playback.tick(19_999, Date.parse(at));
  assert.equal(played.length, 0);
  playback.tick(20_000, Date.parse(at));
  assert.deepEqual(played.map(({ event, replay }) => [event, replay]), [[first, true]]);
  played[0].complete();
  await Promise.resolve();
  playback.tick(24_999, Date.parse(at));
  assert.equal(played.length, 1);
  playback.tick(25_000, Date.parse(at));
  const live = fixture('task_delivered', 3);
  assert.deepEqual(playback.accept([live], 25_100), [live]);
  assert.deepEqual(cancelled, [fixture('message', 2).key]);
  playback.tick(25_101, Date.parse(at));
  assert.equal(played.at(-1).event, live);
  assert.equal(played.at(-1).replay, false);
});

test('unavailable observations cancel and prevent earlier effects while real events still play', async () => {
  const { playback, played, cancelled } = harness();
  const earlier = fixture('message', 10);
  const live = fixture('task_delivered', 11);
  const sampledAt = Date.parse(at);
  playback.setRecent([earlier]);
  playback.setReplayAllowed(false, 0);
  playback.tick(30_000, sampledAt);
  assert.equal(played.length, 0);

  playback.accept([live], 30_001);
  playback.tick(30_002, sampledAt);
  assert.equal(played[0].event, live);
  played[0].complete();
  await Promise.resolve();

  playback.setReplayAllowed(true, 40_000);
  playback.tick(60_000, sampledAt);
  assert.equal(played[1].event, earlier);
  assert.equal(played[1].replay, true);
  playback.setReplayAllowed(false, 60_001);
  assert.deepEqual(cancelled, [earlier.key]);
  playback.tick(90_000, sampledAt);
  assert.equal(played.length, 2);
});

test('backgrounding pauses and restores real effects while reduced motion keeps only the log', () => {
  const { playback, played } = harness();
  const live = fixture();
  playback.accept([live], 0);
  playback.tick(1, Date.parse(at));
  playback.suspend();
  playback.tick(60_000, Date.parse(at));
  assert.equal(played.length, 1);
  playback.resume(60_001);
  playback.tick(60_001, Date.parse(at));
  assert.equal(played.length, 2);
  assert.equal(played[1].event, live);

  playback.setReduced(true, 60_002);
  const next = fixture('agent_rotated', 2);
  assert.deepEqual(playback.accept([next], 60_002), [next]);
  playback.tick(99_999, Date.parse(at));
  assert.equal(played.length, 2);
  assert.equal(playback.active.size, 0);
});

test('letter tags use plain endpoints and human context', () => {
  const endpoint = (id) => id.endsWith('/lead') ? { name: 'harbour lead', isCtoLead: true } : { name: 'birch worker' };
  assert.deepEqual(letterText(fixture(), endpoint), {
    caption: 'task · birch worker → harbour lead', title: 'Review the sample',
  });
  assert.equal(letterText({ ...fixture(), from: 'human' }, endpoint).caption, 'task · you → your CTO');
  assert.equal(letterText({ ...fixture(), to: 'human', from: 'sample/harbour/lead' }, endpoint).caption,
    'task · your CTO → you');
  assert.equal(letterText({ ...fixture(), from: 'wolfmux' }, () => null).caption, 'task · wolfmux → harbour lead');
  const local = (id) => ({ teamId: 'birch', role: id, name: `birch ${id}` });
  assert.equal(letterText({ ...fixture(), from: 'lead', to: 'worker', what: 'message' }, local).caption, 'lead → worker');
  assert.equal(letterText({ ...fixture(), what: 'message' }, endpoint).caption, 'birch worker → harbour lead');
});
