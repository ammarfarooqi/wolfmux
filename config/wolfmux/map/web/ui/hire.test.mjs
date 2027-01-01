import assert from 'node:assert/strict';
import { test } from 'node:test';
import { createHireView, roleProblem, terminalCommand } from './hire.mjs';

class Element {
  constructor(tag, doc) {
    Object.assign(this, { tag, doc, children: [], textContent: '', className: '', value: '', checked: false,
      hidden: false, disabled: false, open: false, attributes: {}, listeners: {}, parent: null, isConnected: false });
  }
  append(...nodes) { for (const n of nodes) { n.parent = this; n.isConnected = true; this.children.push(n); } }
  replaceChildren(...nodes) { this.children = []; this.append(...nodes); }
  set innerHTML(_v) { throw new Error('plain text only'); }
  setAttribute(k, v) { this.attributes[k] = String(v); }
  addEventListener(type, fn) { (this.listeners[type] ||= []).push(fn); }
  emit(type) { for (const fn of this.listeners[type] || []) fn({ preventDefault() {}, stopPropagation() {} }); }
  focus() { this.doc.activeElement = this; }
  showModal() { this.open = true; }
  close() { this.open = false; this.emit('close'); }
  remove() { this.parent.children = this.parent.children.filter((c) => c !== this); }
  all() { return [this, ...this.children.flatMap((c) => c.all())]; }
}
function page() {
  const doc = { activeElement: null };
  doc.createElement = (tag) => new Element(tag, doc);
  doc.body = new Element('body', doc);
  return doc;
}

const DATA = {
  models: [{ key: 'sol', id: 's', label: 'Sol' }, { key: 'opus', id: 'o', label: 'Opus <5>' }],
  routes: [{ class: 'code', model: 'sol', reason: 'Code goes to sol.' }, { class: 'review', model: 'opus', reason: 'Review goes to opus.' },
    { class: 'design', model: '', reason: 'No design model.' }],
  roles: ['lead', 'kit'], permission: 'skip', lead_running: true,
  templates: [{ kind: 'builder', class: 'code', label: 'Builder', text: 'Build it.' },
    { kind: 'reviewer', class: 'review', label: 'Reviewer', text: 'Review it.' },
    { kind: 'designer', class: 'design', label: 'Designer', text: 'Design it.' }],
};

const tick = () => new Promise((done) => setImmediate(done));
async function open({ data = DATA, canAct = true, word = 'done', request } = {}) {
  const doc = page();
  const sent = [];
  const actor = { canAct: () => canAct, act: async (message) => { sent.push(message); return word; } };
  createHireView({ request: request || (async () => data), actor: async () => actor, doc })
    .open('proj-abc123', 'garden');
  await tick(); await tick();
  const all = () => doc.body.all();
  const field = (name) => all().find((n) => n.attributes['data-field'] === name);
  const set = (name, value, type = 'input') => { field(name).value = value; field(name).emit(type); };
  const button = (label) => all().find((n) => n.tag === 'button' && n.textContent === label);
  const text = () => all().map((n) => (n.hidden ? '' : n.textContent)).join('\n');
  return { doc, sent, field, set, button, text };
}

test('picking a template fills the briefing and the routing default with its reason', async () => {
  const view = await open();
  assert.equal(view.field('briefing').value, 'Build it.');
  assert.equal(view.field('model').value, 'sol');
  view.set('template', 'reviewer', 'change');
  assert.equal(view.field('briefing').value, 'Review it.');
  assert.equal(view.field('model').value, 'opus');
  assert.match(view.text(), /Review goes to opus\./);
  assert.match(view.text(), /without asking/);
});

test('a briefing or model the person changed is not overwritten', async () => {
  const view = await open();
  view.set('briefing', 'My own words.');
  view.set('model', 'opus', 'change');
  view.set('template', 'reviewer', 'change');
  assert.equal(view.field('briefing').value, 'My own words.');
  assert.equal(view.field('model').value, 'opus');
  view.set('model', 'sol', 'change');
  assert.match(view.text(), /You chose it/);
});

test('no default model: the reason is shown and nothing is preselected', async () => {
  const view = await open();
  view.set('template', 'designer', 'change');
  assert.equal(view.field('model').value, '');
  assert.match(view.text(), /No design model\./);
});

test('the wish carries exactly the form, with the first task only when asked', async () => {
  const view = await open();
  view.set('role', 'mason');
  view.set('about', 'Lays the stones');
  view.button('Add agent').emit('click');
  await tick(); await tick();
  assert.deepEqual(view.sent, [{ act: 'agent-hire', project: 'proj-abc123', team: 'garden',
    wish: { role: 'mason', model: 'sol', about: 'Lays the stones', briefing: 'Build it.' } }]);
});

test('with a first task', async () => {
  const view = await open();
  view.set('role', 'mason');
  view.set('about', 'Lays the stones');
  view.field('hasTask').checked = true;
  view.field('hasTask').emit('change');
  view.set('taskTitle', 'Wall');
  view.set('taskText', 'Build the wall.');
  view.button('Add agent').emit('click');
  await tick();
  assert.deepEqual(view.sent[0].wish.task, { title: 'Wall', text: 'Build the wall.' });
});

test('a taken name or a missing field is said and nothing is sent', async () => {
  const view = await open();
  for (const [role, about] of [['kit', 'x'], ['Bad Name', 'x'], ['mason', ''], ['', 'x']]) {
    view.set('role', role);
    view.set('about', about);
    view.button('Add agent').emit('click');
    await tick();
  }
  assert.equal(view.sent.length, 0);
  assert.equal(roleProblem('kit', DATA.roles), 'kit is already on record in this team, running or stopped.');
});

test('outside the Mac app there is no button that acts, only the command', async () => {
  const view = await open({ canAct: false });
  view.set('role', 'mason');
  view.set('about', "Lays Bo's stones");
  assert.equal(view.button('Add agent'), undefined);
  assert.match(view.text(), /teamctl --team 'garden' spawn mason 'sol' --about 'Lays Bo'\\''s stones'/);
  assert.equal(terminalCommand('garden', '', 'sol', ''), "teamctl --team 'garden' spawn ROLE 'sol'");
  assert.equal(terminalCommand('a;b', 'x', "m'$(id)", ''), "teamctl --team 'a;b' spawn x 'm'\\''$(id)'");
});

test('no running lead: said, and no button', async () => {
  const view = await open({ data: { ...DATA, lead_running: false } });
  assert.match(view.text(), /lead is not running/);
  assert.equal(view.button('Add agent'), undefined);
});

test('a read that fails says not known', async () => {
  const view = await open({ request: async () => { throw new Error('502'); } });
  assert.match(view.text(), /could not be read/);
  assert.equal(view.button('Add agent'), undefined);
});

test('each word of the act is told as it is, never as success when unknown', async () => {
  for (const [word, expected] of [['done', /is running/], ['partly', /only partly/], ['unknown', /not known/],
    ['refused', /refused/], ['cancelled', /Nothing was started/], ['off', /not switched on/]]) {
    const view = await open({ word });
    view.set('role', 'mason');
    view.set('about', 'x');
    view.button('Add agent').emit('click');
    await tick(); await tick();
    assert.match(view.text(), expected, word);
  }
});
