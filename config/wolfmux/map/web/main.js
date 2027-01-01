import { sceneGithubMarks } from './scene/github-marks.mjs';
import { palette as plainPalette } from './themes/plain-palette.mjs';
import { mountMonitor } from './ui/monitor-view.mjs';
import { createPanel as createDefaultPanel } from './ui/index.js';
import { createComingView } from './ui/coming.mjs';
import { createMessagesView } from './ui/threads.mjs';
import { createMapStatus } from './ui/empty-state.mjs';
import * as mapActs from './ui/act.mjs';
import { createTerminalAccess } from './ui/terminal-access.mjs';
import { addPicker, dressPage, loadChoice, ownLook } from './themes/choice.mjs';
import { renameSnapshot } from './themes/custom.mjs';
import { createParcelLine } from './ui/parcel-line.mjs';
import { createBreakerView } from './ui/breaker.mjs';
import { createMapBar, unavailableMapDetail } from './ui/map-bar.mjs';
import { createSearchView } from './ui/search.mjs';
import { createRulesView } from './ui/rules-view.mjs';
import { createSchedulesView } from './ui/schedules.mjs';
import { createMapSounds } from './map-sounds.mjs';

const keyName = 'wolfmux-map-key';
const fragment = new URLSearchParams(window.location.hash.slice(1));
const fragmentKey = fragment.get('key');
let accessKey = fragmentKey ?? '';
try {
  if (fragmentKey !== null) sessionStorage.setItem(keyName, fragmentKey);
  else accessKey = sessionStorage.getItem(keyName) ?? '';
} catch {
  // The key from the URL still works if this browser disables storage.
}
if (fragmentKey !== null) {
  history.replaceState(null, '', window.location.pathname + window.location.search);
}

const sceneHost = document.querySelector('#scene');
const panelHost = document.querySelector('#panel');
const options = new URLSearchParams(window.location.search);
const choice = await loadChoice(options, window);
const selectedTheme = choice.base;
// Minimal draws no 3D, so the 3D code is loaded only for the themes that draw a scene.
const minimal = selectedTheme === 'minimal';
let look = minimal ? { palette: plainPalette }
  : selectedTheme === 'placeholder' ? await import('./themes/placeholder.js') : null;
let createPanel = createDefaultPanel;
if (selectedTheme === 'archipelago') {
  let css;
  try {
    const [archipelago, coast] = await Promise.all([
      import('./themes/archipelago.js'),
      import('./themes/coast/panel.js'),
    ]);
    css = document.createElement('link');
    css.rel = 'stylesheet';
    css.href = new URL('./themes/coast/interface.css', import.meta.url).href;
    await new Promise((resolve, reject) => {
      css.addEventListener('load', resolve, { once: true });
      css.addEventListener('error', reject, { once: true });
      document.head.append(css);
    });
    look = archipelago;
    createPanel = coast.createPanel;
  } catch {
    css?.remove();
  }
}
look ??= await import('./themes/islands.js');
const theme = ownLook(look.createWorld ? look : {
  ...look, palette: { ...plainPalette, ...look.palette, ui: look.palette.ui },
}, choice.own);

const { palette } = theme;
const colors = {
  foreground: palette.ink,
  muted: palette.muted ?? palette.teamRoute,
  accent: palette.accent ?? palette.route,
  danger: palette.danger ?? palette.route,
  background: palette.paper ?? palette.surface,
  surface: palette.paper ?? palette.surface,
  border: palette.border,
  ...palette.ui,
};
for (const [key, value] of Object.entries(palette)) {
  if (key.startsWith('--')) document.documentElement.style.setProperty(key, value);
}
for (const [name, color] of Object.entries(colors)) {
  if (color) document.documentElement.style.setProperty(`--map-ui-${name}`, color);
}

dressPage(document, choice);
const sounds = createMapSounds(window, document);

function select(agentId, event) {
  scene.select(agentId);
  panel.select(agentId, event);
}

const makeScene = minimal
  ? (await import('./themes/minimal.js')).createMinimalScene : (await import('./scene/index.js')).createScene;
