import assert from 'node:assert/strict';
import { spawnSync } from 'node:child_process';
import { readFile } from 'node:fs/promises';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';
import vm from 'node:vm';
import * as three from '../vendor/three.module.min.js';
import { stepTool } from '../themes/coast/jobs.js';
import * as activity from './activity.js';
import * as playback from './playback.js';
import * as animalMoves from './animal-moves.js';
import * as figureReactions from './figure-reactions.js';
import { fullBudget, lightBudget } from './frame-budget.mjs';
import { createMapStatus } from '../ui/empty-state.mjs';
import { stepLabel } from '../ui/live-activity.mjs';

const { createContext, SourceTextModule, SyntheticModule } = vm;

if (!SourceTextModule) {
  const env = { ...process.env };
  delete env.NODE_TEST_CONTEXT;
  const child = spawnSync(process.execPath, [
    '--experimental-vm-modules', '--test', fileURLToPath(import.meta.url),
  ], { env, stdio: 'inherit' });
  if (child.error) throw child.error;
  process.exit(child.status ?? 1);
}

// Node 20 can crash (SIGSEGV in SyntheticModuleEvaluationStepsCallback) while it evaluates
// synthetic modules. Keeping every module referenced stops the crash.
const liveModules = [];

function syntheticModule(context, specifier, bindings) {
  assert.ok(bindings, `Unexpected module: ${specifier}`);
  const module = new SyntheticModule(Object.keys(bindings), function () {
    for (const [name, value] of Object.entries(bindings)) this.setExport(name, value);
  }, { context, identifier: specifier });
  liveModules.push(module);
  return module;
}

const script = await readFile(new URL('../main.js', import.meta.url), 'utf8');
const archipelagoImports = ['./themes/archipelago.js', './themes/coast/panel.js'];
const fallbackImports = [...archipelagoImports, './themes/islands.js', './scene/index.js'];
const interfaceUrl = 'http://127.0.0.1/assets/themes/coast/interface.css';

