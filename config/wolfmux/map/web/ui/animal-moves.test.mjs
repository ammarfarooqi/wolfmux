import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createAnimalMoves } from '../scene/animal-moves.js';
import { skipped } from '../themes/coast/moves.js';

const epoch = Date.parse('2026-12-29T13:20:00.000Z');
const iso = (offset = 0) => new Date(epoch + offset).toISOString();
const cto = 'lab/cto';
const craft = 'lab/craft';
const ctoLead = cto + '/lead';
const craftLead = craft + '/lead';
const worker = craft + '/comms';

function snapshot({ at = 0, asks = 0, trouble = [], blocked = [], tasks = [] } = {}) {
  return {
    at: iso(at), trouble, blocked,
    projects: [{ id: 'lab', human_ask_count: asks, teams: [
      { id: cto, name: 'cto', is_hub: true, agents: [{ id: ctoLead, kind: 'lead' }] },
      { id: craft, name: 'craft', is_hub: true, agents: [
        { id: craftLead, kind: 'lead' }, { id: worker, kind: 'worker', role: 'comms', tasks },
      ] },
    ] }],
  };
}

function fixture({ connected = true, skip = () => false } = {}) {
  let now = 0;
  const calls = [];
  const effects = [];
  const moves = createAnimalMoves({
    clock: () => now,
    wallClock: () => epoch + now,
    invoke(name, args) {
      if (skip(name)) return skipped();
      assert.equal(effects.filter(effect => !effect.settled).length, 0, 'one animal at a time');
      let resolve;
      const done = new Promise(end => { resolve = end; });
      const effect = {
        name, args, settled: false, canceled: false, done,
        finish(completed = true) { this.settled = true; resolve(completed); },
        cancel() { this.canceled = true; this.finish(false); },
      };
      effects.push(effect);
      calls.push([name, ...args]);
      return effect;
    },
  });
  moves.setEnabled(true);
  moves.setConnection(connected);
  moves.setSnapshot(snapshot());
  return {
    ...moves, calls, effects,
    advance(ms) { now += ms; },
    async finish(completed) { effects.at(-1).finish(completed); await Promise.resolve(); },
    event(kind, offset, fields = {}, replay = false) {
      moves.event({ kind, at: iso(offset), ...fields }, replay);
    },
  };
}

const accepted = { from: craftLead, to: worker, task: 't7', subject: 'Ship the fixture' };
const order = { from: ctoLead, to: worker, ref: 'm4', subject: 'Review the clip' };
const blocked = { team: craft, task: 't5', title: 'Waiting on a review', since: iso(-9000) };
const ask = { kind: 'human_ask', team: cto, key: 'lab/msg/27', id: 'm27', subject: 'May I merge?', since: iso(-7000) };

test('the longest blocked issue fires at first load, repeats at 25 seconds, and rests when resolved', async () => {
  const h = fixture({ connected: false });
  h.setSnapshot(snapshot({
    blocked: [blocked],
    trouble: [{ kind: 'approval', team: cto, text: 'Approval A9 pending', since: iso(-3000) }],
  }));
  h.tick();
  assert.deepEqual(h.calls, [], 'a disconnected snapshot cannot start a move');
  h.setConnection(true);
  h.tick();
  const activity = { team: craft, id: 't5', subject: 'Waiting on a review' };
  assert.deepEqual(h.calls, [['dragonFire', craft]]);
  assert.deepEqual(h.getAnimalActivity('dragon'), activity);
  await h.finish();
  assert.deepEqual(h.getAnimalActivity('dragon'), activity, 'perched dragon still shows the issue');
  h.advance(24_999);
  h.tick();
  assert.equal(h.calls.length, 1);
  h.advance(1);
  h.setSnapshot(snapshot({ at: 25_000, blocked: [blocked] }));
  h.tick();
  assert.deepEqual(h.calls, [['dragonFire', craft], ['dragonFire', craft]]);
  await h.finish();
  h.setSnapshot(snapshot({ at: 25_001 }));
  h.tick();
  assert.deepEqual(h.calls.at(-1), ['dragonRest']);
  assert.equal(h.getAnimalActivity('dragon'), null);
});

