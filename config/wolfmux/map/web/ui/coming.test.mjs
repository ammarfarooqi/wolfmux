import assert from 'node:assert/strict';
import { afterEach, beforeEach, mock, test } from 'node:test';
import { createComingView } from './coming.mjs';

const START = new Date(2026, 11, 29, 17, 40).getTime();
const MINUTE = 60_000;
const list = {
  updated: new Date(START).toISOString(),
  items: [
    { title: 'Read <draft> notes', state: 'ready', target: '18:00' },
    { title: 'Cross-project work', state: 'building', target: '19:00' },
    { title: 'New panel layout', state: 'review', target: 'Tomorrow' },
    { title: 'Next pass', state: 'planned', target: 'This week' },
  ],
};

class Element {
  constructor(tag) {
    this.tag = tag;
    this.children = [];
    this.textContent = '';
    this.hidden = false;
    this.open = false;
  }
  append(...nodes) { this.children.push(...nodes); }
  replaceChildren(...nodes) { this.children = nodes; }
  set innerHTML(_input) { throw new Error('The list must use plain text'); }
  setAttribute() {}
  addEventListener() {}
}

function fixture() {
  const calls = [];
  const doc = { createElement: (tag) => new Element(tag) };
  const view = createComingView((signal) => new Promise((resolve, reject) => {
    calls.push({ signal, resolve, reject });
  }), { doc });
  const [summary, items, footer] = view.element.children;
  return { view, calls, count: summary.children[0], items, footer };
}

async function settle() {
  for (let turn = 0; turn < 4; turn += 1) await Promise.resolve();
}

beforeEach(() => mock.timers.enable({ apis: ['setTimeout', 'Date'], now: START }));
afterEach(() => mock.timers.reset());

test('collapsed list shows only the server rows, state labels and update time', async () => {
  const { view, calls, count, items, footer } = fixture();
  assert.equal(view.element.hidden, true);
  view.start();
  assert.equal(calls.length, 1);
  calls[0].resolve(list);
  await settle();
  assert.equal(view.element.hidden, false);
  assert.equal(view.element.open, false);
  assert.equal(count.textContent, '4');
  assert.deepEqual(items.children.map((row) => row.children.map((node) => node.textContent)), [
    ['Read <draft> notes', 'Ready to try', '18:00'],
    ['Cross-project work', 'Being built', '19:00'],
    ['New panel layout', 'In review', 'Tomorrow'],
    ['Next pass', 'Planned', 'This week'],
  ]);
  assert.match(footer.textContent, /^Updated \d{2}:\d{2}$/);
  mock.timers.tick(MINUTE);
  calls[1].resolve({ updated: null, items: [] });
  await settle();
  assert.equal(view.element.hidden, true);
});

test('visible polling keeps the timestamp and states on errors and updates the stale label', async () => {
  const { view, calls, items, footer } = fixture();
  view.start();
  calls[0].resolve(list);
  await settle();
  const changed = footer.textContent;
  mock.timers.tick(MINUTE - 1);
  assert.equal(calls.length, 1);
  mock.timers.tick(1);
  assert.equal(calls.length, 2);
  calls[1].reject(new Error('Unavailable'));
  await settle();
  assert.equal(footer.textContent, changed);

  mock.timers.tick(121 * MINUTE);
  assert.equal(items.children.length, 4);
  assert.equal(footer.textContent, changed + ' · Over 2 hours old');
  calls[2].resolve({ ...list, items: [{ ...list.items[0], state: 'unknown' }] });
  await settle();
  assert.equal(items.children[0].children[1].textContent, 'Ready to try');
  assert.equal(footer.textContent, changed + ' · Over 2 hours old');
});

test('a list from a different local day includes its date and time', async () => {
  const { view, calls, footer } = fixture();
  const previous = new Date(2026, 11, 28, 12, 30);
  const label = new Intl.DateTimeFormat(undefined, { weekday: 'short', month: 'short', day: 'numeric' }).format(previous);
  view.start();
  calls[0].resolve({ ...list, updated: previous.toISOString() });
  await settle();
  assert.equal(footer.textContent, 'Updated ' + label + ' 12:30 · Over 2 hours old');
});

test('a ten-second timeout preserves the list and still polls on the next minute', async () => {
  const { view, calls, items, footer } = fixture();
  view.start();
  calls[0].resolve(list);
  await settle();
  const updated = footer.textContent;
  mock.timers.tick(MINUTE);
  mock.timers.tick(9999);
  assert.equal(calls.length, 2);
  assert.equal(calls[1].signal.aborted, false);
  mock.timers.tick(1);
  assert.equal(calls[1].signal.aborted, true);
  await settle();
  assert.equal(items.children.length, 4);
  assert.equal(footer.textContent, updated);
  mock.timers.tick(MINUTE - 10_000);
  assert.equal(calls.length, 3);
});

test('hiding stops requests and ignores a late response from the previous visible period', async () => {
  const { view, calls, items } = fixture();
  view.start();
  view.pause();
  assert.equal(calls[0].signal.aborted, true);
  mock.timers.tick(2 * MINUTE);
  assert.equal(calls.length, 1);
  view.start();
  calls[1].resolve(list);
  await settle();
  calls[0].resolve({ updated: null, items: [] });
  await settle();
  assert.equal(items.children.length, 4);
  view.pause();
  mock.timers.tick(2 * MINUTE);
  assert.equal(calls.length, 2);
});
