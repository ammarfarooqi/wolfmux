import assert from 'node:assert/strict';
import { test } from 'node:test';
import { displayPolicy, createDisplayMode } from './display-mode.mjs';

test('Automatic keeps Full figures on battery or under load', () => {
  assert.deepEqual(displayPolicy('auto', { on_battery: true }), { mode: 'full', powerSaving: true });
  assert.deepEqual(displayPolicy('auto', { busy: true }), { mode: 'full', powerSaving: true });
  assert.deepEqual(displayPolicy('auto', null), { mode: 'full', powerSaving: false });
  assert.deepEqual(displayPolicy('full', { busy: true }), { mode: 'full', powerSaving: false });
  assert.deepEqual(displayPolicy('light', null), { mode: 'light', powerSaving: false });
});

function documentWith(store) {
  return {
    defaultView: { localStorage: {
      getItem: (key) => store.get(key), setItem: (key, value) => store.set(key, value), removeItem: (key) => store.delete(key),
    } },
    createElement() {
      return Object.assign(new EventTarget(), {
        children: [],
        append(...nodes) { this.children.push(...nodes); },
        setAttribute() {},
        focus() {},
      });
    },
  };
}
const flush = () => new Promise(setImmediate);

test('Light is an explicit choice and survives reopening the map', async () => {
  const store = new Map();
  const calls = [];
  const apply = (mode, { powerSaving }) => calls.push([mode, powerSaving]);
  const view = createDisplayMode(apply, documentWith(store));
  const [picker, note] = view.element.children;
  const [summary, menu] = picker.children;
  const [status, auto, , light] = menu.children;
  await flush();
  assert.equal(summary.textContent, 'Full');
  view.setMachineStatus({ busy: true });
  await flush();
  assert.deepEqual(calls, [['full', false], ['full', true]]);
  assert.equal(status.textContent, 'Full');
  assert.equal(note.hidden, true);
  view.setOverviewDetail('priority');
  assert.equal(note.hidden, false);
  assert.match(note.textContent, /leads and active figures/);
  view.setOverviewDetail(null);
  assert.equal(note.hidden, true);

  light.dispatchEvent(new Event('click'));
  view.setMachineStatus({ on_battery: true });
  await flush();
  assert.deepEqual(calls.at(-1), ['light', false]);
  assert.equal(status.textContent, 'Light: your choice');

  createDisplayMode(apply, documentWith(store));
  await flush();
  assert.deepEqual(calls.slice(-2), [['light', false], ['light', false]]);
  auto.dispatchEvent(new Event('click'));
  await flush();
  assert.deepEqual(calls.at(-1), ['full', true]);
  assert.equal(store.size, 0);
});

test('the app supplies the active detail preference and receives menu choices', async () => {
  const storage = new Map([['wolfmux-map-detail', 'full']]);
  const modes = [];
  const changes = [];
  const view = createDisplayMode((mode) => modes.push(mode), documentWith(storage), {
    choice: 'light',
    choose: (choice) => changes.push(choice),
  });
  await flush();
  assert.deepEqual(modes, ['light']);
  assert.equal(view.setChoice('unknown'), false);
  view.setChoice('full');
  await flush();
  assert.deepEqual(modes, ['light', 'full']);
  assert.deepEqual(changes, []);
  const [picker] = view.element.children;
  const [, menu] = picker.children;
  const [, , , light] = menu.children;
  light.dispatchEvent(new Event('click'));
  await flush();
  assert.deepEqual(changes, ['light']);
  assert.deepEqual(modes, ['light', 'full', 'light']);
  assert.equal(storage.get('wolfmux-map-detail'), 'full');
});

test('a failed mode switch keeps the applied label and shows its error outside the closed menu', async () => {
  const store = new Map([['wolfmux-map-detail', 'light']]);
  let failFull = true;
  const { element, setOverviewDetail } = createDisplayMode(async (mode) => {
    if (mode === 'full' && failFull) throw new Error('failed import');
  }, documentWith(store));
  const [picker, note] = element.children;
  const [summary, menu] = picker.children;
  const [, , full] = menu.children;
  await flush();
  assert.equal(summary.textContent, 'Light');

  picker.open = true;
  full.dispatchEvent(new Event('click'));
  assert.equal(summary.textContent, 'Light');
  await flush();
  assert.equal(picker.open, false);
  assert.equal(summary.textContent, 'Light');
  assert.equal(note.textContent, 'Full could not load.');
  assert.equal(note.hidden, false);
  setOverviewDetail(null);
  assert.equal(note.hidden, false);

  failFull = false;
  full.dispatchEvent(new Event('click'));
  await flush();
  assert.equal(summary.textContent, 'Full');
  assert.equal(note.hidden, true);
});
