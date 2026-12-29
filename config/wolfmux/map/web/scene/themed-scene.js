import {
  Color, PCFSoftShadowMap, Raycaster, Scene, Vector2, Vector3, WebGLRenderer,
} from '../vendor/three.module.min.js';
import { activity, currentTask, job, lastWrite, taskTitle, work } from './activity.js';
import { createCamera } from './camera.js';
import { createLabels } from './labels.js';

const attentionKinds = new Set(['blocked', 'approval', 'lead_down']);
const maxActive = 6;
const maxQueued = 20;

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

export function createThemedScene(host, { theme, onSelect, onSelectTeam, onInspectEvent, onOverflow }) {
  const scene = new Scene();
  const motion = matchMedia('(prefers-reduced-motion: reduce)');
  const listeners = new AbortController();
  const options = { signal: listeners.signal };
  const ray = new Raycaster();
  const pointer = new Vector2();
  const waiting = [];
  const active = new Set();
  const teams = new Map();
  const agents = new Map();
  const signs = new Map();
  const renderer = new WebGLRenderer({ antialias: true, alpha: true });
  renderer.shadowMap.enabled = true;
  renderer.shadowMap.type = PCFSoftShadowMap;
  renderer.shadowMap.autoUpdate = false;
  const canvas = renderer.domElement;
  canvas.className = 'wm-map-canvas';
  canvas.tabIndex = 0;
  canvas.setAttribute('aria-label', 'Team map. Use arrow keys to pan, Shift with arrow keys to rotate, and plus or minus to zoom.');
  host.append(canvas);

  let world;
  let camera;
  let labels;
  let at = null;
  let frame = null;
  let hourTimer = null;
  let previous = null;
  let elapsed = 0;
  let omitted = 0;
  let disposed = false;
  let selected = null;
  let hovered = null;
  let highlighted = null;
  let teamId = null;
  let focus = 'machine';
  let overviewKey = null;
  let followOverview = true;

  function invalidate() {
    if (!disposed && !document.hidden && frame === null) frame = requestAnimationFrame(draw);
  }

  function resize() {
    if (!camera) return;
    const width = Math.max(1, host.clientWidth);
    const height = Math.max(1, host.clientHeight);
    renderer.setPixelRatio(Math.min(window.devicePixelRatio || 1, 1.5));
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

  function mount(snapshot) {
    world = theme.createWorld(snapshot, { quality: 'high', reducedMotion: motion.matches });
    scene.add(world.group);
    scene.add(...(Array.isArray(world.lights) ? world.lights : [world.lights]).filter(Boolean));
    if (typeof world.background === 'string' && world.background.includes('gradient(')) {
      host.style.backgroundImage = world.background;
    } else if (world.background) {
      scene.background = typeof world.background === 'string' ? new Color(world.background) : world.background;
    }
    const { overview, near, far, limits } = world.camera;
    camera = createCamera(canvas, invalidate, pick, { projection: overview.projection, limits });
    if (typeof near === 'number') camera.camera.near = near;
    if (typeof far === 'number') camera.camera.far = far;
    labels = createLabels(host, camera, { createLabel: theme.createLabel, interactive: true });
    updateHour();
    resize();
  }

  function setSnapshot(snapshot) {
    if (!world) mount(snapshot);
    at = snapshot.at;
    const urgentTeams = new Set();
    const urgentAgents = new Set();
    const trouble = snapshot.trouble ?? [];
    for (const item of trouble) {
      if (!attentionKinds.has(item.kind)) continue;
      if (item.team) urgentTeams.add(item.team);
      if (item.agent) urgentAgents.add(item.agent);
    }

    const seen = new Set(['human']);
    teams.clear();
    agents.clear();
    for (const project of snapshot.projects) {
      for (const team of project.teams) {
        seen.add(team.id);
        const members = team.agents.map((agent) => {
          const task = currentTask(agent);
          const state = activity(agent, at);
          const needsHuman = urgentAgents.has(agent.id) || state === 'approval' || state === 'blocked';
          const member = { agent, state, team: team.id, needsHuman };
          agents.set(agent.id, member);
          seen.add(agent.id);
          world.setAgent(agent.id, {
            activity: state, wroteAt: agent.wrote_at, contextPercent: agent.context_percent,
            tasks: agent.tasks, model: agent.model, isLead: agent.kind === 'lead', needsHuman,
            work: work(agent), job: job(agent), secure: task?.class === 'security',
          });
          return member;
        });
        teams.set(team.id, {
          team, summary: describeTeam(team, members),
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
      signs.delete(id);
    }
    invalidate();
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
    for (const [id, { team, summary, urgent }] of teams) {
      const label = sign(id, 'team', 84, () => chooseTeam(id));
      label.setText(team.name, summary, urgent ? 'urgent' : null);
      visible.push(anchor(label, world.team(id), focus !== 'machine' && teamId !== id));
    }
    for (const [id, { agent, state, team }] of agents) {
      const expanded = (focus === 'team' && teamId === team) ||
        (focus === 'agent' && selected === id) || hovered === id;
      const activate = () => flyTo({ agent: id });
      const label = sign(id, 'agent', 93, activate);
      if (!label.shortLabel) {
        label.shortLabel = labels.makeThemed('agent', label.position, 93, activate);
        label.short = label.shortLabel.node;
        label.head = label.position;
      }
      label.priority = hovered === id ? 105 : selected === id ? 103 : 93;
      const detail = state === 'unknown' ? 'Live state not known'
        : taskTitle(agent) || (state === 'still' ? lastWrite(agent, at) : '');
      label.setText(agent.role, expanded ? detail : '', state);
      label.shortLabel.setText(agent.role, '', state);
      visible.push(anchor(label, world.agent(id), !expanded || (state === 'stopped' && hovered !== id)));
    }
    const human = sign('human', 'human', 95, () => flyTo({ human: true }));
    human.setText('You', '', null);
    visible.push(anchor(human, world.human(), focus === 'agent' && selected !== 'human'));
    return visible;
  }

  function draw(now) {
    frame = null;
    if (!world) return;
    const delta = previous === null ? 0 : Math.min(0.1, (now - previous) / 1000);
    previous = now;
    elapsed += delta;
    const moving = world.update(elapsed, delta);
    const preset = world.camera.overview;
    const key = JSON.stringify(preset);
    if (focus === 'machine' && followOverview && key !== overviewKey) {
      overviewKey = key;
      camera.preset(preset, 'machine');
    }
    const flying = camera.step(now);
    if (world.shadowDirty) {
      for (const light of Array.isArray(world.lights) ? world.lights : [world.lights]) {
        light?.traverse?.((entry) => { if (entry.shadow) entry.shadow.needsUpdate = true; });
      }
      renderer.shadowMap.needsUpdate = true;
      world.shadowDirty = false;
    }
    drain();
    const eventSigns = [...active].filter(({ label }) => label).map(({ label, entity }) => anchor(label, entity, false));
    labels.draw([...positions(), ...eventSigns]);
    renderer.render(scene, camera.camera);
    if (moving || flying || active.size || waiting.length) invalidate();
    else previous = null;
  }

  function playEvents(events) {
    for (const event of events) {
      if (waiting.length + active.size < maxActive + maxQueued) waiting.push(event);
      else omitted += 1;
    }
    if (omitted) onOverflow?.(omitted);
    if (events.length) invalidate();
  }

  function endpoint(id) {
    if (id === 'human') return 'You';
    const member = agents.get(id);
    if (member) return `${teams.get(member.team)?.team.name ?? ''}/${member.agent.role}`;
    return id ?? 'Unknown';
  }

  function drain() {
    while (active.size < maxActive && waiting.length) {
      const event = waiting.shift();
      const entity = world.play(event);
      const label = entity?.labelAnchor
        ? labels.makeThemed('event', new Vector3(), 110, () => onInspectEvent?.(event)) : null;
      label?.setText(`${endpoint(event.from)} > ${endpoint(event.to)}`, event.subject, null);
      const effect = { entity, event, label };
      active.add(effect);
      const finish = () => {
        active.delete(effect);
        label?.node.remove();
        invalidate();
      };
      Promise.resolve(entity?.done).then(finish, finish);
    }
  }

  function pointerAt(x, y) {
    const { width, height } = camera.viewport();
    pointer.set(x * 2 / width - 1, 1 - y * 2 / height);
    ray.setFromCamera(pointer, camera.camera);
  }

  function hits(entity) {
    return Boolean(entity?.object && ray.intersectObject(entity.object, true).length);
  }

  function pick({ x, y }) {
    if (!world) return;
    pointerAt(x, y);
    for (const { entity, event } of active) {
      if (hits(entity)) {
        onInspectEvent?.(event);
        return;
      }
    }
    const id = agentAtPointer();
    if (id) {
      flyTo({ agent: id });
      return;
    }
    if (hits(world.human())) {
      flyTo({ human: true });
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

  function agentAtPointer() {
    let nearest = null;
    let distance = Infinity;
    for (const id of agents.keys()) {
      const entity = world.agent(id);
      if (!entity?.object) continue;
      const hit = ray.intersectObject(entity.object, true)[0];
      if (hit && hit.distance < distance) {
        nearest = id;
        distance = hit.distance;
      }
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

  function flyTo(target) {
    if (!world || !target) return;
    if (target.human) {
      select('human');
      const hub = [...teams.values()].find(({ team }) => team.is_hub)?.team.id ?? null;
      changeView('agent', hub, world.human()?.focus);
    } else if (target.agent) {
      const member = agents.get(target.agent);
      if (!member) return;
      const entity = world.agent(target.agent);
      if (entity?.focus) changeView('agent', member.team, entity.focus);
      else changeView('team', member.team, world.team(member.team)?.focus);
      select(target.agent);
      onSelect?.(target.agent);
    } else if (target.team) {
      chooseTeam(target.team);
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
  canvas.addEventListener('pointerdown', () => { followOverview = false; }, options);
  canvas.addEventListener('wheel', () => { followOverview = false; }, { ...options, passive: true });
  canvas.addEventListener('pointermove', (event) => {
    if (!world || event.buttons) return;
    const rect = canvas.getBoundingClientRect();
    pointerAt(event.clientX - rect.left, event.clientY - rect.top);
    hovered = agentAtPointer();
    highlight();
  }, options);
  canvas.addEventListener('pointerleave', () => {
    hovered = null;
    highlight();
  }, options);
  document.addEventListener('visibilitychange', () => {
    previous = null;
    if (document.hidden) {
      world?.finishEvents?.();
      if (frame !== null) cancelAnimationFrame(frame);
      frame = null;
      clearTimeout(hourTimer);
    } else {
      updateHour();
    }
  }, options);
  motion.addEventListener('change', () => {
    world?.setReducedMotion(motion.matches);
    if (motion.matches) camera?.step(Infinity);
    invalidate();
  }, options);

  function dispose() {
    disposed = true;
    listeners.abort();
    observer.disconnect();
    clearTimeout(hourTimer);
    if (frame !== null) cancelAnimationFrame(frame);
    world?.finishEvents?.();
    world?.dispose();
    labels?.dispose();
    camera?.dispose();
    renderer.dispose();
    canvas.remove();
  }

  return { setSnapshot, playEvents, select, focusTeam, flyTo, zoom, dispose };
}
