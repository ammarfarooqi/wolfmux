import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { setImmediate } from 'node:timers/promises';
import { test } from 'node:test';

const START = Date.parse('2026-01-05T12:00:00Z');
const original = await readFile(new URL('./main.js', import.meta.url), 'utf8');
const moduleUrl = (source) => `data:text/javascript,${encodeURIComponent(source)}`;
const substitutes = {
  './map-sounds.mjs': `export { createMapSounds } from ${JSON.stringify(new URL('./map-sounds.mjs', import.meta.url).href)};`,
  './ui/map-bar.mjs': 'export const createMapBar = () => ({}), unavailableMapDetail = () => ({});',
  './ui/search.mjs': 'export const createSearchView = () => ({});',
  './ui/rules-view.mjs': 'export const createRulesView = () => ({});',
  './ui/schedules.mjs': 'export const createSchedulesView = () => ({});',
  './themes/choice.mjs': `export { addPicker, dressPage, loadChoice, ownLook } from ${JSON.stringify(new URL('./themes/choice.mjs', import.meta.url).href)};`,
  './themes/custom.mjs': `export { renameSnapshot } from ${JSON.stringify(new URL('./themes/custom.mjs', import.meta.url).href)};`,
  './scene/index.js': 'export const createScene = () => globalThis.mapTest.scene;',
  './scene/github-marks.mjs': `export { sceneGithubMarks } from ${JSON.stringify(new URL('./scene/github-marks.mjs', import.meta.url).href)};`,
  './themes/islands.js': 'export const palette = {};',
  './themes/placeholder.js': 'export const palette = {};',
  './themes/plain-palette.mjs': 'export const palette = {};',
  './ui/index.js': 'export const createPanel = (_host, options) => { globalThis.mapTest.options = options; return globalThis.mapTest.panel; };',
  './ui/monitor-view.mjs': 'export const mountMonitor = () => ({ setSnapshot() {}, setConnection() {} });',
  './ui/coming.mjs': 'export const createComingView = () => ({ start() {}, pause() {} });',
  './ui/threads.mjs': 'export const createMessagesView = () => ({ hasUnsentText: () => false });',
  './ui/parcel-line.mjs': 'export const createParcelLine = () => ({ restore() {} });',
  './ui/empty-state.mjs': `export { createMapStatus } from ${JSON.stringify(new URL('./ui/empty-state.mjs', import.meta.url).href)};`,
  './ui/act.mjs': 'export const canAct = () => false; export const act = async () => "off";',
  './ui/terminal-access.mjs': 'export const createTerminalAccess = () => ({ start() {}, pause() {}, pageExit() {} });',
  './ui/breaker.mjs': 'export const createBreakerView = () => {};',
};
// Run the real entry point and its timers with observable rendering boundaries.
const entry = Object.entries(substitutes).reduce((source, [specifier, substitute]) =>
  source.replace(`'${specifier}'`, JSON.stringify(moduleUrl(substitute))), original);
const at = (offset) => new Date(START + offset).toISOString();
const event = (key, offset) => ({ key, at: at(offset) });
let instance = 0;

