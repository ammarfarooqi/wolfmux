import assert from 'node:assert/strict';
import { test } from 'node:test';
import {
  Bone, Box3, BoxGeometry, Float32BufferAttribute, Group, Mesh, MeshBasicMaterial,
  Skeleton, SkinnedMesh, Uint16BufferAttribute, Vector3,
} from '../vendor/three.module.min.js';
import { createLabels } from './labels.js';
import { createGithubMarkNodes } from './github-marks.mjs';

function node(width = 96, height = 20) {
  return {
    offsetWidth: width, offsetHeight: height, style: { setProperty(name, value) { this[name] = value; } }, dataset: {}, children: [],
    setAttribute() {}, append(child) { this.children.push(child); },
    prepend(child) { this.children.unshift(child); }, remove() {},
  };
}

function setup(t, width = 440, height = 250) {
  const previous = globalThis.document;
  const document = { createElement: () => node(), createElementNS: () => node(), activeElement: null };
  globalThis.document = document;
  t.after(() => { globalThis.document = previous; });
  const camera = {
    screen: ({ x, y, z }) => ({ x, y, outside: Math.abs(z ?? 0) > 20 }),
    safeArea: () => ({ left: 0, top: 0, right: width, bottom: height }),
  };
  return { labels: createLabels(node(), camera), document };
}

function item(x, y, priority, figureRect) {
  const head = { x, y };
  return { head, position: head, priority, node: node(), short: node(46, 18), figureRect };
}

function overlaps(a, b) {
  return a.left < b.right && a.right > b.left && a.top < b.bottom && a.bottom > b.top;
}

test('the label avoids its own silhouette and other figures, including skipped names', t => {
  const { labels } = setup(t);
  const lead = item(152, 71, 96, { left: 128, top: 95, right: 178, bottom: 150 });
  const neighbour = item(175, 46, 93, { left: 136, top: 39, right: 223, bottom: 83 });
  neighbour.skip = true;
  labels.draw([lead, neighbour]);
  assert.equal(neighbour.node.style.visibility, 'hidden');
  assert.ok(lead.rect, 'lead has an available compact alternate position');
  assert.ok(!overlaps(lead.rect, lead.figureRect));
  assert.ok(!overlaps(lead.rect, neighbour.figureRect));
});

test('an 80-figure crowd keeps placed names clear and gives the selected and lead names priority', t => {
  const { labels, document } = setup(t);
  const crowd = Array.from({ length: 80 }, (_, i) => {
    const x = 54 + i % 10 * 30, y = 36 + Math.floor(i / 10) * 22;
    return item(x, y, 93, { left: x - 9, top: y + 2, right: x + 9, bottom: y + 19 });
  });
  const selected = crowd[0];
  selected.priority = 103;
  const lead = crowd[9];
  lead.priority = 96;
  const focus = crowd[79];
  document.activeElement = focus.node;
  labels.draw(crowd);
  assert.ok(selected.rect && lead.rect && focus.rect);
  const visible = crowd.filter(entry => entry.rect);
  assert.ok(visible.length < crowd.length, 'hide lower-priority names where space runs out');
  for (const [index, placed] of visible.entries()) {
    assert.ok(!crowd.some(figure => overlaps(placed.rect, figure.figureRect)));
    assert.ok(!visible.slice(index + 1).some(other => overlaps(placed.rect, other.rect)));
  }
  const first = crowd.map(entry => entry.rect);
  labels.draw(crowd);
  assert.deepEqual(crowd.map(entry => entry.rect), first, 'unchanged camera and heights keep exact positions');
});

