import { Mesh, MeshBasicMaterial, RingGeometry, Vector3 } from '../vendor/three.module.min.js';

const duration = 680;
const airborne = new Set(['checker', 'comms', 'reviewer']);
const shapes = {
  dragon: { lift: .26, pitch: -.21, roll: .09 },
  whale: { lift: .73, pitch: -.12, roll: .23 },
  lion: { lift: .27, pitch: -.13, roll: .1 },
  wing: { lift: .12, pitch: -.09, roll: .25 },
  agent: { lift: .21, pitch: -.19, roll: .065 },
};

const reportError = error => console.warn('Map figure reaction stopped:', error);

export function tryReaction(run, clear = () => {}, report = reportError) {
  try {
    return run();
  } catch (error) {
    clear();
    report(error);
    return null;
  }
}

export function createFigureReactions({ scene, target, invalidate, reduced, clock = () => performance.now(),
  report = reportError }) {
  const active = new Map();
  let ring;

  function removeGlow(effect) {
    if (!effect.glow) return;
    effect.glow.removeFromParent();
    effect.glow.material.dispose();
    effect.glow = null;
  }

  function clear() {
    for (const effect of active.values()) removeGlow(effect);
    active.clear();
  }

  function react(figure) {
    const key = figure.kind === 'agent' ? `agent:${figure.id}` : figure.kind;
    const now = clock();
    const previous = active.get(key);
    if (previous && now - previous.start < duration) return false;
    if (previous) {
      removeGlow(previous);
      active.delete(key);
    }
    return tryReaction(() => {
      if (!target(figure)) return false;
      active.set(key, { figure, start: now, glow: null });
      invalidate();
      return true;
    }, () => {
      active.delete(key);
    }, report) ?? false;
  }

  function glow(effect, proxy, camera, amount) {
    if (!effect.glow) {
      ring ??= new RingGeometry(.85, 1, 32);
      const material = new MeshBasicMaterial({
        color: 0xffeb8e, transparent: true, depthWrite: false, depthTest: false,
      });
      effect.glow = new Mesh(ring, material);
      effect.glow.renderOrder = 12;
      scene.add(effect.glow);
    }
    const halo = effect.glow;
    proxy.getWorldPosition(halo.position);
    const scale = proxy.getWorldScale(new Vector3());
    halo.scale.setScalar(Math.max(.62, scale.x * .58, scale.y * .57, scale.z * .28));
    halo.quaternion.copy(camera.quaternion);
    halo.material.opacity = .7 * amount;
  }

  function restore(saved, start = 0) {
    for (let i = saved.length - 1; i >= start; i--) {
      const { node, position, rotation } = saved[i];
      node.position.copy(position);
      node.rotation.copy(rotation);
    }
    saved.length = start;
  }

  // Offset only the render pose. Animation state and pick/label anchors are owned by the scene.
  function prepare(now, camera) {
    if (!active.size) return null;
    const saved = [];
    const still = reduced();
    for (const [key, effect] of active) {
      const start = saved.length;
      tryReaction(() => {
        const elapsed = now - effect.start;
        const resolved = target(effect.figure);
        if (elapsed >= duration || !resolved) {
          removeGlow(effect);
          active.delete(key);
          return;
        }
        const progress = Math.max(0, elapsed / duration);
        const amount = Math.sin(progress * Math.PI);
        if (still) {
          glow(effect, resolved.proxy, camera, amount);
          return;
        }
        removeGlow(effect);
        const { kind } = effect.figure;
        const shape = kind === 'agent' && airborne.has(resolved.job) ? shapes.wing : (shapes[kind] ?? shapes.agent);
        const sway = Math.sin(progress * 2 * Math.PI) * amount;
        for (const node of resolved.nodes) {
          saved.push({ node, position: node.position.clone(), rotation: node.rotation.clone() });
          node.position.y += shape.lift * amount;
          node.rotation.x += shape.pitch * amount;
          node.rotation.z += shape.roll * sway;
        }
      }, () => {
        active.delete(key);
        restore(saved, start);
        removeGlow(effect);
      }, report);
    }
    return saved.length ? () => restore(saved) : null;
  }

  function dispose() {
    clear();
    ring?.dispose();
    ring = undefined;
  }

  return { react, prepare, clear, dispose, moving: () => active.size > 0 };
}