test('native approvals expose the stable approval ID', () => {
  const h = fixture();
  h.setSnapshot(snapshot({ trouble: [{ kind: 'approval', team: cto, text: 'Approval A19 pending', since: iso(-200) }] }));
  h.tick();
  assert.deepEqual(h.getAnimalActivity('dragon'), { team: cto, id: 'A19', subject: 'Approval A19 pending' });
});

test('open asks survive unavailable project counts and clear on an authoritative empty count', async () => {
  const h = fixture();
  h.setSnapshot(snapshot({ trouble: [ask], asks: 1 }));
  h.tick();
  assert.deepEqual(h.getAnimalActivity('dragon'), { team: cto, id: 'm27', subject: 'May I merge?' });
  await h.finish();
  h.advance(26_000);
  h.setSnapshot(snapshot({ at: 26_000, asks: null }));
  h.tick();
  assert.deepEqual(h.calls, [['dragonFire', cto], ['dragonFire', cto]]);
  await h.finish();
  h.setSnapshot(snapshot({ at: 26_001, asks: 0 }));
  h.tick();
  assert.deepEqual(h.calls.at(-1), ['dragonRest']);
});

test('new blocked and unblocked events bridge the gap between snapshots', async () => {
  const h = fixture();
  const fields = { to: worker, task: 't2', subject: 'Need a decision' };
  h.event('task_blocked', 10, fields);
  h.tick();
  assert.deepEqual(h.getAnimalActivity('dragon'), { team: craft, id: 't2', subject: 'Need a decision' });
  await h.finish();
  h.event('task_unblocked', 11, fields);
  h.tick();
  assert.deepEqual(h.calls.at(-1), ['dragonRest']);
});

test('changing to a different known issue on the same island shows the new item', async () => {
  const h = fixture();
  h.setSnapshot(snapshot({ blocked: [blocked] }));
  h.tick();
  await h.finish();
  h.setSnapshot(snapshot({ at: 1, blocked: [{ ...blocked, task: 't6', title: 'Further decision' }] }));
  h.tick();
  assert.deepEqual(h.calls, [['dragonFire', craft], ['dragonFire', craft]]);
  assert.equal(h.getAnimalActivity('dragon').id, 't6');
});

test('occupied slot finishes before dragon, whale and lion drain in priority order', async () => {
  const h = fixture();
  h.event('message', 1, order);
  h.tick();
  assert.deepEqual(h.getAnimalActivity('lion'), { team: cto, id: 'm4', subject: 'Review the clip' });
  h.event('task_accepted', 3, accepted);
  h.event('task_assigned', 4, { ...order, task: 't11', subject: 'Another order' });
  h.setSnapshot(snapshot({ at: 5, blocked: [blocked] }));
  h.tick();
  assert.equal(h.calls.length, 1);
  await h.finish();
  assert.equal(h.getAnimalActivity('lion'), null);
  h.tick();
  assert.deepEqual(h.calls.at(-1), ['dragonFire', craft]);
  await h.finish();
  h.tick();
  assert.deepEqual(h.calls.at(-1), ['whaleDance']);
  assert.deepEqual(h.getAnimalActivity('whale'), { team: craft, id: 't7', subject: 'Ship the fixture' });
  assert.equal(h.getAnimalActivity('dragon').id, 't5');
  await h.finish();
  h.tick();
  assert.deepEqual(h.calls.at(-1), ['lionRoar']);
  assert.deepEqual(h.getAnimalActivity('lion'), { team: cto, id: 't11', subject: 'Another order' });
});

test('a pending animal keeps the newest event and drops events after 20 seconds', async () => {
  const h = fixture();
  h.setSnapshot(snapshot({ blocked: [blocked] }));
  h.tick();
  h.event('task_accepted', 2, accepted);
  h.advance(10_000);
  h.event('task_accepted', 10_001, { ...accepted, task: 't8' });
  h.event('task_accepted', 4, { ...accepted, task: 't9' });
  h.event('message', 10_002, order);
  await h.finish();
  h.tick();
  assert.equal(h.getAnimalActivity('whale').id, 't8');
  h.advance(20_000);
  await h.finish();
  h.tick();
  assert.ok(!h.calls.some(([name]) => name === 'lionRoar'));
});

