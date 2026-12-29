import assert from 'node:assert/strict';
import { test } from 'node:test';
import { BoxGeometry, Mesh, MeshBasicMaterial, Raycaster, Vector2, Vector3 } from '../vendor/three.module.min.js';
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
