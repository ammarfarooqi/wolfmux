import assert from 'node:assert/strict';
import test from 'node:test';
import { createWorkList, reasonIsValid, taskStatus, workCount } from './commands.mjs';

test('reason accepts multiline plain text and counts Unicode code points', () => {
  assert.equal(reasonIsValid('  -First line\nSecond line  '), true);
  assert.equal(reasonIsValid('🟢'.repeat(1000)), true);
  assert.equal(reasonIsValid('🟢'.repeat(1001)), false);
  for (const reason of ['\n  ', '\tUse this', 'line\rnext', 'text\u202E', '\uD800', '\uE000']) {
    assert.equal(reasonIsValid(reason), false);
  }
});

test('What needs me counts questions, approvals and stopped leads in either feed shape', () => {
  const trouble = [{ kind: 'blocked' }, { kind: 'human_ask' }, { kind: 'approval' },
    { kind: 'lead_down' }, { kind: 'human_mail' }];
  assert.equal(workCount({ trouble, blocked: [{}, {}, {}] }), 3);
  assert.equal(workCount({ trouble }), 3);
  assert.equal(workCount({ trouble: [{ kind: 'blocked' }] }), 0);
});

test('an unknown result reads current status from the right project and assignee', () => {
  const first = { id: 'north/default/panel', tasks: [{ id: 't12', status: 'in_progress' }] };
  const second = { id: 'south/default/panel', tasks: [{ id: 't12', status: 'blocked' }] };
  const snapshot = { projects: [
    { teams: [{ agents: [first] }] },
    { teams: [{ agents: [second] }] },
  ], blocked: [{ agent: second.id, task: 't12' }] };
  assert.equal(taskStatus(snapshot, { agent: first.id, task: 't12' }), 'in progress');
  assert.equal(taskStatus(snapshot, { agent: second.id, task: 't12' }), 'blocked');
  assert.equal(taskStatus(snapshot, { agent: first.id, task: 't13' }), 'unknown');
});

function workListDocument(t) {
  function element(tag) {
    const listeners = {};
    return {
      tag, children: [], textContent: '', attrs: {}, dataset: {},
      append(...children) { this.children.push(...children); },
      replaceChildren(...children) { this.children = children; },
      addEventListener(event, callback) { listeners[event] = callback; },
      send(event) { listeners[event](); },
      contains() { return false; },
      querySelector() { return null; },
      setAttribute(name, value) { this.attrs[name] = value; },
      remove() {},
    };
  }
  function find(node, predicate) {
    if (predicate(node)) return node;
    for (const child of node.children) {
      const found = find(child, predicate);
      if (found) return found;
    }
  }
  const doc = Object.getOwnPropertyDescriptor(globalThis, 'document');
  Object.defineProperty(globalThis, 'document', {
    configurable: true, value: { activeElement: null, head: element('head'), createElement: element },
  });
  t.after(() => {
    if (doc) Object.defineProperty(globalThis, 'document', doc);
    else delete globalThis.document;
  });
  return { element, find };
}

const blockedTask = { project: 'north', team: 'north/default', agent: 'north/default/panel',
  task: 't12', since: '2026-12-29T09:30:00Z', title: 'Review the chart', agent_running: false };

test('blocked cards and their unblock controls are inside one initially closed fold', (t) => {
  const { element, find } = workListDocument(t);
  const view = createWorkList({ read: async () => ({ waiting: null, recent: [] }) });
  t.after(() => view.dispose());
  const host = element('main');
  view.mount(host);
  const blocked = [blockedTask];
  view.snapshot({ blocked, trouble: [{ kind: 'blocked' }] });
  const fold = find(host, (node) => node.textContent === 'Waiting on others (1)');
  assert.equal(fold?.attrs['aria-expanded'], 'false');
  assert.ok(find(host, (node) => node.textContent === 'Nothing needs you right now.'));
  const taskGroup = () => find(host, (node) => node.id === fold.attrs['aria-controls']);
  assert.ok(taskGroup().hidden);
  fold.send('click');
  view.snapshot({ blocked, trouble: [{ kind: 'human_ask', subject: 'Which chart?', task: 't12' }] });
  assert.equal(find(host, (node) => node.textContent === fold.textContent).attrs['aria-expanded'], 'true');
  assert.equal(taskGroup().hidden, false);
  assert.ok(find(taskGroup(), (node) => node.textContent === blockedTask.title));
  assert.ok(find(host, (node) => node.textContent === 'Which chart?'));
  const warning = () => find(taskGroup(), (node) => node.textContent.includes('nobody is working on it'));
  assert.equal(warning(), undefined);
  const tick = find(taskGroup(), (node) => node.type === 'checkbox');
  tick.checked = true;
  tick.send('change');
  assert.ok(warning());
});

test('a hung POST aborts, restores polling, and retries with the same list id', async (t) => {
  const { element, find } = workListDocument(t);
  const settle = async () => { for (let turn = 0; turn < 4; turn += 1) await Promise.resolve(); };
  t.mock.timers.enable({ apis: ['setTimeout'] });

  const sent = [];
  const row = { ...blockedTask, agent_running: true };
  let reads = 0;
  let waiting = null;
  const view = createWorkList({
    async read() { reads += 1; return { waiting, recent: [] }; },
    async submit(payload, signal) {
      sent.push({ payload, signal });
      if (sent.length === 1) return new Promise(() => {});
      waiting = { id: payload.id, state: 'waiting', check: '4821',
        items: [{ ...row, ...payload.items[0], state: 'waiting' }] };
      return { list: waiting };
    },
  });
  t.after(() => view.dispose());
  const host = element('main');
  const prepare = () => find(host, (node) => node.tag === 'button' && node.textContent === 'Prepare');
  view.mount(host);
  view.snapshot({ blocked: [row], projects: [], trouble: [] });
  view.afterDrawer(true);
  await settle();

  find(host, (node) => node.textContent === 'Waiting on others (1)').send('click');
  const tick = find(host, (node) => node.type === 'checkbox');
  tick.checked = true;
  tick.send('change');
  const reason = find(host, (node) => node.tag === 'textarea');
  reason.value = 'Use the December chart.';
  reason.send('input');
  prepare().send('click');
  assert.equal(prepare().disabled, true);
  t.mock.timers.tick(9_999);
  assert.equal(sent[0].signal.aborted, false);
  assert.equal(reads, 1);

  t.mock.timers.tick(1);
  await settle();
  assert.equal(sent[0].signal.aborted, true);
  assert.equal(prepare().disabled, false);
  assert.ok(find(host, (node) => node.textContent === 'The map did not answer in time. Try again.'));
  assert.equal(reads, 2);
  t.mock.timers.tick(2500);
  await settle();
  assert.equal(reads, 3);

  prepare().send('click');
  await settle();
  assert.deepEqual(sent[1].payload, sent[0].payload);
  assert.ok(find(host, (node) => node.textContent === 'Check number 4821'));
});
