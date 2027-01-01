import { stepLabel } from '../ui/live-activity.mjs';
import {
  Color, PCFSoftShadowMap, Raycaster, Scene, Vector2, Vector3, WebGLRenderer,
} from '../vendor/three.module.min.js';
import { activity, attention, createSampleClock, currentTask, job, lastWrite, nextActivityAt, roleJob, stepKind, taskTitle, work } from './activity.js';
import { createCamera } from './camera.js';
import { createLabels } from './labels.js';
import { createPlayback, letterText } from './playback.js';
import { createFrameScheduler, fullBudget, lightBudget } from './frame-budget.mjs';
import { createOverviewQuality } from './overview-quality.mjs';
import { createAnimalMoves } from './animal-moves.js';
import { createHeroLayer } from './hero-layer.js';
import { createFigureReactions, tryReaction } from './figure-reactions.js';
import { createGithubMarkNodes } from './github-marks.mjs';
import { observeOverlay, overlayObstacle } from './overlay.js';

const attentionKinds = new Set(['blocked', 'approval', 'lead_down']);
const controlsSelector = '.bay-header, .bay-controls, .bay-render-menu, .map-coming, .bay-footer, .bay-drawer, .bay-alerts-entry';
const replayTime = new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });

function describeTeam(team, members) {
  const running = team.agents.filter(({ state }) => state === 'running').length;
  const working = members.filter(({ state }) => state === 'working').length;
  const { blocked, review } = team.counts ?? {};
  return [
    running > 0 && `${running} running`,
    blocked > 0 && `${blocked} blocked`,
    review > 0 && `${review} in review`,
    working > 0 && `${working} working`,
    team.state === null && 'live state not known',
  ].filter(Boolean).join(' · ');
}

// An own theme with motion off behaves as reduced motion does.
const stillMotion = { matches: true, addEventListener() {} };

