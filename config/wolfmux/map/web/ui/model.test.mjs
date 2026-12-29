// Run with node --test config/wolfmux/map/web/ui/model.test.mjs. Uses generated data only.
import assert from 'node:assert/strict';
import test from 'node:test';

import { ageText, groupDirectory, hasTeamData, mergeEvents, snapshotAge, sortTasks, sortTrouble, timeSince } from './model.mjs';

const NOW = '2026-12-29T09:30:00.000Z';
const BEFORE = '2026-12-29T09:27:30.000Z';
const now = Date.parse(NOW);

test('shows unknown, recent, and elapsed times without negative ages', () => {
  assert.equal(ageText(null), 'not known');
  assert.equal(ageText(timeSince('invalid', now)), 'not known');
  assert.equal(ageText(timeSince(NOW, now - 1000)), 'just now');
  assert.equal(ageText(59), '59 s ago');
  assert.equal(ageText(timeSince(BEFORE, now)), '2 min ago');
  assert.equal(ageText(3600), '1 hr ago');
  assert.equal(ageText(86400), '1 d ago');
});

test('data age uses server age when the browser clock is behind', () => {
  assert.equal(snapshotAge({ at: BEFORE, stale_seconds: 10 }, now, now + 5000), 155);
  assert.equal(snapshotAge({ at: NOW, stale_seconds: 20 }, now - 7000, now), 27);
  assert.equal(snapshotAge({ at: null, stale_seconds: null }, now, now), null);
});

test('distinguishes an empty dashboard from an unavailable sample', () => {
  const problems = [{ project: null, what: 'Dashboard sampling' }];
  assert.equal(hasTeamData(undefined), false);
  assert.equal(hasTeamData({ projects: [{ teams: [] }], problems }), false);
  assert.equal(hasTeamData({ projects: [], problems: [] }), true);
  assert.equal(hasTeamData({ projects: [{ teams: [{}] }], problems }), true);
});

test('puts the active hub first, separates stopped agents, and searches both groups', () => {
  const team = (name, agents, is_hub = false) => ({ name, id: 'p/' + name, agents, is_hub });
  const agent = (role, kind, state, model) => ({ role, kind, state, model });
  const projects = [{ root: '/sandbox/demo', teams: [
    team('aardvark', [agent('builder', 'worker', 'stopped')]),
    team('alpha', [agent('worker10', 'worker', 'running'), agent('worker2', 'worker', 'running', 'Sonnet'),
      agent('boss', 'lead', 'running'), agent('reviewer', 'worker', 'stopped')]),
    team('Zulu', [agent('lead', 'lead', 'running')], true),
  ] }];
  const grouped = groupDirectory(projects);
  assert.deepEqual(grouped.map(({ team, active }) => [team.name, active]), [
    ['Zulu', true], ['alpha', true], ['aardvark', false],
  ]);
  assert.deepEqual(grouped[1].running.map(({ role }) => role), ['boss', 'worker2', 'worker10']);
  assert.deepEqual(grouped[1].stopped.map(({ role }) => role), ['reviewer']);
  assert.deepEqual(groupDirectory(projects, ' ALPHA sonnet ')[0].running.map(({ role }) => role), ['worker2']);
  assert.equal(groupDirectory(projects, 'builder')[0].stopped[0].role, 'builder');
  assert.equal(groupDirectory(projects, 'reviewer')[0].active, true);
  assert.equal(groupDirectory(projects, 'missing').length, 0);
});

test('merges event batches newest first, deduplicates, and enforces the cap', () => {
  const old = { key: 'm1', at: BEFORE };
  const event = { key: 'm2', at: NOW, subject: 'New subject' };
  const last = { key: 'm3', at: NOW };
  assert.deepEqual(mergeEvents([old, { ...event, subject: 'Old subject' }], [event, last], 2), [last, event]);
  const many = Array.from({ length: 80 }, (_, index) => ({ key: 'm' + index, at: NOW }));
  assert.equal(mergeEvents([], many).length, 40);
});

test('sorts urgent task states and puts oldest known trouble first within a type', () => {
  const tasks = [{ status: 'open' }, { status: 'review' }, { status: 'blocked' }, { status: 'in_progress' }];
  const trouble = [{ kind: 'blocked', since: null }, { kind: 'blocked', since: NOW },
    { kind: 'blocked', since: BEFORE }, { kind: 'lead_down', since: NOW }];
  assert.deepEqual(sortTasks(tasks).map(({ status }) => status), ['blocked', 'review', 'in_progress', 'open']);
  assert.deepEqual(sortTrouble(trouble), [trouble[3], trouble[2], trouble[1], trouble[0]]);
  assert.equal(tasks[0].status, 'open');
});