async function harness(t, snapshot = { at: at(0), projects: [] }, hasUnsentText) {
  const log = [];
  const couriers = [];
  const connections = [];
  const githubMarks = [];
  const batches = [];
  const scenes = [];
  const panels = [];
  const pending = [];
  const notices = [];
  const sceneHost = { classList: { toggle() {} } };
  const panelRoot = { prepend() {} };
  const window = Object.assign(new EventTarget(), { location: { hash: '', search: '?theme=placeholder' } });
  const document = Object.assign(new EventTarget(), {
    hidden: false,
    querySelector: (selector) => selector === '#scene' ? sceneHost : { querySelector: () => panelRoot },
    createElement: () => ({ setAttribute() {}, append() {} }),
    body: { append: (element) => notices.push(element.textContent) },
    documentElement: { style: { setProperty() {} } },
  });
  if (hasUnsentText) {
    window.webkit = { messageHandlers: { mapDetailChoice: {} } };
    document.querySelectorAll = () => { throw new Error('Drafts do not have to be in the document'); };
  }
  panelRoot.ownerDocument = document;
  const scene = {
    canvas: new EventTarget(),
    setSnapshot(value) { scenes.push(value); },
    setGithubMarks(value) { githubMarks.push(value); },
    playEvents(events) {
      const accepted = events.slice(0, 3);
      couriers.push(...accepted);
      return accepted;
    },
  };
  const panel = {
    hasUnsentText,
    setSnapshot(value) { panels.push(value); },
    setConnection(state, _snapshotAt, _snapshotState, lastUpdate) { connections.push({ state, lastUpdate }); },
    addEvents(events, { highlight = true, githubEventsId } = {}) {
      batches.push({ events, highlight, githubEventsId });
      for (const event of events) log.push({ event, highlight });
    },
  };
  t.after(() => {
    window.dispatchEvent(new Event('pagehide'));
    delete globalThis.window;
    delete globalThis.document;
    delete globalThis.mapTest;
  });
  Object.assign(globalThis, { window, document, mapTest: { scene, panel } });
  t.mock.timers.enable({ apis: ['setTimeout', 'Date'], now: START });
  t.mock.method(globalThis, 'fetch', async (path) => {
    if (path === '/api/snapshot') return Response.json(snapshot);
    return new Promise((resolve) => pending.push({ path, resolve }));
  });
  const reply = async (path, { cursor, events = [], received_at, date, status = 200, github } = {}) => {
    const request = pending.shift();
    assert.equal(request?.path, path);
    const headers = date === undefined ? {} : { date: new Date(START + date).toUTCString() };
    request.resolve(Response.json({ cursor, events, received_at, github }, { status, headers }));
    await setImmediate();
  };
  const tick = async (ms) => {
    t.mock.timers.tick(ms);
    await setImmediate();
  };
  const visible = (value) => {
    document.hidden = !value;
    document.dispatchEvent(new Event('visibilitychange'));
  };
  await import(`${moduleUrl(entry)}#test-${++instance}`);
  return { log, batches, couriers, connections, githubMarks, scenes, panels, pending, reply, tick, visible, notices,
    requestChat: globalThis.mapTest.options.requestChat };
}

test('the native scene guard asks the panel about drafts outside the document', async (t) => {
  let draft = '';
  await harness(t, undefined, () => Boolean(draft));
  assert.equal(window.wolfmuxMapHasUnsentText(), false);
  draft = 'An unfinished message to the agent I just left.';
  assert.equal(window.wolfmuxMapHasUnsentText(), true);
  draft = '';
  assert.equal(window.wolfmuxMapHasUnsentText(), false);
});

test('chat distinguishes a private thread from a dead page key and stops requests with a dead key', async (t) => {
  const { notices, pending, requestChat } = await harness(t);
  const signal = new AbortController().signal;
  const respond = (body) => pending.at(-1).resolve(Response.json(body, { status: 403 }));

  const privateRequest = requestChat('private/default/lead', {}, signal);
  assert.match(pending.at(-1).path, /^\/api\/chat\?/);
  respond({ why: 'private' });
  await assert.rejects(privateRequest, { status: 403, why: 'private' });
  assert.deepEqual(notices, []);

  const deniedRequest = requestChat('private/default/reader', {}, signal);
  respond({ error: 'Forbidden' });
  await assert.rejects(deniedRequest, { status: 403 });
  assert.deepEqual(notices, ['This page has no valid key. Run teamctl map again.']);
  const requests = pending.length;
  await assert.rejects(requestChat('private/default/reader', {}, signal), { status: 403 });
  assert.equal(pending.length, requests);
});

