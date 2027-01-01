import assert from 'node:assert/strict';
import { test } from 'node:test';
import { activityEntries, activityGroups, activityStatus, currentStep, stepLabel } from './live-activity.mjs';

const at = '2027-01-01T10:00:05Z';
const agent = {id: 'wolf/map/one', role: 'one', state: 'running', doing: {kind: 'testing', text: 'Testing the map', at}};
const team = {id: 'wolf/map', name: 'map', agents: [agent, {...agent, id: 'wolf/map/off', state: 'stopped'}]};
const snapshot = {projects: [{id: 'wolf', teams: [team]}]};
const filters = {team: '', agent: '', kind: ''};

test('timestamped steps preserve what was observed and omit stopped or unknown steps', () => {
  assert.deepEqual(currentStep(agent), agent.doing);
  assert.equal(currentStep({...agent, doing: {...agent.doing, at: 'unknown'}}), null);
  const items = activityEntries(snapshot, [], filters);
  assert.deepEqual(items.map(({kind, agent, at, subject}) => [kind, agent, at, subject]),
    [['step', 'wolf/map/one', '2027-01-01T10:00:05Z', 'Testing the map']]);
});

test('team, agent and kind match both event endpoints and branch associations', () => {
  const events = [
    {key: '1', kind: 'message', what: 'ask', at, from: 'elsewhere', to: agent.id},
    {key: '2', kind: 'git_push', at, agent: agent.id, team: team.id},
    {key: '3', kind: 'task_assigned', at, from: 'wolf/map2/lead'},
  ];
  const select = (extra) => activityEntries(snapshot, events, {...filters, ...extra}).map(({key}) => key);
  assert.deepEqual(select({team: team.id, agent: agent.id, kind: 'question'}), ['1']);
  assert.deepEqual(select({team: team.id, agent: agent.id, kind: 'git_push'}), ['2']);
  assert.deepEqual(select({team: 'wolf/map2', kind: 'task'}), ['3']);
});

test('groups a 40-event burst and leaves the later isolated event easy to find', () => {
  const events = Array.from({length: 40}, (_, index) => ({key: String(index), kind: 'message', at}));
  events.unshift({key: 'isolated', kind: 'message', at: '2027-01-01T10:03:00Z'});
  const groups = activityGroups(events);
  assert.deepEqual(groups.map(({entries}) => entries.map(({key}) => key)), [
    ['isolated'], events.slice(1).map(({key}) => key),
  ]);
});

test('shows the age of the last successful update while disconnected', () => {
  assert.equal(activityStatus('lost', Date.parse(at), Date.parse(at) + 61000),
    'Connection lost · Last update 1 min ago');
  assert.equal(activityStatus('lost', null), 'Connection lost · Last update unknown');
});

test('scene step labels accept an ISO snapshot time and distinguish a last known step', () => {
  assert.equal(stepLabel(agent, '2027-01-01T10:00:12Z'), 'Testing the map · 7 s ago');
  assert.equal(stepLabel(agent, '2027-01-01T10:10:05Z'), 'Last known step · Testing the map · 10 min ago');
});

test('step groups switch from current to last known after ten minutes', () => {
  const entries = activityEntries(snapshot, [], filters);
  assert.equal(activityGroups(entries, Date.parse(at) + 599999)[0].key, 'steps');
  assert.equal(activityGroups(entries, Date.parse(at) + 600000)[0].key, 'last-steps');
});
