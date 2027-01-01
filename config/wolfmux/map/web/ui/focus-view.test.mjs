import assert from 'node:assert/strict';
import { test } from 'node:test';
import { focusAgentEvents, focusAgents, focusTask, nextFocusAgent } from './focus-view.mjs';

test('focus lists agents in map order and steps across teams in both directions', () => {
  const agents = focusAgents({ projects: [
    { id: 'one', teams: [
      { id: 'one/a', agents: [{ id: 'one/a/lead' }, { id: 'one/a/review' }] },
      { id: 'one/b', agents: [] },
    ] },
    { id: 'two', teams: [
      { id: 'two/a', agents: [{ id: 'two/a/lead', state: 'stopped' }] },
    ] },
  ] });
  assert.deepEqual([...agents.keys()], ['one/a/lead', 'one/a/review', 'two/a/lead']);
  assert.equal(agents.get('one/a/review').team.id, 'one/a');
  assert.equal(nextFocusAgent(agents, 'one/a/review', 1), 'two/a/lead');
  assert.equal(nextFocusAgent(agents, 'one/a/lead', -1), 'two/a/lead');
  assert.equal(nextFocusAgent(agents, 'two/a/lead', 1), 'one/a/lead');
  assert.equal(nextFocusAgent(agents, 'removed', -1), 'two/a/lead');
  assert.equal(nextFocusAgent(new Map(), 'removed', 1), null);
});

test('focus shows only events associated with the agent, newest first and bounded', () => {
  const incoming = [
    { key: 'a', at: '2026-05-30T05:00:00Z', from: 'bay/guide', to: 'bay/lookout' },
    { key: 'b', at: '2026-05-30T05:30:00Z', by: 'bay/lookout' },
    { key: 'c', at: '2026-05-30T05:45:00Z', by: 'another/lookout' },
    { key: 'd', at: '2026-05-30T04:30:00Z', to: 'bay/lookout' },
  ];
  assert.deepEqual(focusAgentEvents(incoming, 'bay/lookout', 2).map(({ key }) => key), ['b', 'a']);
  assert.deepEqual(focusAgentEvents(incoming, 'bay/guide').map(({ key }) => key), ['a']);
});

test('Focus reports no open tasks only when this agent’s task read succeeded', () => {
  assert.deepEqual(focusTask({ tasks: [], tasks_known: true }), { text: 'No open tasks', at: undefined });
  assert.deepEqual(focusTask({ tasks: [], tasks_known: false }), { text: 'Task not known', at: undefined });
  assert.deepEqual(focusTask({ tasks: [] }), { text: 'Task not known', at: undefined });
});