const scene = makeScene(sceneHost, {
  theme, overlay: panelHost,
  onSelect: select,
  onCharacterPress: sounds.character,
  onSelectTeam: (teamId) => {
    scene.select(null);
    panel.selectTeam?.(teamId);
  },
  onInspectSignal: (signal) => panel.inspectSignal?.(signal),
  onInspectHuman: () => panel.inspectHuman?.(),
  onOverviewDetail: (detail) => displayMode?.setOverviewDetail(detail),
  onInspectEvent: (event) => {
    scene.select(null);
    panel.inspectEvent?.(event);
  },
  onOverflow: (count) => panel.setOverflow?.(count),
  onZoomLevel: (level) => panel.setZoom?.(level),
});
const detailMenu = scene.setRenderMode ? await import('./ui/display-mode.mjs') : null;
const appDetail = window.webkit?.messageHandlers?.mapDetailChoice;
const displayMode = detailMenu?.createDisplayMode(scene.setRenderMode, document, appDetail && {
  choice: window.wolfmuxMapDetail ?? options.get('detail'),
  choose: (choice) => appDetail.postMessage(choice),
}, true) ?? null;
if (appDetail && displayMode) window.addEventListener('wolfmux-map-detail', () => displayMode.setChoice(window.wolfmuxMapDetail));
const coming = createComingView((signal) => request('/api/coming', signal, { denyOnForbidden: false }));
const terminalAccess = createTerminalAccess(requestTerminal, panelHost);
const messagesView = createMessagesView((query, signal) => request(`/api/threads?${query}`, signal), {
  requestChat, requestSend,
});
const parcelLine = createParcelLine({
  request: (path, signal) => request(path, signal),
  showQuestion: (trigger, key) => panel.showParcelQuestion?.(trigger, key),
  getRequests: () => panel.parcelRequests?.(),
  showAlerts: () => panel.showParcelAlerts?.(),
  showActivity: () => panel.showParcelActivity?.(),
  onEvents: (events) => panel.addParcelEvents?.(events),
  watchDialog: terminalAccess.watchDialog,
});
const panel = createPanel(panelHost, {
  sharedNavigation: true,
  messages: messagesView,
  coming: coming.element,
  visibleSignals: () => scene.visibleSignals?.() ?? [],
  getAnimalActivity: (animal) => scene.getAnimalActivity?.(animal),
  onSelect: select,
  onFocusTeam: (teamId) => scene.focusTeam(teamId),
  onFlyTo: (target) => scene.flyTo(target),
  onZoom: (level) => scene.zoom(level),
  onLocateEvent: (event) => scene.locateEvent?.(event),
  requestAgent: (agentId, signal) => request(`/api/agent?agent=${encodeURIComponent(agentId)}`, signal),
  requestLive,
  terminalAccess,
  parcelLine,
  requestSend,
  requestChat,
  requestHire: (project, team, signal) => request(`/api/hire?${new URLSearchParams({ project, team })}`, signal),
  mapActs,
  requestTeamOptions: (signal) => request('/api/team-options', signal),
  modelColors: theme.modelColors,
  modelBadges: theme.modelBadges,
  requestCommands: (signal) => commandRequest(signal),
  submitCommands: (payload, signal) => commandRequest(signal, payload),
  requestAsks: (signal, key) => {
    const params = new URLSearchParams({ summary: '1' });
    if (key) {
      const [project, id] = JSON.parse(key);
      params.set('project', project);
      params.set('id', id);
    }
    return request('/api/asks?' + params, signal, { denyOnForbidden: false });
  },
});
const hasUnsentText = () => panel.hasUnsentText?.() || messagesView.hasUnsentText();
if (appDetail) window.wolfmuxMapHasUnsentText = hasUnsentText;
const navigation = panel.navigation;
let bar;
let searchView;
let mapSnapshot;
if (navigation) {
  const { root, container, brand, attention } = navigation;
  bar = createMapBar(container, brand, attention);
  navigation.focusSearch = () => bar.focus('search');
  const mount = (id, view) => {
    bar.set(id, view.button);
    root.append(view.dialog);
    terminalAccess.watchDialog(view.dialog);
  };
  const teamId = (project, name) => mapSnapshot?.projects?.find(({ id }) => id === project)?.teams.find((team) => team.name === name)?.id;
  searchView = createSearchView((query, signal) => request(`/api/search?${query}`, signal, { denyOnForbidden: false }), {
    getSnapshot: () => mapSnapshot,
    getSignals: () => panel.inspectSignal ? scene.visibleSignals?.() ?? [] : [],
    hasTeam: (project, name) => Boolean(teamId(project, name)),
    onTeam: (project, name) => panel.jumpFromSearch({ team: teamId(project, name) }),
    onJump: (target, event) => panel.jumpFromSearch(target, event),
  });
  mount('search', searchView);
  messagesView.setUnread(null);
  if (panel.showRecentMail) messagesView.addRecentMail(panel.showRecentMail);
  mount('messages', messagesView);
  mount('schedules', createSchedulesView((signal) => request('/api/schedules', signal, { denyOnForbidden: false })));
  mount('rules', createRulesView((signal) => request('/api/rules', signal)));
  bar.set('board', parcelLine.entry({}, 'Board'));
  const detail = displayMode ?? unavailableMapDetail(document);
  bar.set('detail', detail.button, detail.element);
}
parcelLine.restore();
addPicker(panelHost, {
  window, choice, accessKey, teamNames: () => knownTeams, hasUnsentText, sounds,
}, bar && ((button) => bar.set('theme', button))).catch(() => {}); // The Map works without the button.
const mapStatus = createMapStatus(panelHost.querySelector(':scope > :is(.wm-ui, .bay-ui)'));
const monitor = mountMonitor(panelHost, bar && ((button) => bar.set('agents', button)));
createBreakerView(panelHost, (signal) => request('/api/breaker', signal), bar && ((button) => bar.set('warnings', button)));

