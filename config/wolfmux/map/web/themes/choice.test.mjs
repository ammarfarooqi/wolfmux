import test from 'node:test';
import assert from 'node:assert/strict';
import { SAVE_KEY, defaultTheme } from './custom.mjs';
import { loadChoice, ownLook, storeFor } from './choice.mjs';

const own = { ...defaultTheme('archipelago'), scenery: 0, motion: false, colors: { accent: '#ff00ff', sea: '#102030' } };
const pageWith = (saved) => ({
  localStorage: { getItem: (key) => key === SAVE_KEY && saved ? JSON.stringify(saved) : null, setItem() {} },
});
const search = (value) => new URLSearchParams(value);

test('without a saved choice the Archipelago starts, and the address can name another', async () => {
  assert.equal((await loadChoice(search(''), {})).base, 'archipelago');
  assert.equal((await loadChoice(search('?theme=nonsense'), {})).base, 'archipelago');
  assert.equal((await loadChoice(search('?theme=minimal'), {})).base, 'minimal');
});

test('a saved choice applies, and an address overrides it without losing the own theme', async () => {
  const page = pageWith({ choice: 'custom', custom: own });
  const saved = await loadChoice(search(''), page);
  assert.deepEqual([saved.base, saved.own?.name], ['archipelago', 'My theme']);
  const named = await loadChoice(search('?theme=islands'), page);
  assert.deepEqual([named.base, named.own, named.custom?.name], ['islands', null, 'My theme']);
});

test('the Mac app keeps the choice itself, because its page storage does not last', async () => {
  const sent = [];
  const page = {
    webkit: { messageHandlers: { mapTheme: { postMessage: async (message) => {
      sent.push(message);
      return message.do === 'load' ? JSON.stringify({ choice: 'minimal', custom: null }) : 'saved';
    } } } },
  };
  assert.equal((await loadChoice(search(''), page)).base, 'minimal');
  const store = await storeFor(page);
  store.setItem(SAVE_KEY, '{"choice":"islands","custom":null}');
  assert.deepEqual(sent.at(-1), { do: 'save', text: '{"choice":"islands","custom":null}' });
});

test('an own theme passes its scenery, colour and motion to the base theme', () => {
  const given = [];
  const look = { name: 'base', createWorld: (snapshot, options) => { given.push(options); return {}; } };
  const theme = ownLook(look, own);
  assert.equal(theme.still, true);
  theme.createWorld({}, { quality: 'light' });
  assert.deepEqual(given, [{ quality: 'light', scenery: 0, sea: '#102030' }]);
  assert.equal(ownLook(look, null), look);
});