async function startPage(search, {
  missingModule, missingStylesheet = false, accessKey = null, fetch, onCreatePanel, onNotice,
  canvas = new EventTarget(), onPanelSnapshot, onStatus, onRulesReader,
} = {}) {
  const chosen = { imports: [], sheets: [] };
  const sceneClasses = new Set();
  const sceneHost = { classList: {
    toggle(name, enabled) {
      if (enabled) sceneClasses.add(name);
      else sceneClasses.delete(name);
    },
  } };
  const panelRoot = {
    ownerDocument: { createElement: () => ({
      children: [],
      append(...children) { this.children.push(...children); },
      setAttribute() {},
    }) },
    prepend(status) { onStatus?.(status.children[0], sceneClasses); },
  };
  function createPanel(panel, options) {
    chosen.panel = panel;
    onCreatePanel?.(options);
    const navigation = onRulesReader ? { root: { append() {} } } : undefined;
    return { setConnection() {}, setSnapshot: onPanelSnapshot, navigation };
  }
  const context = createContext({
    URL,
    URLSearchParams,
    AbortController,
    setTimeout: () => 0,
    clearTimeout() {},
    fetch,
    sessionStorage: { getItem: () => accessKey },
    window: { location: { search, hash: '' }, addEventListener() {} },
    document: {
      hidden: !onPanelSnapshot,
      querySelector: (selector) => selector === '#scene' ? sceneHost : { querySelector: () => panelRoot },
      addEventListener() {},
      documentElement: { style: { setProperty() {} } },
      createElement(tag) {
        if (tag === 'p' && onNotice) return { setAttribute() {} };
        assert.equal(tag, 'link');
        const element = new EventTarget();
        element.remove = () => chosen.sheets.splice(chosen.sheets.indexOf(element.href), 1);
        return element;
      },
      body: { append: (notice) => onNotice(notice.textContent) },
      head: {
        append(element) {
          chosen.sheets.push(element.href);
          queueMicrotask(() => element.dispatchEvent(new Event(missingStylesheet ? 'error' : 'load')));
        },
      },
    },
  });
  const exports = new Map([
    ['./map-sounds.mjs', await import('../map-sounds.mjs')],
    ['./themes/choice.mjs', await import('../themes/choice.mjs')],
    ['./themes/custom.mjs', await import('../themes/custom.mjs')],
    ['./ui/terminal-access.mjs', { createTerminalAccess: () => ({ start() {}, pause() {}, pageExit() {}, watchDialog() {} }) }],
    ['./ui/breaker.mjs', { createBreakerView: () => {} }],
    ['./ui/act.mjs', { canAct: () => false, act: async () => 'off' }],
    ['./scene/index.js', { createScene(_host, { theme }) { chosen.theme = theme.name; return { canvas, setSnapshot() {} }; } }],
    ['./scene/github-marks.mjs', { sceneGithubMarks: () => [] }],
    ['./themes/islands.js', { name: 'islands', palette: {} }],
    ['./themes/placeholder.js', { name: 'placeholder', palette: {} }],
    ['./themes/plain-palette.mjs', { palette: {} }],
    ['./themes/archipelago.js', { name: 'archipelago', palette: {}, createWorld() {} }],
    ['./ui/monitor-view.mjs', { mountMonitor: () => ({ setSnapshot() {}, setConnection() {} }) }],
    ['./ui/coming.mjs', { createComingView: () => ({ element: {}, start() {}, pause() {} }) }],
    ['./ui/threads.mjs', { createMessagesView: () => ({ hasUnsentText: () => false, setUnread() {} }) }],
    ['./ui/parcel-line.mjs', { createParcelLine: () => ({ entry() {}, restore() {} }) }],
    ['./ui/empty-state.mjs', { createMapStatus }],
    ['./ui/map-bar.mjs', { createMapBar: () => ({ set() {} }), unavailableMapDetail: () => ({}) }],
    ['./ui/search.mjs', { createSearchView: () => ({}) }],
    ['./ui/rules-view.mjs', { createRulesView: (read) => { onRulesReader?.(read); return {}; } }],
    ['./ui/schedules.mjs', { createSchedulesView: () => ({}) }],
    ['./ui/index.js', { createPanel: (_host, options) => createPanel('default', options) }],
    ['./themes/coast/panel.js', { createPanel: (_host, options) => createPanel('coast', options) }],
  ]);

  const fixtureModule = (specifier) => syntheticModule(context, specifier, exports.get(specifier));

  const main = new SourceTextModule(script, {
    context,
    initializeImportMeta(meta) { meta.url = 'http://127.0.0.1/assets/main.js'; },
    async importModuleDynamically(specifier) {
      chosen.imports.push(specifier);
      if (specifier === missingModule) throw new Error('Fixture module unavailable');
      const child = fixtureModule(specifier);
      await child.link(fixtureModule);
      await child.evaluate();
      return child;
    },
  });
  await main.link(fixtureModule);
  await main.evaluate();
  return chosen;
}

for (const search of ['', '?theme=', '?theme=archipelago', '?theme=unknown', '?theme=__proto__']) {
  test(`${search || 'no theme'} starts Archipelago using the fixed assets`, async () => {
    assert.deepEqual(await startPage(search), {
      theme: 'archipelago', panel: 'coast', imports: [...archipelagoImports, './scene/index.js'], sheets: [interfaceUrl],
    });
  });
}

for (const theme of ['islands', 'placeholder']) {
  test(`explicit ${theme} keeps its own panel and skips the Coast assets`, async () => {
    assert.deepEqual(await startPage(`?theme=${theme}`), {
      theme, panel: 'default', imports: [`./themes/${theme}.js`, './scene/index.js'], sheets: [],
    });
  });
}

for (const missingModule of archipelagoImports) {
  test(`unavailable ${missingModule} starts Islands`, async () => {
    assert.deepEqual(await startPage('', { missingModule }), {
      theme: 'islands', panel: 'default', imports: fallbackImports, sheets: [],
    });
  });
}

test('unavailable Coast stylesheet starts Islands without keeping the failed link', async () => {
  assert.deepEqual(await startPage('?theme=archipelago', { missingStylesheet: true }), {
    theme: 'islands', panel: 'default', imports: fallbackImports, sheets: [],
  });
});

