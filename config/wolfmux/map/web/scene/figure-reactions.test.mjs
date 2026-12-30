import assert from 'node:assert/strict';
import { test } from 'node:test';
import { Group, PerspectiveCamera, Scene, Vector3 } from '../vendor/three.module.min.js';
import { createFigureReactions, tryReaction } from './figure-reactions.js';

function fixture(still = false, report) {
  const scene = new Scene();
  const camera = new PerspectiveCamera();
  const targets = new Map();
  let now = 0;
  let wakes = 0;
  const reactions = createFigureReactions({
    scene, report, reduced: () => still, clock: () => now, invalidate: () => { wakes++; },
    target: ({ kind }) => targets.get(kind),
  });
  for (const kind of ['agent', 'dragon', 'lion', 'whale']) {
    const object = new Group();
    const proxy = new Group();
    object.position.set(2, 1, -1);
    object.rotation.y = .4;
    proxy.position.copy(object.position);
    targets.set(kind, { nodes: [object], proxy, job: 'checker' });
  }
  return {
    ...reactions, scene, targets, wakes: () => wakes,
    at: (value) => { now = value; },
    frame: () => reactions.prepare(now, camera),
  };
}

test('each figure reacts over its current pose, restoring the render transform afterward', () => {
  const h = fixture();
  const pose = new Map();
  for (const [kind, { nodes: [object] }] of h.targets) {
    assert.ok(h.react({ kind, id: 'fixture' }));
    pose.set(kind, { y: object.position.y, q: object.quaternion.clone() });
  }
  h.at(260);
  const restore = h.frame();
  for (const [kind, { nodes: [object], proxy }] of h.targets) {
    assert.ok(object.position.y > pose.get(kind).y);
    assert.equal(proxy.position.y, pose.get(kind).y);
  }
  restore();
  for (const [kind, { nodes: [object] }] of h.targets) {
    assert.equal(object.position.y, pose.get(kind).y);
    assert.ok(object.quaternion.equals(pose.get(kind).q));
  }
  h.at(680);
  assert.equal(h.frame(), null);
  assert.equal(h.moving(), false);
  assert.deepEqual(h.scene.children, []);
});

test('clicks during a reaction do not extend it or queue another', () => {
  const h = fixture();
  assert.equal(h.react({ kind: 'bad' }), false);
  assert.equal(h.react({ kind: 'lion' }), true);
  h.at(500);
  assert.equal(h.react({ kind: 'lion' }), false);
  assert.equal(h.wakes(), 1);
  h.at(680);
  assert.equal(h.frame(), null);
  assert.equal(h.react({ kind: 'lion' }), true);
  assert.equal(h.wakes(), 2);
});

test('reduced motion changes neither the figure nor its pick target and removes the glow', () => {
  const h = fixture(true);
  const { nodes: [object], proxy } = h.targets.get('dragon');
  assert.equal(h.react({ kind: 'dragon' }), true);
  h.at(300);
  assert.equal(h.frame(), null);
  assert.equal(h.scene.children.length, 1);
  assert.equal(object.position.y, 1);
  assert.equal(proxy.position.y, 1);
  assert.ok(h.scene.children[0].material.opacity > 0);
  h.at(680);
  h.frame();
  assert.deepEqual(h.scene.children, []);
  assert.equal(h.moving(), false);
  h.dispose();
});

test('a later yaw-only animation still points forward after a click past ninety degrees', () => {
  for (const yaw of [2.5, -1.875]) {
    const h = fixture();
    const target = h.targets.get('dragon').nodes[0];
    target.rotation.set(0, yaw, 0, 'YXZ');
    const expected = new Vector3(0, 0, 1).applyEuler(target.rotation);
    h.react({ kind: 'dragon' });
    h.at(260);
    h.frame()();
    h.at(680);
    h.frame();
    target.rotation.y = yaw;
    assert.equal(target.rotation.order, 'YXZ');
    assert.ok(new Vector3(0, 0, 1).applyEuler(target.rotation).distanceTo(expected) < 1e-12);
  }
});

test('a failed reaction logs once and does not block the panel action', () => {
  const errors = [];
  const events = [];
  tryReaction(() => { throw new Error('feedback failed to start'); }, undefined, error => errors.push(error.message));
  events.push('panel opened');
  assert.deepEqual(events, ['panel opened']);
  assert.deepEqual(errors, ['feedback failed to start']);
});

test('failure during a reaction restores partial changes and drops only that effect', () => {
  const errors = [];
  const h = fixture(false, error => errors.push(error.message));
  const failed = h.targets.get('dragon');
  const first = failed.nodes[0];
  failed.nodes.push({ position: { clone() { throw new Error('missing model'); } } });
  h.react({ kind: 'dragon' });
  h.react({ kind: 'lion' });
  h.at(210);
  const restore = h.frame();
  assert.equal(first.position.y, 1);
  assert.ok(h.targets.get('lion').nodes[0].position.y > 1);
  restore();
  h.at(350);
  h.frame()();
  assert.deepEqual(errors, ['missing model']);
  h.at(690);
  assert.equal(h.frame(), null);
  assert.equal(h.moving(), false);
});

test('a model swap during the reaction preserves the exact original and replacement poses', () => {
  const h = fixture();
  const target = h.targets.get('agent');
  const original = target.nodes[0];
  const next = new Group();
  next.position.y = 2.4;
  next.rotation.set(.17, -2.2, .37, 'ZYX');
  const expected = next.rotation.clone();
  h.react({ kind: 'agent', id: 'fixture' });
  h.at(170);
  h.frame()();
  target.nodes = [next];
  h.at(370);
  h.frame()();
  h.at(680);
  h.frame();
  assert.equal(original.position.y, 1);
  assert.equal(next.position.y, 2.4);
  assert.ok(next.rotation.equals(expected));
});