export function createThemedScene(host, {
  theme, overlay, onSelect, onSelectTeam, onInspectEvent, onInspectSignal, onInspectHuman,
  onCharacterPress, onZoomLevel, onOverviewDetail, observeFrame,
}) {
  const scene = new Scene();
  const motion = theme.still ? stillMotion : matchMedia('(prefers-reduced-motion: reduce)');
  const listeners = new AbortController();
  const options = { signal: listeners.signal };
  const ray = new Raycaster();
  const pointer = new Vector2();
  const sampleClock = createSampleClock();
  const playback = createPlayback({ play, invalidate, startAt: performance.now(), reduced: motion.matches,
    replayAllowed: false });
  const animals = createAnimalMoves({
    clock: () => performance.now(),
    wallClock: () => Date.now(),
    invoke: (name, args) => world?.moves?.[name]?.(...args),
    wake: invalidate,
  });
  const replayMark = document.createElement('span');
  replayMark.className = 'bay-replay';
  replayMark.hidden = true;
  const teams = new Map();
  const agents = new Map();
  const signs = new Map();
  const renderer = new WebGLRenderer({ antialias: true, alpha: true });
  renderer.shadowMap.enabled = !theme.loadCast;
  renderer.shadowMap.type = PCFSoftShadowMap;
  renderer.shadowMap.autoUpdate = false;
  const canvas = renderer.domElement;
  canvas.className = 'wm-map-canvas';
  canvas.tabIndex = 0;
  canvas.setAttribute('aria-label', 'Team map. Use arrow keys to pan, Shift with arrow keys to rotate, and plus or minus to zoom.');
  host.append(canvas, replayMark);

  let world;
  let heroLayer;
  let camera;
  let labels;
  let at = NaN;
  let nextActivity = 0;
  let activityTimer = null;
  let mode = 'full';
  let castFactory = null;
  let requestedMode = null;
  let powerSaving = false;
  let latestSnapshot = null;
  let lastOverviewDetail = null;
  const overviewQuality = createOverviewQuality();
  let overviewEffectsReduced = false;
  let hourTimer = null;
  let previous = null;
  let elapsed = 0;
  let disposed = false;
  let selected = null;
  let hovered = null;
  let hoveredSignal = null;
  let highlighted = null;
  let teamId = null;
  let focus = 'machine';
  let overviewKey = null;
  let followOverview = true;
  let githubMarks = [];
  const markNodes = createGithubMarkNodes((node) => labels.appendMark(node));

  const reactions = createFigureReactions({
    scene, target: reactionTarget, invalidate, reduced: () => motion.matches,
  });
  let movedLastFrame = false;
  const scheduler = createFrameScheduler(draw, {
    mode: () => mode, active: () => Boolean(camera?.moving() || playback.moving() || reactions.moving()),
    powerSaving: () => powerSaving, document,
  });

  function invalidate() {
    if (!disposed) scheduler.invalidate();
  }

  function resize() {
    if (!camera) return;
    const width = Math.max(1, host.clientWidth);
    const height = Math.max(1, host.clientHeight);
    const maxRatio = mode === 'light' ? 1 : overviewEffectsReduced ? .85 : 1.5;
    renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, maxRatio));
    renderer.setSize(width, height, false);
    camera.resize(width, height);
    invalidate();
  }

  function updateHour() {
    const now = new Date();
    world?.setHour(now.getHours() + now.getMinutes() / 60);
    invalidate();
    if (!document.hidden && !disposed) {
      clearTimeout(hourTimer);
      hourTimer = setTimeout(updateHour, 60_000 - (Date.now() % 60_000));
    }
  }

  function worldLights() {
    return (Array.isArray(world.lights) ? world.lights : [world.lights]).filter(Boolean);
  }

  let heroEnvironment;
  function useHeroEnvironment(create) {
    if (!create) return () => {};
    if (!heroEnvironment) {
      let target;
      try {
        target = create(renderer);
      } catch {
        return () => {};
      }
      const { environment, environmentIntensity } = scene;
      scene.environment = target.texture;
      scene.environmentIntensity = .52;
      heroEnvironment = { target, environment, environmentIntensity, refs: 0 };
    }
    const lease = heroEnvironment;
    lease.refs += 1;
    let released = false;
    return () => {
      if (released) return;
      released = true;
      if (--lease.refs) return;
      scene.environment = lease.environment;
      scene.environmentIntensity = lease.environmentIntensity;
      lease.target.dispose();
      heroEnvironment = undefined;
    };
  }

  function setEventConnection(connected) {
    animals.setConnection(connected);
  }

  function syncAnimalAvailability() {
    const hasMoves = typeof world?.moves?.dragonFire === 'function';
    animals.setEnabled(hasMoves && !document.hidden && !motion.matches);
  }

  function mount(snapshot) {
    world = theme.createWorld(snapshot, {
      quality: theme.loadCast ? mode : 'high', reducedMotion: motion.matches, castFactory,
      invalidate, useHeroEnvironment,
    });
    scene.add(world.group);
    scene.add(...worldLights());
    syncAnimalAvailability();
    if (mode === 'full' && theme.loadHeroes && world.heroSeats) {
      heroLayer = createHeroLayer(world.group, { load: theme.loadHeroes, invalidate, useEnvironment: useHeroEnvironment });
    }
    if (typeof world.background === 'string' && world.background.includes('gradient(')) {
      host.style.backgroundImage = world.background;
    } else if (world.background) {
      scene.background = typeof world.background === 'string' ? new Color(world.background) : world.background;
    }
    if (camera) return;
    const { overview, near, far, limits } = world.camera;
    camera = createCamera(canvas, invalidate, pick, { projection: overview.projection, limits });
    if (typeof near === 'number') camera.camera.near = near;
    if (typeof far === 'number') camera.camera.far = far;
    labels = createLabels(host, camera, { createLabel: theme.createLabel, interactive: true });
    updateHour();
    resize();
  }

  function applyRenderPolicy() {
    powerSaving = requestedMode.powerSaving;
    const shadows = mode === 'full' && !powerSaving && !overviewEffectsReduced;
    if (renderer.shadowMap.enabled !== shadows) {
      renderer.shadowMap.enabled = shadows;
      if (world) {
        if (!shadows) {
          for (const { shadow } of worldLights()) {
            shadow?.dispose();
            if (shadow) shadow.map = shadow.mapPass = null;
          }
        }
        world.shadowDirty = true;
      }
    }
    invalidate();
  }

  async function setRenderMode(next, { powerSaving = false } = {}) {
    requestedMode = { mode: next, powerSaving };
    if (castFactory && mode === next) {
      applyRenderPolicy();
      return;
    }
    const constructor = await theme.loadCast(next);
    if (disposed || requestedMode.mode !== next || (mode === next && castFactory)) return;

    scheduler.cancel();
    previous = null;
    const replacing = Boolean(world);
    if (replacing) {
      animals.resetWorld();
      reactions.clear();
      playback.suspend();
      heroLayer?.dispose();
      heroLayer = undefined;
      scene.remove(world.group, ...worldLights());
      world.dispose();
      renderer.renderLists.dispose();
      world = null;
    }
    if (mode !== next) {
      overviewQuality.reset();
      overviewEffectsReduced = false;
    }
    mode = next;
    castFactory = constructor;
    applyRenderPolicy();
    host.dataset.renderMode = mode;
    if (!latestSnapshot) return;

    setSnapshot(latestSnapshot);
    if (replacing) {
      world.setZoom(focus, teamId);
      highlighted = null;
      highlight();
      resize();
      if (!document.hidden) playback.resume(performance.now());
    }
  }

  function setSnapshot(snapshot) {
    latestSnapshot = snapshot;
    if (!world) {
      if (theme.loadCast && !castFactory) return;
      mount(snapshot);
    }
    sampleClock.update(snapshot.at, performance.now());
    at = sampleClock.now(performance.now());
    nextActivity = 0;
    playback.setRecent(snapshot.recent_events);
    animals.setSnapshot(snapshot);
    const urgentTeams = new Set();
    const urgentAgents = new Set();
    const trouble = snapshot.trouble ?? [];
    for (const item of trouble) {
      if (!attentionKinds.has(item.kind)) continue;
      if (item.team) urgentTeams.add(item.team);
      if (item.agent) urgentAgents.add(item.agent);
    }

    const seen = new Set(['human', ...(world.signals ?? []).map(({ id }) => 'signal-' + id)]);
    teams.clear();
    agents.clear();
    for (const project of snapshot.projects) {
      for (const team of project.teams) {
        seen.add(team.id);
        const members = team.agents.map((agent) => {
          const status = attention(agent);
          const state = activity(agent, at);
          const needsHuman = urgentAgents.has(agent.id) || status === 'approval' || status === 'blocked';
          const member = { agent, state, status, team: team.id, needsHuman };
          agents.set(agent.id, member);
          seen.add(agent.id);
          updateAgent(member);
          return member;
        });
        teams.set(team.id, {
          team, members, summary: describeTeam(team, members),
          urgent: urgentTeams.has(team.id) || members.some(({ needsHuman }) => needsHuman),
        });
        world.setTeam(team.id, { counts: team.counts, focus: team.focus, state: team.state });
      }
    }
    world.setSnapshot(snapshot);
    if (selected && !agents.has(selected)) select(null);
    for (const [id, label] of signs) {
      if (seen.has(id)) continue;
      label.node.remove();
      label.short?.remove();
      label.line?.remove();
      signs.delete(id);
    }
    invalidate();
  }

  function updateAgent({ agent, state, status, needsHuman }) {
    world.setAgent(agent.id, {
      activity: state, attention: status, wroteAt: agent.wrote_at, contextPercent: agent.context_percent,
      tasks: agent.tasks, model: agent.model, isLead: agent.kind === 'lead', needsHuman,
      work: work(agent), job: job(agent), secure: currentTask(agent)?.class === 'security',
      stepKind: stepKind(agent), approval: !!agent.approval,
    });
  }

  function updateActivity(now) {
    if (now < nextActivity) return;
    at = sampleClock.now(now);
    nextActivity = Infinity;
    const changed = new Set();
    for (const member of agents.values()) {
      const boundary = nextActivityAt(member.agent, at);
      if (Number.isFinite(boundary)) nextActivity = Math.min(nextActivity, now + boundary - at);
      const next = activity(member.agent, at);
      if (next === member.state) continue;
      member.state = next;
      changed.add(member.team);
      updateAgent(member);
    }
    for (const id of changed) {
      const entry = teams.get(id);
      if (entry) entry.summary = describeTeam(entry.team, entry.members);
    }
  }

  function sign(id, kind, priority, activate) {
    if (!signs.has(id)) signs.set(id, labels.makeThemed(kind, new Vector3(), priority, activate));
    return signs.get(id);
  }

  function anchor(label, entity, hidden) {
    label.skip = hidden || !entity?.labelAnchor;
    if (!label.skip) entity.labelAnchor.getWorldPosition(label.position);
    return label;
  }

  function positions() {
    const visible = [];
    const focusedNode = document.activeElement;
    for (const [id, { team, summary, urgent }] of teams) {
      const label = sign(id, 'team', 84, () => chooseTeam(id));
      label.setText(team.name, summary, urgent ? 'urgent' : null);
      visible.push(anchor(label, world.team(id), focus !== 'machine' && teamId !== id));
    }
    for (const [id, { agent, state, status, team }] of agents) {
      const activate = (event) => activateFigure({ id }, event);
      const label = sign(id, 'agent', 93, activate);
      if (!label.shortLabel) {
        label.shortLabel = labels.makeThemed('agent', label.position, 93, activate);
        label.short = label.shortLabel.node;
        label.head = label.position;
      }
      const focused = label.node === focusedNode || label.short === focusedNode;
      const expanded = (focus === 'team' && teamId === team) ||
        selected === id || hovered === id || focused;
      const entity = world.agent(id);
      label.figureBounds = entity?.bounds;
      label.figureObject = entity?.figure;
      label.figureObjects = heroLayer?.reactionTargets(id);
      label.figurePose = world.heroSeats?.get(id)?.pose ?? state;
      label.priority = hovered === id ? 105 : selected === id ? 103 : agent.kind === 'lead' ? 96 : 93;
      const step = expanded ? stepLabel(agent, at) : '';
      const detail = state === 'unknown' ? 'Live state not known'
        : step || taskTitle(agent) || (state === 'quiet' || state === 'asleep' ? lastWrite(agent, at) : '');
      label.setText(agent.role, expanded ? detail : '', status ?? state);
      label.shortLabel.setText(agent.role, focused || selected === id || hovered === id ? step : '', status ?? state);
      if (label.short.title !== step) label.short.title = step;
      visible.push(anchor(label, entity, !expanded || (state === 'stopped' && hovered !== id && selected !== id && !focused)));
    }
    const human = sign('human', 'human', 95, (event) => activateFigure({ human: true }, event));
    const humanEntity = world.human();
    human.figureBounds = humanEntity?.bounds;
    human.figureObject = humanEntity?.figure;
    human.setText('You', '', null);
    visible.push(anchor(human, humanEntity, focus === 'agent' && selected !== 'human'));
    for (const signal of world.signals ?? []) {
      const label = sign('signal-' + signal.id, 'signal', 92, (event) => {
        if (signal.visible()) activateFigure({ signal }, event);
      });
      label.priority = signal.id === hoveredSignal ? 106 : 92;
      const showing = signal.visible();
      label.figureRig = showing ? signal.figure : undefined;
      label.figureEffect = signal.mouth?.emitter;
      label.attachToBody = true;
      label.setText(signal.title, '', null);
      visible.push(anchor(label, signal, !showing));
    }
    return visible;
  }

  function draw(now) {
    if (!world) return;
    const maxDelta = mode === 'light' ? .25 : .1;
    const delta = previous === null ? 0 : Math.min(maxDelta, (now - previous) / 1000);
    previous = now;
    elapsed += delta;
    updateActivity(now);
    world.update(elapsed, delta);
    const preset = world.camera.overview;
    const key = JSON.stringify(preset);
    if (focus === 'machine' && followOverview && key !== overviewKey) {
      overviewKey = key;
      camera.preset(preset, 'machine');
    }
    const flying = camera.step(now);
    const inOverview = Boolean(heroLayer && focus === 'machine');
    if (inOverview) overviewQuality.setFigureCount(world.heroSeats.size);
    const overview = inOverview ? overviewQuality.mode() : null;
    const reduceEffects = inOverview && overviewQuality.reducedEffects();
    if (reduceEffects !== overviewEffectsReduced) {
      overviewEffectsReduced = reduceEffects;
      world.setDetailEffectsReduced?.(reduceEffects);
      applyRenderPolicy();
      resize();
    }
    const heroChanged = heroLayer?.update({
      level: focus, team: teamId, agent: selected, span: camera.viewSize(), overview,
      eye: camera.camera.position, visible: ({ id }) => camera.intersectsViewport(world.agent(id).bounds),
    }, world.heroSeats, delta, motion.matches);
    if (heroChanged) world.shadowDirty = true;
    playback.tick(now, at);
    world.updateBeasts?.(camera.viewSize(), delta, motion.matches);
    animals.tick();
    const tags = [];
    let replay = animals.replayEvent();
    for (const entry of playback.active) {
      const { label, entity } = entry.effect;
      if (label) tags.push(anchor(label, entity, false));
      if (entry.replay) replay = entry.event;
    }
    replayMark.hidden = !replay;
    if (replay) {
      const earlier = replay.kind === 'message' ? 'Earlier message' : 'Earlier activity';
      replayMark.textContent = `${earlier} · ${replayTime.format(new Date(replay.at))}`;
    }
    const strip = overlayObstacle(overlay?.querySelector('.bay-event-strip'), host.getBoundingClientRect());
    const items = positions();
    const marks = markNodes(githubMarks, (id) => {
      const member = agents.get(id);
      if (!member || !world.agent(id)?.labelAnchor || (focus === 'agent' && selected !== id) ||
          (focus === 'team' && teamId !== member.team)) return null;
      return { anchor: signs.get(id), island: world.team(member.team)?.bounds };
    });
    labels.draw(items, {
      tags, marks, markIslands: marks.length ? [...teams.keys()].map((id) => world.team(id)?.bounds).filter(Boolean) : [],
      reserved: strip ? [strip] : [], obstacles: tags.length || marks.length ? tagObstacles() : [],
      fallbackReserved: controlObstacles,
    });
    const reacting = reactions.moving();
    const restoreReaction = reacting
      ? tryReaction(() => reactions.prepare(now, camera.camera), reactions.clear)
      : null;
    if (restoreReaction || movedLastFrame) world.shadowDirty = true;
    movedLastFrame = Boolean(restoreReaction);
    try {
      if (world.shadowDirty && renderer.shadowMap.enabled) {
        for (const light of Array.isArray(world.lights) ? world.lights : [world.lights]) {
          light?.traverse?.((entry) => { if (entry.shadow) entry.shadow.needsUpdate = true; });
        }
        renderer.shadowMap.needsUpdate = true;
        world.shadowDirty = false;
      }
      renderer.render(scene, camera.camera);
      observeFrame?.({ now, camera, renderer, world, agents, effects: playback.active, heroes: heroLayer?.visible() ?? [] });
    } finally {
      restoreReaction?.();
    }
    const detail = heroLayer?.status() ?? (overview === 'priority' ? 'priority' : null);
    if (detail !== lastOverviewDetail) {
      lastOverviewDetail = detail;
      onOverviewDetail?.(detail);
    }
    const fps = powerSaving ? lightBudget.active.fps : fullBudget.focused;
    overviewQuality.observe(now, {
      eligible: Boolean(overview && !reacting && !document.hidden && document.hasFocus()),
      period: 1000 / fps, triangles: renderer.info.render.triangles, calls: renderer.info.render.calls,
      textures: renderer.info.memory.textures,
    });
    if (flying || !motion.matches || reactions.moving()) {
      invalidate();
    } else {
      previous = null;
      clearTimeout(activityTimer);
      if (Number.isFinite(nextActivity)) activityTimer = setTimeout(invalidate, Math.max(0, nextActivity - now));
    }
  }

  function playEvents(events) {
    const accepted = playback.accept(events, performance.now());
    if (accepted.length) animals.cancelReplay();
    return accepted;
  }

  function setReplayAllowed(allowed) {
    playback.setReplayAllowed(allowed, performance.now());
    animals.setReplayAllowed(allowed);
    if (!allowed && !replayMark.hidden) replayMark.hidden = true;
  }

  function endpoint(id) {
    const member = agents.get(id);
    if (!member) return null;
    const team = teams.get(member.team)?.team;
    return {
      teamId: team?.id,
      role: member.agent.role,
      name: [team?.name, member.agent.role].filter(Boolean).join(' '),
      isCtoLead: team?.is_hub && member.agent.kind === 'lead',
    };
  }

  function play(event, replay) {
    animals.event(event, replay);
    const entity = world.play(event);
    const letter = entity?.isLetter ?? Boolean(entity?.labelAnchor);
    const label = letter && entity?.labelAnchor
      ? labels.makeThemed('event', new Vector3(), 0, () => onInspectEvent?.(event)) : null;
    if (label) {
      const { caption, title } = letterText(event, endpoint);
      label.node.classList.add('wm-event-tag');
      label.node.dataset.replay = String(replay);
      label.node.title = title;
      label.setText(caption, title, null);
    }
    return {
      entity, label, letter, done: entity?.done,
      cancel: () => entity?.cancel ? entity.cancel() : world.finishEvents?.(),
      dispose: () => label?.node.remove(),
    };
  }

  function setGithubMarks(value) {
    if (!value.length && githubMarks.length) canvas.title = '';
    githubMarks = value;
    invalidate();
  }

  function controlObstacles() {
    const hostRect = host.getBoundingClientRect();
    const controls = overlay?.querySelectorAll(controlsSelector) ?? [];
    return [replayMark, ...controls].map((node) => overlayObstacle(node, hostRect)).filter(Boolean);
  }

  function tagObstacles() {
    const obstacles = controlObstacles();
    for (const box of world.warningBounds?.() ?? []) {
      const points = [];
      for (const x of [box.min.x, box.max.x]) {
        for (const y of [box.min.y, box.max.y]) {
          for (const z of [box.min.z, box.max.z]) points.push(camera.screen(new Vector3(x, y, z)));
        }
      }
      if (points.every(({ outside }) => outside)) continue;
      obstacles.push({
        left: Math.min(...points.map(({ x }) => x)), right: Math.max(...points.map(({ x }) => x)),
        top: Math.min(...points.map(({ y }) => y)), bottom: Math.max(...points.map(({ y }) => y)),
      });
    }
    return obstacles;
  }

  function pointerAt(x, y) {
    const { width, height } = camera.viewport();
    pointer.set(x * 2 / width - 1, 1 - y * 2 / height);
    ray.setFromCamera(pointer, camera.camera);
  }

  function hits(entity) {
    return Boolean(entity?.object && ray.intersectObject(entity.object, true).length);
  }

  function pick({ x, y }, event) {
    if (!world) return;
    pointerAt(x, y);
    for (const { effect, event } of playback.active) {
      if (effect.letter && hits(effect.entity)) {
        onInspectEvent?.(event);
        return;
      }
    }
    const figure = figureAtPointer(true);
    if (figure) {
      activateFigure(figure, event);
      return;
    }
    for (const id of teams.keys()) {
      if (hits(world.team(id))) {
        chooseTeam(id);
        return;
      }
    }
    onSelect?.(null);
  }

  function reactionTarget(figure) {
    if (!world) return null;
    if (figure.kind === 'agent') {
      const entity = world.agent(figure.id);
      const member = agents.get(figure.id);
      if (!entity?.figure || !member || member.state === 'stopped') return null;
      const heroes = heroLayer?.reactionTargets(figure.id) ?? [];
      return { nodes: [entity.figure, ...heroes], proxy: entity.object, job: job(member.agent) };
    }
    const signal = world.signals?.find(entry => entry.id === figure.kind);
    return signal?.visible()
      ? { nodes: [signal.figure], proxy: signal.object }
      : null;
  }

  function react(figure) {
    return tryReaction(() => reactions.react(figure)) ?? false;
  }

  function activateFigure(figure, event) {
    if (figure.signal) {
      onCharacterPress?.(figure.signal.id, event);
      react({ kind: figure.signal.id });
      onInspectSignal?.(figure.signal);
    } else if (figure.human) {
      onCharacterPress?.('human', event);
      flyTo({ human: true });
    } else {
      const member = agents.get(figure.id);
      if (member) onCharacterPress?.(roleJob(member.agent) ?? 'crew', event);
      react({ kind: 'agent', id: figure.id });
      flyTo({ agent: figure.id }, event);
    }
  }

  function figureAtPointer(exact = false) {
    const detail = heroLayer?.hit(ray, exact);
    let nearest = detail;
    function check(candidate, object, recursive = false) {
      if (!object?.visible) return;
      const hit = ray.intersectObject(object, recursive)[0];
      if (hit && (!nearest || hit.distance < nearest.distance)) nearest = { ...candidate, distance: hit.distance };
    }
    if (exact) for (const id of agents.keys()) check({ id }, world.agent(id)?.figure, true);
    if (!nearest) for (const id of agents.keys()) check({ id }, world.agent(id)?.object);
    check({ human: true }, world.human()?.object);
    for (const signal of world.signals ?? []) {
      if (!signal.visible()) continue;
      check({ signal }, signal.object);
      check({ signal }, signal.tailProxy);
    }
    return nearest;
  }

  function highlight() {
    const next = hovered ?? selected;
    if (!world || next === highlighted) return;
    highlighted = next;
    world.highlight(next);
    invalidate();
  }

  function select(id) {
    selected = id;
    highlight();
  }

  function changeView(level, id, preset) {
    if (!preset) return;
    focus = level;
    teamId = id;
    world.setZoom(level, id);
    onZoomLevel?.(level);
    camera.preset(preset, level, motion.matches ? 0 : 630);
  }

  function focusTeam(id) {
    if (!world) return;
    if (id === null) {
      select(null);
      followOverview = true;
      overviewKey = JSON.stringify(world.camera.overview);
      changeView('machine', null, world.camera.overview);
    } else {
      select(null);
      changeView('team', id, world.team(id)?.focus);
    }
  }

  function chooseTeam(id) {
    focusTeam(id);
    onSelectTeam?.(id);
  }

  function flyTo(target, event) {
    if (!world || !target) return;
    if (target.human) {
      select('human');
      const hub = [...teams.values()].find(({ team }) => team.is_hub)?.team.id ?? null;
      changeView('agent', hub, world.human()?.focus);
      onInspectHuman?.();
    } else if (target.agent) {
      const member = agents.get(target.agent);
      if (!member) return;
      const entity = world.agent(target.agent);
      if (entity?.focus) changeView('agent', member.team, entity.focus);
      else changeView('team', member.team, world.team(member.team)?.focus);
      select(target.agent);
      onSelect?.(target.agent, event);
    } else if (target.team) {
      chooseTeam(target.team);
    }
  }

  function locateEvent(event) {
    if (!world || !event) return;
    const id = event.to === 'human' || agents.has(event.to) ? event.to : event.from;
    const member = agents.get(id);
    const entity = id === 'human' ? world.human() : world.agent(id);
    const hub = [...teams.values()].find(({ team }) => team.is_hub)?.team.id ?? null;
    const entry = [...playback.active].find(({ event: playing }) => playing.key === event.key);
    const anchor = entry?.effect.entity?.labelAnchor;
    if (anchor) {
      const base = world.camera.overview;
      const target = anchor.getWorldPosition(new Vector3()).toArray();
      const position = base.position.map((value, i) => value + target[i] - base.target[i]);
      changeView('team', member?.team ?? hub, { ...base, target, position, viewHeight: Math.min(base.viewHeight ?? 22, 22) });
    } else if (entity?.focus) {
      changeView('agent', member?.team ?? hub, entity.focus);
    } else if (member) {
      changeView('team', member.team, world.team(member.team)?.focus);
    }
  }

  function zoom(level) {
    if (typeof level === 'number') {
      followOverview = false;
      camera?.zoomBy(level);
    } else if (level === 'machine') {
      focusTeam(null);
    } else if (level === 'team' && teamId) {
      focusTeam(teamId);
    } else if (level === 'agent' && selected) {
      flyTo(selected === 'human' ? { human: true } : { agent: selected });
    }
  }

  const observer = new ResizeObserver(resize);
  observer.observe(host);
  const overlayObserver = observeOverlay(overlay, host, () => {
    if (githubMarks.length) invalidate();
  }, controlsSelector);
  canvas.addEventListener('pointerdown', () => { followOverview = false; }, options);
  canvas.addEventListener('wheel', () => { followOverview = false; }, { ...options, passive: true });
  canvas.addEventListener('pointermove', (event) => {
    if (!world || event.buttons) return;
    const rect = canvas.getBoundingClientRect();
    const x = event.clientX - rect.left;
    const y = event.clientY - rect.top;
    canvas.title = githubMarks.length ? labels.markTooltip({ x, y }) ?? '' : '';
    pointerAt(x, y);
    const target = figureAtPointer();
    hovered = target?.id ?? null;
    const next = target?.signal?.id ?? null;
    if (hoveredSignal !== next) {
      hoveredSignal = next;
      invalidate();
    }
    canvas.classList.toggle('wm-figure-hit', Boolean(target));
    highlight();
  }, options);
  canvas.addEventListener('pointerleave', () => {
    hovered = hoveredSignal = null;
    canvas.title = '';
    canvas.classList.remove('wm-figure-hit');
    highlight();
    invalidate();
  }, options);
  document.addEventListener('visibilitychange', () => {
    previous = null;
    syncAnimalAvailability();
    if (document.hidden) {
      reactions.clear();
      playback.suspend();
      clearTimeout(activityTimer);
      scheduler.cancel();
      clearTimeout(hourTimer);
    } else {
      playback.resume(performance.now());
      updateHour();
    }
  }, options);
  window.addEventListener('focus', invalidate, options);
  window.addEventListener('blur', invalidate, options);
  canvas.addEventListener('webglcontextrestored', invalidate, options);
  motion.addEventListener('change', () => {
    syncAnimalAvailability();
    playback.setReduced(motion.matches, performance.now());
    clearTimeout(activityTimer);
    world?.setReducedMotion(motion.matches);
    if (motion.matches) camera?.step(Infinity);
    invalidate();
  }, options);

  function dispose() {
    disposed = true;
    listeners.abort();
    observer.disconnect();
    overlayObserver.dispose();
    clearTimeout(hourTimer);
    clearTimeout(activityTimer);
    scheduler.cancel();
    playback.dispose();
    animals.resetWorld();
    reactions.dispose();
    heroLayer?.dispose();
    world?.dispose();
    labels?.dispose();
    camera?.dispose();
    renderer.dispose();
    canvas.remove();
    replayMark.remove();
  }

  return { canvas, setSnapshot, setGithubMarks, playEvents, setReplayAllowed, select, focusTeam, flyTo, locateEvent, zoom, dispose,
    setRenderMode: theme.loadCast ? setRenderMode : undefined,
    visibleSignals: () => (world?.signals ?? []).filter((signal) => signal.visible()),
    react,
    setEventConnection,
    getAnimalActivity: animals.getAnimalActivity,
  };
}
