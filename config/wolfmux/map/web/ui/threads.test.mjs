import assert from 'node:assert/strict';
import { afterEach, beforeEach, mock, test } from 'node:test';
import { ageWords, createMessagesView, listQuery, whoWords } from './threads.mjs';

const START = Date.parse('2027-01-01T12:00:00Z');

class Element {
  constructor(tag, doc) {
    Object.assign(this, { tag, doc, children: [], textContent: '', hidden: false, open: false, value: '' });
    this.dataset = {};
    this.attributes = {};
    this.listeners = {};
  }
  append(...nodes) { this.children.push(...nodes); }
  replaceChildren(...nodes) { this.children = nodes; }
  set innerHTML(_input) { throw new Error('Messages are plain text'); }
  setAttribute(name, value) { this.attributes[name] = value; }
  addEventListener(name, run) { this.listeners[name] = run; }
  focus() { this.doc.activeElement = this; }
  showModal() { this.open = true; }
  close() { this.open = false; this.listeners.close(); }
}

const text = (node) => [node.textContent ?? '', ...node.children.map(text)].join(' ');
const find = (node, name) => node.className === name ? node
  : node.children.map((child) => find(child, name)).find(Boolean);

const listed = {
  you: 'human', more: false, older: [], problems: [{ project: 'old-abc123', what: 'beads' }],
  teams: [{ id: 'alpha-abc123/red', project: 'alpha-abc123', team: 'red' }], agents: [],
  threads: [{
    key: 'alpha-abc123/m1', project: 'alpha-abc123', subject: '<img src=x>', from: 'red.ui', to: 'human',
    at: '2027-01-01T11:55:00Z', count: 2, unread: 2, waiting: true,
  }],
};
const thread = {
  subject: 'Decide', project: 'alpha-abc123', earlier: 0, reply: [{ id: 'id-ui', role: 'red.ui', isLead: false }],
  messages: [
    { from: 'red.ui', to: 'human', at: '2027-01-01T11:50:00Z', subject: 'Decide', body: '<b>Blue?</b>' },
    { from: 'lead', to: 'red.ui', at: '2027-01-01T11:55:00Z', subject: 'Between agents' },
  ],
};

function fixture(read) {
  const doc = { createElement: (tag) => new Element(tag, doc) };
  const followed = [];
  const queries = [];
  const listeners = {};
  doc.addEventListener = (name, run) => { listeners[name] = run; };
  const sent = [];
  const chat = { section: new Element('section', doc), follow: (...args) => followed.push(args), hasUnsentText: () => true };
  const view = createMessagesView(async (query) => {
    queries.push(query);
    return read ? read(query) : query.startsWith('thread=') ? thread : listed;
  }, {
    doc, now: () => Date.now(), requestSend: async (message) => { sent.push(message); return { id: 'm9' }; },
    chatFactory: (_chat, send) => Object.assign(chat, { send }),
  });
  return { view, doc, followed, queries, chat, listeners, sent };
}

async function settle() {
  for (let turn = 0; turn < 12; turn += 1) await Promise.resolve();
}

beforeEach(() => mock.timers.enable({ apis: ['setTimeout', 'Date'], now: START }));
afterEach(() => mock.timers.reset());

test('ages, names and the query are plain', () => {
  assert.equal(ageWords('2027-01-01T11:59:40Z', START), 'just now');
  assert.equal(ageWords('2027-01-01T09:00:00Z', START), '3 h ago');
  assert.equal(ageWords('', START), 'time unknown');
  assert.equal(whoWords('human', 'human'), 'you');
  assert.equal(whoWords('@map', 'human'), 'the Map');
  assert.equal(listQuery({ q: ' a b ', team: '', agent: 'p/lead', unread: true, limit: 100 }),
    'q=a+b&agent=p%2Flead&unread=1&limit=100');
});

test('nothing is read before the view is opened, and the list says what is new in words', async () => {
  const { view, queries } = fixture();
  assert.deepEqual(queries, []);
  view.button.listeners.click();
  await settle();
  const words = text(view.dialog);
  assert.match(words, /<img src=x>/);
  assert.match(words, /Needs your answer/);
  assert.match(words, /2 unread/);
  assert.match(words, /red\.ui to you · 5 min ago · 2 messages/);
  assert.match(words, /old uses the Beads store/);
});

