import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createMonitorView } from './monitor-view.mjs';

function harness() {
  let focused = null;
  class Element {
    constructor(tag) { this.tag = tag; this.children = []; this.attributes = new Map(); this.listeners = new Map(); this.value = ''; this.checked = false; }
    set textContent(value) { this.text = value; this.children = []; }
    get textContent() { return this.text ?? this.children.map((child) => child.textContent).join(''); }
    set innerHTML(value) { throw new Error('Unexpected HTML: ' + value); }
    append(...children) { this.children.push(...children); }
    replaceChildren(...children) { this.children = children; }
    setAttribute(key, value) { this.attributes.set(key, value); }
    addEventListener(key, callback) { this.listeners.set(key, callback); }
    contains(node) { return this === node || this.children.some((child) => child.contains?.(node)); }
    focus() { focused = this; }
    showModal() { this.open = true; }
    close() { this.open = false; this.fire('close'); }
    fire(type) { this.listeners.get(type)?.({ preventDefault() {} }); }
  }
  const doc = { createElement: (tag) => new Element(tag), get activeElement() { return focused; } };
  const all = (node) => [node, ...node.children.flatMap(all)];
  const find = (node, test) => all(node).find(test);
  const cls = (node, name) => all(node).filter((item) => item.className?.split(' ').includes(name));
  return { doc, all, find, cls };
}

const agent = (role, over = {}) => ({
  id: 'p/alpha/' + role, role, kind: 'worker', state: 'running', model: 'sonnet', engine: 'claude', model_label: 'Sonnet 5.6',
  branch: 'ai/x', context_percent: 20, context_text: '20k/100k 20%', cpu_percent: 2.5, rss_kb: 204800,
  wrote_at: new Date(Date.now() - 120000).toISOString(), tasks: [], approval: null, doing: null, ...over,
});
const snapshot = (agents, extra = {}) => ({ at: new Date(Date.now() - 40000).toISOString(),
  projects: [{ id: 'p', teams: [{ id: 'p/alpha', name: 'alpha', agents }] }], ...extra });

function open(value) {
  const ui = harness();
  const view = createMonitorView(ui.doc);
  view.setSnapshot(value);
  view.button.fire('click');
  return { ...ui, view, dialog: view.dialog, rows: () => ui.cls(view.dialog, 'mon-row') };
}

test('opening shows a row per agent, worst first, with the age of the reading', () => {
  const ui = open(snapshot([agent('fine'), agent('dead', { state: 'stopped', tasks: [{ id: 't4', status: 'open', title: 'Ship' }] })]));
  assert.equal(ui.dialog.open, true);
  assert.deepEqual(ui.rows().map((row) => ui.cls(row, 'mon-name')[0].textContent), ['fine', 'dead']);
  const group = ui.cls(ui.dialog, 'mon-group')[0];
  assert.match(group.textContent, /Stopped with open work \(1\).*dead.*t4 Ship/s);
  assert.doesNotMatch(group.textContent, /Not known/);
  const jump = ui.cls(ui.dialog, 'mon-jump')[0];
  assert.match(jump.textContent, /Stopped with open work: 1/);
  jump.fire('click');
  assert.equal(group.open, true);
  assert.match(ui.dialog.textContent, /Read 4\d s ago/);
});

test('store text is shown as text, and unknown values say so', () => {
  const ui = open(snapshot([agent('<img>', { context_percent: null, context_text: null, cpu_percent: null,
    rss_kb: null, wrote_at: null, state: null, about: '<script>x</script>' })]));
  assert.match(ui.rows()[0].textContent, /<img>/);
  assert.match(ui.rows()[0].textContent, /State not known/);
  assert.match(ui.rows()[0].textContent, /Context Not known/);
  assert.doesNotMatch(ui.dialog.textContent, /idle/i);
});

