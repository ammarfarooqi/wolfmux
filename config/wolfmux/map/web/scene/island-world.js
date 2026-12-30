import { Box3, Group, Vector3 } from '../vendor/three.module.min.js';
import { createBatches, disposeObject } from './batches.js';
import { currentTask, job } from './activity.js';

function shore(room, towards) {
  const delta = towards.center.clone().sub(room.center);
  const ratio = Math.hypot(delta.x / room.hints.rx, delta.z / room.hints.rz);
  return delta.multiplyScalar(0.90 / ratio).add(room.center).setY(0.24);
}

function anchor(room, local) {
  return room.center.clone().add(local);
}

function addAt(parent, object, position, scale = 1) {
  object.position.copy(position);
  object.scale.multiplyScalar(scale);
  parent.add(object);
  return object;
}

function readable(count) {
  return count ?? '–';
}

export function createIslandWorld(world, theme, map, snapshot, labels) {
  const models = new Group();
  const terrain = new Group();
  const fixtures = createBatches({ disposeSources: false });
  const actors = new Map();
  const bridgePoints = new Map();
  const landmarks = [];
  const pileCounts = new Map();
  const boardLabels = [];
  const effects = [];
  let harbourLight = null;
  let lighthousePoint = null;
  const unread = (snapshot.trouble ?? [])
    .filter(({ kind }) => kind === 'human_mail').reduce((total, entry) => total + (entry.count ?? 0), 0);

  function makeIsland(room) {
    const { hints, kind, seed } = room;
    const floor = theme.room({ rx: hints.rx, rz: hints.rz, kind, seed });
    addAt(terrain, floor, room.center);

    if (room !== map.hub) {
      const bridge = theme.bridge(shore(map.hub, room), shore(room, map.hub));
      terrain.add(bridge);
      bridgePoints.set(room, bridge.userData.curve.getPoints(16));
    }
    if (room.parked) return;

    if (hints.landmark) {
      const landmark = addAt(
        models, theme.createLandmark(kind, { busy: room.busy }), anchor(room, hints.landmark),
      );
      landmarks.push({ landmark, busy: room.busy });
    }
    if (hints.board && !map.readingTeams) {
      const board = addAt(models, theme.createNoticeBoard(), anchor(room, hints.board));
      const counts = room.team.counts ?? {};
      board.userData.set({
        open: counts.open,
        inProgress: counts.in_progress,
        blocked: counts.blocked,
        review: counts.review,
        doneToday: counts.done_today,
      });
      const position = board.localToWorld(board.userData.labelAnchor.clone());
      const text = `Open ${readable(counts.open)} · In progress ${readable(counts.in_progress)} · Blocked ${readable(counts.blocked)} · Review ${readable(counts.review)}`;
      const label = labels.make(text, position, 'wm-map-board', 28);
      boardLabels.push(label);
    }
    if (hints.pile && !map.readingTeams) {
      const pile = addAt(models, theme.createDonePile(), anchor(room, hints.pile));
      const count = room.team.counts?.done_today ?? 0;
      pile.userData.set(count);
      pileCounts.set(room.team.id, { pile, count });
    }
    if (room.hub && hints.lighthouse) {
      harbourLight = addAt(models, theme.createLighthouse(), anchor(room, hints.lighthouse));
      harbourLight.userData.set(unread);
      lighthousePoint = harbourLight.position.clone().add(new Vector3(0, 4.2, 0));
    }
  }

  map.rooms.forEach(makeIsland);
  for (const seat of map.seats.values()) {
    const secure = currentTask(seat.agent)?.class === 'security';
    const options = {
      work: seat.work, job: job(seat.agent), secure,
      model: seat.agent.model, isLead: seat.isLead,
      isHuman: seat.isHuman, activity: seat.pose, seed: seat.agent.id,
    };
    const [x, y, z] = seat.position;
    if (seat.activity === 'stopped') {
      fixtures.add(theme.createSleeper, { model: theme.modelFamily(seat.agent.model) }, x, y, z, seat.scale);
      continue;
    }
    if (!seat.isHuman) {
      fixtures.add(theme.createStation, { work: seat.work, activity: seat.activity === 'blocked' ? 'blocked' : seat.pose, secure }, x, y, z, seat.scale);
    }
    const object = addAt(models, theme.createCharacter(options), seat.position, seat.scale);
    theme.setContext(object, seat.agent.context_percent ?? null);
    actors.set(seat.agent.id, { object, seat, motion: null });
  }
  terrain.add(fixtures.build());
  world.add(terrain, models);

  function tick(now, animate) {
    const seconds = animate ? now / 1000 : 0;
    for (const { object, seat, motion } of actors.values()) {
      object.position.copy(motion?.position ?? seat.position);
      object.rotation.y = motion?.yaw ?? 0;
      theme.pose(object, motion?.activity ?? seat.pose, motion?.seconds ?? (seat.pose === 'unknown' ? 0 : seconds), seat.seed);
    }
    for (const { landmark, busy } of landmarks) landmark.userData.update?.(seconds, busy);
    harbourLight?.userData.update?.(seconds);
    for (let i = effects.length - 1; i >= 0; i -= 1) {
      const effect = effects[i];
      if (effect.object.userData.play((now - effect.start) / 1000)) {
        disposeObject(effect.object);
        effects.splice(i, 1);
      }
    }
  }

  function finishWork(teamId, position, now, animate, increment) {
    const entry = pileCounts.get(teamId);
    if (entry && increment) entry.pile.userData.set(++entry.count);
    if (animate) {
      const object = addAt(models, theme.createCelebration(), position);
      effects.push({ object, start: now });
    }
  }

  function dispose() {
    for (const { object } of actors.values()) {
      object.traverse((child) => {
        if (child.isInstancedMesh) child.dispose();
        if (child.isSkinnedMesh) child.skeleton.dispose();
      });
      object.removeFromParent();
    }
    for (const label of boardLabels) label.node.remove();
    fixtures.dispose();
    disposeObject(terrain);
    disposeObject(models);
  }

  return {
    map, actors, bridgePoints, lighthousePoint, boardLabels, tick, finishWork, dispose,
    markObstacles: harbourLight ? [new Box3().setFromObject(harbourLight)] : [],
    moving: () => unread > 0 || effects.length > 0 ||
      [...actors.values()].some(({ seat }) => !['still', 'stopped', 'unknown'].includes(seat.pose)),
  };
}
