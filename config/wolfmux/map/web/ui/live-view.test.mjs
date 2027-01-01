import assert from 'node:assert/strict';
import { afterEach, beforeEach, mock, test } from 'node:test';
import { LIVE_NOTE, createLiveView } from './live-view.mjs';

// All screen text here is invented.
const NOON = Date.parse('2026-01-05T12:00:00Z');
const MINUTE = 60_000;
const SCREEN = 'invented harbor screen';

class Element {
  constructor(tag) {
    this.tag = tag;
    this.children = [];
    this.attributes = {};
    this.listeners = {};
    this.dataset = {};
    this.className = '';
    this.hidden = false;
    this.text = '';
    this.scrollTop = 0;
    this.scrollLeft = 0;
  }
  get textContent() { return this.text + this.children.map((child) => child.textContent).join(''); }
  set textContent(value) { this.children = []; this.text = String(value); }
  set innerHTML(_value) { throw new Error('innerHTML is forbidden'); }
  append(...children) { this.children.push(...children); }
  setAttribute(name, value) { this.attributes[name] = value; }
  addEventListener(name, listener) { this.listeners[name] = listener; }
  click(isTrusted = true) { this.listeners.click({ isTrusted }); }
}

const flush = async () => { for (let turn = 0; turn < 5; turn += 1) await Promise.resolve(); };
const pass = async (ms) => { mock.timers.tick(ms); await flush(); };
const picture = (agent, lines = [SCREEN], cut = false) => ({ agent, at: new Date().toISOString(), lines, cut });
const failure = (status, why) => Object.assign(new Error(`HTTP ${status} ${SCREEN}`), { status, why });

function harness({ preferences = new Map(), request = true } = {}) {
  const calls = [];
  const states = [];
  const requestLive = (agent, signal) => new Promise((resolve, reject) => {
    calls.push({ agent, signal, resolve, reject });
  });
  const doc = {
    createElement: (tag) => new Element(tag),
    defaultView: { sessionStorage: {
      getItem: (key) => preferences.get(key),
      setItem: (key, value) => preferences.set(key, value),
    } },
  };
  const view = createLiveView(request ? requestLive : null, doc, (state) => states.push(state));
  async function select(agent) {
    view.follow(agent, true);
    view.choose(agent);
    await pass(300);
  }
  return { calls, view, states, select, preferences };
}

function assertCleared(view) {
  assert.equal(view.screen.textContent, '');
  assert.equal(view.screen.hidden, true);
  assert.ok(!view.section.textContent.includes(SCREEN));
}

beforeEach(() => mock.timers.enable({ apis: ['setTimeout', 'Date'], now: NOON }));
afterEach(() => mock.timers.reset());

test('restoring a selection, synthetic clicks and redraws issue no screen request', async () => {
  const { calls, view } = harness();
  await pass(MINUTE);
  view.follow('bay/keeper', true);
  view.resume.click(false);
  view.follow('bay/keeper', true);
  await pass(MINUTE);
  assert.equal(calls.length, 0);
  assert.match(LIVE_NOTE, /secrets/);
});

test('three quick selections issue one read for the settled agent', async () => {
  const { calls, view } = harness();
  for (const agent of ['bay/keeper', 'bay/lookout', 'bay/guide']) {
    view.follow(agent, true);
    view.choose(agent);
    await pass(100);
  }
  assert.equal(calls.length, 0);
  await pass(200);
  assert.deepEqual(calls.map(({ agent }) => agent), ['bay/guide']);
});

test('a good picture is plain text and the next request waits one second', async () => {
  const { calls, view, select } = harness();
  await select('bay/keeper');
  const markup = '<img src=x onerror=alert(1)><b>hi</b>';
  calls[0].resolve(picture('bay/keeper', [SCREEN, markup], true));
  await flush();
  assert.equal(view.screen.textContent, SCREEN + '\n' + markup);
  assert.equal(view.screen.attributes.translate, 'no');
  assert.match(view.section.textContent, /Part of the screen is missing/);
  await pass(999);
  assert.equal(calls.length, 1);
  await pass(1);
  assert.equal(calls.length, 2);
});

test('closing, switching, and hiding the page erase the picture and abort a pending read', async () => {
  for (const [next, visible] of [[null, true], ['bay/lookout', true], ['bay/keeper', false]]) {
    const { calls, view, select } = harness();
    await select('bay/keeper');
    calls[0].resolve(picture('bay/keeper'));
    await flush();
    await pass(1000);
    view.follow(next, visible);
    assertCleared(view);
    assert.ok(calls[1].signal.aborted);
    calls[1].resolve(picture('bay/keeper'));
    await flush();
    assertCleared(view);
    view.dispose();
  }
});

