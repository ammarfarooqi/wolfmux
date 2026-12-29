import { createScene } from './scene/index.js';
import * as islands from './themes/islands.js';
import * as placeholder from './themes/placeholder.js';
import { createPanel as createDefaultPanel } from './ui/index.js';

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
const defaultTheme = 'archipelago';
const requested = new URLSearchParams(window.location.search).get('theme');
const selectedTheme = requested === 'islands' || requested === 'placeholder' || requested === 'archipelago'
  ? requested : defaultTheme;
let look = selectedTheme === 'placeholder' ? placeholder : islands;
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
const theme = look.createWorld ? look : {
  ...look, palette: { ...placeholder.palette, ...look.palette, ui: look.palette.ui },
};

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

function select(agentId) {
  scene.select(agentId);
  panel.select(agentId);
}

const scene = createScene(sceneHost, {
  theme, overlay: panelHost,
  onSelect: select,
  onSelectTeam: (teamId) => {
    scene.select(null);
    panel.selectTeam?.(teamId);
  },
  onInspectEvent: (event) => {
    scene.select(null);
    panel.inspectEvent?.(event);
  },
  onOverflow: (count) => panel.setOverflow?.(count),
});
const panel = createPanel(panelHost, {
  onSelect: select,
  onFocusTeam: (teamId) => scene.focusTeam(teamId),
  onFlyTo: (target) => scene.flyTo(target),
  onZoom: (level) => scene.zoom(level),
  modelColors: theme.modelColors,
  modelBadges: theme.modelBadges,
});

let cursor = null;
let polling = null;
let lastSnapshotAt = null;
let denied = false;

async function request(path, signal) {
  const response = await fetch(path, { signal, headers: { 'X-Wolfmux-Map-Key': accessKey } });
  if (response.status === 403 && !signal.aborted) denyAccess();
  if (!response.ok) throw new Error(`HTTP ${response.status}`);
  return response.json();
}

async function pollSnapshot(signal) {
  const snapshot = await request('/api/snapshot', signal);
  if (signal.aborted) return;
  lastSnapshotAt = snapshot.at;
  scene.setSnapshot(snapshot);
  panel.setSnapshot(snapshot);
}

async function pollEvents(signal) {
  const path = cursor === null
    ? '/api/events'
    : `/api/events?after=${encodeURIComponent(cursor)}`;
  const result = await request(path, signal);
  if (signal.aborted) return;
  cursor = result.cursor;
  scene.playEvents(result.events);
  panel.addEvents(result.events);
}

function repeat(session, poll, interval) {
  const signal = session.controller.signal;
  const run = async () => {
    try {
      await poll(signal);
      if (signal.aborted) return;
      session.health.set(poll, true);
    } catch {
      if (signal.aborted) return;
      session.health.set(poll, false);
    }
    panel.setConnection(
      [...session.health.values()].every(Boolean) ? 'live' : 'lost',
      lastSnapshotAt,
    );
    const timer = setTimeout(() => {
      session.timers.delete(timer);
      run();
    }, interval);
    session.timers.add(timer);
  };
  run();
}

function stopPolling() {
  if (!polling) return;
  polling.controller.abort();
  polling.timers.forEach(clearTimeout);
  polling = null;
}

function denyAccess() {
  if (denied) return;
  denied = true;
  stopPolling();
  panel.setConnection('lost', lastSnapshotAt);
  const notice = document.createElement('p');
  notice.className = 'wm-map-auth-error';
  notice.setAttribute('role', 'alert');
  notice.textContent = 'This page has no valid key. Run teamctl map again.';
  document.body.append(notice);
}

function syncVisibility() {
  if (document.hidden) {
    stopPolling();
  } else if (!polling && !denied) {
    polling = {
      controller: new AbortController(),
      timers: new Set(),
      health: new Map(),
    };
    repeat(polling, pollSnapshot, 10_000);
    repeat(polling, pollEvents, 1_000);
  }
}

document.addEventListener('visibilitychange', syncVisibility);
window.addEventListener('pagehide', stopPolling);
window.addEventListener('pageshow', syncVisibility);
syncVisibility();
