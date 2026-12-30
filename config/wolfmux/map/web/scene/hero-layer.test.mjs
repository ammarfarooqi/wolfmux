import assert from 'node:assert/strict';
import { test } from 'node:test';
import { BoxGeometry, Group, Mesh, MeshBasicMaterial, Vector3 } from '../vendor/three.module.min.js';
import { createHeroLayer } from './hero-layer.js';

test('a throwing builder leaves its fallback visible while other heroes keep drawing', async (context) => {
  const parent = new Group();
  const makeSeat = (id, role) => ({ id, role, pose: 'quiet', heading: 0, figure: new Group() });
  const broken = makeSeat('broken', 'designer');
  const healthy = makeSeat('healthy', 'crew');
  const seats = new Map([broken, healthy].map((seat) => [seat.id, seat]));
  const view = { level: 'machine', overview: 'all', visible: () => true };
  const warning = context.mock.method(console, 'warn', () => {});
  const error = new Error('broken model');
  const builds = [];
  const heroes = createHeroLayer(parent, {
    async load() {
      return {
        build(role, id, variant) {
          if (role === 'designer') {
            builds.push(variant);
            throw error;
          }
          const object = new Group();
          return { object, quiet() {}, update() {}, dispose: () => object.removeFromParent() };
        },
      };
    },
    invalidate() {},
    useEnvironment: () => () => {},
  });
  try {
    heroes.update(view, seats, 0, true);
    await new Promise(setImmediate);
    heroes.update(view, seats, 0, true);
    heroes.update(view, seats, 0, true);
    assert.ok(broken.figure.visible);
    assert.equal(healthy.figure.visible, false);
    assert.equal(heroes.status(), 'partial');
    seats.delete(healthy.id);
    heroes.update(view, seats, 0, true);
    assert.equal(heroes.status(), 'unavailable');
    assert.deepEqual(builds, ['team', 'compact']);
    assert.deepEqual(warning.mock.calls.map(({ arguments: args }) => args), [
      ['Could not build map figure designer/team', error],
    ]);
  } finally {
    heroes.dispose();
  }
});

test('a failed import retries in a reduced-motion overview', async (context) => {
  context.mock.timers.enable({ apis: ['setTimeout'] });
  const figure = new Group();
  const seats = new Map([['crew', { id: 'crew', role: 'crew', pose: 'quiet', heading: 0, figure }]]);
  const view = { level: 'machine', overview: 'all', visible: () => true };
  const attempts = [];
  let redraws = 0;
  const heroes = createHeroLayer(new Group(), {
    async load(attempt) {
      attempts.push(attempt);
      if (attempt === 0) throw new Error('network interruption');
      return {
        build() {
          const object = new Group();
          return { object, quiet() {}, update() {}, dispose: () => object.removeFromParent() };
        },
      };
    },
    invalidate() { redraws++; },
    useEnvironment: () => () => {},
  });
  try {
    heroes.update(view, seats, 0, true);
    await new Promise(setImmediate);
    assert.equal(heroes.status(), 'unavailable');
    assert.ok(figure.visible);
    heroes.update(view, seats, 0, true);
    assert.deepEqual(attempts, [0]);
    const beforeRetry = redraws;
    context.mock.timers.tick(1000);
    assert.equal(redraws, beforeRetry + 1);
    heroes.update(view, seats, 0, true);
    await new Promise(setImmediate);
    heroes.update(view, seats, 0, true);
    assert.deepEqual(attempts, [0, 1]);
    assert.equal(heroes.status(), null);
    assert.equal(figure.visible, false);
  } finally {
    heroes.dispose();
  }
});

