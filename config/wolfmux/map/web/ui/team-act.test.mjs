import assert from 'node:assert/strict';
import { beforeEach, test } from 'node:test';
import { openNewTeam, wrongEntries } from './team-new.mjs';
import { openEndTeam, whoStops } from './team-end.mjs';

class Element {
  constructor(tag, doc) {
    Object.assign(this, { tag, doc, children: [], textContent: '', className: '', disabled: false, value: '',
      open: false, attributes: {}, listeners: {}, parent: null, isConnected: false });
  }
  append(...nodes) { for (const n of nodes) { n.parent = this; n.isConnected = true; this.children.push(n); } }
  replaceChildren(...nodes) { this.children = []; this.append(...nodes); }
  set innerHTML(_value) { throw new Error('Only plain text'); }
  setAttribute(k, v) { this.attributes[k] = String(v); }
  addEventListener(type, fn) { (this.listeners[type] ||= []).push(fn); }
  emit(type, event = {}) { for (const fn of this.listeners[type] || []) fn(event); }
  focus() { this.doc.activeElement = this; }
  showModal() { this.open = true; }
  close() { if (!this.open) return; this.open = false; this.emit('close'); }
  remove() { this.parent.children = this.parent.children.filter((c) => c !== this); this.isConnected = false; }
  all() { return [this, ...this.children.flatMap((c) => c.all())]; }
}

const OPTIONS = {
  projects: [{ id: 'shop-1', name: 'shop' }, { id: 'site-2', name: '<b>site</b>' }],
  models: [{ key: 'opus', name: 'Opus 5.6' }, { key: 'haiku', name: 'Haiku 5.5' }], default: 'opus',
};
let doc;
let asked;
beforeEach(() => {
  asked = [];
  doc = { activeElement: null };
  doc.createElement = (tag) => new Element(tag, doc);
  doc.body = new Element('body', doc);
});
const all = () => doc.body.all();
const button = (label) => all().find((n) => n.tag === 'button' && n.textContent === label);
const byId = (id) => all().find((n) => n.id === id);
const text = () => all().map((n) => n.textContent).join('\n');
const sheetError = () => all().find((n) => n.className === 'wm-sheet-error').textContent;
const settled = () => new Promise((resolve) => { setImmediate(resolve); });
const answers = (word) => async (wish) => { asked.push(wish); if (word instanceof Error) throw word; return word; };

async function form(word = 'done', options = OPTIONS, more = {}) {
  await openNewTeam({ requestOptions: async () => options, act: answers(word), document: doc,
    teamNames: (id) => (id === 'shop-1' ? ['web'] : []), ...more });
}
function fill(name = 'garden', purpose = 'Check every link.', project = 'shop-1') {
  if (byId('wm-team-project')) byId('wm-team-project').value = project;
  byId('wm-team-name').value = name;
  byId('wm-team-purpose').value = purpose;
}
async function press(label) { button(label).emit('click'); await settled(); }

test('entries that teamctl would refuse are named by field', () => {
  const good = { project: 'p', name: 'garden-2', purpose: 'Work.' };
  assert.deepEqual(wrongEntries(good), {});
  for (const name of ['', 'Garden', '-a', 'a-', 'a b', '../x', 'a'.repeat(51), 'cto', 'web']) {
    assert.deepEqual(Object.keys(wrongEntries({ ...good, name }, ['web'])), ['name'], name);
  }
  assert.deepEqual(wrongEntries({ ...good, name: 'a'.repeat(50) }), {});
  assert.deepEqual(Object.keys(wrongEntries({ ...good, purpose: '' })), ['purpose']);
  assert.deepEqual(Object.keys(wrongEntries({ ...good, purpose: 'x'.repeat(4001) })), ['purpose']);
  assert.deepEqual(Object.keys(wrongEntries({ ...good, project: '' })), ['project']);
  assert.deepEqual(wrongEntries({ ...good, project: null }), {});
});