test('tab return logs multiple pages of earlier events with their time and animates new events', async (t) => {
  const map = await harness(t);
  await map.reply('/api/events', { cursor: 'before-tab-was-hidden', received_at: at(0) });
  map.visible(false);
  await map.tick(65_000);
  assert.equal(map.pending.length, 0);
  map.visible(true);

  const whileHidden = event('hidden-page-one', 8_000);
  await map.reply('/api/events?after=before-tab-was-hidden', {
    cursor: 'page-one', received_at: at(65_000), events: [whileHidden],
  });
  await map.tick(1_000);
  const moreWhileHidden = event('hidden-page-two', 62_000);
  const afterReturn = event('after-return', 65_500);
  await map.reply('/api/events?after=page-one', {
    cursor: 'page-two', received_at: at(66_000), events: [moreWhileHidden, afterReturn],
  });

  assert.deepEqual(map.log, [
    { event: whileHidden, highlight: false },
    { event: moreWhileHidden, highlight: false },
    { event: afterReturn, highlight: true },
  ]);
  assert.deepEqual(map.couriers, [afterReturn]);
});

test('GitHub alerts and events reach the panel without triggering scene activity', async (t) => {
  const github = { ...event('pull-request', 1_000), kind: 'github_pr' };
  const message = { ...event('message', 1_000), kind: 'message' };
  const trouble = [{ kind: 'github_pr' }, { kind: 'approval' }];
  const snapshot = { at: at(0), projects: [], trouble, recent_events: [github, message] };
  const map = await harness(t, snapshot);
  await map.reply('/api/events', { cursor: 'initial', received_at: at(0), events: [github, message] });

  assert.deepEqual(map.couriers, [message]);
  assert.deepEqual(map.scenes, [{ ...snapshot, trouble: [trouble[1]], recent_events: [message] }]);
  assert.deepEqual(map.panels, [snapshot]);
  assert.deepEqual(map.log, [message, github].map((event) => ({ event, highlight: true })));
});

test('bursts enter the Activity list even when the scene limits couriers', async (t) => {
  const map = await harness(t);
  const burst = Array.from({ length: 40 }, (_, index) => event(String(index), 100));
  await map.reply('/api/events', { cursor: 'next', received_at: at(0), events: burst });
  assert.deepEqual(map.couriers, burst.slice(0, 3));
  assert.deepEqual(map.log.map(({event}) => event), burst);
  assert.deepEqual(map.connections.at(-1), { state: 'live', lastUpdate: START });

  await map.tick(1_000);
  await map.reply('/api/events?after=next', { status: 503 });
  assert.deepEqual(map.connections.at(-1), { state: 'lost', lastUpdate: START });
});

test('both sides of an Activity poll carry the response GitHub events ID to the panel', async (t) => {
  const map = await harness(t);
  const earlier = { ...event('old', -100), kind: 'github_pr' };
  const live = { ...event('live', 100), kind: 'github_pr' };
  await map.reply('/api/events', { cursor: 'next', received_at: at(0), events: [earlier, live],
    github: { events_id: 'another-login' } });
  assert.deepEqual(map.batches, [
    { events: [earlier], highlight: false, githubEventsId: 'another-login' },
    { events: [live], highlight: true, githubEventsId: 'another-login' },
  ]);
});

test('scene marks use the approved PR facts and clear when the feature is turned off', async (t) => {
  const agent = { id: 'project/team/agent', role: 'agent', state: 'running' };
  const team = { id: 'project/team', agents: [agent] };
  const pr = { project: 'project', repo: 'example-team/project', number: 7, agent: agent.id,
    checks: { failed: 2, state: 'failed' }, checked_at: at(0), state: 'open' };
  const snapshot = {
    at: at(0), projects: [{ id: 'project', teams: [team] }], prs: [pr],
    trouble: [{ ...pr, kind: 'github_pr', reasons: ['checks'] }],
    github: { on: true, state: 'ok', repos: [{ project: 'project', repo: pr.repo, state: 'ok' }] },
  };
  const map = await harness(t, snapshot);
  await map.reply('/api/events', { cursor: 'start', received_at: at(0) });
  assert.deepEqual(map.githubMarks, [[{ id: agent.id, role: 'agent', kind: 'alert', number: 7,
    reasons: ['2 checks failed'], problem: '', age: '' }]]);
  assert.deepEqual(map.scenes[0].trouble, []);

  snapshot.github = { on: false, state: 'off', repos: [] };
  await map.tick(2_000);
  assert.deepEqual(map.githubMarks.at(-1), []);
});