async function startLivePage(theme, canvas, teams) {
  const snapshot = { at: '2030-01-01T00:00:00Z', problems: [], projects: [{ teams }] };
  let status;
  let received;
  await startPage(`?theme=${theme}`, {
    canvas,
    onStatus(surface, sceneClasses) {
      const [notice, firstTeam] = surface.children;
      status = { notice, firstTeam, sceneClasses };
    },
    onPanelSnapshot(value) { received = value; },
    fetch: async (path) => ({
      ok: true,
      headers: new Headers(),
      json: async () => path === '/api/snapshot' ? snapshot : { cursor: 'first', events: [] },
    }),
  });
  await new Promise(setImmediate);
  assert.equal(received, snapshot, 'the ordinary panel received the snapshot');
  return status;
}

for (const theme of ['archipelago', 'islands']) {
  test(`${theme} without WebGL keeps team data and shows a readable scene notice`, async () => {
    const { notice, firstTeam, sceneClasses } = await startLivePage(theme, null, [{ state: 'running' }]);
    assert.equal(notice.hidden, false);
    assert.equal(firstTeam.hidden, true);
    assert.ok(sceneClasses.has('wm-scene-unavailable'));
  });

  test(`${theme} keeps first-team instructions without WebGL`, async () => {
    const { notice, firstTeam } = await startLivePage(theme, null, []);
    assert.equal(notice.hidden, false);
    assert.equal(firstTeam.hidden, false);
  });

  test(`${theme} shows a scene notice only between context loss and recovery`, async () => {
    const canvas = new EventTarget();
    const { notice, sceneClasses } = await startLivePage(theme, canvas, [{ state: 'running' }]);
    assert.equal(notice.hidden, true);
    assert.equal(sceneClasses.has('wm-scene-unavailable'), false);

    canvas.dispatchEvent(new Event('webglcontextlost'));
    assert.equal(notice.hidden, false);
    assert.ok(sceneClasses.has('wm-scene-unavailable'));

    canvas.dispatchEvent(new Event('webglcontextrestored'));
    assert.equal(notice.hidden, true);
    assert.equal(sceneClasses.has('wm-scene-unavailable'), false);
  });
}

async function agentRequest(fetch) {
  let callback;
  await startPage('?theme=archipelago', {
    accessKey: 'fixture-map-key',
    fetch,
    onCreatePanel: ({ requestAgent }) => { callback = requestAgent; },
  });
  assert.equal(typeof callback, 'function');
  return callback;
}

test('agent detail uses the encoded ID, authenticated GET and original AbortSignal', async () => {
  const id = 'sample/team/searcher?note=one & two';
  const response = { agent: id, doing: null };
  const { signal } = new AbortController();
  const requestAgent = await agentRequest(async (path, options) => {
    assert.equal(path, `/api/agent?agent=${encodeURIComponent(id)}`);
    assert.equal(options.method ?? 'GET', 'GET');
    assert.equal(options.headers['X-Wolfmux-Map-Key'], 'fixture-map-key');
    assert.equal(options.signal, signal);
    return { ok: true, status: 200, json: async () => response };
  });
  assert.equal(await requestAgent(id, signal), response);
});

for (const status of [404, 503]) {
  test(`agent detail returns HTTP ${status} to the panel without retrying`, async () => {
    let requests = 0;
    const requestAgent = await agentRequest(async () => {
      requests += 1;
      return { ok: false, status };
    });
    await assert.rejects(requestAgent('sample/team/searcher', new AbortController().signal),
      { message: `HTTP ${status}`, status });
    assert.equal(requests, 1);
  });
}

test('closing the detail panel aborts the in-flight request', async () => {
  const controller = new AbortController();
  const requestAgent = await agentRequest((_path, { signal }) => new Promise((_resolve, reject) => {
    assert.equal(signal, controller.signal);
    signal.addEventListener('abort', () => reject(signal.reason), { once: true });
  }));
  const pending = requestAgent('sample/team/searcher', controller.signal);
  controller.abort();
  await assert.rejects(pending, { name: 'AbortError' });
});

