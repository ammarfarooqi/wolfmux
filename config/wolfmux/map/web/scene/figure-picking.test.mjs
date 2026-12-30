import assert from 'node:assert/strict';
import { test } from 'node:test';
import { BoxGeometry, Group, Mesh, MeshBasicMaterial, Raycaster, Vector3 } from '../vendor/three.module.min.js';
import { createHeroLayer } from './hero-layer.js';
import { createWorld, loadCast } from '../themes/archipelago.js';

test('a visible hero is pickable beyond its fallback figure', async () => {
  const scene = new Group();
  const base = new Mesh(new BoxGeometry(), new MeshBasicMaterial());
  scene.add(base);
  const seats = new Map([['agent', { id: 'agent', role: 'lead', pose: 'quiet', figure: base, heading: 0, team: 'team' }]]);
  const heroes = createHeroLayer(scene, {
    async load() {
      return {
        build() {
          const object = new Group();
          const side = new Mesh(new BoxGeometry(), new MeshBasicMaterial());
          side.position.x = 2;
          object.add(side);
          return {
            object, quiet() {}, update() {},
            dispose() { side.geometry.dispose(); side.material.dispose(); object.removeFromParent(); },
          };
        },
      };
    },
    invalidate() {},
    useEnvironment: () => () => {},
  });
  const ray = new Raycaster(new Vector3(2, 0, 5), new Vector3(0, 0, -1));
  const near = { span: 18, level: 'team', team: 'team', eye: new Vector3(0, 0, 5) };
  try {
    heroes.update(near, seats, .18, false);
    await new Promise(setImmediate);
    heroes.update(near, seats, .18, false);
    scene.updateMatrixWorld(true);
    assert.equal(ray.intersectObject(base).length, 0);
    assert.equal(heroes.hit(ray, true)?.id, 'agent');
    heroes.update({ ...near, span: 52 }, seats, .2, false);
    scene.updateMatrixWorld(true);
    assert.equal(heroes.visible()[0].variant, 'compact');
    assert.equal(heroes.hit(ray, true)?.id, 'agent');
  } finally {
    heroes.dispose();
    base.geometry.dispose();
    base.material.dispose();
  }
});

test('the dragon hit box follows its flight and all signal targets hide up close', async () => {
  const snapshot = {
    projects: [{ id: 'fixture', teams: [
      { id: 'hub', is_hub: true, agents: [] },
      { id: 'outpost', agents: [] },
    ] }], trouble: [],
  };
  const world = createWorld(snapshot, { quality: 'full', castFactory: await loadCast('light') });
  try {
    const dragon = world.signals.find(({ id }) => id === 'dragon');
    assert.ok(dragon.visible());
    const start = dragon.object.getWorldPosition(new Vector3());
    world.moves.dragonFire('outpost');
    for (let i = 1; i <= 20; i++) world.update(i / 20, .05);
    const moved = dragon.object.getWorldPosition(new Vector3());
    assert.ok(moved.distanceTo(start) > 1);
    world.setZoom('agent', 'hub');
    assert.equal(world.signals.some((signal) => signal.visible()), false);
  } finally {
    world.dispose();
  }
});