test('GitHub marks leave eight pixels around controls and existing names and use a nearby slot', (t) => {
  const { labels } = setup(t);
  const anchored = item(188, 72, 93, { left: 174, right: 202, top: 72, bottom: 103 });
  anchored.skip = true;
  const team = { node: node(), position: { x: 188, y: 180 }, priority: 84 };
  const control = { left: 0, top: 0, right: 440, bottom: 65 };
  const sides = [{ left: 0, top: 0, right: 125, bottom: 250 }, { left: 251, top: 0, right: 440, bottom: 250 }];
  const marker = { node: node(92, 33), anchor: anchored, kind: 'alert', island: {
    min: { x: 140, y: 68, z: 0 }, max: { x: 240, y: 148, z: 0 },
  } };
  labels.draw([anchored, team], { marks: [marker], reserved: sides, fallbackReserved: () => [control] });
  assert.ok(marker.rect);
  assert.equal(marker.node.dataset.side, 'below');
  assert.ok(marker.rect.top >= anchored.figureRect.bottom + 8);
  assert.ok(!overlaps(marker.rect, team.rect));
  marker.island = { ...marker.island, max: { ...marker.island.max, y: 105 } };
  const neighbour = { min: { x: 115, y: 180, z: 0 }, max: { x: 265, y: 225, z: 0 } };
  labels.draw([anchored, team], { marks: [marker], markIslands: [marker.island, neighbour], reserved: sides,
    fallbackReserved: () => [control] });
  assert.equal(marker.rect, null, 'omit the mark if the only slot is between islands');
  labels.draw([anchored, team], { marks: [marker], reserved: [{ left: 0, top: 0, right: 440, bottom: 250 }] });
  assert.equal(marker.rect, null);
  assert.equal(marker.node.style.visibility, 'hidden');
});

test('an alert wins the last GitHub marker slot over a passed check', (t) => {
  const { labels } = setup(t);
  const anchored = item(200, 90, 93, { left: 194, right: 206, top: 90, bottom: 128 });
  anchored.skip = true;
  const passed = { node: node(70, 25), anchor: anchored, kind: 'passed' };
  const alert = { node: node(70, 25), anchor: anchored, kind: 'alert' };
  const reserved = [{ left: 0, top: 0, right: 154, bottom: 250 }, { left: 246, top: 0, right: 440, bottom: 250 },
    { left: 155, top: 0, right: 245, bottom: 41 },
    { left: 155, top: 129, right: 245, bottom: 250 }];
  labels.draw([anchored], { marks: [passed, alert], reserved });
  assert.equal(passed.rect, null);
  assert.ok(alert.rect);
});

test('an alert can slide along the top of its figure to clear a fixed control', (t) => {
  const { labels } = setup(t);
  const anchor = item(174, 142, 93, { left: 164, right: 184, top: 142, bottom: 171 });
  anchor.skip = true;
  const mark = { node: node(114, 43), anchor, kind: 'alert' };
  const control = { left: 0, top: 0, right: 248, bottom: 133 };
  labels.draw([anchor], { marks: [mark], reserved: [control] });
  assert.ok(mark.rect);
  assert.equal(mark.node.dataset.side, 'above');
  assert.ok(mark.rect.left >= control.right + 8);
  assert.ok(mark.line.style.visibility === 'visible');
});

test('a GitHub mark keeps its free slot when a control shifts by two pixels', (t) => {
  const { labels } = setup(t);
  const anchor = item(220, 112, 93, { left: 207, right: 233, top: 112, bottom: 146 });
  anchor.skip = true;
  const mark = { node: node(90, 34), anchor, kind: 'alert' };
  const obstacle = { left: 127, right: 313, top: 24, bottom: 60 };
  labels.draw([anchor], { marks: [mark], reserved: [obstacle] });
  const original = { ...mark.rect };
  assert.ok(mark.rect);
  for (let frame = 0; frame < 32; frame += 1) {
    const bottom = 58 + frame % 2 * 2;
    labels.draw([anchor], { marks: [mark], reserved: [{ ...obstacle, bottom }] });
    assert.deepEqual(mark.rect, original);
  }
});

