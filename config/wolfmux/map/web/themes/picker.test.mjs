import assert from 'node:assert/strict';
import { test } from 'node:test';
import { setImmediate } from 'node:timers/promises';
import { defaultTheme } from './custom.mjs';
import { createPicker } from './picker.mjs';

// Only what the picker asks of a page.
function fakeElement(tag) {
  const listeners = {};
  return {
    tag, children: [], attributes: {}, dataset: {}, textContent: '', value: '', className: '',
    style: { setProperty() {} },
    append(...nodes) { this.children.push(...nodes); },
    replaceChildren(...nodes) { this.children = nodes; },
    setAttribute(name, value) { this.attributes[name] = value; },
    addEventListener(name, listener) { listeners[name] = listener; },
    fire(name) { listeners[name]?.({ stopPropagation() {}, preventDefault() {} }); },
    focus() {}, showModal() {}, close() {}, click() {}, remove() {},
  };
}

const all = (node) => [node, ...node.children.flatMap((child) => (typeof child === 'object' ? all(child) : []))];

function page({ key = '', session = null, unsent = false, names = {} } = {}) {
  const log = [];
  const saved = [];
  const window = {
    document: { createElement: fakeElement },
    location: { href: 'http://127.0.0.1:1/', reload: () => log.push('reload') },
    history: { replaceState: (_state, _title, url) => { window.location.href = url; } },
    sessionStorage: {
      getItem() {
        if (session === 'off') throw new Error('Storage is off');
        return session;
      },
    },
  };
  const custom = { ...defaultTheme('archipelago'), names };
  const state = { unsent };
  const picker = createPicker({
    window, accessKey: key, teamNames: () => [], hasUnsentText: () => state.unsent,
    choice: {
      current: 'islands', base: 'islands', custom, broken: false,
      store: { setItem: (_name, value) => saved.push(value), getItem: () => null },
    },
  });
  const nodes = () => all(picker.element);
  const press = async (label) => {
    const found = nodes().find((node) => node.tag === 'button' &&
      (node.attributes['aria-label'] ?? node.textContent) === label);
    assert.ok(found, 'no button ' + label);
    found.fire('click');
    await setImmediate();
  };
  return { window, log, saved, custom, state, nodes, press };
}

test('a name cleared in the editor and not saved stays in the saved theme', async () => {
  const { press, nodes, custom } = page({ names: { alpha: 'North bay' } });
  await press('Theme');
  await press('Edit my theme');
  const input = nodes().find((node) => node.tag === 'input' && node.value === 'North bay');
  input.value = '';
  input.fire('input');
  assert.deepEqual(custom.names, { alpha: 'North bay' });
});

test('a name cleared after an import stays in the saved theme', async () => {
  const file = JSON.stringify(defaultTheme('archipelago'));
  const window = page().window;
  window.webkit = { messageHandlers: { mapTheme: { postMessage: async () => file } } };
  const custom = { ...defaultTheme('archipelago'), names: { alpha: 'North bay' } };
  const picker = createPicker({
    window, teamNames: () => [], hasUnsentText: () => false,
    choice: { current: 'custom', base: 'archipelago', custom, store: { setItem() {} } },
  });
  const button = (label) => all(picker.element).find((node) => node.tag === 'button' && node.textContent === label);
  button('Theme').fire('click');
  button('Import from file').fire('click');
  await setImmediate();
  const input = all(picker.element).find((node) => node.tag === 'input' && node.value === 'North bay');
  input.value = '';
  input.fire('input');
  assert.deepEqual(custom.names, { alpha: 'North bay' });
});

test('the key stays over the reload when the tab cannot keep it', async () => {
  for (const session of ['off', null]) {
    const { press, window, log } = page({ key: 'k 1', session });
    await press('Theme');
    await press('Use Minimal');
    assert.equal(new URL(window.location.href).hash, '#key=k+1');
    assert.deepEqual(log, ['reload']);
  }
});

test('a key the tab keeps is not put in the address', async () => {
  const { press, window, log } = page({ key: 'k1', session: 'k1' });
  await press('Theme');
  await press('Use Minimal');
  assert.equal(window.location.href, 'http://127.0.0.1:1/');
  assert.deepEqual(log, ['reload']);
});

test('with unsent text the page asks first, and keeping the text changes nothing', async () => {
  const { press, log, saved } = page({ unsent: true });
  await press('Theme');
  await press('Use Minimal');
  assert.deepEqual([log, saved.length], [[], 0]);
  await press('Keep my text');
  assert.deepEqual([log, saved.length], [[], 0]);
  await press('Use Minimal');
  await press('Change theme and lose the text');
  assert.deepEqual([log, saved.length], [['reload'], 1]);
});
