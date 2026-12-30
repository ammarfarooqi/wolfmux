import assert from 'node:assert/strict';
import { test } from 'node:test';
import { Box3, BoxGeometry, Mesh, MeshBasicMaterial, Raycaster, Vector2, Vector3 } from '../vendor/three.module.min.js';
import { createCamera } from './camera.js';

const preset = {
  projection: 'orthographic', position: [0, 12, 18], target: [0, 0, 0],
  viewHeight: 20, zoom: 1,
};

test('focus view offsets labels and picking without moving the camera target', () => {
  const view = createCamera(new EventTarget(), () => {}, () => {}, { projection: 'orthographic' });
  const origin = new Vector3();
  view.resize(1200, 720);
  view.preset(preset, 'machine');
  assert.ok(Math.abs(view.screen(origin).x - 600) < 1e-8);
  view.preset(preset, 'team');
  assert.deepEqual(view.camera.position.toArray().map(Math.round), preset.position);
  assert.equal(view.safeArea().right, 840);
  assert.equal(view.camera.view.fullWidth, 840);
  const point = view.screen(origin);
  assert.ok(Math.abs(point.x - 420) < 1e-8);

  const mesh = new Mesh(new BoxGeometry(1, 1, 1), new MeshBasicMaterial({ visible: false }));
  mesh.updateMatrixWorld();
  const ray = new Raycaster();
  ray.setFromCamera(new Vector2(point.x / 1200 * 2 - 1, 1 - point.y / 720 * 2), view.camera);
  assert.ok(ray.intersectObject(mesh).length);
  mesh.geometry.dispose();
  mesh.material.dispose();

  view.resize(899, 720);
  assert.equal(view.safeArea().right, 899);
  assert.equal(view.camera.view.enabled, false);
  assert.ok(Math.abs(view.screen(origin).x - 449.5) < 1e-8);
  view.dispose();
});

test('viewport bounds keep a figure whose feet are below the screen and body is visible', () => {
  const view = createCamera(new EventTarget(), () => {}, () => {}, { projection: 'orthographic' });
  view.resize(1200, 720);
  view.preset(preset, 'machine');
  const side = new Vector3(500, 0, 0);
  const offscreen = new Box3().setFromCenterAndSize(side, new Vector3(1, 1, 1));
  assert.equal(view.screen(side).outside, false);
  assert.equal(view.intersectsViewport(offscreen), false);
  const feet = new Vector3(0, -1.04, 0).unproject(view.camera);
  const body = new Vector3(0, -.98, 0).unproject(view.camera);
  assert.ok(view.screen(feet).y > 720);
  assert.ok(view.screen(body).y < 720);
  assert.equal(view.intersectsViewport(new Box3().setFromPoints([feet, body])), true);
  const seat = new Vector3(1.025, 0, 0).unproject(view.camera);
  assert.ok(view.screen(seat).x > 1200);
  assert.equal(view.intersectsViewport(new Box3().setFromCenterAndSize(seat, new Vector3(.1, .1, .1))), true,
    'a just-offscreen seat can still have a wing or tail in view');
  view.dispose();
});

test('the reserved width eases into a detail view and clears at overview', () => {
  const view = createCamera(new EventTarget(), () => {}, () => {}, { projection: 'orthographic' });
  view.resize(1200, 720);
  view.preset(preset, 'machine');
  const before = performance.now();
  view.preset(preset, 'agent', 600);
  assert.equal(view.step(before + 300), true);
  assert.ok(view.safeArea().right > 840 && view.safeArea().right < 1200);
  assert.equal(view.step(before + 700), false);
  assert.equal(view.safeArea().right, 840);
  view.preset(preset, 'machine');
  assert.equal(view.safeArea().right, 1200);
  view.dispose();
});

test('ending a turn invalidates once after the camera stops moving', () => {
  const canvas = Object.assign(new EventTarget(), {
    getBoundingClientRect: () => ({ left: 0, top: 0 }),
    setPointerCapture() {},
  });
  const invalidations = [];
  const view = createCamera(canvas, () => invalidations.push(view.moving()), () => {});
  const pointer = (type, x) => canvas.dispatchEvent(Object.assign(new Event(type), {
    pointerId: 1, clientX: x, clientY: 40, button: 2,
  }));
  try {
    pointer('pointerdown', 40);
    pointer('pointermove', 60);
    assert.deepEqual(invalidations, [true]);
    pointer('pointerup', 60);
    pointer('lostpointercapture', 60);
    assert.deepEqual(invalidations, [true, false]);
  } finally {
    view.dispose();
  }
});