test('updated mark text keeps its slot until the new width will no longer fit', (t) => {
  const { labels } = setup(t);
  const anchor = item(200, 120, 93, { left: 180, right: 220, top: 120, bottom: 160 });
  anchor.skip = true;
  const place = createGithubMarkNodes(labels.appendMark);
  const info = { id: 'agent', role: 'agent', kind: 'alert', number: 52, reasons: ['Checks failed'] };
  const tip = (age) => place([{ ...info, age }], () => ({ anchor }));
  const above = { left: 0, top: 0, right: 440, bottom: 96 };

  const initial = tip('Last checked 3 min ago');
  labels.draw([anchor], { marks: initial, reserved: [above] });
  const side = { ...initial[0].rect };
  const initialNode = initial[0].node;
  assert.equal(initialNode.dataset.side, 'right');
  labels.draw([anchor], { marks: initial });
  assert.deepEqual(initial[0].rect, side, 'the original mark keeps its side when the space above opens');

  const sameWidth = tip('Last checked 4 min ago');
  labels.draw([anchor], { marks: sameWidth });
  assert.notEqual(sameWidth[0].node, initialNode);
  assert.deepEqual(sameWidth[0].rect, side, 'a new DOM node for the same agent keeps that free slot');

  const bigger = tip('Last checked 10 min ago');
  bigger[0].full.offsetWidth = 150;
  const wall = { left: side.right + 11, top: 0, right: 440, bottom: 250 };
  labels.draw([anchor], { marks: bigger, reserved: [wall] });
  assert.ok(bigger[0].rect);
  assert.equal(bigger[0].rect.right - bigger[0].rect.left, 150);
  assert.notEqual(bigger[0].rect.left, side.left, 'a wider node must move when its old slot is blocked');
  assert.ok(!overlaps(bigger[0].rect, wall));
  assert.deepEqual(place([], () => ({ anchor })), []);
  const returned = tip('Last checked 11 min ago');
  labels.draw([anchor], { marks: returned });
  assert.equal(returned[0].node.dataset.side, 'above', 'a removed mark leaves no previous slot');
});

function compactFixture(t) {
  const { labels } = setup(t, 200, 180);
  const anchor = item(100, 90, 93, { left: 88, right: 112, top: 85, bottom: 125 });
  anchor.skip = true;
  const neighbour = item(178, 77, 90, { left: 162, right: 194, top: 64, bottom: 108 });
  neighbour.skip = true;
  const control = { left: 0, top: 0, right: 200, bottom: 41 };
  const footer = { left: 0, top: 144, right: 200, bottom: 180 };
  const place = createGithubMarkNodes(labels.appendMark);
  function update(reasons, height) {
    const [mark] = place([{ id: 'agent', role: 'agent', kind: 'alert', number: 52, reasons }], () => ({ anchor }));
    Object.assign(mark.full, { offsetWidth: 92, offsetHeight: height });
    Object.assign(mark.compact, { offsetWidth: 58, offsetHeight: 20 });
    return mark;
  }
  function draw(mark, bottom) {
    labels.draw([anchor, neighbour], { marks: [mark], reserved: [footer, { ...control, bottom }] });
  }
  return { update, draw, anchor, neighbour, control };
}

test('a compact GitHub mark stays in its slot when replaced with text that still needs it', (t) => {
  const { update, draw, anchor, neighbour, control } = compactFixture(t);
  const mark = update(['Checks failed', 'Merge conflict'], 54);
  draw(mark, 0);
  assert.equal(mark.node.dataset.form, 'full');
  assert.equal(mark.node.dataset.side, 'above');

  draw(mark, 41);
  assert.equal(mark.node.dataset.form, 'compact');
  assert.equal(mark.node.dataset.side, 'above');
  assert.equal(mark.line.style.visibility, 'hidden');
  assert.equal(mark.rect.right - mark.rect.left, 58);
  for (const rect of [control, anchor.figureRect, neighbour.figureRect]) {
    assert.ok(!overlaps(mark.rect, rect));
  }

  const compactRect = { ...mark.rect };
  const originalNode = mark.node;
  const updated = update(['Checks failed', 'Changes requested'], 54);
  assert.notEqual(updated.node, originalNode);
  draw(updated, 41);
  assert.equal(updated.node.dataset.form, 'compact');
  assert.deepEqual(updated.rect, compactRect);
  draw(updated, 180);
  assert.equal(updated.rect, null);
  assert.equal(updated.node.style.visibility, 'hidden');
});

test('a compact GitHub mark expands as soon as an updated full form fits in its slot', (t) => {
  const { update, draw } = compactFixture(t);
  const mark = update(['Checks failed', 'Merge conflict'], 54);
  draw(mark, 41);
  assert.equal(mark.node.dataset.form, 'compact');

  const originalNode = mark.node;
  const updated = update(['Checks failed'], 18);
  assert.notEqual(updated.node, originalNode);
  draw(updated, 41);
  draw(updated, 41);
  assert.equal(updated.node.dataset.form, 'full');
  assert.equal(updated.node.dataset.side, 'above');
  const fullRect = { ...updated.rect };
  for (let frame = 0; frame < 3; frame += 1) {
    draw(updated, 41);
    assert.equal(updated.node.dataset.form, 'full');
    assert.deepEqual(updated.rect, fullRect);
  }
});

