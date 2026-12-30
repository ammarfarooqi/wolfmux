import {
  BufferGeometry, CatmullRomCurve3, Line, LineBasicMaterial, Vector3,
} from '../vendor/three.module.min.js';
import { disposeObject } from './batches.js';

const maxActive = 6;
const maxQueue = 20;
const travelTime = 2800;
const startGap = 240;

function destination(view, id) {
  const seat = view.map.seats.get(id);
  if (seat) {
    return {
      id, room: seat.room, place: seat.isHuman && view.lighthousePoint
        ? view.lighthousePoint.clone() : seat.position.clone(),
      name: seat.isHuman ? 'You' : `${seat.room.name}/${seat.agent.role}`,
    };
  }
  const parked = view.map.parkedAgents.get(id);
  return {
    id, room: parked?.room ?? view.map.hub,
    place: (parked?.room ?? view.map.hub).center.clone(),
    name: parked ? `${parked.team.name}/${parked.agent.role}` : id ?? 'Unknown',
  };
}

function lead(room) {
  return room.seats.find(({ isLead, activity }) => isLead && activity !== 'stopped')?.agent.id;
}

function route(view, from, to) {
  const start = from.place.clone().add(new Vector3(0, 1.6, 0));
  const end = to.place.clone().add(new Vector3(0, 1.6, 0));
  if (from.room === to.room) {
    return new CatmullRomCurve3([
      start, start.clone().lerp(end, 0.5).add(new Vector3(0.5, 2, 0.5)), end,
    ]);
  }
  const points = [start];
  const firstBridge = view.bridgePoints.get(from.room);
  const secondBridge = view.bridgePoints.get(to.room);
  if (firstBridge) points.push(...[...firstBridge].reverse());
  if (firstBridge && secondBridge) points.push(view.map.hub.center.clone().setY(2));
  if (secondBridge) points.push(...secondBridge);
  points.push(end);
  return new CatmullRomCurve3(points.map((point) => point.clone().add(new Vector3(0, 2.7, 0))));
}

