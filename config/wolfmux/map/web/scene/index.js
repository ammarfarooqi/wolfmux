import { Color, Scene, Vector3, WebGLRenderer } from '../vendor/three.module.min.js';
import { createBatches } from './batches.js';
import { createCamera } from './camera.js';
import { createCouriers } from './couriers.js';
import { createLabels } from './labels.js';
import { createLayout } from './layout.js';
import { observeOverlay } from './overlay.js';

function extent(rooms) {
  return {
    minX: Math.min(...rooms.map((room) => room.x - room.width / 2)),
    maxX: Math.max(...rooms.map((room) => room.x + room.width / 2)),
    minZ: Math.min(...rooms.map((room) => room.z - room.depth / 2)),
    maxZ: Math.max(...rooms.map((room) => room.z + room.depth / 2)),
  };
}

function displayText(name, problems, theme) {
  if (!problems.length) return name;
  const markers = new Set(problems.map(({ kind }) => theme.palette.markers?.[kind] ?? '!'));
  return `${[...markers].join(' ')} ${name}`;
}

function unavailable(host) {
  const notice = document.createElement('p');
  notice.className = 'wm-map-unavailable';
  notice.textContent = 'The 3D map requires WebGL 2. Team details are available in the panel.';
  host.append(notice);
  return { setSnapshot() {}, playEvents() {}, select() {}, focusTeam() {}, dispose: () => notice.remove() };
}