test('a failed event poll resets the cutoff before the next successful read', async (t) => {
  const map = await harness(t);
  await map.reply('/api/events', { cursor: 'initial', received_at: at(0) });
  await map.tick(1_000);
  await map.reply('/api/events?after=initial', { status: 503 });
  await map.tick(1_000);
  await map.reply('/api/events?after=initial', { status: 503 });
  await map.tick(1_000);

  const duringFailure = event('during-failure', 2_500);
  await map.reply('/api/events?after=initial', {
    cursor: 'recovered', received_at: at(3_000), events: [duringFailure],
  });
  await map.tick(1_000);
  const afterRecovery = event('after-recovery', 3_500);
  await map.reply('/api/events?after=recovered', {
    cursor: 'next', received_at: at(4_000), events: [afterRecovery],
  });

  assert.deepEqual(map.log, [
    { event: duringFailure, highlight: false },
    { event: afterRecovery, highlight: true },
  ]);
  assert.deepEqual(map.couriers, [afterRecovery]);
});

test('an older server uses its HTTP Date for catch-up and subsequent animation', async (t) => {
  const map = await harness(t);
  const clockSkew = 120_000;
  await map.reply('/api/events', { cursor: 'initial', date: -clockSkew });
  await map.tick(1_000);
  await map.reply('/api/events?after=initial', { status: 503 });
  await map.tick(1_000);

  const duringFailure = event('old-server-during-failure', 1_500 - clockSkew);
  const ambiguousSecond = event('old-server-same-second', 2_100 - clockSkew);
  await map.reply('/api/events?after=initial', {
    cursor: 'recovered', date: 2_000 - clockSkew, events: [duringFailure, ambiguousSecond],
  });
  await map.tick(1_000);
  const afterRecovery = event('old-server-after-recovery', 3_000 - clockSkew);
  await map.reply('/api/events?after=recovered', {
    cursor: 'next', date: 3_000 - clockSkew, events: [afterRecovery],
  });

  assert.deepEqual(map.log, [
    { event: duringFailure, highlight: false },
    { event: ambiguousSecond, highlight: false },
    { event: afterRecovery, highlight: true },
  ]);
  assert.deepEqual(map.couriers, [afterRecovery]);
});

test('a response without either server clock still animates later events', async (t) => {
  const map = await harness(t);
  await map.reply('/api/events', { cursor: 'initial' });
  await map.tick(1_000);
  const live = event('after-clockless-baseline', 500);
  await map.reply('/api/events?after=initial', { cursor: 'next', events: [live] });
  assert.deepEqual(map.log, [{ event: live, highlight: true }]);
  assert.deepEqual(map.couriers, [live]);
});

test('Minimal loads no 3D code', async () => {
  const seen = new Set();
  async function walk(url) {
    if (seen.has(url.href)) return;
    seen.add(url.href);
    const source = await readFile(url, 'utf8');
    for (const [, specifier] of source.matchAll(/^(?:import|export)\b[^;]*?from\s+'(\.[^']+)'/gm)) {
      await walk(new URL(specifier, url));
    }
  }
  await walk(new URL('./main.js', import.meta.url));
  await walk(new URL('./themes/minimal.js', import.meta.url));
  assert.deepEqual([...seen].filter((href) => href.includes('three')), []);
});