test('a thread shows only the words that the server gave, and writing starts on request', async () => {
  const { view, followed, chat } = fixture();
  view.button.listeners.click();
  await settle();
  find(view.dialog, 'wm-threads-row').listeners.click();
  await settle();
  const words = text(view.dialog);
  assert.match(words, /<b>Blue\?<\/b>/);
  assert.match(words, /only the subject is shown/);
  assert.equal(chat.section.hidden, true);
  assert.equal(followed.filter(([, active]) => active).length, 0);

  find(view.dialog, 'wm-threads-target').listeners.click();
  assert.equal(chat.section.hidden, false);
  assert.deepEqual(followed.at(-1), [thread.reply[0], true]);
  assert.equal(view.hasUnsentText(), true);

  // Another agent joins: the chosen one stays marked.
  thread.reply = [...thread.reply, { id: 'id-db', role: 'red.db', isLead: false }];
  mock.timers.tick(5000);
  await settle();
  assert.deepEqual(find(view.dialog, 'wm-threads-targets').children.map((pick) => pick.attributes['aria-pressed']),
    ['true', 'false']);

  view.dialog.close();
  assert.equal(followed.at(-1)[1], false);
});

test('a closed view stops reading and a failed read keeps what was shown, with its age', async () => {
  let fail = false;
  const { view, queries } = fixture(async () => {
    if (fail) throw new Error('down');
    return listed;
  });
  view.button.listeners.click();
  await settle();
  fail = true;
  mock.timers.tick(5000);
  await settle();
  assert.match(text(view.dialog), /could not be read\. Shown is what was read just now/);
  assert.match(text(view.dialog), /<img src=x>/);

  view.dialog.close();
  const count = queries.length;
  mock.timers.tick(60_000);
  await settle();
  assert.equal(queries.length, count);
});

test('after a send the sheet says so, with the send itself unchanged', async () => {
  const { view, chat, sent } = fixture();
  view.button.listeners.click();
  await settle();
  find(view.dialog, 'wm-threads-row').listeners.click();
  await settle();
  find(view.dialog, 'wm-threads-target').listeners.click();
  const message = { agent: 'id-ui', text: 'Go', id: 'x' };
  assert.deepEqual(await chat.send(message), { id: 'm9' });
  assert.deepEqual(sent, [message]);
  assert.match(text(view.dialog), /Sent to red\.ui\. It is a message of its own/);
});

test('the heading is the subject of the thread, not of the oldest message shown', async () => {
  const { view } = fixture(async (query) => query.startsWith('thread=')
    ? { ...thread, subject: 'First words', earlier: 7 } : listed);
  view.button.listeners.click();
  await settle();
  find(view.dialog, 'wm-threads-row').listeners.click();
  await settle();
  const heading = find(view.dialog, 'wm-threads-view').children.find((node) => node.tag === 'h3');
  assert.equal(heading.textContent, 'First words');
});

test('a chosen team that leaves what is read stays chosen and in the list', async () => {
  let teams = listed.teams;
  const { view, queries } = fixture(async () => ({ ...listed, teams }));
  view.button.listeners.click();
  await settle();
  const [, select] = find(view.dialog, 'wm-threads-filters').children;
  select.value = 'alpha-abc123/red';
  select.listeners.change();
  await settle();
  teams = [];
  mock.timers.tick(5000);
  await settle();
  assert.equal(select.value, 'alpha-abc123/red');
  assert.deepEqual(select.children.map((option) => option.value), ['', 'alpha-abc123/red']);
  assert.match(text(select), /alpha · red/);
  assert.match(queries.at(-1), /team=alpha-abc123%2Fred/);
});

test('a hidden tab reads nothing', async () => {
  const { view, doc, queries, listeners } = fixture();
  view.button.listeners.click();
  await settle();
  doc.hidden = true;
  listeners.visibilitychange();
  const count = queries.length;
  mock.timers.tick(60_000);
  await settle();
  assert.equal(queries.length, count);
  doc.hidden = false;
  listeners.visibilitychange();
  await settle();
  assert.equal(queries.length, count + 1);
});

test('a search runs on typing, not with every poll, while the open thread is still read', async () => {
  const { view, queries } = fixture();
  view.button.listeners.click();
  await settle();
  const [search] = find(view.dialog, 'wm-threads-filters').children;
  search.value = 'blue';
  search.listeners.input();
  mock.timers.tick(250);
  await settle();
  find(view.dialog, 'wm-threads-row').listeners.click();
  await settle();
  mock.timers.tick(5000);
  await settle();
  mock.timers.tick(5000);
  await settle();
  assert.equal(queries.filter((query) => query === 'q=blue').length, 1);
  assert.ok(queries.filter((query) => query.startsWith('thread=')).length >= 3);
  assert.match(text(view.dialog), /Searched just now/);
});