function setSceneUnavailable(unavailable) {
  sceneHost.classList.toggle('wm-scene-unavailable', unavailable);
  mapStatus.setSceneUnavailable(unavailable);
}

if (scene.canvas) {
  scene.canvas.addEventListener('webglcontextlost', () => setSceneUnavailable(true));
  scene.canvas.addEventListener('webglcontextrestored', () => setSceneUnavailable(false));
} else {
  setSceneUnavailable(true);
}

let cursor = null;
let knownTeams = [];
let polling = null;
let lastSnapshotAt = null;
let lastEventUpdate = null;
let lastSnapshotData = null;
let githubSnapshot;
let lastGithubMarks = '[]';
let ageTimer = null;
let denied = false;
const SNAPSHOT_POLL_MS = 2_000;
const EVENT_POLL_MS = 1_000;
const POLL_TIMEOUT_MS = 5_000;

async function getResponse(path, signal, { denyOnForbidden = true } = {}) {
  const response = await fetch(path, { signal, headers: { 'X-Wolfmux-Map-Key': accessKey } });
  if (denyOnForbidden && response.status === 403 && !signal?.aborted) denyAccess();
  if (!response.ok) {
    const error = new Error(`HTTP ${response.status}`);
    error.status = response.status;
    throw error;
  }
  return response;
}

async function request(path, signal, options) {
  const response = await getResponse(path, signal, options);
  return response.json();
}

const COMMAND_ERRORS = new Set([
  'bad_request', 'forbidden', 'not_found', 'state', 'busy', 'id_reused', 'taken', 'rate', 'store',
]);
const COMMAND_ITEM_ERRORS = new Set([
  'bad_reason', 'bad_item', 'duplicate', 'not_blocked', 'blocked_again', 'no_such_task',
  'other_assignee', 'store_not_supported', 'not_open', 'changed', 'no_such_ask',
]);
// The one refusal whose text the page needs: it names the character.
const UNSEEN_ANSWER = /^The answer has a character that cannot be shown \((U\+[0-9A-F]{4,6})\)\.$/;