test('only a known CTO lead can call the lion, and no agent signature is triggered', async () => {
  const h = fixture();
  h.event('message', 1, { ...order, from: craftLead });
  h.event('message', 2, { ...order, from: worker });
  h.event('task_assigned', 3, { ...order, from: craftLead });
  h.event('task_claimed', 4, { ...accepted, from: worker });
  h.event('task_delivered', 5, accepted);
  h.tick();
  assert.deepEqual(h.calls, []);
  h.event('message', 6, order);
  h.tick();
  assert.deepEqual(h.calls, [['lionRoar']]);
});

test('first connection and reconnect discard the history returned by the feed', async () => {
  const h = fixture({ connected: false });
  h.event('task_accepted', -1000, accepted);
  h.advance(100);
  h.setConnection(true);
  h.event('task_accepted', -100, accepted);
  h.tick();
  assert.deepEqual(h.calls, []);
  h.event('task_accepted', 101, accepted);
  h.tick();
  assert.deepEqual(h.calls, [['whaleDance']]);
  await h.finish();
  h.setConnection(false);
  h.advance(1000);
  h.setConnection(true);
  h.event('message', 1000, order);
  h.tick();
  assert.equal(h.calls.length, 1);
  h.setSnapshot(snapshot({ at: 1100 }));
  h.event('message', 1101, order);
  h.tick();
  assert.deepEqual(h.calls.at(-1), ['lionRoar']);
});

test('a replay uses the courier mark and current trouble interrupts the replay, never the reverse', () => {
  const h = fixture();
  h.setReplayAllowed(true);
  h.event('task_blocked', -3000, { ...accepted, to: worker }, true);
  h.event('task_accepted', -2000, accepted, true);
  h.tick();
  assert.equal(h.replayEvent()?.task, 't7');
  assert.deepEqual(h.calls, [['whaleDance']]);
  h.setSnapshot(snapshot({ blocked: [blocked] }));
  h.tick();
  assert.equal(h.effects[0].canceled, true);
  assert.equal(h.replayEvent(), null);
  assert.deepEqual(h.calls.at(-1), ['dragonFire', craft]);
});

test('replay permission defaults off and dropping it cancels only replay', async () => {
  const h = fixture();
  h.event('task_accepted', -4000, accepted, true);
  h.tick();
  assert.deepEqual(h.calls, []);

  h.setReplayAllowed(true);
  h.event('task_accepted', -3000, accepted, true);
  h.tick();
  h.event('message', -2000, order, true);
  h.setReplayAllowed(false);
  assert.equal(h.effects[0].canceled, true);
  h.tick();
  assert.equal(h.calls.length, 1, 'queued replay is also discarded');

  h.setReplayAllowed(true);
  h.event('task_accepted', 1, accepted);
  h.tick();
  h.event('message', 2, order);
  h.setReplayAllowed(false);
  assert.equal(h.effects[1].canceled, false);
  await h.finish();
  h.tick();
  assert.deepEqual(h.calls, [['whaleDance'], ['whaleDance'], ['lionRoar']]);
});

test('losing the event connection stops repeats until a post-loss sample confirms the issue', async () => {
  const h = fixture();
  h.setSnapshot(snapshot({ blocked: [blocked] }));
  h.tick();
  await h.finish();

  h.advance(1_000);
  h.setConnection(false);
  h.advance(25_000);
  h.tick();
  assert.equal(h.calls.length, 1);
  assert.equal(h.getAnimalActivity('dragon'), null);

  h.setConnection(true);
  h.setSnapshot(snapshot({ at: 999, blocked: [blocked] }));
  h.tick();
  assert.equal(h.calls.length, 1);
  h.setSnapshot(snapshot({ at: 26_000, blocked: [blocked] }));
  h.tick();
  assert.deepEqual(h.calls, [['dragonFire', craft], ['dragonFire', craft]]);
});