test('rules uses the authenticated GET and passes the request signal through', async () => {
  const { signal } = new AbortController();
  const response = { sections: [] };
  let requestRules;
  await startPage('?theme=archipelago', {
    accessKey: 'fixture-map-key',
    onRulesReader: (read) => { requestRules = read; },
    fetch: async (path, options) => {
      assert.equal(path, '/api/rules');
      assert.equal(options.method ?? 'GET', 'GET');
      assert.equal(options.headers['X-Wolfmux-Map-Key'], 'fixture-map-key');
      assert.equal(options.signal, signal);
      return { ok: true, status: 200, json: async () => response };
    },
  });
  assert.equal(await requestRules(signal), response);
});

function rendererFixture() {
  const element = () => Object.assign(new EventTarget(), { setAttribute() {}, remove() {} });
  const canvas = element();
  class Renderer {
    domElement = canvas;
    shadowMap = {};
    setPixelRatio() {}
    setSize() {}
    dispose() {}
  }
  class ResizeObserver {
    observe() {}
    disconnect() {}
  }
  const context = createContext({
    AbortController,
    ResizeObserver,
    performance: { now: () => 0 },
    matchMedia: () => Object.assign(new EventTarget(), { matches: false }),
    document: Object.assign(new EventTarget(), { hidden: true, createElement: element }),
    window: Object.assign(new EventTarget(), { devicePixelRatio: 1 }),
    clearTimeout,
  });
  return { canvas, context, threeModule: { ...three, WebGLRenderer: Renderer } };
}

test('the Islands scene exposes the actual canvas it mounts', async () => {
  const { canvas, context, threeModule } = rendererFixture();
  const modules = new Map([
    ['../ui/live-activity.mjs', { stepLabel }],
    ['../vendor/three.module.min.js', threeModule],
    ['./activity.js', activity],
    ['./batches.js', { createBatches() {}, disposeObject() {} }],
    ['./camera.js', { createCamera: () => ({ resize() {}, dispose() {} }) }],
    ['./couriers.js', { createCouriers() {} }],
    ['./labels.js', { createLabels: () => ({ dispose() {} }) }],
    ['./island-events.js', { createIslandEvents: () => ({ dispose() {} }) }],
    ['./island-layout.js', { createIslandLayout() {} }],
    ['./island-world.js', { createIslandWorld() {} }],
    ['./layout.js', { createLayout() {} }],
    ['./overlay.js', { observeOverlay: () => ({ measure() {}, dispose() {} }), overlayObstacle() {} }],
    ['./github-marks.mjs', { createGithubMarkNodes() {} }],
    ['./themed-scene.js', { createThemedScene() {} }],
    ['./figure-reactions.js', figureReactions],
  ]);
  const module = new SourceTextModule(await readFile(new URL('./index.js', import.meta.url), 'utf8'), { context });
  await module.link((specifier) => syntheticModule(context, specifier, modules.get(specifier)));
  await module.evaluate();
  const mounted = [];
  const host = { append: (element) => mounted.push(element), clientWidth: 800, clientHeight: 600 };
  const scene = module.namespace.createScene(host, { theme: { layoutHints: {} } });
  try {
    assert.deepEqual(mounted, [canvas]);
    assert.equal(scene.canvas, canvas);
  } finally {
    scene.dispose();
  }
});