async function commandRequest(signal, payload) {
  const headers = { 'X-Wolfmux-Map-Key': accessKey };
  const options = { signal, cache: 'no-store', headers };
  if (payload) {
    headers['Content-Type'] = 'application/json';
    options.method = 'POST';
    options.body = JSON.stringify(payload);
  }
  const response = await fetch('/api/commands', options);
  const answer = await response.json().catch(() => null);
  if (response.ok && answer) return answer;

  const error = new Error(`HTTP ${response.status}`);
  error.status = response.status;
  const details = answer?.error;
  if (COMMAND_ERRORS.has(details?.code)) {
    const items = Array.isArray(details.items) ? details.items.filter((item) =>
      Number.isInteger(item?.n) && item.n >= 0 && item.n < 20 && COMMAND_ITEM_ERRORS.has(item.code)
    ).map(({ n, code, text }) => {
      const character = payload?.kind === 'answer' && code === 'bad_reason' && UNSEEN_ANSWER.exec(text)?.[1];
      return character ? { n, code: 'unseen_answer', character } : { n, code };
    }) : [];
    error.data = { why: details.code, items };
  }
  throw error;
}

// The whole 403 body for a screen the map never shows. Matched as text, so an extra or
// repeated key does not pass for it.
const PRIVATE_SCREEN = /^[ \t\r\n]*\{[ \t\r\n]*"why"[ \t\r\n]*:[ \t\r\n]*"private"[ \t\r\n]*\}[ \t\r\n]*$/;

// The answer is an agent's screen and can hold secrets: it goes to the caller only, never
// into an error, a log or a cache.
async function requestLive(agentId, signal) {
  const response = await fetch(`/api/live?agent=${encodeURIComponent(agentId)}`, {
    signal, cache: 'no-store', headers: { 'X-Wolfmux-Map-Key': accessKey },
  });
  if (!response.ok) {
    const error = new Error(`HTTP ${response.status}`);
    error.status = response.status;
    if (response.status === 403) {
      const body = await response.text().catch(() => '');
      if (PRIVATE_SCREEN.test(body)) error.why = 'private';
      else if (!signal?.aborted) denyAccess();
    }
    throw error;
  }
  try {
    return await response.json();
  } catch {
    // The parser's own message quotes the text it could not read.
    signal?.throwIfAborted();
    throw new Error('Unreadable live answer');
  }
}

async function requestTerminal(path, { body, secret, ticket, signal, stream, keepalive = false } = {}) {
  const headers = { 'X-Wolfmux-Map-Key': accessKey };
  if (secret) headers['X-Map-Term'] = secret;
  if (ticket) headers['X-Map-Ticket'] = ticket;
  const options = { headers, signal, cache: 'no-store', keepalive };
  if (!stream) {
    const limit = AbortSignal.timeout(10_000);
    options.signal = signal ? AbortSignal.any([signal, limit]) : limit;
  }
  if (body !== undefined) {
    headers['Content-Type'] = 'application/json';
    options.method = 'POST';
    options.body = JSON.stringify(body);
  }
  const response = await fetch('/api/term' + path, options);
  if (!response.ok) {
    const data = await response.json().catch(() => null);
    throw Object.assign(new Error(typeof data?.text === 'string' ? data.text : 'Terminal request failed.'), {
      status: response.status, code: data?.error, expected: data?.expected,
    });
  }
  if (stream) return response.body;
  return response.status === 204 ? {} : response.json();
}