for (const interruption of ['tab hidden', 'reduced motion']) {
  test(`returning from ${interruption} waits for a fresh sample before showing any animals`, async () => {
    const h = fixture();
    h.event('task_accepted', 1, accepted);
    h.tick();
    h.setSnapshot(snapshot({ blocked: [blocked] }));
    h.event('message', 2, order);
    h.setEnabled(false);
    assert.equal(h.effects[0].canceled, true);
    assert.equal(h.getAnimalActivity('whale'), null);
    h.event('task_accepted', 3, accepted);
    h.advance(10_000);
    h.setSnapshot(snapshot({ at: 9_999, blocked: [blocked] }));
    h.setEnabled(true);
    h.tick();
    h.setSnapshot(snapshot({ at: 9_999, blocked: [blocked] }));
    h.tick();
    assert.deepEqual(h.calls, [['whaleDance']]);
    h.setSnapshot(snapshot({ at: 10_000 }));
    h.tick();
    assert.deepEqual(h.calls, [['whaleDance']]);
    h.setSnapshot(snapshot({ at: 10_001, blocked: [blocked] }));
    h.tick();
    assert.deepEqual(h.calls, [['whaleDance'], ['dragonFire', craft]]);
    await h.finish();
    h.resetWorld();
    h.setEnabled(true);
    h.tick();
    assert.equal(h.calls.length, 2, 'remount also waits for a new observation');
  });
}

test('a skipped dragon move exposes no issue and can retry immediately', () => {
  let skipFire = true;
  const h = fixture({ skip: name => name === 'dragonFire' && skipFire });
  h.setSnapshot(snapshot({ blocked: [blocked] }));
  h.tick();
  assert.equal(h.getAnimalActivity('dragon'), null);
  assert.deepEqual(h.calls, []);

  skipFire = false;
  h.advance(1);
  h.tick();
  assert.deepEqual(h.calls, [['dragonFire', craft]]);
  assert.equal(h.getAnimalActivity('dragon')?.id, blocked.task);
});

test('live whale and lion expire 20 seconds from the event, including any courier delay', () => {
  const h = fixture();
  h.advance(19_500);
  h.event('task_accepted', 0, accepted);
  h.event('message', 100, order);
  h.advance(600);
  h.tick();
  assert.deepEqual(h.calls, []);
});

test('repeated observations do not give the dragon a new breath while events remain connected', async () => {
  const h = fixture();
  const observation = snapshot({ trouble: [ask], asks: 1 });
  h.setSnapshot(observation);
  h.tick();
  await h.finish();

  h.advance(75_000);
  h.setSnapshot(observation);
  h.tick();
  assert.deepEqual(h.calls, [['dragonFire', cto]]);

  h.setSnapshot(snapshot({ at: 75_000, trouble: [ask], asks: 1 }));
  h.tick();
  assert.deepEqual(h.calls, [['dragonFire', cto], ['dragonFire', cto]]);
});

test('a cancelled return flight keeps retrying until the dragon completes its rest', async () => {
  const h = fixture();
  h.setSnapshot(snapshot({ blocked: [blocked] }));
  h.tick();
  await h.finish();
  h.advance(1_000);
  h.setSnapshot(snapshot({ at: 1_000 }));
  h.tick();
  assert.deepEqual(h.calls.at(-1), ['dragonRest']);

  h.setConnection(false);
  assert.equal(h.effects.at(-1).canceled, true);
  h.advance(1_000);
  h.setConnection(true);
  h.setSnapshot(snapshot({ at: 2_000 }));
  h.tick();
  assert.deepEqual(h.calls, [['dragonFire', craft], ['dragonRest'], ['dragonRest']]);

  await h.finish(false); // The theme can cancel a flight while rebuilding.
  h.tick();
  assert.equal(h.calls.length, 4);
  assert.deepEqual(h.calls.at(-1), ['dragonRest']);
  await h.finish(true);
  h.tick();
  assert.equal(h.calls.length, 4, 'completed rest is not retried');
});
