// The prototype put the CTO at the center and used a five-column desk
// grid. Keep room cells and desk slots for the life of the page so a
// snapshot cannot shift surviving teams or agents.
const columns = 5;
const capacity = columns * columns;
const deskWidth = 1.75;
const deskDepth = 1.8;
const roomWidth = columns * deskWidth + 0.85;
const roomDepth = columns * deskDepth + 1.1;
const stride = 12.25;
const human = { id: 'human', role: 'human', kind: 'human', state: 'running' };
const quiet = {
  x: -stride, z: stride, width: roomWidth, depth: 4.3, seats: [], parked: true,
};

function* ringCells() {
  for (let ring = 1; ; ring += 1) {
    for (let i = -ring; i <= ring; i += 1) yield [i, -ring];
    for (let i = 1 - ring; i <= ring; i += 1) yield [ring, i];
    for (let i = ring - 1; i >= -ring; i -= 1) {
      if (i !== -1 || ring !== 1) yield [i, ring];
    }
    for (let i = ring - 1; i > -ring; i -= 1) yield [-ring, i];
  }
}

function teamName(team) {
  return team.name || team.id;
}

export function createLayout() {
  const coordinates = new Map();
  const desks = new Map();
  const spiral = ringCells();
  let hubId = null;

  function cell(teamId, index, isHub) {
    if (isHub && index === 0) return [0, 0];
    const key = JSON.stringify([teamId, index]);
    if (!coordinates.has(key)) coordinates.set(key, spiral.next().value);
    return coordinates.get(key);
  }

  function room(team, index, rootHub) {
    const [x, z] = cell(team.id, index, rootHub);
    return {
      team, x: x * stride, z: z * stride,
      width: roomWidth, depth: roomDepth, seats: [],
      hub: rootHub && index === 0, annex: index > 0,
      name: teamName(team),
    };
  }

  function seat(room, agent, slot) {
    const index = slot % capacity;
    return {
      agent, room, isHuman: agent.kind === 'human', isLead: agent.kind === 'lead',
      x: room.x + (index % columns - (columns - 1) / 2) * deskWidth,
      z: room.z + (Math.floor(index / columns) - (columns - 1) / 2) * deskDepth,
    };
  }

  function addTeam(team, rootHub, map) {
    const rooms = new Map([[0, room(team, 0, rootHub)]]);
    if (!desks.has(team.id)) desks.set(team.id, { slots: new Map(), next: 2 });
    const { slots } = desks.get(team.id);
    const agents = [...team.agents].sort((a, b) => a.id.localeCompare(b.id));
    if (rootHub) agents.push(human);

    for (const agent of agents) {
      if (!slots.has(agent.id)) {
        const isFirstLead = agent.kind === 'lead' && ![...slots.values()].includes(0);
        const slot = agent === human ? 1 : isFirstLead ? 0 : desks.get(team.id).next++;
        slots.set(agent.id, slot);
      }
      const slot = slots.get(agent.id);
      const index = Math.floor(slot / capacity);
      if (!rooms.has(index)) rooms.set(index, room(team, index, rootHub));
      const destination = rooms.get(index);
      const location = seat(destination, agent, slot);
      destination.seats.push(location);
      map.seats.set(agent.id, location);
    }

    if (team.id !== null) map.teams.set(team.id, rooms.get(0));
    map.rooms.push(...rooms.values());
  }

  return (snapshot) => {
    const map = { rooms: [], teams: new Map(), seats: new Map(), parkedAgents: new Map() };
    const active = [];
    const parked = [];
    let parkedProjects = 0;

    for (const project of snapshot.projects) {
      const running = project.teams.some((team) => team.agents.some((agent) => agent.state === 'running'));
      if (running) {
        active.push(...project.teams);
      } else {
        parked.push(...project.teams);
        parkedProjects += 1;
      }
    }
    active.sort((a, b) => a.id.localeCompare(b.id));

    const hubs = active.filter((team) => team.is_hub);
    const hub = hubs.find((team) => team.id === hubId) ?? hubs[0];
    hubId = hub?.id ?? null;
    const center = hub ?? { id: null, name: 'CTO hub', agents: [] };
    addTeam(center, true, map);
    for (const team of active) {
      if (team !== hub) addTeam(team, false, map);
    }
    map.hub = map.rooms[0];

    if (parkedProjects) {
      map.quiet = {
        ...quiet, teams: parked,
        name: `Quiet area · ${parkedProjects} ${parkedProjects === 1 ? 'project' : 'projects'}`,
      };
      map.rooms.push(map.quiet);
      for (const team of parked) {
        map.teams.set(team.id, map.quiet);
        for (const agent of team.agents) map.parkedAgents.set(agent.id, { agent, room: map.quiet, team });
      }
    }
    return map;
  };
}