test('a quick pan away and back keeps the neighbor in Full colors', async () => {
  const seats = new Map(['hub', 'neighbor'].map((id) => [
    id, { id, role: 'crew', pose: 'quiet', team: id, heading: 0, figure: new Group() },
  ]));
  let showNeighbor = false;
  let leases = 0;
  const view = {
    level: 'team', team: 'hub', span: 18,
    visible: ({ id }) => id === 'hub' || showNeighbor,
  };
  const heroes = createHeroLayer(new Group(), {
    async load() {
      return {
        retainTemplates() {
          leases++;
          return () => { leases--; };
        },
        build() {
          const object = new Group();
          return { object, quiet() {}, update() {}, dispose: () => object.removeFromParent() };
        },
      };
    },
    invalidate() {},
    useEnvironment: () => () => {},
  });
  try {
    heroes.update(view, seats, .18, false);
    await new Promise(setImmediate);
    heroes.update(view, seats, .18, false);
    assert.equal(heroes.visible().length, 1);
    showNeighbor = true;
    heroes.update(view, seats, .01, false);
    const neighbors = heroes.visible().filter(({ id }) => id === 'neighbor');
    assert.deepEqual(neighbors.map(({ variant, alpha }) => [variant, alpha]), [['compact', 1]]);
    assert.equal(seats.get('neighbor').figure.visible, false);
    assert.equal(leases, 1);

    showNeighbor = false;
    heroes.update(view, seats, .03, false);
    assert.equal(heroes.visible().some(({ id }) => id === 'neighbor'), false);
    assert.equal(seats.get('neighbor').figure.visible, false);
    showNeighbor = true;
    heroes.update(view, seats, .03, false);
    assert.equal(heroes.visible().find(({ id }) => id === 'neighbor').alpha, 1);
    assert.equal(seats.get('neighbor').figure.visible, false);
    assert.equal(leases, 1);

    showNeighbor = false;
    heroes.update(view, seats, .03, false);
  } finally {
    heroes.dispose();
  }
  assert.equal(seats.get('neighbor').figure.visible, true);
  assert.equal(leases, 0);
});

test('hero load, crossfade, variant and disposal keep the same fallback seat', async () => {
  const parent = new Group();
  const figure = new Group();
  parent.add(figure);
  const base = new Mesh(new BoxGeometry(), new MeshBasicMaterial());
  figure.add(base);
  const keptMaterial = base.material;
  const seats = new Map([['guard', { id: 'guard', role: 'security', pose: 'waiting', heading: .6, team: 'hub', figure }]]);
  const view = { level: 'team', team: 'hub', agent: null, span: 52, eye: new Vector3(0, 4, 20) };
  let loads = 0;
  let lives = 0;
  let environments = 0;
  const poses = [];
  const heroes = createHeroLayer(parent, {
    async load() {
      loads++;
      return {
        build(role, id, variant) {
          assert.equal(id, 'guard');
          assert.equal(role, 'security');
          lives++;
          const object = new Mesh(new BoxGeometry(), new MeshBasicMaterial());
          return {
            object, update() {}, waiting: () => poses.push(variant),
            dispose() {
              lives--;
              object.removeFromParent();
              object.geometry.dispose();
              object.material.dispose();
            },
          };
        },
      };
    },
    invalidate() {},
    useEnvironment() {
      environments++;
      return () => { environments--; };
    },
  });
  try {
    heroes.update(view, seats, .09, false);
    assert.equal(loads, 0);
    assert.ok(figure.visible);

    view.span = 18;
    heroes.update(view, seats, .09, false);
    await new Promise(setImmediate);
    assert.equal(loads, 1);
    heroes.update(view, seats, .09, false);
    assert.equal(heroes.visible()[0].alpha, .5);
    assert.ok(figure.visible);
    assert.notEqual(base.material, keptMaterial);
    heroes.update(view, seats, .09, false);
    assert.equal(heroes.visible()[0].alpha, 1);
    assert.equal(figure.visible, false);
    assert.equal(base.material, keptMaterial);

    view.level = 'agent';
    view.agent = 'guard';
    heroes.update(view, seats, .09, false);
    assert.deepEqual(heroes.visible().map(({ variant }) => variant), ['team', 'agent']);
    assert.equal(lives, 2);
    heroes.update(view, seats, .09, false);
    assert.equal(lives, 1);
    assert.deepEqual(poses, ['team', 'agent']);

    view.level = 'team';
    heroes.update(view, seats, .035, false);
    view.span = 30;
    heroes.update(view, seats, .065, false);
    assert.ok(heroes.visible().some(({ variant }) => variant === 'compact'));
    assert.equal(figure.visible, false, 'a third tier cannot expose the Coast figure during a crossfade');

    seats.delete('guard');
    heroes.update(view, seats, .09, false);
    assert.equal(lives, 0);
    assert.equal(environments, 0);
    assert.ok(figure.visible);
  } finally {
    heroes.dispose();
    base.geometry.dispose();
    base.material.dispose();
  }
});