test('the themed scene exposes its canvas and updates step tools while activity stays working', async () => {
  const { canvas, context, threeModule } = rendererFixture();
  const modules = new Map([
    ['../ui/live-activity.mjs', { stepLabel }],
    ['../vendor/three.module.min.js', threeModule],
    ['./activity.js', activity],
    ['./playback.js', playback],
    ['./animal-moves.js', animalMoves],
    ['./figure-reactions.js', figureReactions],
    ['./frame-budget.mjs', { fullBudget, lightBudget, createFrameScheduler: () => ({ invalidate() {}, cancel() {} }) }],
    ['./hero-layer.js', { createHeroLayer() {} }],
    ['./overview-quality.mjs', { createOverviewQuality: () => ({ observe() {}, reset() {}, setFigureCount() {}, mode: () => 'all', reducedEffects: () => false }) }],
    ['./camera.js', { createCamera: () => ({ camera: {}, resize() {}, dispose() {} }) }],
    ['./labels.js', { createLabels: () => ({ dispose() {} }) }],
    ['./github-marks.mjs', { createGithubMarkNodes: () => () => [] }],
    ['./overlay.js', { observeOverlay: () => ({ dispose() {} }), overlayObstacle: () => null }],
  ]);
  const module = new SourceTextModule(await readFile(new URL('./themed-scene.js', import.meta.url), 'utf8'), { context });
  await module.link((specifier) => syntheticModule(context, specifier, modules.get(specifier)));
  await module.evaluate();

  const calls = [];
  const world = {
    group: new three.Group(),
    camera: { overview: { projection: 'orthographic' } },
    setAgent: (id, state) => calls.push({
      id, activity: state.activity, stepKind: state.stepKind, tool: stepTool(state),
    }),
    setTeam() {},
    setHour() {},
    setSnapshot() {},
    dispose() {},
  };
  const mounted = [];
  const host = { append: (...elements) => mounted.push(...elements), clientWidth: 800, clientHeight: 600 };
  const scene = module.namespace.createThemedScene(host, { theme: { createWorld: () => world } });
  const agent = {
    id: 'fixture/team/builder',
    role: 'builder',
    state: 'running',
    kind: 'worker',
    wrote_at: '2030-01-01T00:00:00Z',
  };
  const snapshot = (seconds, doing) => ({
    at: `2030-01-01T00:00:${seconds}Z`,
    projects: [{ teams: [{ id: 'fixture/team', agents: [{ ...agent, doing }] }] }],
  });

  try {
    assert.equal(mounted[0], canvas);
    assert.equal(scene.canvas, canvas);
    scene.setSnapshot(snapshot(10, { kind: 'editing' }));
    scene.setSnapshot(snapshot(20, { kind: 'testing' }));
    scene.setSnapshot(snapshot(30, null));
    assert.deepEqual(calls, [
      { id: agent.id, activity: 'working', stepKind: 'editing', tool: 'pencil' },
      { id: agent.id, activity: 'working', stepKind: 'testing', tool: 'vial' },
      { id: agent.id, activity: 'working', stepKind: null, tool: 'terminal' },
    ]);
  } finally {
    scene.dispose();
  }
});

async function livePage(fetch) {
  const notices = [];
  let requestLive;
  let requestAgent;
  await startPage('?theme=archipelago', {
    accessKey: 'fixture-map-key',
    fetch,
    onCreatePanel: (options) => { ({ requestLive, requestAgent } = options); },
    onNotice: (text) => notices.push(text),
  });
  assert.equal(typeof requestLive, 'function');
  return { requestLive, requestAgent, notices };
}

const liveId = 'sample/team/searcher?note=one & two';
const lockNotice = ['This page has no valid key. Run teamctl map again.'];
const marker = 'SCREEN-MARKER';

// What a caller could print or store from an error.
function errorText(error) {
  return [String(error), error.stack, JSON.stringify(error), String(error.cause)].join(' ');
}

async function rejection(promise) {
  try {
    await promise;
  } catch (error) {
    return error;
  }
  return assert.fail('The request must be rejected');
}

test('the live screen uses the encoded ID, the key, the AbortSignal and no cache', async () => {
  const answer = { agent: liveId, at: 1, lines: [marker], cut: false };
  const { signal } = new AbortController();
  const { requestLive, notices } = await livePage(async (path, options) => {
    assert.equal(path, `/api/live?agent=${encodeURIComponent(liveId)}`);
    assert.equal(options.method ?? 'GET', 'GET');
    assert.equal(options.cache, 'no-store');
    assert.equal(options.headers['X-Wolfmux-Map-Key'], 'fixture-map-key');
    assert.equal(options.signal, signal);
    return Response.json(answer);
  });
  assert.deepEqual(await requestLive(liveId, signal), answer);
  assert.deepEqual(notices, []);
});

