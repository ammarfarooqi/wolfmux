import test from 'node:test';
import assert from 'node:assert/strict';
import {
  BASES, MAX_FILE_BYTES, SAVE_KEY, contrastProblems, contrastRatio, defaultTheme, effectiveColors,
  exportTheme, loadSaved, parseTheme, renameSnapshot, saveSaved, serialTheme,
} from './custom.mjs';

const own = (changes = {}) => ({ ...defaultTheme('archipelago'), name: 'Mine', ...changes });
const text = (changes) => JSON.stringify(own(changes));

function memory(initial = {}) {
  const data = new Map(Object.entries(initial));
  return {
    getItem: (key) => data.get(key) ?? null,
    setItem: (key, value) => data.set(key, String(value)),
  };
}

test('a theme written to a file is read back unchanged', () => {
  const theme = own({ motion: false, scenery: 1, names: { 'wolfmux-map': 'North bay' } });
  assert.deepEqual(parseTheme(serialTheme(theme)), { theme });
  assert.deepEqual(parseTheme(exportTheme(theme)), { theme: { ...theme, names: {} } });
  assert.doesNotMatch(exportTheme(theme), /wolfmux-map"|North bay/);
});

test('every base has a complete default theme that passes its own checks', () => {
  for (const base of BASES) {
    const theme = defaultTheme(base);
    assert.deepEqual(parseTheme(JSON.stringify(theme)), { theme }, base);
    assert.deepEqual(contrastProblems(theme), [], base);
  }
});

test('an imported file is data only: unknown or missing fields are refused', () => {
  const extra = { ...own(), script: 'alert(1)' };
  assert.ok(parseTheme(JSON.stringify(extra)).error);
  const short = own();
  delete short.motion;
  assert.ok(parseTheme(JSON.stringify(short)).error);
  assert.ok(parseTheme(text({ colors: { ...own().colors, extra: '#000000' } })).error);
});

test('wrong values are refused', () => {
  for (const changes of [
    { format: 'other' }, { version: 2 }, { base: 'desert' }, { base: '__proto__' }, { scenery: 3 },
    { scenery: '1' }, { motion: 'no' }, { name: '' }, { name: 'x'.repeat(41) }, { name: 'a\nb' },
    { name: 5 }, { colors: null }, { names: [] }, { names: { team: 7 } },
    { colors: { ...own().colors, panel: 'red' } }, { colors: { ...own().colors, panel: 'url(x)' } },
    { colors: { ...own().colors, panel: '#fff' } }, { colors: { ...own().colors, sea: 'none' } },
  ]) assert.ok(parseTheme(text(changes)).error, JSON.stringify(changes));
});

test('addresses and code-like names are refused', () => {
  for (const name of [
    'https://example.org', 'see www.example.org', 'me@example.org', 'example.com', 'a/b', 'a\\b',
    'javascript:alert(1)', '<img src=x>', 'data:text/html', 'a‮b',
  ]) {
    assert.ok(parseTheme(text({ name })).error, name);
    assert.ok(parseTheme(text({ names: { team: name } })).error, name);
    assert.ok(parseTheme(text({ names: { [name]: 'Alias' } })).error, name);
  }
});

test('broken, huge and hostile files give a plain error', () => {
  for (const source of ['', '{', 'null', '[]', '1', '"x"', ' '.repeat(MAX_FILE_BYTES + 1)]) {
    assert.equal(typeof parseTheme(source).error, 'string', source.slice(0, 20));
  }
  assert.ok(parseTheme(text().replace('"names":{}', '"names":{"__proto__":"x"}')).error);
  const many = Object.fromEntries(Array.from({ length: 101 }, (_, index) => ['t' + index, 'n']));
  assert.ok(parseTheme(text({ names: many })).error);
  assert.equal({}.polluted, undefined);
});

test('colours are optional and fall back to those of the base', () => {
  const theme = own({ colors: { accent: '#ff00ff' } });
  assert.deepEqual(parseTheme(JSON.stringify(theme)), { theme });
  const colors = effectiveColors(theme);
  assert.equal(colors.accent, '#ff00ff');
  assert.equal(colors.panel, effectiveColors(defaultTheme('archipelago')).panel);
});

test('contrast is measured and weak pairs are named', () => {
  assert.equal(Math.round(contrastRatio('#000000', '#ffffff')), 21);
  assert.equal(contrastRatio('#777777', '#777777'), 1);
  const problems = contrastProblems(own({ colors: { panel: '#ffffff', text: '#eeeeee' } }));
  assert.ok(problems.some((line) => line.includes('Text') && line.includes('4.5')));
});

test('double fields, prototype names and style or markup values refuse the whole file', () => {
  assert.ok(parseTheme(text().replace('"motion":true', '"motion":false,"motion":true')).error);
  assert.ok(parseTheme(text().replace('"names":{}', '"names":{"a":"x","a":"y"}')).error);
  assert.ok(parseTheme(text().replace('"names":{}', '"names":{"a":"x","\\u0061":"y"}')).error);
  for (const key of ['constructor', 'prototype']) assert.ok(parseTheme(text({ names: { [key]: 'x' } })).error, key);
  for (const color of ['red;}', 'url(x)', '#000000;}']) {
    assert.ok(parseTheme(text({ colors: { panel: color } })).error, color);
  }
  assert.ok(parseTheme(text({ names: { team: '<img src=x onerror=a()>' } })).error);
});

test('a theme that would hide warnings or text is refused', () => {
  for (const colors of [
    { text: '#0b2336' }, { danger: '#0a2236' }, { warn: '#123456' },
    { panel: '#ffffff', text: '#000000', warn: '#000000', danger: '#000000' },
  ]) assert.match(parseTheme(text({ colors })).error ?? '', /read|dark/, JSON.stringify(colors));
  assert.ok(parseTheme(text({ base: 'minimal', colors: { sea: '#000000' } })).error);
});

test('the choice is stored, and damaged storage gives no choice', () => {
  const store = memory();
  assert.equal(saveSaved(store, { choice: 'custom', custom: own() }), true);
  assert.deepEqual(loadSaved(store), { choice: 'custom', custom: own() });
  const broken = { choice: null, custom: null, broken: true };
  assert.deepEqual(loadSaved(memory({ [SAVE_KEY]: '{"choice":"x","custom":{"a":1}}' })), broken);
  assert.deepEqual(loadSaved(memory({ [SAVE_KEY]: 'nonsense' })), broken);
  const hostile = { choice: 'custom', custom: own({ colors: { panel: 'red;}' } }) };
  assert.deepEqual(loadSaved(memory({ [SAVE_KEY]: JSON.stringify(hostile) })), broken);
  assert.deepEqual(loadSaved(memory()), { choice: null, custom: null });
  assert.deepEqual(loadSaved({ getItem() { throw new Error('blocked'); } }), { choice: null, custom: null });
  assert.equal(saveSaved({ setItem() { throw new Error('blocked'); } }, { choice: 'minimal', custom: null }), false);
});

test('own names of areas change the shown name only and leave the source alone', () => {
  const snapshot = { projects: [{ id: 'p', teams: [{ id: 'p/one', name: 'one' }, { id: 'p/two', name: 'two' }] }] };
  const renamed = renameSnapshot(snapshot, { one: 'North bay' });
  assert.deepEqual(renamed.projects[0].teams.map(({ name }) => name), ['North bay', 'two']);
  assert.equal(renamed.projects[0].teams[0].id, 'p/one');
  assert.equal(snapshot.projects[0].teams[0].name, 'one');
  assert.equal(renameSnapshot(snapshot, {}), snapshot);
  assert.equal(renameSnapshot(snapshot, { constructor: 'x' }).projects[0].teams[0].name, 'one');
});