test('two-pixel movement at the expansion threshold does not alternate the form', (t) => {
  const { update, draw } = compactFixture(t);
  const mark = update(['Checks failed'], 28);
  draw(mark, 37);
  assert.equal(mark.node.dataset.form, 'compact');
  for (let frame = 0; frame < 16; frame += 1) {
    draw(mark, 34 + frame % 2 * 2);
    assert.equal(mark.node.dataset.form, 'compact');
  }

  draw(mark, 33);
  assert.equal(mark.node.dataset.form, 'full');
  assert.equal(mark.node.dataset.side, 'above');
  for (let frame = 0; frame < 16; frame += 1) {
    draw(mark, 33 + frame % 2 * 2);
    assert.equal(mark.node.dataset.form, 'full');
  }
});

test('a GitHub mark measures both forms once and avoids the projected lighthouse', (t) => {
  const { labels } = setup(t);
  const anchor = item(220, 123, 93, { left: 207, right: 233, top: 123, bottom: 153 });
  anchor.skip = true;
  let fullReads = 0, compactReads = 0;
  const full = node(94, 34);
  const compact = node(82, 22);
  Object.defineProperty(full, 'offsetWidth', { get() { fullReads += 1; return 94; } });
  Object.defineProperty(compact, 'offsetWidth', { get() { compactReads += 1; return 82; } });
  const mark = { node: node(), full, compact, anchor, kind: 'alert' };
  const lighthouse = new Box3(new Vector3(182, 41, 0), new Vector3(257, 98, 1));
  for (let frame = 0; frame < 8; frame += 1) {
    labels.draw([anchor], { marks: [mark], markObstacles: [lighthouse] });
    assert.ok(mark.rect);
    assert.ok(!overlaps(mark.rect, { left: 174, top: 33, right: 265, bottom: 106 }));
  }
  assert.equal(fullReads, 1);
  assert.equal(compactReads, 1);
});

test('a free remembered side stays chosen through small obstacle moves', t => {
  const { labels } = setup(t);
  const actor = item(183, 75, 96, { left: 153, top: 83, right: 211, bottom: 126 });
  const wall = { left: 88, top: 14, right: 260, bottom: 74 };
  labels.draw([actor], { reserved: [wall] });
  const side = actor.rect;
  assert.ok(side);
  labels.draw([actor], { reserved: [{ ...wall, bottom: 26 }] });
  assert.deepEqual(actor.rect, side, 'appearance of another slot does not move a visible label');
});

test('visual bounds are walked once per pose and reprojected as the model moves', t => {
  const { labels } = setup(t);
  const actor = item(120, 83, 100);
  const root = new Group();
  root.position.set(120, 85, 0);
  root.add(new Mesh(new BoxGeometry(75, 50, 6), new MeshBasicMaterial()));
  actor.figureObject = root;
  actor.figurePose = 'waiting';
  const walk = root.traverseVisible.bind(root);
  let visits = 0;
  root.traverseVisible = callback => { visits += 1; walk(callback); };
  labels.draw([actor]);
  assert.ok(actor.rect);
  assert.ok(!overlaps(actor.rect, { left: 82.5, top: 60, right: 157.5, bottom: 110 }));
  root.position.x += 6;
  labels.draw([actor]);
  assert.equal(visits, 1);
  actor.figurePose = 'quiet';
  labels.draw([actor]);
  assert.equal(visits, 2);
});

function skinFixture(x, y) {
  const geometry = new BoxGeometry(30, 36, 4);
  const vertices = geometry.attributes.position.count;
  geometry.setAttribute('skinIndex', new Uint16BufferAttribute(new Uint16Array(vertices * 4), 4));
  const weights = new Float32Array(vertices * 4);
  for (let vertex = 0; vertex < vertices; vertex += 1) weights[vertex * 4] = 1;
  geometry.setAttribute('skinWeight', new Float32BufferAttribute(weights, 4));
  const mesh = new SkinnedMesh(geometry, new MeshBasicMaterial());
  const bone = new Bone();
  mesh.add(bone);
  mesh.bind(new Skeleton([bone]));
  const root = new Group();
  root.add(mesh);
  root.position.set(x, y, 0);
  return { root, mesh, bone };
}