// Sends one message as "the map". Every call takes its own page token, so none can be too old.
// The text goes into the request body only. A failure carries the server's word `why`;
// without one the outcome is not known.
async function requestSend({ agent, text, id }, signal) {
  let token;
  try {
    ({ token } = await request('/api/session', signal));
    if (typeof token !== 'string' || !token) throw new Error('No token');
    signal?.throwIfAborted();
  } catch {
    throw Object.assign(new Error('No session'), { why: 'session' });
  }
  const response = await fetch('/api/send', {
    method: 'POST', signal, cache: 'no-store',
    headers: {
      'X-Wolfmux-Map-Key': accessKey, 'X-Wolfmux-Map-Token': token, 'Content-Type': 'application/json',
    },
    body: JSON.stringify({ agent, text, id }),
  });
  const answer = await response.json().catch(() => null);
  if (response.ok) return answer;
  if (response.status === 403 && answer?.why !== 'token') denyAccess();
  throw Object.assign(new Error(`HTTP ${response.status}`), {
    status: response.status, why: answer?.why, retry: answer?.retry,
  });
}

async function requestChat(agent, { before, after }, signal) {
  if (denied) throw Object.assign(new Error('Chat access ended.'), { status: 403 });
  const params = new URLSearchParams({ agent });
  if (before) params.set('before', before);
  if (after) params.set('after', after);
  const response = await fetch('/api/chat?' + params, {
    signal: AbortSignal.any([signal, AbortSignal.timeout(4500)]),
    headers: { 'X-Wolfmux-Map-Key': accessKey },
    cache: 'no-store',
  });
  const answer = await response.json().catch(() => null);
  if (!response.ok || !answer) {
    if (response.status === 403 && answer?.why !== 'private' && !signal.aborted) denyAccess();
    throw Object.assign(new Error('Chat is unavailable.'), { why: answer?.why, status: response.status });
  }
  return answer;
}

async function pollSnapshot(signal) {
  const snapshot = await request('/api/snapshot', signal);
  if (signal.aborted) return;
  lastSnapshotAt = snapshot.at;
  // The server can serve the same observation on several polls. Its response
  // clock advances independently, so avoid rebuilding the map just for that.
  const serialized = JSON.stringify({ ...snapshot, served_at: undefined, stale_seconds: undefined });
  if (serialized === lastSnapshotData) return;
  displayMode?.setMachineStatus(snapshot.machine_status);
  // Keep PRs out of the existing trouble marks and courier stream. GitHub
  // scene labels use only the approved per-agent facts.
  mapSnapshot = snapshot;
  knownTeams = (snapshot.projects ?? []).flatMap(({ teams }) => teams.map(({ name }) => name));
  searchView?.setProjects();
  scene.setSnapshot({
    ...renameSnapshot(snapshot, choice.own?.names ?? {}),
    trouble: snapshot.trouble?.filter(({ kind }) => kind !== 'github_pr'),
    recent_events: snapshot.recent_events?.filter(({ kind }) => kind !== 'github_pr'),
  });
  panel.setSnapshot(snapshot);
  monitor.setSnapshot(snapshot);
  mapStatus.setSnapshot(snapshot);
  githubSnapshot = snapshot.github?.on ? snapshot : undefined;
  updateGithubMarks();
  lastSnapshotData = serialized;
}

function updateGithubMarks() {
  if (!scene.setGithubMarks) return;
  const marks = sceneGithubMarks(githubSnapshot);
  const signature = JSON.stringify(marks);
  if (signature === lastGithubMarks) return;
  lastGithubMarks = signature;
  scene.setGithubMarks(marks);
}

async function pollEvents(signal, session) {
  const path = cursor === null
    ? '/api/events'
    : `/api/events?after=${encodeURIComponent(cursor)}`;
  const requestedAt = Date.now();
  const response = await getResponse(path, signal);
  const result = await response.json();
  if (signal.aborted) return;
  cursor = result.cursor;
  lastEventUpdate = Date.now();
  scene.setEventConnection?.(true);
  // Keep the first boundary across every page of the backlog. Older servers
  // have a whole-second HTTP Date, so treat that ambiguous second as history.
  if (session.eventCutoff === null) {
    const receivedAt = Date.parse(result.received_at);
    const responseDate = Date.parse(response.headers.get('Date'));
    const fallback = Number.isFinite(responseDate) ? responseDate + 1_000 : requestedAt;
    session.eventCutoff = Number.isFinite(receivedAt) ? receivedAt : fallback;
  }
  const earlier = [];
  const live = [];
  for (const event of result.events) {
    if (Date.parse(event.at) >= session.eventCutoff) live.push(event);
    else earlier.push(event);
  }
  const githubEventsId = result.github?.events_id;
  if (earlier.length) panel.addEvents(earlier, { highlight: false, githubEventsId });
  if (!live.length) return;
  const sceneEvents = live.filter(({ kind }) => kind !== 'github_pr');
  if (sceneEvents.length) scene.playEvents(sceneEvents);
  panel.addEvents([...sceneEvents, ...live.filter(({ kind }) => kind === 'github_pr')], { githubEventsId });
}