export function createScene(canvasHost, { theme, onSelect, overlay }) {
  let renderer;
  try {
    renderer = new WebGLRenderer({ antialias: true });
  } catch {
    return unavailable(canvasHost);
  }

  const world = new Scene();
  world.background = new Color(theme.background);
  world.add(...theme.lights());
  const canvas = renderer.domElement;
  canvas.className = 'wm-map-canvas';
  canvas.tabIndex = 0;
  canvas.setAttribute('aria-label', 'Team map. Drag or use arrow keys to pan. Shift and drag or use Shift and arrow keys to rotate. Scroll or use plus and minus to zoom.');
  canvasHost.append(canvas);

  const layout = createLayout();
  const camera = createCamera(canvas, invalidate, click);
  const labels = createLabels(canvasHost, camera);
  const reducedMotion = matchMedia('(prefers-reduced-motion: reduce)');
  const couriers = createCouriers(world, labels, theme, reducedMotion);
  const listeners = new AbortController();
  const options = { signal: listeners.signal };
  let map = null;
  let batches = null;
  let signature = null;
  let staticLabels = [];
  const agents = new Map();
  let selected = null;
  let frame = null;
  let wakeup = null;
  let fitOnResize = true;
  let focusedTeam = null;
  let disposed = false;

  function cancelFrame() {
    if (frame !== null) cancelAnimationFrame(frame);
    if (wakeup !== null) clearTimeout(wakeup);
    frame = null;
    wakeup = null;
  }

  function invalidate() {
    if (disposed || document.hidden || frame !== null) return;
    if (wakeup !== null) clearTimeout(wakeup);
    wakeup = null;
    frame = requestAnimationFrame(render);
  }

  function render(now) {
    frame = null;
    const eventLabels = couriers.update(now, map);
    labels.draw([...staticLabels, ...eventLabels]);
    renderer.render(world, camera.camera);
    if (couriers.isMoving()) invalidate();
    else {
      const delay = couriers.delay(now, map);
      if (Number.isFinite(delay)) wakeup = setTimeout(invalidate, delay);
    }
  }

  function fitCurrent() {
    if (!map || !fitOnResize) return;
    const room = map.teams.get(focusedTeam);
    const rooms = room ? map.rooms.filter((entry) => entry === room ||
      (entry.annex && entry.team.id === focusedTeam)) : map.rooms;
    camera.fit(extent(rooms), !room);
  }

  const overlayObserver = observeOverlay(overlay, canvasHost, (insets) => {
    if (camera.setInsets(insets)) {
      fitCurrent();
      invalidate();
    }
  });

  function resize() {
    const width = canvasHost.clientWidth;
    const height = canvasHost.clientHeight;
    if (!width || !height) return;
    renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 1.5));
    renderer.setSize(width, height, false);
    camera.resize(width, height);
    overlayObserver.measure();
    fitCurrent();
    invalidate();
  }

  function click(point) {
    fitOnResize = false;
    const picks = [...agents.values()].filter(({ label, seat }) => !seat.isHuman && label.rect &&
      point.x >= label.rect.left && point.x <= label.rect.right &&
      point.y >= label.rect.top && point.y <= label.rect.bottom);
    if (picks.length) {
      onSelect?.(picks[0].seat.agent.id);
      return;
    }
    let nearest = null;
    let minimum = 13;
    for (const { seat } of agents.values()) {
      if (seat.isHuman) continue;
      const scale = seat.scale ?? 1;
      const projected = camera.screen(new Vector3(
        seat.x, 0.65 * scale, seat.agent.state === 'stopped' ? seat.z : seat.z + 0.53,
      ));
      const distance = Math.hypot(point.x - projected.x, point.y - projected.y);
      if (!projected.outside && distance < minimum) {
        nearest = seat;
        minimum = distance;
      }
    }
    onSelect?.(nearest?.agent.id ?? null);
  }

  function addRoom(room, snapshotTrouble) {
    const { x, z, width, depth, hub = false, parked = false } = room;
    batches.add(theme.room, { width, depth, hub, parked, stopped: Boolean(room.stopped) }, x, 0, z);
    if (room.annex) return;
    const ids = new Set(parked ? room.teams.map(({ id }) => id) : [room.team?.id]);
    const restingIds = new Set(room.seats.filter(({ scale }) => scale).map(({ agent }) => agent.id));
    const problems = snapshotTrouble.filter(({ team, agent }) => parked
      ? ids.has(team) || map.parkedAgents.has(agent) : ids.has(team) && (!agent || restingIds.has(agent)));
    const type = problems.length ? 'wm-map-room wm-map-problem' : 'wm-map-room';
    const label = labels.make(
      displayText(room.name, problems, theme),
      new Vector3(x, 0.32, z + depth / 2),
      type, 80,
      [room.name, ...problems.map(({ text }) => text)].join('\n'),
    );
    label.connect = true;
    staticLabels.push(label);
    if (room.stopped) {
      const stoppedLabel = labels.make(
        `${room.stopped} stopped`, new Vector3(x, 0.65, z - depth / 2 + 1.05), 'wm-map-stopped', 35,
      );
      staticLabels.push(stoppedLabel);
    }
  }

  function addSeat(seat, snapshotTrouble) {
    const { x, z, agent, isLead, isHuman, scale = 1 } = seat;
    const { state } = agent;
    if (state === 'running') batches.add(theme.desk, { state, isHuman }, x, 0, z - 0.27);
    batches.add(theme.character, { state, isLead, isHuman }, x, 0,
      state === 'running' ? z + 0.53 : z, scale);
    const problems = snapshotTrouble.filter(({ agent: id, kind }) =>
      id === agent.id || (isHuman && kind === 'human_mail'));
    const type = [state === 'stopped' && 'wm-map-stopped', problems.length && 'wm-map-problem'].filter(Boolean).join(' ');
    const priority = problems.length ? 96 : isHuman ? 95 : isLead ? 92 : state === 'running' ? 90 : 20;
    const name = isHuman ? 'Human' : agent.role;
    const label = labels.make(
      displayText(name, problems, theme),
      new Vector3(x, 1.25 * scale, state === 'running' ? z + 0.53 : z),
      `wm-map-agent ${type}`, priority, [name, ...problems.map(({ text }) => text)].join('\n'),
    );
    label.skip = state === 'stopped';
    label.connect = true;
    if (state === 'running') label.feet = new Vector3(x, 0, z + 0.53);
    staticLabels.push(label);
    agents.set(agent.id, { seat, label, priority });
  }

  function select(agentId) {
    const prior = agents.get(selected);
    if (prior) {
      prior.label.priority = prior.priority;
      prior.label.skip = prior.seat.agent.state === 'stopped';
      prior.label.node.classList.remove('wm-map-chosen');
    }
    selected = agentId;
    const entry = agents.get(selected);
    if (entry) {
      entry.label.priority = entry.seat.agent.state === 'stopped' ? 75 : 105;
      entry.label.skip = false;
      entry.label.node.classList.add('wm-map-chosen');
    }
    invalidate();
  }

  function setSnapshot(snapshot) {
    const nextMap = layout(snapshot);
    const trouble = snapshot.trouble ?? [];
    const nextSignature = JSON.stringify([
      nextMap.rooms.map((room) => [
        room.team?.id, room.name, room.x, room.z, room.teams?.map(({ id }) => id), room.hub,
        room.seats.map(({ agent }) => [agent.id, agent.role, agent.kind, agent.state]),
      ]),
      trouble.map(({ kind, team, agent, text }) => [kind, team, agent, text]),
    ]);
    const first = !map;
    map = nextMap;
    if (signature === nextSignature) return;
    signature = nextSignature;

    batches?.dispose();
    batches = createBatches();
    staticLabels.forEach(({ node, line }) => { node.remove(); line?.remove(); });
    staticLabels = [];
    agents.clear();
    const bounds = extent(map.rooms);
    batches.add(theme.ground, {
      width: bounds.maxX - bounds.minX + 4,
      depth: bounds.maxZ - bounds.minZ + 4,
    }, (bounds.minX + bounds.maxX) / 2, 0, (bounds.minZ + bounds.maxZ) / 2);
    map.rooms.forEach((room) => addRoom(room, trouble));
    map.seats.forEach((seat) => addSeat(seat, trouble));
    world.add(batches.build());
    select(selected);
    if (first) fitCurrent();
    invalidate();
  }

  function focusTeam(teamId) {
    if (!map || (teamId !== null && !map.teams.has(teamId))) return;
    focusedTeam = teamId;
    fitOnResize = true;
    fitCurrent();
  }

  function playEvents(events) {
    couriers.push(events);
    if (events.length) invalidate();
  }

  const observer = new ResizeObserver(resize);
  observer.observe(canvasHost);
  resize();

  document.addEventListener('visibilitychange', () => {
    if (document.hidden) {
      cancelFrame();
      couriers.pause(performance.now());
    } else {
      couriers.resume(performance.now());
      invalidate();
    }
  }, options);
  reducedMotion.addEventListener('change', invalidate, options);
  canvas.addEventListener('pointerdown', () => { fitOnResize = false; }, options);
  canvas.addEventListener('wheel', () => { fitOnResize = false; }, { ...options, passive: true });
  canvas.addEventListener('keydown', () => { fitOnResize = false; }, options);

  function dispose() {
    disposed = true;
    listeners.abort();
    observer.disconnect();
    overlayObserver.dispose();
    cancelFrame();
    couriers.dispose();
    labels.dispose();
    camera.dispose();
    batches?.dispose();
    renderer.dispose();
    canvas.remove();
  }

  return { setSnapshot, playEvents, select, focusTeam, dispose };
}