for (const body of ['{"why":"private"}', '{"why": "private"}', '{"why":"private"}\n']) {
  test(`live 403 ${JSON.stringify(body)} says private and leaves the map open`, async () => {
    const { requestLive, notices } = await livePage(async () => new Response(body, { status: 403 }));
    const error = await rejection(requestLive(liveId, new AbortController().signal));
    assert.equal(error.status, 403);
    assert.equal(error.why, 'private');
    assert.deepEqual(notices, []);
  });
}

for (const [name, body] of Object.entries({
  'an empty body': '',
  'the key refusal': '{"error":"forbidden"}',
  'another reason': '{"why":"key"}',
  'a longer reason': '{"why":"private "}',
  'a malformed body': '{"why":"private"',
  'an extra key': `{"why":"private","more":"${marker}"}`,
  'a repeated key': `{"why":"${marker}","why":"private"}`,
  'text after the object': `{"why":"private"} ${marker}`,
  'an array': '[{"why":"private"}]',
  'a bare string': '"private"',
})) {
  test(`live 403 with ${name} locks the map`, async () => {
    const { requestLive, notices } = await livePage(async () => new Response(body, { status: 403 }));
    const error = await rejection(requestLive(liveId, new AbortController().signal));
    assert.equal(error.status, 403);
    assert.equal(error.why, undefined);
    assert.deepEqual(notices, lockNotice);
    assert.ok(!errorText(error).includes(marker));
  });
}

test('live 403 whose body cannot be read locks the map', async () => {
  const { requestLive, notices } = await livePage(async () => ({
    ok: false, status: 403, text: async () => { throw new TypeError('Connection lost'); },
  }));
  const error = await rejection(requestLive(liveId, new AbortController().signal));
  assert.equal(error.status, 403);
  assert.equal(error.why, undefined);
  assert.deepEqual(notices, lockNotice);
});

test('live 403 does not lock the map once the view was stopped', async () => {
  const controller = new AbortController();
  const { requestLive, notices } = await livePage(async () => ({
    ok: false,
    status: 403,
    text: async () => { controller.abort(); throw controller.signal.reason; },
  }));
  const error = await rejection(requestLive(liveId, controller.signal));
  assert.equal(error.why, undefined);
  assert.deepEqual(notices, []);
});

test('the private 403 still locks the map on another route', async () => {
  const { requestAgent, notices } = await livePage(
    async () => new Response('{"why":"private"}', { status: 403 }),
  );
  const error = await rejection(requestAgent(liveId, new AbortController().signal));
  assert.equal(error.why, undefined);
  assert.deepEqual(notices, lockNotice);
});

for (const status of [404, 503]) {
  test(`live ${status} reaches the caller once, without its body or a lock`, async () => {
    let requests = 0;
    const { requestLive, notices } = await livePage(async () => {
      requests += 1;
      return new Response(`{"why":"private","text":"${marker}"}`, { status });
    });
    const error = await rejection(requestLive(liveId, new AbortController().signal));
    assert.equal(error.message, `HTTP ${status}`);
    assert.equal(error.status, status);
    assert.equal(error.why, undefined);
    assert.ok(!errorText(error).includes(marker));
    assert.equal(requests, 1);
    assert.deepEqual(notices, []);
  });
}

test('an unreadable live answer does not put the screen in the error', async () => {
  const { requestLive, notices } = await livePage(async () => new Response(marker));
  const error = await rejection(requestLive(liveId, new AbortController().signal));
  assert.equal(error.message, 'Unreadable live answer');
  assert.ok(!errorText(error).includes(marker));
  assert.deepEqual(notices, []);
});

test('stopping the live view aborts the in-flight request', async () => {
  const controller = new AbortController();
  const { requestLive, notices } = await livePage((_path, { signal }) => new Promise((_resolve, reject) => {
    signal.addEventListener('abort', () => reject(signal.reason), { once: true });
  }));
  const pending = requestLive(liveId, controller.signal);
  controller.abort();
  await assert.rejects(pending, { name: 'AbortError' });
  assert.deepEqual(notices, []);
});

const letter = { agent: liveId, text: 'LETTER-MARKER "$(id)"\n<b>', id: 'A'.repeat(32) };