export function createIslandEvents(world, labels, theme, reducedMotion, onInspectEvent, onOverflow) {
  const waiting = [];
  const active = [];
  const receiving = new Map();
  let omitted = 0;
  let nextLaunch = 0;
  let pausedAt = null;

  function push(events) {
    let dropped = 0;
    for (const event of events) {
      if (event.kind === 'task_status' && !['review', 'closed'].includes(event.status)) continue;
      if (waiting.length + active.length < maxActive + maxQueue) waiting.push(event);
      else dropped += 1;
    }
    if (dropped) {
      omitted += dropped;
      onOverflow?.(omitted);
    }
  }

  function moveLine(entry) {
    const geometry = new BufferGeometry().setFromPoints(entry.route.getPoints(36));
    return new Line(geometry, new LineBasicMaterial({
      color: theme.palette.accent ?? theme.palette.route ?? theme.palette.ink,
      depthTest: false,
    }));
  }

  function visual(entry) {
    if (reducedMotion.matches) return moveLine(entry);
    if (entry.walk) return null;
    const courier = theme.createCourier({ kind: entry.kind });
    theme.decorateCourier?.(courier);
    courier.scale.setScalar(2.12);
    return courier;
  }

  function begin(event, view, now) {
    let from = destination(view, event.from);
    let to = destination(view, event.to);
    if (event.kind === 'task_status' && event.by) from = destination(view, event.by);
    if (event.kind === 'task_status' && !event.by && !event.from) from = to;
    if (event.kind === 'task_status' && event.status === 'closed') {
      const afterSample = Date.parse(event.at) > Date.parse(view.sampleAt);
      const owner = view.map.seats.has(event.to) || view.map.parkedAgents.has(event.to) ? to : from;
      view.finishWork(owner.room.team?.id, owner.place, now, !reducedMotion.matches, afterSample);
      return;
    }

    let kind = 'message';
    let walk = false;
    if (event.kind === 'task_assigned') {
      kind = 'task';
      if (from.room === to.room) {
        const assignedLead = lead(to.room);
        if (assignedLead) from = destination(view, assignedLead);
        walk = view.actors.has(from.id) && view.actors.has(to.id) && from.id !== to.id;
      }
    }
    if (event.kind === 'task_status') {
      kind = 'report';
      const reportingLead = lead(from.room);
      if (reportingLead) to = destination(view, reportingLead);
      walk = view.actors.has(from.id) && view.actors.has(to.id) && from.id !== to.id;
    }

    const caption = labels.make(
      `${from.name} > ${to.name}: ${event.subject}`, to.place.clone(), 'wm-map-event', 110,
    );
    caption.node.addEventListener('click', () => onInspectEvent?.(event));
    const entry = {
      event, kind, walk, caption, from, to, start: now,
      route: route(view, from, to), mesh: null, position: new Vector3(), delivered: false,
      reduced: reducedMotion.matches,
    };
    entry.mesh = visual(entry);
    if (entry.mesh) world.add(entry.mesh);
    active.push(entry);
  }

  function finish(index) {
    const [entry] = active.splice(index, 1);
    entry.caption.node.remove();
    if (entry.mesh) disposeObject(entry.mesh);
  }

  function motion(entry, view, phase, now) {
    const { from, to, route: path, walk, position, mesh, caption } = entry;
    let delivery = 0.93;
    if (reducedMotion.matches) {
      path.getPointAt(0.68, position);
    } else if (walk && view.actors.has(from.id)) {
      delivery = 0.62;
      const progress = phase < delivery ? phase / delivery : (1 - phase) / (1 - delivery);
      position.lerpVectors(from.place, to.place, progress);
      const direction = to.place.clone().sub(from.place);
      view.actors.get(from.id).motion = {
        position, activity: phase < delivery && entry.kind === 'report' ? 'carrying' : 'walking',
        yaw: Math.atan2(direction.x, direction.z) + (phase < delivery ? 0 : Math.PI),
        seconds: (now - entry.start) / 1000,
      };
    } else {
      path.getPointAt(phase, position);
      if (mesh) {
        mesh.position.copy(position);
        const forward = path.getTangentAt(phase);
        mesh.rotation.y = Math.atan2(forward.x, forward.z);
        mesh.userData.update?.((now - entry.start) / 1000);
      }
    }
    if (phase >= delivery && !entry.delivered) {
      entry.delivered = true;
      if (!reducedMotion.matches && view.actors.has(to.id)) receiving.set(to.id, now);
    }
    caption.avoid = position;
    caption.position.copy(position);
    caption.position.y += walk && !reducedMotion.matches ? 4.4 : 1.8;
  }

  function update(now, view) {
    if (!view) return [];
    for (const actor of view.actors.values()) actor.motion = null;
    for (let index = active.length - 1; index >= 0; index -= 1) {
      const entry = active[index];
      if (now - entry.start >= travelTime) {
        if (!entry.delivered && !reducedMotion.matches && view.actors.has(entry.to.id)) receiving.set(entry.to.id, now);
        finish(index);
      }
    }
    while (waiting.length && active.length < maxActive && now >= nextLaunch) {
      begin(waiting.shift(), view, now);
      nextLaunch = now + startGap;
    }
    for (const entry of active) {
      if (entry.reduced !== reducedMotion.matches) {
        if (entry.mesh) disposeObject(entry.mesh);
        entry.reduced = reducedMotion.matches;
        entry.mesh = visual(entry);
        if (entry.mesh) world.add(entry.mesh);
      }
      motion(entry, view, Math.min(1, (now - entry.start) / travelTime), now);
    }
    for (const [id, start] of receiving) {
      const actor = view.actors.get(id);
      if (now - start >= 650 || !actor || reducedMotion.matches) {
        receiving.delete(id);
      } else if (!actor.motion) {
        actor.motion = { activity: 'receiving', seconds: (now - start) / 1000 };
      }
    }
    return active.map(({ caption }) => caption);
  }

  function click(point, camera) {
    for (const { event, position, caption } of active) {
      const rect = caption.rect;
      if (rect && point.x >= rect.left && point.x <= rect.right && point.y >= rect.top && point.y <= rect.bottom) {
        onInspectEvent?.(event);
        return true;
      }
      const screen = camera.screen(position);
      if (Math.hypot(screen.x - point.x, screen.y - point.y) <= 12) {
        onInspectEvent?.(event);
        return true;
      }
    }
    return false;
  }

  function pause(now) {
    pausedAt = now;
  }

  function resume(now) {
    if (pausedAt === null) return;
    const elapsed = now - pausedAt;
    nextLaunch += elapsed;
    for (const entry of active) entry.start += elapsed;
    for (const [id, start] of receiving) receiving.set(id, start + elapsed);
    pausedAt = null;
  }

  function delay(now, view) {
    const deadlines = active.map(({ start }) => start + travelTime - now);
    if (view && waiting.length && active.length < maxActive) deadlines.push(nextLaunch - now);
    return Math.max(0, Math.min(...deadlines));
  }

  function dispose() {
    while (active.length) finish(active.length - 1);
    waiting.length = 0;
    receiving.clear();
  }

  return {
    push, update, click, pause, resume, delay, dispose,
    isMoving: () => !reducedMotion.matches && (active.length > 0 || receiving.size > 0),
  };
}
