import assert from 'node:assert/strict';
import { test } from 'node:test';
import { Vector3 } from '../vendor/three.module.min.js';
import { createWorld, loadCast, loadHeroes } from '../themes/archipelago.js';
import { activity, attention, job } from './activity.js';
import { fullRosterFixture } from './dev/performance-fixture.mjs';
import { createHeroLayer, heroRoles } from './hero-layer.js';
import { createOverviewQuality } from './overview-quality.mjs';

function hasDetailedFigure(figure) {
  let detailed = false;
  figure?.traverseVisible((object) => { detailed ||= Boolean(object.isSkinnedMesh); });
  return detailed;
}

test('Full uses detailed figures for every role near, at span 30, and in an 80-agent overview', async () => {
  const snapshot = fullRosterFixture('2026-12-29T12:00:00Z');
  const teams = snapshot.projects[0].teams;
  const hub = teams[0];
  const roster = teams.flatMap(({ agents }) => agents).filter(({ state }) => state !== 'stopped');
  const world = createWorld(snapshot, { quality: 'full', castFactory: await loadCast('full'), reducedMotion: true });
  const heroes = createHeroLayer(world.group, { load: loadHeroes, invalidate() {}, useEnvironment: () => () => {} });
  const eye = new Vector3(0, 10, 20);
  function assertDetailedFigures(view) {
    heroes.update({ eye, ...view }, world.heroSeats, 0, true);
    assert.equal(heroes.status(), null);
    const drawn = new Map(heroes.visible().filter(({ alpha }) => alpha === 1).map(({ id, variant }) => [id, variant]));
    for (const { id, role } of roster) {
      assert.ok(drawn.has(id), `${role} uses the old cast in ${view.level} view at span ${view.span}`);
    }
    assert.ok(hasDetailedFigure(world.human().figure), 'the You wolf has its detailed mesh');
    return drawn;
  }
  try {
    for (const agent of roster) {
      world.setAgent(agent.id, {
        activity: activity(agent, Date.parse(snapshot.at)), attention: attention(agent), job: job(agent),
      });
    }
    world.update(0, 0);
    assert.equal(roster.length, 80);
    assert.equal(world.heroSeats.size, 80);
    assert.ok(hub.agents.length >= 17);
    assert.equal(world.agent('fixture/harbor/stopped'), undefined);
    assert.equal(job(hub.agents.find(({ role }) => role === 'unfamiliar-role')), 'builder');
    assert.equal(world.heroSeats.get('fixture/harbor/extra-0').role, 'crew');

    const near = { level: 'team', team: hub.id, span: 18 };
    world.setZoom(near.level, near.team);
    heroes.update({ eye, ...near }, world.heroSeats, 0, true);
    await loadHeroes();
    await new Promise(setImmediate);
    const drawn = assertDetailedFigures(near);
    for (const { id } of roster) {
      assert.equal(drawn.get(id), id.startsWith(hub.id + '/') ? 'team' : 'compact');
    }
    assert.deepEqual([...new Set(heroes.visible().map(({ role }) => role))].sort(), [...heroRoles].sort());

    assert.deepEqual(new Set(assertDetailedFigures({ ...near, span: 30 }).values()), new Set(['compact']));

    const quality = createOverviewQuality();
    quality.setFigureCount(roster.length);
    const overview = quality.mode();
    assert.equal(overview, 'priority');
    world.setZoom('machine', null);
    const machine = assertDetailedFigures({ level: 'machine', span: 52, overview });
    assert.deepEqual(new Set(machine.values()), new Set(['team', 'compact']));
  } finally {
    heroes.dispose();
    world.dispose();
  }
});

test('23 startup islands seat only their detailed leads until the 145-agent live roster arrives', async () => {
  const seed = fullRosterFixture('2026-12-29T12:00:00Z');
  const [project] = seed.projects;
  const sample = project.teams[1];
  const teams = Array.from({ length: 23 }, (_, index) => {
    const id = 'fixture/team-' + index;
    return {
      ...sample, id, is_hub: index === 0, state: null,
      agents: sample.agents.slice(0, index < 7 ? 7 : 6).map((agent) => ({
        ...agent, id: id + '/' + agent.role, state: null, wrote_at: null, tasks: [],
      })),
    };
  });
  const snapshot = {
    ...seed, projects: [{ ...project, teams }],
    problems: [{ project: null, what: 'Live state is still being read.' }],
  };
  const world = createWorld(snapshot, { quality: 'full', castFactory: await loadCast('full'), reducedMotion: true });
  try {
    const agents = teams.flatMap((team) => team.agents);
    assert.equal(agents.length, 145);
    assert.equal(world.heroSeats.size, 23);
    for (const { id } of teams) assert.ok(world.team(id), 'the startup island is visible');
    for (const { id, kind } of agents) {
      if (kind === 'lead') assert.ok(hasDetailedFigure(world.agent(id).figure), 'the startup lead is detailed');
      else assert.equal(world.agent(id), undefined, 'the worker waits for live state');
    }

    world.setSnapshot({
      ...snapshot, problems: [],
      projects: [{ ...project, teams: teams.map((team) => ({
        ...team, state: 'running', agents: team.agents.map((agent) => ({ ...agent, state: 'running' })),
      })) }],
    });
    assert.equal(world.heroSeats.size, 145);
    for (const { id } of agents) assert.ok(hasDetailedFigure(world.agent(id).figure), 'the live seat is detailed');
  } finally {
    world.dispose();
  }
});