test('a late answer from the previous agent cannot replace the new picture', async () => {
  const { calls, view, select } = harness();
  await select('bay/keeper');
  await select('bay/lookout');
  assert.ok(calls[0].signal.aborted);
  calls[1].resolve(picture('bay/lookout', ['new']));
  calls[0].resolve(picture('bay/keeper'));
  await flush();
  assert.equal(view.screen.textContent, 'new');
});

test('redraw and visibility changes do not extend the ten minutes', async () => {
  const { calls, view, select } = harness();
  await select('bay/keeper');
  await pass(8 * MINUTE);
  view.follow('bay/keeper', true);
  view.follow('bay/keeper', false);
  assert.ok(calls[0].signal.aborted);
  await pass(MINUTE);
  view.follow('bay/keeper', true);
  await pass(300);
  assert.equal(calls.length, 2);
  await pass(MINUTE);
  assert.ok(calls[1].signal.aborted);
  assertCleared(view);
  assert.equal(view.resume.textContent, 'Keep watching');
  assert.equal(view.resume.hidden, false);
  await pass(MINUTE);
  assert.equal(calls.length, 2);
  view.resume.click();
  await pass(300);
  assert.equal(calls.length, 3);
});

test('a hidden page that returns after expiry does not start another request', async () => {
  const { calls, view, select } = harness();
  await select('bay/keeper');
  view.follow('bay/keeper', false);
  await pass(11 * MINUTE);
  view.follow('bay/keeper', true);
  await pass(MINUTE);
  assert.equal(calls.length, 1);
  assert.equal(view.resume.textContent, 'Keep watching');
});

test('Hide screen clears and disables subsequent selections until explicitly shown in this tab', async () => {
  const { calls, view, select, preferences } = harness();
  await select('bay/keeper');
  calls[0].resolve(picture('bay/keeper'));
  await flush();
  view.hide.click();
  assertCleared(view);
  await select('bay/lookout');
  assert.equal(calls.length, 1);
  view.dispose();
  const reopened = harness({ preferences });
  await reopened.select('bay/keeper');
  assert.equal(reopened.calls.length, 0);
  assert.equal(reopened.view.resume.textContent, 'Show screen');
  reopened.view.resume.click();
  await pass(300);
  assert.equal(reopened.calls.length, 1);
  assert.deepEqual([...preferences.values()], ['no']);
});

test('a private response clears the old picture and never automatically retries', async () => {
  const { calls, view, select, states } = harness();
  await select('bay/keeper');
  calls[0].resolve(picture('bay/keeper'));
  await flush();
  await pass(1000);
  calls[1].reject(failure(403, 'private'));
  await flush();
  assertCleared(view);
  assert.equal(states.at(-1), 'private');
  assert.equal(view.resume.hidden, true);
  view.follow('bay/keeper', false);
  view.follow('bay/keeper', true);
  await pass(3 * MINUTE);
  assert.equal(calls.length, 2);
});

test('busy responses clear the old image and retry quietly', async () => {
  const { calls, view, select } = harness();
  await select('bay/keeper');
  calls[0].resolve(picture('bay/keeper'));
  await flush();
  await pass(1000);
  calls[1].reject(failure(503));
  await flush();
  assertCleared(view);
  assert.match(view.section.textContent, /Waiting for the screen/);
  await pass(1000);
  calls[2].resolve(picture('bay/keeper'));
  await flush();
  assert.equal(view.screen.textContent, SCREEN);
});

test('wrong-agent, malformed and gone responses never render or retry', async () => {
  for (const response of [picture('bay/lookout'), picture('bay/keeper', [5]), failure(404)]) {
    const { calls, view, select } = harness();
    await select('bay/keeper');
    if (response instanceof Error) calls[0].reject(response);
    else calls[0].resolve(response);
    await flush();
    assertCleared(view);
    await pass(MINUTE);
    assert.equal(calls.length, 1);
  }
});

test('a view without a request callback does not make a request', async () => {
  const { calls, select } = harness({ request: false });
  await select('bay/keeper');
  assert.equal(calls.length, 0);
});

test('Focus displays a single screen control without starting a read on entry', async () => {
  const { calls, view } = harness();
  view.useSingleControl(true);
  view.follow('bay/keeper', true);
  assert.equal(view.resume.textContent, 'Show screen');
  assert.equal(view.resume.hidden, false);
  assert.equal(view.hide.hidden, true);
  assert.equal(calls.length, 0);

  view.resume.click();
  await pass(300);
  assert.equal(calls.length, 1);
  assert.equal(view.resume.hidden, true);
  assert.equal(view.hide.hidden, false);
  view.hide.click();
  assert.equal(calls[0].signal.aborted, true);
  assert.equal(view.resume.hidden, false);
  assert.equal(view.hide.hidden, true);
});
