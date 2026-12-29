import { createScene } from './scene/index.js';
import * as islands from './themes/islands.js';
import * as placeholder from './themes/placeholder.js';
import { createPanel } from './ui/index.js';

const sceneHost = document.querySelector('#scene');
const panelHost = document.querySelector('#panel');
const look = new URLSearchParams(window.location.search).get('theme') === 'placeholder'
  ? placeholder : islands;
const theme = { ...look, palette: { ...placeholder.palette, ...look.palette, ui: look.palette.ui } };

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
  onSelectTeam: (teamId) => panel.selectTeam?.(teamId),
  onInspectEvent: (event) => panel.inspectEvent?.(event),
  onOverflow: (count) => panel.setOverflow?.(count),
});
const panel = createPanel(panelHost, {
  onSelect: select,
  onFocusTeam: (teamId) => scene.focusTeam(teamId),
  onFlyTo: (target) => scene.flyTo(target),
  modelColors: theme.modelColors,
  modelBadges: theme.modelBadges,
});

let cursor = null;
let polling = null;
let lastSnapshotAt = null;

async function request(path, signal) {
  const response = await fetch(path, { signal });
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

function syncVisibility() {
  if (document.hidden) {
    stopPolling();
  } else if (!polling) {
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
