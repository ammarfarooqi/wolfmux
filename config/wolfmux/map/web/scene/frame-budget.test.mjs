import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createFrameScheduler, lightBudget } from './frame-budget.mjs';
import { performanceFixture } from './dev/performance-fixture.mjs';
import { createWorld, loadCast } from '../themes/archipelago.js';
import { DoubleSide, Group, MeshBasicMaterial } from '../vendor/three.module.min.js';

function schedulerAt(mode, { focused = true, active = false, powerSaving = false } = {}) {
  let time = 0;
  let sequence = 0;
  const jobs = new Map();
  const paints = [];
  const document = { visibilityState: 'visible', hasFocus: () => focused };
  const queue = (callback, at) => {
    const id = ++sequence;
    jobs.set(id, { callback, at });
    return id;
  };
  const cancel = (id) => jobs.delete(id);
  const scheduler = createFrameScheduler(() => {
    paints.push(time);
    scheduler.invalidate();
  }, {
    mode: () => mode, active: () => active, powerSaving: () => powerSaving, document, now: () => time,
    request: (callback) => queue(callback, time + 5), cancelRequest: cancel,
    delay: (callback, duration) => queue(callback, time + duration), cancelDelay: cancel,
  });
  scheduler.invalidate();
  return {
    document, paints,
    until(end) {
      while (jobs.size) {
        const [id, job] = [...jobs].sort(([, a], [, b]) => a.at - b.at)[0];
        if (job.at > end) break;
        jobs.delete(id);
        time = job.at;
        job.callback();
      }
      time = end;
    },
  };
}

for (const [mode, focused, active, cap, powerSaving] of [
  ['light', true, true, 30],
  ['light', true, false, 10],
  ['light', false, true, 5],
  ['full', true, true, 60],
  ['full', false, true, 15],
  ['full', true, true, 30, true],
]) {
  test(`${mode} schedules at most ${cap} frames per second and paints zero while hidden`, () => {
    const frame = schedulerAt(mode, { focused, active, powerSaving });
    frame.until(1000);
    assert.ok(frame.paints.length > cap * .75 && frame.paints.length <= cap);
    for (let i = 1; i < frame.paints.length; i++) {
      assert.ok(frame.paints[i] - frame.paints[i - 1] >= 1000 / cap - 1e-9);
    }
    const count = frame.paints.length;
    frame.document.visibilityState = 'hidden';
    frame.until(2000);
    assert.equal(frame.paints.length, count);
  });
}

function unculledDraws(root) {
  const counts = { calls: 0, triangles: 0, textures: new Set() };
  root.traverseVisible((mesh) => {
    const { geometry, material } = mesh;
    if (!mesh.isMesh || !material.visible) return;
    const passes = material.transparent && material.side === DoubleSide && !material.forceSinglePass ? 2 : 1;
    counts.calls += passes;
    counts.triangles += passes * (geometry.index?.count ?? geometry.attributes.position.count) / 3;
    for (const value of Object.values(material)) if (value?.isTexture) counts.textures.add(value);
    if (mesh.isSkinnedMesh) counts.textures.add(mesh.skeleton);
  });
  return counts;
}

test('Light working, quiet, waiting and asleep figures have distinct silhouettes', async () => {
  const material = new MeshBasicMaterial();
  const cast = (await loadCast('light'))(material);
  const poses = ['working', 'quiet', 'waiting', 'asleep'];
  try {
    const station = .55;
    const figures = poses.map((activity) => {
      const parent = new Group();
      const { motion } = cast.create(parent, activity, { job: 'builder', activity }, 0, null, 0, station);
      assert.equal(parent.children.length, 1);
      assert.equal(parent.children[0].scale.x, 1.5);
      return { mesh: parent.children[0], motion };
    });
    const [working, quiet, waiting, asleep] = figures;
    assert.notEqual(working.mesh.geometry.index.count, quiet.mesh.geometry.index.count);
    assert.equal(quiet.mesh.rotation.y, station);
    assert.ok(waiting.mesh.rotation.y - station > Math.PI / 2);
    const rest = waiting.mesh.geometry;
    for (let second = 0; second < 4; second += .25) waiting.motion.update(second, false);
    assert.notEqual(waiting.mesh.geometry, rest);
    waiting.motion.update(0, true);
    assert.equal(waiting.mesh.geometry, rest);
    quiet.mesh.geometry.computeBoundingBox();
    asleep.mesh.geometry.computeBoundingBox();
    assert.ok(asleep.mesh.geometry.boundingBox.max.y < quiet.mesh.geometry.boundingBox.max.y);
  } finally {
    cast.dispose();
    material.dispose();
  }
});

test('Light scene stays within the 50-agent geometry, draw-call and texture budgets', async () => {
  const snapshot = performanceFixture();
  const world = createWorld(snapshot, { quality: 'light', castFactory: await loadCast('light') });
  const agents = snapshot.projects[0].teams.flatMap((team) => team.agents);
  assert.equal(agents.length, 50);
  assert.equal(snapshot.projects[0].teams.length, 7);
  try {
    for (const [index, agent] of agents.entries()) world.setAgent(agent.id, {
      activity: ['working', 'quiet', 'waiting', 'asleep'][index % 4], work: 'active', job: agent.role,
    });
    world.update(0, 0);
    assert.ok(world.lights.every((light) => !light.castShadow));
    function within(budget) {
      const draw = unculledDraws(world.group);
      assert.ok(draw.triangles <= budget.triangles, `${draw.triangles} triangles`);
      assert.ok(draw.calls <= budget.calls, `${draw.calls} draw calls`);
      assert.ok(draw.textures.size <= lightBudget.textures, `${draw.textures.size} textures`);
    }
    within(lightBudget.idle);
    for (let i = 0; i < 6; i++) world.play({
      key: 'flight-' + i, kind: 'message', at: snapshot.at, from: agents[i].id, to: agents[i + 20].id,
    });
    for (let i = 1; i <= 24; i++) {
      world.update(i / 10, .1);
      within(lightBudget.active);
    }
  } finally {
    world.dispose();
  }
});