async function sendPage(answers) {
  const calls = [];
  const notices = [];
  let requestSend;
  await startPage('?theme=archipelago', {
    accessKey: 'fixture-map-key',
    async fetch(path, options) {
      calls.push({ path, options });
      const answer = answers.shift();
      assert.ok(answer, `Unexpected request: ${path}`);
      return typeof answer === 'function' ? answer(options) : answer;
    },
    onCreatePanel: (options) => { ({ requestSend } = options); },
    onNotice: (text) => notices.push(text),
  });
  assert.deepEqual(calls, []);
  return { calls, notices, send: (signal = new AbortController().signal) => requestSend(letter, signal) };
}

const session = (token = 'fixture-token') => Response.json({ token });

test('a message takes a new token and goes into the body of one POST only', async () => {
  const stored = { status: 'stored', id: 'm1', copy: 'm2' };
  const { calls, notices, send } = await sendPage([
    session('first'), Response.json(stored), session('second'), Response.json(stored),
  ]);
  assert.deepEqual(await send(), stored);
  assert.deepEqual(await send(), stored);
  assert.deepEqual(calls.map(({ path }) => path), ['/api/session', '/api/send', '/api/session', '/api/send']);
  assert.equal(calls[0].options.headers['X-Wolfmux-Map-Key'], 'fixture-map-key');
  const { method, headers, body, cache } = calls[1].options;
  assert.equal(method, 'POST');
  assert.equal(cache, 'no-store');
  assert.deepEqual({ ...headers }, {
    'X-Wolfmux-Map-Key': 'fixture-map-key', 'X-Wolfmux-Map-Token': 'first', 'Content-Type': 'application/json',
  });
  assert.deepEqual(JSON.parse(body), letter);
  assert.equal(calls[3].options.headers['X-Wolfmux-Map-Token'], 'second');
  assert.deepEqual(notices, []);
});

for (const [name, answer, locks] of [
  ['refused', () => Response.json({ error: 'Forbidden' }, { status: 403 }), true],
  ['ending', () => Response.json({}, { status: 503 }), false],
  ['without a token', () => Response.json({}), false],
  ['unreadable', () => new Response('<'), false],
  ['not reachable', () => { throw new TypeError('fetch failed'); }, false],
]) {
  test(`a session that is ${name} sends no message`, async () => {
    const { calls, notices, send } = await sendPage([answer]);
    assert.equal((await rejection(send())).why, 'session');
    assert.equal(calls.length, 1);
    assert.deepEqual(notices, locks ? lockNotice : []);
  });
}

test('a send stopped while it waits for its token posts nothing', async () => {
  const controller = new AbortController();
  const { calls, send } = await sendPage([() => { controller.abort(); return session(); }]);
  assert.equal((await rejection(send(controller.signal))).why, 'session');
  assert.equal(calls.length, 1);
});

for (const [status, why, locks] of [
  [400, 'text', false], [403, 'refused', true], [403, 'token', false], [404, 'agent', false],
  [429, 'rate', false], [502, 'failed', false], [504, 'unknown', false],
]) {
  test(`send ${status} ${why} reaches the box without the text`, async () => {
    const { calls, notices, send } = await sendPage([
      session(), Response.json({ error: letter.text, why, retry: 3 }, { status }),
    ]);
    const error = await rejection(send());
    assert.deepEqual([error.status, error.why, error.retry], [status, why, 3]);
    assert.ok(!errorText(error).includes('LETTER-MARKER'));
    assert.equal(calls.length, 2);
    assert.deepEqual(notices, locks ? lockNotice : []);
  });
}

test('an unreadable or missing answer to a send gives no word why and is not repeated', async () => {
  const unreadable = await sendPage([session(), new Response(letter.text, { status: 500 })]);
  const error = await rejection(unreadable.send());
  assert.equal(error.why, undefined);
  assert.ok(!errorText(error).includes('LETTER-MARKER'));
  const okay = await sendPage([session(), new Response(letter.text)]);
  assert.equal(await okay.send(), null);
  const lost = await sendPage([session(), () => { throw new TypeError('fetch failed'); }]);
  assert.equal((await rejection(lost.send())).why, undefined);
  assert.equal(lost.calls.length, 2);
});