function setConnection(events, snapshot) {
  panel.setConnection(events, lastSnapshotAt, snapshot, lastEventUpdate);
  mapStatus.setConnection(events, snapshot);
  monitor.setConnection(snapshot);
}

function repeat(session, poll, interval) {
  const lifetime = session.controller.signal;
  const run = async () => {
    if (lifetime.aborted || document.hidden) return;
    const request = new AbortController();
    const cancel = () => request.abort();
    lifetime.addEventListener('abort', cancel, { once: true });
    const deadline = setTimeout(cancel, POLL_TIMEOUT_MS);
    let status = 'lost';
    try {
      await poll(request.signal, session);
      if (!request.signal.aborted) status = 'live';
    } catch {
      // The last displayed data keeps its original age while we reconnect.
    } finally {
      clearTimeout(deadline);
      lifetime.removeEventListener('abort', cancel);
    }
    if (lifetime.aborted) return;
    if (poll === pollEvents && status === 'lost') {
      session.eventCutoff = null;
      scene.setEventConnection?.(false);
    }
    session.health.set(poll, status);
    setConnection(
      session.health.get(pollEvents) ?? 'pending',
      session.health.get(pollSnapshot) ?? 'pending',
    );
    syncReplayAvailability();
    const timer = setTimeout(() => {
      session.timers.delete(timer);
      run();
    }, interval);
    session.timers.add(timer);
  };
  run();
}

function syncReplayAvailability() {
  scene.setReplayAllowed?.(Boolean(polling && panel.hasCurrentData?.()));
}

function stopPolling() {
  coming.pause();
  terminalAccess.pause();
  panel.setQuestionsActive?.(false);
  scene.setReplayAllowed?.(false);
  scene.setEventConnection?.(false);
  if (!polling) return;
  polling.controller.abort();
  polling.timers.forEach(clearTimeout);
  polling = null;
}

function stopPageWork() {
  stopPolling();
  if (ageTimer !== null) {
    clearInterval(ageTimer);
    ageTimer = null;
  }
}

function denyAccess() {
  if (denied) return;
  denied = true;
  stopPolling();
  setConnection('lost', 'lost');
  const notice = document.createElement('p');
  notice.className = 'wm-map-auth-error';
  notice.setAttribute('role', 'alert');
  notice.textContent = 'This page has no valid key. Run teamctl map again.';
  document.body.append(notice);
}

function syncVisibility() {
  if (document.hidden) {
    stopPageWork();
    return;
  }
  if (ageTimer === null && panel.updateAge) {
    panel.updateAge();
    updateGithubMarks();
    ageTimer = setInterval(() => {
      panel.updateAge();
      updateGithubMarks();
      syncReplayAvailability();
    }, 1_000);
  }
  if (!polling && !denied) {
    polling = {
      controller: new AbortController(),
      timers: new Set(),
      health: new Map(),
      eventCutoff: null,
    };
    setConnection('pending', 'pending');
    coming.start();
    terminalAccess.start();
    panel.setQuestionsActive?.(true);
    repeat(polling, pollSnapshot, SNAPSHOT_POLL_MS);
    repeat(polling, pollEvents, EVENT_POLL_MS);
  }
}

document.addEventListener('visibilitychange', syncVisibility);
window.addEventListener('pagehide', stopPageWork);
window.addEventListener('pagehide', () => terminalAccess.pageExit());
window.addEventListener('pageshow', syncVisibility);
syncVisibility();
