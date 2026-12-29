import { Vector3 } from '../vendor/three.module.min.js';
import { disposeObject } from './batches.js';

const maxActive = 3;
const maxWaiting = 30;
const displayTime = 1700;
const launchSpacing = 380;

function location(map, id) {
  const seat = map.seats.get(id);
  if (seat) {
    return {
      point: new Vector3(seat.x, 1.2, seat.z),
      room: seat.room,
      name: seat.isHuman ? 'human' : `${seat.room.name}/${seat.agent.role}`,
    };
  }
  const parked = map.parkedAgents.get(id);
  return {
    point: parked ? new Vector3(parked.room.x, 1.2, parked.room.z) : new Vector3(0, 1.2, 0),
    room: parked?.room ?? map.hub,
    name: parked ? `${parked.team.name}/${parked.agent.role}` : (id ?? 'Unknown'),
  };
}

export function createCouriers(world, labels, theme, reducedMotion) {
  let waiting = [];
  let nextLaunch = 0;
  let pausedAt = null;
  const active = [];

  function push(events) {
    const combined = waiting.concat(events);
    waiting = combined.length <= maxWaiting ? combined
      : Array.from({ length: maxWaiting }, (_, index) =>
        combined[Math.round(index * (combined.length - 1) / (maxWaiting - 1))]);
  }

  function begin(event, map, now) {
    const from = location(map, event.from);
    const to = location(map, event.to);
    const differentRooms = from.room !== to.room;
    const betweenTeams = (from.room.team?.id ?? from.room) !== (to.room.team?.id ?? to.room);
    const hub = new Vector3(0, 1.3, 0);
    const waypoints = differentRooms && betweenTeams && from.room !== map.hub && to.room !== map.hub
      ? [from.point, hub, to.point] : [from.point, to.point];
    const mesh = theme.courier({ kind: betweenTeams ? 'team' : 'agent' });
    const subject = `${from.name} > ${to.name}: ${event.subject}`;
    const label = labels.make(subject, new Vector3(), 'wm-map-event', 110);
    world.add(mesh);
    active.push({ mesh, label, waypoints, start: now });
  }

  function finish(index) {
    const [courier] = active.splice(index, 1);
    courier.label.node.remove();
    disposeObject(courier.mesh);
  }

  function update(now, map) {
    for (let index = active.length - 1; index >= 0; index -= 1) {
      if (now - active[index].start >= displayTime) finish(index);
    }
    if (map && waiting.length && active.length < maxActive && now >= nextLaunch) {
      begin(waiting.shift(), map, now);
      nextLaunch = now + launchSpacing;
    }
    for (const { mesh, label, waypoints, start } of active) {
      const end = waypoints.length - 1;
      if (reducedMotion.matches) {
        mesh.position.copy(waypoints[end]);
      } else {
        const phase = Math.min(end, (now - start) / displayTime * end);
        const segment = Math.min(end - 1, Math.floor(phase));
        const fraction = phase - segment;
        mesh.position.lerpVectors(waypoints[segment], waypoints[segment + 1], fraction);
        mesh.position.y += Math.sin(Math.PI * fraction) * 0.8;
      }
      label.position.copy(mesh.position);
      label.position.y += 0.72;
    }
    return active.map(({ label }) => label);
  }

  function pause(now) {
    pausedAt = now;
  }

  function resume(now) {
    if (pausedAt === null) return;
    const elapsed = now - pausedAt;
    for (const courier of active) courier.start += elapsed;
    nextLaunch += elapsed;
    pausedAt = null;
  }

  function delay(now, map) {
    const deadlines = active.map(({ start }) => start + displayTime - now);
    if (waiting.length && map && active.length < maxActive) deadlines.push(nextLaunch - now);
    return Math.max(0, Math.min(...deadlines));
  }

  function dispose() {
    while (active.length) finish(active.length - 1);
    waiting.length = 0;
  }

  return { push, update, pause, resume, delay, isMoving: () => !reducedMotion.matches && active.length > 0, dispose };
}