test('a wrong form asks nothing, marks the field and goes to it', async () => {
  await form();
  fill('web', '');
  await press('Start team');
  assert.deepEqual(asked, []);
  assert.equal(byId('wm-team-name').attributes['aria-invalid'], 'true');
  assert.match(byId('wm-team-name-hint').textContent, /already has a team/);
  assert.match(byId('wm-team-purpose-hint').textContent, /one sentence/);
  assert.equal(doc.activeElement, byId('wm-team-name'));
  byId('wm-team-name').emit('input');
  assert.equal(byId('wm-team-name').attributes['aria-invalid'], 'false');
  assert.equal(byId('wm-team-purpose').attributes['aria-invalid'], 'true');
});

test('a good form sends the four values and nothing else', async () => {
  await form();
  fill(' garden ', ' Check "it".\nThen stop. ');
  await press('Start team');
  assert.deepEqual(asked, [{ act: 'team-found', project: 'shop-1', team: 'garden',
    wish: { purpose: 'Check "it".\nThen stop.', model: 'opus' } }]);
  assert.match(text(), /garden has started/);
  assert.equal(button('Start team'), undefined);
});

test('one press asks once, and the sheet says where to look', async () => {
  let finish;
  await form('', OPTIONS, { act: (wish) => { asked.push(wish); return new Promise((resolve) => { finish = resolve; }); } });
  fill();
  button('Start team').emit('click');
  button('Start team').emit('click');
  assert.equal(asked.length, 1);
  assert.match(text(), /Look at the Wolfmux window/);
  assert.equal(button('Start team').disabled, true);
  finish('cancelled');
  await settled();
  assert.equal(sheetError(), '');
  assert.equal(byId('wm-team-name').value, 'garden');
  assert.equal(button('Start team').disabled, false);
});

test('every word has its own sentence, and only a clean failure can be tried again', async () => {
  for (const [word, sentence, again] of [
    ['running', /still being started/, false], ['unknown', /not known/, false], [new Error('gone'), /not known/, false],
    ['partly', /half made/, false], ['failed', /no team is left/, true], ['refused', /changed nothing/, true],
    ['busy', /another Touch ID window/, true], ['off', /only in the Mac app/, true], ['odd', /refused/, true],
  ]) {
    await form(word);
    fill();
    await press('Start team');
    assert.match(text(), sentence, String(word));
    assert.equal(Boolean(button('Start team')), again, String(word));
    assert.doesNotMatch(text(), /has started/);
  }
});

test('with no known project the app asks for the folder, and the page names none', async () => {
  await form('done', { ...OPTIONS, projects: [] });
  assert.equal(byId('wm-team-project'), undefined);
  assert.match(text(), /asks for the project’s folder/);
  fill();
  await press('Start team');
  assert.equal(asked[0].project, null);
});

test('options that cannot be read are no empty list', async () => {
  await openNewTeam({ requestOptions: async () => { throw new Error('503'); }, act: answers('done'), document: doc });
  assert.match(sheetError(), /could not be read/);
  assert.ok(button('Try again'));
  assert.equal(button('Start team'), undefined);
});

test('the selected project is chosen first', async () => {
  await form('done', OPTIONS, { project: 'site-2' });
  assert.equal(byId('wm-team-project').value, 'site-2');
  assert.equal(doc.activeElement, byId('wm-team-name'));
});

const end = (word, totals = { known: true, running: 3 }) => openEndTeam({
  act: answers(word), project: 'shop-1', projectName: 'shop', team: 'web', totals, document: doc });

test('ending says how many stop, or that it is not known', () => {
  assert.equal(whoStops({ known: true, running: 1 }), 'This stops 1 agent.');
  assert.equal(whoStops({ known: true, running: 3 }), 'This stops 3 agents.');
  assert.match(whoStops({ known: false, running: 2 }), /not known/);
});

test('ending asks with the team only and keeps the work', async () => {
  end('done');
  assert.match(text(), /All work stays on disk/);
  await press('End team');
  assert.deepEqual(asked, [{ act: 'team-end', project: 'shop-1', team: 'web', wish: {} }]);
  assert.match(text(), /web is ended/);
  assert.equal(button('End team'), undefined);
});

test('an ending that is not proven is not called ended', async () => {
  for (const [word, sentence] of [['partly', /may still run/], ['failed', /was not ended/], ['refused', /changed nothing/],
    ['unknown', /not known/], ['running', /still being ended/]]) {
    end(word);
    await press('End team');
    assert.match(text(), sentence, word);
    assert.doesNotMatch(text(), /is ended/, word);
  }
});
