import test from 'node:test';
import assert from 'node:assert/strict';
import { minimalModel } from './minimal-model.mjs';

const at = '2027-01-01T12:00:00+00:00';
const agent = (changes) => ({
  id: 'p/one/dev', role: 'dev', kind: 'worker', state: 'running', wrote_at: '2027-01-01T11:59:30+00:00',
  context_percent: 40, tasks: [], approval: null, ...changes,
});
const snapshot = (agents, team = {}) => ({
  at, projects: [{ id: 'p', teams: [{ id: 'p/one', name: 'one', state: 'running', counts: {}, agents, ...team }] }],
});

test('a team shows its agents with their work, last write and context', () => {
  const task = { id: 't1', status: 'in_progress', title: 'Fix the bridge' };
  const [team] = minimalModel(snapshot([agent({ tasks: [task] })], { counts: { blocked: 2, review: 1 } }));
  assert.equal(team.name, 'one');
  assert.deepEqual(team.notes, ['2 blocked', '1 in review']);
  const [row] = team.agents;
  assert.equal(row.task, 'Fix the bridge');
  assert.equal(row.signal, 'working');
  assert.match(row.label, /^Working: wrote /);
  assert.equal(row.context, 40);
});

test('what is not known says so and is never called idle', () => {
  const [team] = minimalModel(snapshot([agent({ wrote_at: null, context_percent: null, state: null })], { state: null }));
  const [row] = team.agents;
  assert.equal(team.state, 'Live state not known');
  assert.equal(row.label, 'State not known yet');
  assert.equal(row.context, null);
  assert.doesNotMatch(JSON.stringify(team), /idle/i);
});

test('stopped agents are counted and not listed, and a stopped team comes last', () => {
  const data = snapshot([agent(), agent({ id: 'p/one/old', state: 'stopped' })]);
  data.projects[0].teams.unshift({ id: 'p/zz', name: 'zz', state: 'stopped', counts: {}, agents: [] });
  const teams = minimalModel(data);
  assert.deepEqual(teams.map(({ id }) => id), ['p/one', 'p/zz']);
  assert.equal(teams[0].agents.length, 1);
  assert.equal(teams[0].stopped, 1);
});

test('a waiting approval is named in words', () => {
  const [team] = minimalModel(snapshot([agent({ approval: { tool: 'x' } })]));
  assert.equal(team.agents[0].waits, 'Approval pending');
});

test('no open task is said only when the tasks of the team were read', () => {
  const [unread] = minimalModel(snapshot([agent()], { counts: { in_progress: null } }));
  assert.equal(unread.agents[0].task, 'Task not known');
  const [read] = minimalModel(snapshot([agent()], { counts: { in_progress: 0 } }));
  assert.equal(read.agents[0].task, 'No open task');
});

test('who waits on a person comes first, then who works, and the asleep last', () => {
  const ago = (seconds) => new Date(Date.parse(at) - seconds * 1000).toISOString();
  const data = snapshot([
    agent({ id: 'p/one/a', wrote_at: ago(9000) }), agent({ id: 'p/one/b', wrote_at: ago(300) }),
    agent({ id: 'p/one/c', wrote_at: ago(5) }), agent({ id: 'p/one/d', wrote_at: ago(9000) }),
  ]);
  data.trouble = [{ kind: 'human_ask', agent: 'p/one/d' }];
  const [team] = minimalModel(data);
  assert.deepEqual(team.agents.map(({ id }) => id), ['p/one/d', 'p/one/c', 'p/one/b', 'p/one/a']);
  assert.equal(team.agents[0].person, true);
  assert.equal(team.agents[0].waits, 'Waits for your answer');
  assert.deepEqual(team.agents.map(({ brief }) => brief), [false, false, false, true]);
});

test('a project is shown by its name, without the store suffix', () => {
  const data = snapshot([agent()]);
  data.projects[0].id = 'home-4e7270';
  assert.equal(minimalModel(data)[0].project, 'home');
  data.projects[0].name = 'Wolfmux';
  assert.equal(minimalModel(data)[0].project, 'Wolfmux');
});
