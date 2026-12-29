// The prototype put the CTO at the center and used a five-column desk
// grid. Keep room cells and desk slots for the life of the page so a
// snapshot cannot shift surviving teams or agents.
const columns = 5;
const capacity = columns * columns;
// Give the first few desks the whole room. Later arrivals fill the gaps.
const seatOrder = [
  12, 13, 0, 4, 20, 24, 10, 14, 2, 22, 6, 8, 16,
  18, 11, 7, 17, 3, 15, 23, 1, 5, 9, 19, 21,
];
const deskWidth = 1.75;
const deskDepth = 1.8;
const roomWidth = columns * deskWidth + 0.85;
const roomDepth = columns * deskDepth + 2.9;
const stride = 13.75;
const human = { id: 'human', role: 'human', kind: 'human', state: 'running' };
const quiet = {
  x: -stride, z: stride, width: roomWidth, depth: 4.3, seats: [], parked: true,
};

function* ringCells() {
  yield* [[-1, -1], [1, 1], [1, -1], [-1, 0], [1, 0], [0, -1], [0, 1]];
  for (let ring = 2; ; ring += 1) {
    for (let i = -ring; i <= ring; i += 1) yield [i, -ring];
    for (let i = 1 - ring; i <= ring; i += 1) yield [ring, i];
    for (let i = ring - 1; i >= -ring; i -= 1) yield [i, ring];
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
    const index = seatOrder[slot % capacity];
    return {
      agent, room, isHuman: agent.kind === 'human', isLead: agent.kind === 'lead',
      x: room.x + (index % columns - (columns - 1) / 2) * deskWidth,
      z: room.z + 0.9 + (Math.floor(index / columns) - (columns - 1) / 2) * deskDepth,
    };
  }

  function addTeam(team, rootHub, map) {
    const rooms = new Map([[0, room(team, 0, rootHub)]]);
    if (!desks.has(team.id)) desks.set(team.id, { slots: new Map(), next: 2 });
    const { slots } = desks.get(team.id);
    const agents = [...team.agents].sort((a, b) => a.id.localeCompare(b.id));
    if (rootHub) agents.push(human);

    function place(destination, location) {
      destination.seats.push(location);
      map.seats.set(location.agent.id, location);
    }

    const stopped = agents.filter(({ state }) => state === 'stopped');
    const resting = rooms.get(0);
    const restingColumns = Math.min(12, Math.max(1, Math.ceil(Math.sqrt(stopped.length * 3))));
    const restingRows = Math.ceil(stopped.length / restingColumns);
    const spacing = Math.min(0.7, 1.8 / Math.max(1, restingRows));
    const scale = spacing * 0.72;
    stopped.forEach((agent, index) => {
      place(resting, {
        agent, room: resting, isHuman: false, isLead: agent.kind === 'lead', scale,
        x: resting.x + (index % restingColumns - (restingColumns - 1) / 2) * spacing,
        z: resting.z - resting.depth / 2 + 0.55 + Math.floor(index / restingColumns) * spacing,
      });
    });
    resting.stopped = stopped.length;

    for (const agent of agents) {
      if (agent.state === 'stopped') continue;
      if (!slots.has(agent.id)) {
        const isFirstLead = agent.kind === 'lead' && ![...slots.values()].includes(0);
        const slot = agent === human ? 1 : isFirstLead ? 0 : desks.get(team.id).next++;
        slots.set(agent.id, slot);
      }
      const slot = slots.get(agent.id);
      const index = Math.floor(slot / capacity);
      if (!rooms.has(index)) rooms.set(index, room(team, index, rootHub));
      const destination = rooms.get(index);
      place(destination, seat(destination, agent, slot));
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
      const running = project.teams.some((team) => team.state === null || team.agents.some((agent) => agent.state !== 'stopped'));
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
