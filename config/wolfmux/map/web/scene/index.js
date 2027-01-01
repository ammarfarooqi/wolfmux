import { stepLabel } from '../ui/live-activity.mjs';
import { Color, Scene, Vector3, WebGLRenderer } from '../vendor/three.module.min.js';
import { currentTask, lastWrite, roleJob, taskTitle } from './activity.js';
import { createBatches, disposeObject } from './batches.js';
import { createCamera } from './camera.js';
import { createCouriers } from './couriers.js';
import { createLabels } from './labels.js';
import { createIslandEvents } from './island-events.js';
import { createIslandLayout } from './island-layout.js';
import { createIslandWorld } from './island-world.js';
import { createLayout } from './layout.js';
import { observeOverlay, overlayObstacle } from './overlay.js';
import { createGithubMarkNodes } from './github-marks.mjs';
import { createThemedScene } from './themed-scene.js';
import { createFigureReactions, tryReaction } from './figure-reactions.js';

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

function unavailable() {
  return { setSnapshot() {}, playEvents() {}, select() {}, focusTeam() {}, flyTo() {}, zoom() {}, dispose() {} };
}

export function createScene(canvasHost, config) {
  const { theme, onSelect, onSelectTeam, onInspectEvent, onCharacterPress, onOverflow, overlay } = config;
  if (theme.createWorld) {
    try {
      return createThemedScene(canvasHost, config);
    } catch {
      return unavailable();
    }
  }
  const islands = Boolean(theme.layoutHints);
  let renderer;
  try {
    renderer = new WebGLRenderer({ antialias: true, alpha: islands });
  } catch {
    return unavailable();
  }

  const world = new Scene();
  let lighting = null;
  let cloudSea = null;
  let hourKey = null;
  if (islands) {
    renderer.shadowMap.enabled = true;
    renderer.shadowMap.autoUpdate = false;
  } else {
    world.background = new Color(theme.background);
    world.add(...theme.lights());
  }
  const canvas = renderer.domElement;
  canvas.className = 'wm-map-canvas';
  canvas.tabIndex = 0;
  canvas.setAttribute('aria-label', 'Team map. Drag or use arrow keys to pan. Shift and drag or use Shift and arrow keys to rotate. Scroll or use plus and minus to zoom.');
  canvasHost.append(canvas);

  const layout = islands ? createIslandLayout(theme) : createLayout();
  const camera = createCamera(canvas, invalidate, click);
  const labels = createLabels(canvasHost, camera);
  const markNodes = createGithubMarkNodes(labels.appendMark);
  const islandBounds = new WeakMap();
  let githubMarks = [];

  function boundsForIsland(room) {
    if (!islandBounds.has(room)) islandBounds.set(room, {
      min: { x: room.x - room.width / 2, y: 0, z: room.z - room.depth / 2 },
      max: { x: room.x + room.width / 2, y: 0, z: room.z + room.depth / 2 },
    });
    return islandBounds.get(room);
  }
  const reducedMotion = theme.still ? { matches: true, addEventListener() {} }
    : matchMedia('(prefers-reduced-motion: reduce)');
  const couriers = islands
    ? createIslandEvents(world, labels, theme, reducedMotion, onInspectEvent, onOverflow)
    : createCouriers(world, labels, theme, reducedMotion);
  const listeners = new AbortController();
  const options = { signal: listeners.signal };
  let map = null;
  let islandView = null;
  let sampleAt = null;
  let batches = null;
  let signature = null;
  let layoutSignature = null;
  let staticLabels = [];
  const agents = new Map();
  const roomLabels = new Map();
  let selected = null;
  let hovered = null;
  let frame = null;
  let wakeup = null;
  let fitOnResize = true;
  let focusedTeam = null;
  let disposed = false;

  const reactions = createFigureReactions({
    scene: world,
    invalidate,
    reduced: () => reducedMotion.matches,
    target: ({ kind, id }) => {
      const actor = kind === 'agent' && islandView?.actors.get(id);
      return actor && { nodes: [actor.object], proxy: actor.object };
    },
  });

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

  function viewportLabels() {
    if (!islandView) return;
    const zoomed = camera.viewSize() <= 53;
    const observedAt = Date.parse(sampleAt);
    for (const [id, { label, seat, name, priority }] of agents) {
      const { agent, isHuman, activity: state } = seat;
      const hoveredHere = id === hovered;
      const selectedHere = id === selected;
      label.skip = map.readingTeams ||
        (!isHuman && !hoveredHere && !selectedHere && (state === 'stopped' || !zoomed));
      label.priority = hoveredHere ? 107 : selectedHere ? 105 : seat.isLead ? 99 : priority;
      const item = zoomed || hoveredHere ? stepLabel(agent, observedAt) || taskTitle(agent) : '';
      const detail = state === 'unknown' ? 'Live state not known'
        : state === 'still' && (zoomed || hoveredHere) ? lastWrite(agent, sampleAt) : '';
      const text = [name, item, detail].filter(Boolean).join('\n');
      if (label.node.textContent !== text) label.node.textContent = text;
      const actor = islandView.actors.get(id);
      if (actor) {
        label.figureObject = actor.object;
        label.figurePose = state;
        const hasMark = ['blocked', 'approval', 'review'].includes(state);
        label.head.copy(actor.object.position).add(new Vector3(0, 1.73 * seat.scale, 0));
        label.position.copy(actor.object.position).add(new Vector3(0, (hasMark ? 2.12 : 1.73) * seat.scale, 0));
        label.feet.copy(actor.object.position);
      } else {
        label.figureObject = undefined;
      }
    }
    for (const [room, label] of roomLabels) {
      let text = label.name;
      if (!map.readingTeams && !zoomed && !room.parked) {
        text += room.unknownState ? ' · live state not known'
          : ` · ${room.working} working · ${room.attention} need attention`;
      }
      if (label.node.textContent !== text) label.node.textContent = text;
    }
    for (const label of islandView.boardLabels) label.skip = !zoomed;
  }

  function render(now) {
    frame = null;
    const flying = camera.step(now);
    const view = islands ? islandView : map;
    const eventLabels = couriers.update(now, view);
    if (islandView) islandView.tick(now, !reducedMotion.matches);
    viewportLabels();
    const marks = markNodes(githubMarks, (id) => {
      const member = agents.get(id);
      if (!member || !islandView?.actors.has(id)) return null;
      return { anchor: member.label, island: boundsForIsland(member.seat.room) };
    });
    labels.draw([...staticLabels, ...(islandView?.boardLabels ?? []), ...eventLabels], {
      marks, markIslands: marks.length ? map.rooms.map(boundsForIsland) : [],
      markObstacles: islandView?.markObstacles, fallbackReserved: markControls,
    });
    const restoreReaction = reactions.moving()
      ? tryReaction(() => reactions.prepare(now, camera.camera), reactions.clear)
      : null;
    try {
      renderer.render(world, camera.camera);
    } finally {
      restoreReaction?.();
    }
    if (flying || reactions.moving() || couriers.isMoving() || (!reducedMotion.matches && islandView?.moving())) invalidate();
    else {
      const delay = couriers.delay(now, view);
      if (Number.isFinite(delay)) wakeup = setTimeout(invalidate, delay);
    }
  }

  function fitCurrent() {
    if (!map || !fitOnResize) return;
    const room = map.teams.get(focusedTeam);
    const rooms = room ? map.rooms.filter((entry) => entry === room ||
      (entry.annex && entry.team.id === focusedTeam)) : map.rooms;
    camera.fit({ ...extent(rooms), height: islands ? 7 : 2 }, !room);
  }

  const overlayObserver = observeOverlay(overlay, canvasHost, (insets) => {
    if (camera.setInsets(insets)) {
      fitCurrent();
      invalidate();
    } else if (githubMarks.length) invalidate();
  });

  function markControls() {
    const area = canvasHost.getBoundingClientRect();
    const controls = overlay?.querySelectorAll(
      '.wm-overview, .wm-controls, .wm-legend, .wm-activity, .wm-dock, .wm-directory, .wm-detail, .map-coming',
    ) ?? [];
    return [...controls].map((node) => overlayObstacle(node, area)).filter(Boolean);
  }

  function setGithubMarks(value) {
    if (!islands) return;
    if (!value.length && githubMarks.length) canvas.title = '';
    githubMarks = value;
    invalidate();
  }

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

  function contains(rect, point) {
    return rect && point.x >= rect.left && point.x <= rect.right &&
      point.y >= rect.top && point.y <= rect.bottom;
  }

  function pickAgent(point, human = false) {
    for (const { label, seat } of agents.values()) {
      if (Boolean(seat.isHuman) === human && contains(label.rect, point)) return seat;
    }
    let nearest = null;
    let minimum = 13;
    for (const { seat } of agents.values()) {
      if (Boolean(seat.isHuman) !== human) continue;
      const scale = seat.scale ?? 1;
      const actor = islandView?.actors.get(seat.agent.id);
      const position = islandView
        ? (actor?.object.position ?? seat.position).clone().add(new Vector3(0, 0.8 * scale, 0))
        : new Vector3(seat.x, 0.65 * scale, seat.agent.state === 'stopped' ? seat.z : seat.z + 0.53);
      const projected = camera.screen(position);
      const distance = Math.hypot(point.x - projected.x, point.y - projected.y);
      if (!projected.outside && distance < minimum) {
        nearest = seat;
        minimum = distance;
      }
    }
    return nearest;
  }

  function click(point, event) {
    fitOnResize = false;
    if (couriers.click?.(point, camera)) return;
    const roomLabel = islands && [...roomLabels].find(([room, label]) =>
      room.team?.id && contains(label.rect, point));
    if (roomLabel) {
      onSelectTeam?.(roomLabel[0].team.id);
      return;
    }
    const seat = pickAgent(point);
    if (seat) {
      onCharacterPress?.(roleJob(seat.agent) ?? 'crew', event);
      if (!seat.isHuman) tryReaction(() => reactions.react({ kind: 'agent', id: seat.agent.id }));
      onSelect?.(seat.agent.id);
      return;
    }
    if (onCharacterPress && pickAgent(point, true)) onCharacterPress('human', event);
    if (islands && map) {
      const ground = camera.ground(point.x, point.y);
      const room = map.rooms.find((entry) =>
        Math.hypot((ground.x - entry.x) * 2 / entry.width, (ground.z - entry.z) * 2 / entry.depth) <= 1);
      if (room?.team?.id) {
        onSelectTeam?.(room.team.id);
        return;
      }
    }
    onSelect?.(null);
  }

  function hover(event) {
    if (event.buttons) return;
    const rect = canvas.getBoundingClientRect();
    const point = { x: event.clientX - rect.left, y: event.clientY - rect.top };
    const seat = pickAgent(point);
    const id = seat?.agent.id ?? null;
    if (id !== hovered) {
      hovered = id;
      invalidate();
    }
    const task = seat && (stepLabel(seat.agent, sampleAt) || currentTask(seat.agent)?.title);
    const detail = seat?.agent.state == null && seat ? 'Live state not known'
      : seat?.activity === 'still' ? lastWrite(seat.agent, sampleAt) : '';
    const markTitle = githubMarks.length ? labels.markTooltip(point) : undefined;
    canvas.title = markTitle ?? [seat?.agent.role, task, detail].filter(Boolean).join(' · ');
  }

  function addRoom(room, snapshotTrouble) {
    const { x, z, width, depth, hub = false, parked = false } = room;
    if (!islands) batches.add(theme.room, { width, depth, hub, parked, stopped: Boolean(room.stopped) }, x, 0, z);
    if (room.annex) return;
    const ids = new Set(parked ? room.teams.map(({ id }) => id) : [room.team?.id]);
    const restingIds = new Set(room.seats.filter(({ agent }) => agent.state === 'stopped').map(({ agent }) => agent.id));
    const problems = snapshotTrouble.filter(({ team, agent }) => parked
      ? ids.has(team) || map.parkedAgents.has(agent) : ids.has(team) && (!agent || restingIds.has(agent)));
    const type = problems.length ? 'wm-map-room wm-map-problem' : 'wm-map-room';
    const name = map.readingTeams ? 'Reading teams...' : displayText(room.name, problems, theme);
    const label = labels.make(
      name,
      new Vector3(x, 0.32, z + depth * (islands ? 0.43 : 0.5)),
      type, 80,
      map.readingTeams ? name : [room.name, ...problems.map(({ text }) => text)].join('\n'),
    );
    label.connect = true;
    label.name = name;
    roomLabels.set(room, label);
    staticLabels.push(label);
    if (!islands && room.stopped) {
      const stoppedLabel = labels.make(
        `${room.stopped} stopped`, new Vector3(x, 0.65, z - depth / 2 + 1.05), 'wm-map-stopped', 35,
      );
      staticLabels.push(stoppedLabel);
    }
  }

  function addSeat(seat, snapshotTrouble) {
    const { x, z, agent, isLead, isHuman, scale = 1 } = seat;
    const { state } = agent;
    if (!islands) {
      if (state === 'running') batches.add(theme.desk, { state, isHuman }, x, 0, z - 0.27);
      batches.add(theme.character, { state, isLead, isHuman }, x, 0,
        state === 'running' ? z + 0.53 : z, scale);
    }
    const problems = snapshotTrouble.filter(({ agent: id, kind }) =>
      id === agent.id || (isHuman && kind === 'human_mail'));
    const type = [state === 'stopped' && 'wm-map-stopped', problems.length && 'wm-map-problem'].filter(Boolean).join(' ');
    const priority = problems.length ? 96 : isHuman ? 95 : isLead ? 92 : state === 'running' ? 90 : 20;
    const name = displayText(isHuman ? (islands ? 'You' : 'Human') : agent.role, problems, theme);
    const point = islands ? seat.position.clone().add(new Vector3(0, (state === 'stopped' ? 0.64 : 1.73) * scale, 0))
      : new Vector3(x, 1.25 * scale, state === 'running' ? z + 0.53 : z);
    const task = stepLabel(agent, sampleAt) || currentTask(agent)?.title;
    const write = agent.state == null ? 'Live state not known'
      : seat.activity === 'still' ? lastWrite(agent, sampleAt) : '';
    const label = labels.make(
      name, point,
      `wm-map-agent ${type}`, priority, [name, task, write, ...problems.map(({ text }) => text)].filter(Boolean).join('\n'),
    );
    label.skip = state === 'stopped';
    label.connect = true;
    if (islands) {
      const { node } = labels.make(name, point, `wm-map-short ${type}`, priority);
      label.short = node;
      label.head = point.clone();
      label.node.classList.add('wm-map-task-sign');
    }
    if (state !== 'stopped') label.feet = islands ? seat.position.clone() : new Vector3(x, 0, z + 0.53);
    staticLabels.push(label);
    agents.set(agent.id, { seat, label, priority, name });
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

  function setLighting(at) {
    if (!islands) return;
    const time = new Date(at);
    const hour = Number.isFinite(time.getTime()) ? time.getHours() + time.getMinutes() / 60 : 9;
    const key = Math.floor(hour * 4);
    if (key === hourKey) return;
    hourKey = key;
    if (lighting) {
      lighting.traverse((part) => part.shadow?.dispose());
      lighting.removeFromParent();
    }
    canvasHost.style.backgroundImage = theme.background(hour);
    lighting = theme.lights(hour);
    world.add(lighting);
    renderer.shadowMap.needsUpdate = true;
  }

  function setSnapshot(snapshot) {
    sampleAt = snapshot.at;
    setLighting(sampleAt);
    const readingTeams = Boolean(snapshot.problems?.length) &&
      !snapshot.projects.some(({ teams }) => teams.length);
    const nextMap = layout(readingTeams ? { ...snapshot, projects: [] } : snapshot);
    nextMap.readingTeams = readingTeams;
    const trouble = readingTeams ? [] : snapshot.trouble ?? [];
    const nextSignature = JSON.stringify([
      readingTeams,
      nextMap.rooms.map((room) => [
        room.team?.id, room.name, room.x, room.z, room.teams?.map(({ id }) => id), room.hub,
        room.kind, room.team?.counts, room.unknownState, room.width, room.depth,
        room.seats.map(({ agent, activity: status, work: station }) => [
          agent.id, agent.role, agent.kind, agent.state, status, station, agent.model,
          agent.context_percent, agent.doing, currentTask(agent)?.title, currentTask(agent)?.class, agent.wrote_at,
        ]),
      ]),
      trouble.map(({ kind, team, agent, text, count }) => [kind, team, agent, text, count]),
    ]);
    const nextLayoutSignature = JSON.stringify(nextMap.rooms.map((room) => [room.x, room.z, room.width, room.depth]));
    const layoutChanged = layoutSignature !== nextLayoutSignature;
    layoutSignature = nextLayoutSignature;
    if (signature === nextSignature) {
      if (islandView) islandView.sampleAt = sampleAt;
      if (islands) invalidate();
      return;
    }
    signature = nextSignature;
    map = nextMap;
    staticLabels.forEach(({ node, line, short }) => { node.remove(); line?.remove(); short?.remove(); });
    staticLabels = [];
    agents.clear();
    roomLabels.clear();

    if (islands) {
      islandView?.dispose();
      cloudSea ??= theme.ground();
      world.add(cloudSea);
      islandView = createIslandWorld(world, theme, map, snapshot, labels);
      islandView.sampleAt = sampleAt;
      renderer.shadowMap.needsUpdate = true;
    } else {
      batches?.dispose();
      batches = createBatches();
      const bounds = extent(map.rooms);
      batches.add(theme.ground, {
        width: bounds.maxX - bounds.minX + 4,
        depth: bounds.maxZ - bounds.minZ + 4,
      }, (bounds.minX + bounds.maxX) / 2, 0, (bounds.minZ + bounds.maxZ) / 2);
    }
    map.rooms.forEach((room) => addRoom(room, trouble));
    if (!readingTeams) map.seats.forEach((seat) => addSeat(seat, trouble));
    if (!islands) world.add(batches.build());
    select(selected);
    if (layoutChanged) fitCurrent();
    invalidate();
  }

  function focusTeam(teamId) {
    if (!map || (teamId !== null && !map.teams.has(teamId))) return;
    focusedTeam = teamId;
    fitOnResize = true;
    fitCurrent();
  }

  function flyTo(target) {
    if (!map || !target) return;
    const duration = reducedMotion.matches ? 0 : 630;
    if (target.team) {
      const room = map.teams.get(target.team);
      if (!room) return;
      fitOnResize = false;
      camera.fit({ ...extent([room]), height: islands ? 7 : 2 }, false, duration);
      return;
    }
    const seat = map.seats.get(target.human ? 'human' : target.agent);
    if (!seat) {
      const parked = map.parkedAgents.get(target.agent);
      if (parked) flyTo({ team: parked.team.id });
      return;
    }
    const targetPoint = target.human && islandView?.lighthousePoint ? islandView.lighthousePoint : seat;
    const { x, z } = targetPoint;
    const half = islands ? 7 : 3.4;
    fitOnResize = false;
    camera.fit({
      minX: x - half, maxX: x + half, minZ: z - half, maxZ: z + half,
      height: target.human && islands ? 7 : 3.5,
    }, false, duration);
    if (target.agent) onSelect?.(target.agent);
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
      reactions.clear();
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
  canvas.addEventListener('webglcontextrestored', invalidate, options);
  if (islands) {
    canvas.addEventListener('pointermove', hover, options);
    canvas.addEventListener('pointerleave', () => {
      hovered = null;
      canvas.title = '';
      invalidate();
    }, options);
  }

  function dispose() {
    disposed = true;
    listeners.abort();
    observer.disconnect();
    overlayObserver.dispose();
    cancelFrame();
    reactions.dispose();
    couriers.dispose();
    labels.dispose();
    camera.dispose();
    batches?.dispose();
    islandView?.dispose();
    if (cloudSea) disposeObject(cloudSea);
    lighting?.traverse((part) => part.shadow?.dispose());
    renderer.dispose();
    canvas.remove();
  }

  return { canvas, setSnapshot, setGithubMarks, playEvents, select, focusTeam, flyTo, zoom: camera.zoomBy, dispose,
    react: (figure) => tryReaction(() => reactions.react(figure)) ?? false,
  };
}
