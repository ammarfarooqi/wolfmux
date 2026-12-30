import { Vector3 } from '../vendor/three.module.min.js';
import { activity, attention, figurePose, stepKind, work } from './activity.js';

const harbourRadius = 53;

function* islandSlots() {
  for (let ring = 1; ; ring += 1) {
    const length = ring * 6;
    for (let i = 0; i < length; i += 1) {
      // Fill opposite pairs before adding the next pair.
      const step = i % 2 ? Math.floor(i / 2) + length / 2 : i / 2;
      const angle = step * 2 * Math.PI / length + Math.PI / 6;
      yield new Vector3(Math.cos(angle) * ring * harbourRadius, 0, Math.sin(angle) * ring * harbourRadius);
    }
  }
}

function seeded(name) {
  let value = 2166136261;
  for (const character of name) value = Math.imul(value ^ character.codePointAt(0), 16777619);
  return value >>> 0;
}

export function createIslandLayout(theme) {
  const slots = islandSlots();
  const centers = new Map();
  const localSeats = new Map();
  let hubId = null;

  function centerFor(team, isHub) {
    if (isHub) return new Vector3();
    if (!centers.has(team.id)) centers.set(team.id, slots.next().value);
    return centers.get(team.id);
  }

  function addSeat(map, room, agent, local, isHuman, at) {
    const position = local.clone().add(room.center);
    const timed = activity(agent, at);
    const status = attention(agent);
    const pose = figurePose({ activity: timed, attention: status, stepKind: stepKind(agent), approval: !!agent.approval });
    const state = isHuman ? 'still' : timed === 'stopped' || timed === 'unknown' ? timed
      : status ?? (timed === 'working' ? 'working' : 'still');
    const seat = {
      agent, room, position,
      x: position.x, z: position.z,
      isHuman, isLead: agent.kind === 'lead',
      // Keep the marker even if a different task is active. The classic
      // islands cast uses its approval/blocked animation for a wait.
      pose: pose === 'waiting' ? (status === 'blocked' ? 'blocked' : 'approval')
        : status === 'blocked' && pose === 'working' ? 'working' : state,
      activity: state, work: isHuman ? 'general' : work(agent),
      seed: seeded(agent.id) / 4294967296,
      scale: state === 'stopped' ? room.hints.sleeperScale ?? 1 : room.hints.scale ?? 1,
    };
    room.seats.push(seat);
    map.seats.set(agent.id, seat);
  }

  function addIsland(map, team, isHub, at) {
    const agents = [...team.agents].sort((a, b) =>
      Number(b.kind === 'lead') - Number(a.kind === 'lead') || a.id.localeCompare(b.id));
    const seated = agents.filter(({ state }) => state !== 'stopped');
    const running = seated.filter(({ state }) => state === 'running');
    const stopped = agents.filter(({ state }) => state === 'stopped');
    const classes = running.flatMap((agent) => (agent.tasks ?? []).map((task) => task.class).filter(Boolean));
    const kind = isHub ? 'harbour' : theme.islandKind({ name: team.name, classes });
    if (!localSeats.has(team.id)) localSeats.set(team.id, new Map());
    const indices = localSeats.get(team.id);
    for (const agent of seated) {
      if (!indices.has(agent.id)) indices.set(agent.id, indices.size);
    }
    const center = centerFor(team, isHub);
    const hints = theme.layoutHints({
      isHub, runningCount: indices.size, stoppedCount: stopped.length, kind,
    });
    const room = {
      center, team, hints, kind,
      x: center.x, z: center.z,
      width: hints.rx * 2, depth: hints.rz * 2,
      name: team.name, hub: isHub, seats: [],
      seed: seeded(team.id ?? team.name),
    };
    for (const agent of seated) {
      addSeat(map, room, agent, hints.stations[indices.get(agent.id)], false, at);
    }
    stopped.forEach((agent, i) => addSeat(map, room, agent, hints.sleepers[i], false, at));
    if (isHub) {
      const human = { id: 'human', role: 'You', kind: 'human', state: 'running', tasks: [] };
      addSeat(map, room, human, hints.human, true, at);
      map.hub = room;
    }
    if (team.id) map.teams.set(team.id, room);
    map.rooms.push(room);
    const workers = room.seats.filter(({ isHuman }) => !isHuman);
    room.working = workers.filter(({ pose }) => pose === 'working').length;
    room.attention = workers.filter(({ activity: state }) => state === 'approval' || state === 'blocked').length;
    room.busy = running.length ? room.working / running.length : 0;
    room.unknownState = team.state === null || seated.some(({ state }) => state == null);
    room.running = running.length;
    room.stopped = stopped.length;
  }

  return (snapshot) => {
    const map = { rooms: [], seats: new Map(), teams: new Map(), parkedAgents: new Map() };
    const active = [];
    const quiet = [];
    let parkedProjects = 0;
    for (const { teams } of snapshot.projects) {
      if (teams.some((team) => team.state === null || team.agents.some(({ state }) => state !== 'stopped'))) {
        active.push(...teams);
      } else {
        quiet.push(...teams);
        parkedProjects += 1;
      }
    }
    active.sort((a, b) => a.id.localeCompare(b.id));
    const hubs = active.filter(({ is_hub }) => is_hub);
    const hub = hubs.find(({ id }) => id === hubId) ?? hubs[0];
    hubId = hub?.id ?? null;
    addIsland(map, hub ?? { id: null, name: 'Harbour', agents: [] }, true, snapshot.at);
    for (const team of active) {
      if (team !== hub) addIsland(map, team, false, snapshot.at);
    }
    if (parkedProjects) {
      // Use the gap between the first and third live island slots.
      const center = new Vector3(harbourRadius / 2, 0, harbourRadius * Math.sqrt(3) / 2);
      const room = {
        center, x: center.x, z: center.z, width: 14, depth: 12,
        hints: { rx: 7, rz: 6 }, kind: 'quiet', seed: 19,
        name: `Quiet area · ${parkedProjects} ${parkedProjects === 1 ? 'project' : 'projects'}`,
        teams: quiet, seats: [], parked: true,
      };
      map.quiet = room;
      map.rooms.push(room);
      for (const team of quiet) {
        map.teams.set(team.id, room);
        for (const agent of team.agents) map.parkedAgents.set(agent.id, { agent, room, team });
      }
    }
    return map;
  };
}
