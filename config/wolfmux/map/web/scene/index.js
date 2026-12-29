import { Color, Scene, Vector3, WebGLRenderer } from '../vendor/three.module.min.js';
import { createBatches } from './batches.js';
import { createCamera } from './camera.js';
import { createCouriers } from './couriers.js';
import { createLabels } from './labels.js';
import { createLayout } from './layout.js';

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

export function createScene(canvasHost, { theme, onSelect }) {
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

  function resize() {
    const width = canvasHost.clientWidth;
    const height = canvasHost.clientHeight;
    if (!width || !height) return;
    renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 1.5));
    renderer.setSize(width, height, false);
    camera.resize(width, height);
    if (map && fitOnResize) camera.fit(extent(map.rooms));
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
      const projected = camera.screen(new Vector3(seat.x, 0.65, seat.z + 0.53));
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
    batches.add(theme.room, { width, depth, hub, parked }, x, 0, z);
    if (room.annex) return;
    const ids = new Set(parked ? room.teams.map(({ id }) => id) : [room.team?.id]);
    const problems = snapshotTrouble.filter(({ team, agent }) => parked
      ? ids.has(team) || map.parkedAgents.has(agent) : ids.has(team) && !agent);
    const type = problems.length ? 'wm-map-room wm-map-problem' : 'wm-map-room';
    const label = labels.make(
      displayText(room.name, problems, theme),
      new Vector3(x, 0.32, z + depth / 2),
      type, 87,
      [room.name, ...problems.map(({ text }) => text)].join('\n'),
    );
    staticLabels.push(label);
  }

  function addSeat(seat, snapshotTrouble) {
    const { x, z, agent, isLead, isHuman } = seat;
    const { state } = agent;
    batches.add(theme.desk, { state, isHuman }, x, 0, z - 0.27);
    batches.add(theme.character, { state, isLead, isHuman }, x, 0, z + 0.53);
    const problems = snapshotTrouble.filter(({ agent: id, kind }) =>
      id === agent.id || (isHuman && kind === 'human_mail'));
    const type = problems.length ? 'wm-map-problem' : state === 'stopped' ? 'wm-map-stopped' : '';
    const priority = problems.length ? 94 : isHuman ? 83 : isLead ? 77 : state === 'running' ? 60 : 20;
    const name = isHuman ? 'Human' : agent.role;
    const label = labels.make(
      displayText(name, problems, theme), new Vector3(x, 1.25, z + 0.53),
      type, priority, [name, ...problems.map(({ text }) => text)].join('\n'),
    );
    staticLabels.push(label);
    agents.set(agent.id, { seat, label, priority });
  }

  function select(agentId) {
    const prior = agents.get(selected);
    if (prior) {
      prior.label.priority = prior.priority;
      prior.label.node.classList.remove('wm-map-chosen');
    }
    selected = agentId;
    const entry = agents.get(selected);
    if (entry) {
      entry.label.priority = 105;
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
    staticLabels.forEach(({ node }) => node.remove());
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
    if (first) camera.fit(bounds);
    invalidate();
  }

  function focusTeam(teamId) {
    if (!map) return;
    const room = map.teams.get(teamId);
    if (teamId !== null && !room) return;
    fitOnResize = teamId === null;
    camera.fit(room ? extent(map.rooms.filter((entry) => entry === room ||
      (entry.annex && entry.team.id === teamId))) : extent(map.rooms));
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