test('a newly mounted skin uses its current bind transform before the first render', t => {
  const { labels } = setup(t);
  const { root, mesh } = skinFixture(190, 95);
  const actor = item(190, 50, 100);
  actor.figureObject = root;
  labels.draw([actor]);
  assert.equal(actor.node.style.visibility, 'visible');
  assert.deepEqual(actor.rect, { left: 142, top: 49, right: 238, bottom: 69 });
  assert.equal(mesh.boundingBox, null, 'label measurement leaves the picking bounds alone');
});

test('an animated landmark reserves its current joint positions', t => {
  const { labels } = setup(t);
  const { mesh, bone } = skinFixture(290, 85);
  const landmark = item(290, 50, 90);
  landmark.figureSkin = mesh;
  landmark.skip = true;
  const actor = item(190, 90, 100);
  labels.draw([actor, landmark]);
  const previous = actor.rect;
  assert.ok(overlaps(previous, { left: 165, top: 67, right: 195, bottom: 103 }));

  bone.position.x = -110;
  labels.draw([actor, landmark]);
  assert.ok(actor.rect);
  assert.notDeepEqual(actor.rect, previous);
  assert.ok(!overlaps(actor.rect, { left: 165, top: 67, right: 195, bottom: 103 }));
});

test('a focused compact name finds the only open strip outside its usual positions', t => {
  const { labels, document } = setup(t);
  const actor = item(130, 104, 93, { left: 105, top: 116, right: 155, bottom: 160 });
  const covered = { left: 0, top: 0, right: 380, bottom: 250 };
  document.activeElement = actor.short;
  labels.draw([actor], { reserved: [covered] });
  assert.ok(actor.rect);
  assert.equal(actor.short.style.visibility, 'visible');
  assert.equal(actor.node.style.visibility, 'hidden');
  assert.ok(!overlaps(actor.rect, covered));
  assert.ok(actor.rect.right <= 437);
  assert.equal(actor.line.style.visibility, 'visible');

  const first = actor.rect;
  labels.draw([actor], { reserved: [covered] });
  assert.deepEqual(actor.rect, first);
});

test('a crowded island finds a separate compact name for every agent', t => {
  const { labels } = setup(t, 620, 380);
  const crowd = Array.from({ length: 13 }, (_, index) => {
    const x = 224 + index % 5 * 33;
    const y = 118 + Math.floor(index / 5) * 47;
    return item(x, y - 7, index === 0 ? 96 : 93,
      { left: x - 20, top: y, right: x + 20, bottom: y + 48 });
  });
  labels.draw(crowd);
  assert.equal(crowd.filter(({ rect }) => rect).length, 13);
  for (const [index, { rect }] of crowd.entries()) {
    assert.ok(!crowd.some(figure => overlaps(rect, figure.figureRect)));
    assert.ok(!crowd.slice(index + 1).some(other => overlaps(rect, other.rect)));
  }
});

test('a landmark name tracks the visible skin rather than its elevated pick anchor', t => {
  const { labels } = setup(t);
  const { root, mesh } = skinFixture(208, 116);
  const landmark = item(208, 15, 94);
  landmark.short = undefined;
  landmark.figureRig = root;
  landmark.attachToBody = true;
  labels.draw([landmark]);
  assert.ok(landmark.rect);
  assert.ok(landmark.rect.top > 55);
  assert.ok(landmark.rect.bottom < 98);
  assert.equal(landmark.line.style.visibility, 'visible');

  mesh.visible = false;
  const replacement = skinFixture(290, 116);
  root.add(replacement.root);
  replacement.root.position.x -= root.position.x;
  replacement.root.position.y -= root.position.y;
  labels.draw([landmark]);
  assert.ok(landmark.rect.left > 230);
  assert.equal(landmark.line.style.visibility, 'visible');
});

test('a focused full name transfers focus when the remaining space fits only the compact name', t => {
  const { labels, document } = setup(t);
  const actor = item(130, 104, 93, { left: 105, top: 116, right: 155, bottom: 160 });
  actor.short.focus = () => { document.activeElement = actor.short; };
  document.activeElement = actor.node;
  labels.draw([actor], { reserved: [{ left: 0, top: 0, right: 380, bottom: 250 }] });
  assert.equal(document.activeElement, actor.short);
  assert.equal(actor.short.style.visibility, 'visible');
  assert.equal(actor.node.style.visibility, 'hidden');
});
