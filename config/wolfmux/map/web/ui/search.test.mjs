import assert from 'node:assert/strict';
import { afterEach, beforeEach, mock, test } from 'node:test';
import { createSearchView } from './search.mjs';

class Element {
  constructor(tag) {
    this.tag = tag;
    this.children = [];
    this.attributes = {};
    this.listeners = {};
    this.textContent = '';
    this.value = '';
    this.hidden = false;
    this.open = false;
    this.focused = false;
  }
  append(...nodes) { this.children.push(...nodes); }
  replaceChildren(...nodes) { this.children = nodes; }
  set innerHTML(_input) { throw new Error('Search results must be plain text'); }
  setAttribute(name, value) { this.attributes[name] = String(value); }
  addEventListener(type, listener) { this.listeners[type] = listener; }
  fire(type, event = {}) { this.listeners[type]?.({ preventDefault() {}, stopPropagation() {}, ...event }); }
  showModal() { this.open = true; }
  close() { this.open = false; }
  focus() { this.focused = true; }
  get text() { return this.textContent + this.children.map((child) => child.text ?? child).join(''); }
  find(className) {
    if ((this.className ?? '').split(' ').includes(className)) return this;
    for (const child of this.children) {
      const found = child.find?.(className);
      if (found) return found;
    }
    return null;
  }
}

const result = {
  id: 'task:shop-abc123:t7', kind: 'task', project: 'shop-abc123', ref: 't7', title: 'Fix <b>lane</b>',
  snippet: [['the ', false], ['lane', true], [' is gone', false]], at: '2027-01-01T09:00:00Z',
  who: 'web.coder', team: 'web', status: 'closed',
};
const found = {
  results: [result], total: 1, counts: { task: 1 }, unread: [], projects: ['shop-abc123'],
  read_at: '2027-01-01T10:00:00Z',
};

function fixture(options = {}) {
  const calls = [];
  const teams = [];
  const doc = { createElement: (tag) => new Element(tag) };
  const view = createSearchView(
    (query, signal) => new Promise((resolve, reject) => calls.push({ query, signal, resolve, reject })),
    { doc, onTeam: (...target) => teams.push(target), hasTeam: (project, team) => team === 'web', ...options },
  );
  const part = (name) => view.dialog.find(`map-search-${name}`);
  const type = (value) => {
    part('input').value = value;
    part('input').fire('input');
    mock.timers.tick(300);
  };
  return { view, calls, teams, part, type };
}

async function settle() {
  for (let turn = 0; turn < 4; turn += 1) await Promise.resolve();
}

beforeEach(() => mock.timers.enable({ apis: ['setTimeout'] }));
afterEach(() => mock.timers.reset());

test('a single search offers Map jumps alongside shared records', async () => {
  const jumps = [];
  const { view, calls, part, type } = fixture({
    getProjects: () => [{ id: 'shop-abc123', teams: [{ id: 'shop/web', name: 'web', agents: [
      { id: 'shop/web/lane', role: 'lane', state: 'running' },
      { id: 'shop/web/other', role: 'other', state: 'stopped' },
    ] }] }],
    onJump: (target) => jumps.push(target),
  });
  view.button.fire('click');
  assert.equal(part('local-results').children.length, 1);
  type('lane');
  calls[0].resolve(found);
  await settle();
  const local = part('local-results').children;
  assert.equal(local.length, 2);
  assert.match(local[1].text, /laneweb · shop/);
  assert.match(part('results').text, /Fix <b>lane<\/b>/);
  local[1].find('map-search-jump').fire('click');
  assert.deepEqual(jumps, [{ agent: 'shop/web/lane' }]);
  assert.equal(view.dialog.open, false);
  view.button.fire('click');
  local[0].find('map-search-jump').fire('click');
  assert.deepEqual(jumps[1], { team: 'shop/web' });
});

test('the button opens the sheet, and typing asks once after a pause', () => {
  const { view, calls, part } = fixture();
  view.button.fire('click');
  assert.equal(view.dialog.open, true);
  assert.equal(part('input').focused, true);
  part('input').value = 'la';
  part('input').fire('input');
  mock.timers.tick(100);
  part('input').value = 'lane gone';
  part('input').fire('input');
  mock.timers.tick(300);
  assert.deepEqual(calls.map((call) => call.query), ['q=lane+gone']);
});

test('results say what and where they are, with hits marked in plain text', async () => {
  const { calls, part, type } = fixture();
  type('lane');
  calls[0].resolve(found);
  await settle();
  const row = part('results').children[0];
  assert.match(row.text, /Fix <b>lane<\/b>/);
  assert.match(row.text, /Task t7 · shop · web · closed/);
  assert.equal(row.find('map-search-hit').textContent, 'lane');
  assert.match(part('status').textContent, /^1 result/);
});

test('a result opens in the sheet and can show its team', async () => {
  const { view, calls, teams, part, type } = fixture();
  view.button.fire('click');
  type('lane');
  calls[0].resolve(found);
  await settle();
  part('results').children[0].find('map-search-result').fire('click');
  assert.equal(calls[1].query, 'open=task%3Ashop-abc123%3At7');
  calls[1].resolve({ ...result, text: 'first line\n<script>' });
  await settle();
  assert.equal(part('body').textContent, 'first line\n<script>');
  part('team').fire('click');
  assert.equal(view.dialog.open, false);
  assert.deepEqual(teams, [['shop-abc123', 'web']]);
});

test('an older answer never replaces a newer one', async () => {
  const { calls, part, type } = fixture();
  type('one');
  type('two');
  assert.equal(calls[0].signal.aborted, true);
  calls[1].resolve(found);
  calls[0].resolve({ ...found, results: [], total: 0 });
  await settle();
  assert.equal(part('results').children.length, 1);
});

test('no match, a failure and unread stores are said in words', async () => {
  const { calls, part, type } = fixture();
  type('nothing');
  calls[0].resolve({ ...found, results: [], total: 0, counts: {}, unread: ['bad-abc123'] });
  await settle();
  assert.match(part('status').textContent, /^No result/);
  assert.match(part('status').textContent, /Could not read bad now/);
  type('again');
  calls[1].reject(new Error('503'));
  await settle();
  assert.match(part('status').textContent, /did not work/);
});

test('a kind filter asks again and says which one is on', async () => {
  const { view, calls, part, type } = fixture();
  type('lane');
  calls[0].resolve(found);
  await settle();
  const tasks = part('kinds').children.find((button) => button.textContent.startsWith('Tasks'));
  assert.equal(tasks.textContent, 'Tasks 1');
  tasks.fire('click');
  assert.equal(calls[1].query, 'q=lane&kind=task');
  assert.equal(tasks.attributes['aria-pressed'], 'true');
  assert.ok(view.dialog);
});

test('a cut file and a project that could not be read are said in words', async () => {
  const { calls, part, type } = fixture();
  type('lane');
  calls[0].resolve({ ...found, results: [{ ...result, cut: true }], unread: ['shop-abc123'] });
  await settle();
  assert.match(part('results').children[0].text, /only its newest part was searched/);
  assert.match(part('status').textContent, /Could not read shop now.*from the last read/);
});