test('choosing a row shows every fact of that agent, and says what cannot be done here', () => {
  const ui = open(snapshot([agent('build', { doing: { text: 'Running tests', at: null },
    tasks: [{ id: 't1', status: 'in_progress', title: 'Build' }] })]));
  ui.rows()[0].fire('click');
  const detail = ui.cls(ui.dialog, 'mon-detail')[0].textContent;
  for (const fact of ['alpha', 'Sonnet 5.6', 'claude', '20% full', '20k of 100k tokens', '2.5%', '200 MB', '2 min ago',
    'ai/x', 't1 Build', 'Running tests', 'Settings', 'Restart']) assert.match(detail, new RegExp(fact.replace('.', '\\.')), fact);
});

test('a new reading redraws without losing the chosen agent or the keyboard place', () => {
  const ui = open(snapshot([agent('a'), agent('b')]));
  ui.rows()[1].fire('click');
  ui.rows()[1].focus();
  ui.view.setSnapshot(snapshot([agent('a'), agent('b', { context_percent: 99 })]));
  assert.equal(ui.cls(ui.rows()[0], 'mon-name')[0].textContent, 'b');
  assert.equal(ui.doc.activeElement, ui.rows()[0]);
  assert.match(ui.cls(ui.dialog, 'mon-detail')[0].textContent, /99% full/);
});

test('other stopped agents show only behind the switch, and search narrows', () => {
  const ui = open(snapshot([agent('a'), agent('b', { state: 'stopped' })]));
  assert.equal(ui.rows().length, 1);
  assert.match(ui.dialog.textContent, /1 of 1 running agents/);
  assert.match(ui.dialog.textContent, /Show other stopped agents \(1\)/);
  const other = ui.find(ui.dialog, (node) => node.attributes.get('role') === 'switch');
  other.checked = true;
  other.fire('change');
  assert.equal(ui.rows().length, 2);
  const search = ui.find(ui.dialog, (node) => node.attributes.get('aria-label') === 'Search agents');
  search.value = 'nothing';
  search.fire('input');
  assert.equal(ui.rows().length, 0);
  assert.match(ui.dialog.textContent, /No agent matches/);
});

test('a lost connection or a failed dashboard is said, and closing returns the focus', () => {
  const ui = open(snapshot([agent('a')], { problems: [{ project: null, what: 'Dashboard command timed out after 120 s' }] }));
  assert.match(ui.dialog.textContent, /Dashboard command timed out/);
  ui.view.setConnection('lost');
  assert.match(ui.dialog.textContent, /Connection lost/);
  ui.dialog.close();
  assert.equal(ui.doc.activeElement, ui.view.button);
});

test('the 5 second timer stops while the page is hidden and starts again when it is seen', () => {
  const ui = harness();
  let running = 0;
  const heard = new Map();
  Object.assign(ui.doc, { hidden: false, addEventListener: (key, callback) => heard.set(key, callback),
    defaultView: { setInterval: () => { running += 1; return running; }, clearInterval: () => { running = 0; } } });
  const view = createMonitorView(ui.doc);
  view.setSnapshot(snapshot([agent('dev')]));
  view.button.fire('click');
  assert.equal(running, 1);
  ui.doc.hidden = true;
  heard.get('visibilitychange')();
  assert.equal(running, 0);
  ui.doc.hidden = false;
  heard.get('visibilitychange')();
  assert.equal(running, 1);
  view.dialog.close();
  assert.equal(running, 0);
  heard.get('visibilitychange')();
  assert.equal(running, 0);
});

test('a redraw keeps the nodes of the detail pane and changes only what changed', () => {
  const ui = open(snapshot([agent('dev')]));
  ui.rows()[0].fire('click');
  const heading = ui.find(ui.view.dialog, (node) => node.tag === 'h3');
  ui.view.setSnapshot(snapshot([agent('dev', { context_percent: 55 })]));
  assert.equal(ui.find(ui.view.dialog, (node) => node.tag === 'h3'), heading);
  assert.match(ui.view.dialog.textContent, /55% full/);
});
