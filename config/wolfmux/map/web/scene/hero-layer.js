import { Box3, Group, Vector3 } from '../vendor/three.module.min.js';
import { overviewSeats } from './overview-quality.mjs';

export const heroRoles = ['lead', 'builder', 'security', 'reviewer', 'writer', 'reader', 'designer', 'checker', 'comms', 'operator', 'crew'];
const poses = new Set(['working', 'quiet', 'waiting', 'asleep']);
const transitionSeconds = .18;
const enterSpan = 24;
const leaveSpan = 28;
const reloadWaits = [1000, 4000, 15_000];


export function crossfade(object, releaseHiddenSkin = false) {
  let original = [];
  const materials = new Map();

  function restore() {
    for (const [mesh, material, shadow] of original) {
      mesh.material = material;
      mesh.castShadow = shadow;
    }
    original = [];
    for (const ghost of materials.values()) ghost.dispose();
    materials.clear();
  }

  function ghost(material) {
    if (!materials.has(material)) {
      const copy = material.clone();
      copy.transparent = true;
      copy.depthWrite = false;
      copy.forceSinglePass = true;
      materials.set(material, copy);
    }
    return materials.get(material);
  }

  function show(alpha) {
    if (releaseHiddenSkin && object.visible && alpha <= 0) {
      // Three recreates these pose textures on demand if the fallback returns.
      object.traverse((node) => node.skeleton?.dispose());
    }
    object.visible = alpha > 0;
    if (alpha <= 0 || alpha >= 1) {
      restore();
      return;
    }
    if (!original.length) {
      object.traverse((node) => {
        if (!node.isMesh) return;
        const { material, castShadow } = node;
        original.push([node, material, castShadow]);
        node.material = Array.isArray(material) ? material.map(ghost) : ghost(material);
        node.castShadow = false;
      });
    }
    for (const [source, material] of materials) material.opacity = source.opacity * alpha;
  }

  return { show, restore };
}

export function createHeroLayer(parent, { load, invalidate, useEnvironment }) {
  const root = new Group();
  parent.add(root);
  const mounted = new Map();
  let bundle;
  let pending;
  let failed = false;
  let attempts = 0;
  let retryTimer = null;
  let disposed = false;
  let near = false;
  let elapsed = 0;
  let hasShownFull = false;
  let wantedCount = 0;
  let missingCount = 0;
  let lastSeats;
  let releaseTemplates;
  let releaseEnvironment;
  const missingModels = new Map();
  const reportedErrors = new Set();

  function request() {
    if (bundle || pending || retryTimer !== null || attempts > reloadWaits.length) return;
    const attempt = attempts++;
    pending = Promise.resolve().then(() => load(attempt)).then((loaded) => {
      if (disposed) return;
      bundle = loaded;
      releaseTemplates = bundle?.retainTemplates?.();
      failed = false;
    }, () => {
      if (disposed) return;
      failed = true;
      const wait = reloadWaits[attempt];
      if (wait !== undefined) retryTimer = setTimeout(() => {
        retryTimer = null;
        invalidate();
      }, wait);
    }).finally(() => {
      pending = undefined;
      if (!disposed) invalidate();
    });
  }

  function positionOnFloor(object, slot) {
    // Hero poses own their height. A waiting checker fallback gets a lift from its seat.
    object.position.set(slot.figure.position.x, 0, slot.figure.position.z);
  }

  function lift(model, slot, variant) {
    let hero;
    try {
      hero = model.build(slot.role, slot.id, variant);
    } catch (error) {
      const key = slot.role + '/' + variant;
      if (!reportedErrors.has(slot.role)) {
        reportedErrors.add(slot.role);
        console.warn('Could not build map figure ' + key, error);
      }
    }
    if (!hero) return null;
    root.add(hero.object);
    positionOnFloor(hero.object, slot);
    hero.object.visible = false;
    hero.object.traverse((mesh) => {
      if (mesh.isMesh) mesh.castShadow = true;
    });
    return { hero, fade: crossfade(hero.object), alpha: 0, pose: null, reduced: null };
  }

  function drop(figure) {
    figure.fade.restore();
    figure.hero.dispose();
  }

  function remove(entry, showFallback = true) {
    entry.fallback.show(Number(showFallback));
    for (const figure of entry.figures.values()) drop(figure);
  }

  function alignPick(slot, coverage) {
    if (!slot.pick) return;
    const { entity, pickHeight, labelHeight } = slot.pick;
    // The detailed drone hovers on its own. Track its body instead of the elevated fallback.
    const center = slot.pose === 'asleep' ? .89 : 1.43;
    entity.object.position.y = pickHeight + (center - pickHeight) * coverage;
    entity.labelAnchor.position.y = labelHeight + (Math.max(2.55, center + 1.35) - labelHeight) * coverage;
  }

  function mountVariant(entry, slot, variant) {
    if (entry.figures.has(variant)) return true;
    const key = slot.role + '/' + variant;
    const knownMissing = missingModels.get(slot.id) ?? new Set();
    if (knownMissing.has(key)) return false;
    const figure = lift(bundle, slot, variant);
    if (!figure) {
      knownMissing.add(key);
      missingModels.set(slot.id, knownMissing);
      return false;
    }
    // Once Full has loaded, a newly visible figure starts in its Full dyes.
    if (hasShownFull && !entry.figures.size) figure.alpha = 1;
    entry.figures.set(variant, figure);
    return true;
  }

  function update(view, seats, dt, reduced) {
    lastSeats = seats;
    const { span, level, team, agent, visible = () => true, eye, overview } = view;
    if (!reduced) elapsed += dt;
    near = level !== 'machine' && span <= (near ? leaveSpan : enterSpan);
    const wanted = new Map();
    if (level === 'machine' && overview) {
      for (const { id } of overviewSeats(seats, overview, visible)) wanted.set(id, 'team');
    } else if (near) {
      for (const [id, slot] of seats) {
        if (slot.team !== team) continue;
        wanted.set(id, level === 'agent' && id === agent ? 'agent' : 'team');
      }
    }
    for (const [id, slot] of seats) {
      if (!wanted.has(id) && visible(slot)) wanted.set(id, 'compact');
    }
    wantedCount = wanted.size;
    missingCount = 0;
    if (wanted.size) request();
    for (const id of missingModels.keys()) if (!seats.has(id)) missingModels.delete(id);

    let changed = false;
    for (const [id, entry] of mounted) {
      const sameRole = seats.get(id)?.role === entry.role;
      if (sameRole && wanted.has(id)) continue;
      // Offscreen tiers leave together. Fading one into its Coast figure
      // would show the old colors if a pan immediately reversed.
      remove(entry, !sameRole);
      mounted.delete(id);
      changed = true;
    }
    if (bundle) {
      for (const [id, { figure }] of seats) {
        if (!wanted.has(id)) figure.visible = false;
      }
    }
    if (bundle) for (const [id, variant] of wanted) {
      const slot = seats.get(id);
      let entry = mounted.get(id);
      if (!entry) {
        entry = { role: slot.role, figure: slot.figure, fallback: crossfade(slot.figure, true), figures: new Map() };
        mounted.set(id, entry);
      }
      if (!entry.figures.has(variant)) {
        if (mountVariant(entry, slot, variant)) {
          changed = true;
        } else {
          missingCount++;
          if (variant !== 'compact' && mountVariant(entry, slot, 'compact')) {
            wanted.set(id, 'compact');
          } else if (entry.figures.size) {
            wanted.set(id, entry.figures.keys().next().value);
          }
        }
      }
    }

    for (const [id, entry] of mounted) {
      const slot = seats.get(id);
      const variant = wanted.get(id);
      if (slot.figure !== entry.figure) {
        entry.fallback.show(1);
        entry.figure = slot.figure;
        entry.fallback = crossfade(slot.figure, true);
        for (const { hero } of entry.figures.values()) positionOnFloor(hero.object, slot);
      }
      const step = reduced ? 1 : dt / transitionSeconds;
      const target = entry.figures.get(variant);
      const nextAlpha = target ? Math.min(1, target.alpha + step) : 0;
      let outgoing = 0;
      for (const figure of entry.figures.values()) {
        if (figure !== target) outgoing += figure.alpha;
      }
      const fade = outgoing > 0 ? Math.min(1, (1 - nextAlpha) / outgoing) : 0;
      const pose = poses.has(slot.pose) ? slot.pose : 'quiet';
      let coverage = 0;
      for (const [detail, figure] of entry.figures) {
        const before = figure.alpha;
        figure.alpha = figure === target ? nextAlpha : before * fade;
        if (figure !== target && !figure.alpha) {
          drop(figure);
          entry.figures.delete(detail);
          changed = true;
          continue;
        }
        if (figure.alpha !== before && figure.alpha === 1) changed = true;
        const advance = figure.reduced === null ? elapsed : dt;
        if (figure.reduced !== reduced) {
          figure.reduced = reduced;
          figure.hero.setReducedMotion?.(reduced);
        }
        if (figure.pose !== pose) {
          figure.pose = pose;
          figure.hero[pose]();
          changed = true;
        }
        figure.hero.object.rotation.y = pose === 'waiting'
          ? Math.atan2(eye.x - slot.figure.position.x, eye.z - slot.figure.position.z)
          : slot.heading;
        figure.hero.update(reduced ? 0 : advance);
        figure.fade.show(figure.alpha);
        coverage += figure.alpha;
      }
      alignPick(slot, Math.min(1, coverage));
      entry.fallback.show(coverage >= 1 - 1e-6 ? 0 : 1 - coverage);
      if (!entry.figures.size) mounted.delete(id);
    }

    if (mounted.size) {
      hasShownFull = true;
      if (!releaseEnvironment) releaseEnvironment = useEnvironment(bundle.environment);
    }
    if (!seats.size && releaseEnvironment) {
      releaseEnvironment();
      releaseEnvironment = undefined;
    }
    return changed;
  }

  function dispose() {
    disposed = true;
    clearTimeout(retryTimer);
    for (const entry of mounted.values()) remove(entry);
    mounted.clear();
    if (lastSeats) for (const { figure } of lastSeats.values()) figure.visible = true;
    lastSeats = undefined;
    releaseTemplates?.();
    releaseTemplates = undefined;
    releaseEnvironment?.();
    releaseEnvironment = undefined;
    bundle = undefined;
    root.removeFromParent();
  }

  const pickBounds = new Box3();
  const hitPoint = new Vector3();
  function hit(ray, exact) {
    let closest;
    for (const [id, entry] of mounted) for (const figure of entry.figures.values()) {
      if (figure.alpha < .5) continue;
      const root = figure.hero.object;
      const hit = exact
        ? ray.intersectObject(root, true)[0]
        : ray.ray.intersectBox(pickBounds.setFromObject(root), hitPoint);
      if (!hit) continue;
      const distance = exact ? hit.distance : hitPoint.distanceTo(ray.ray.origin);
      if (!closest || distance < closest.distance) closest = { id, distance };
    }
    return closest;
  }

  function visible() {
    return [...mounted].flatMap(([id, entry]) => [...entry.figures].filter(([, figure]) => figure.alpha > 0)
      .map(([variant, figure]) => ({ id, role:entry.role, variant, pose:figure.pose, alpha:figure.alpha })));
  }

  function reactionTargets(id) {
    const entry = mounted.get(id);
    if (!entry) return [];
    return [...entry.figures.values()].filter(({ alpha }) => alpha > 0).map(({ hero }) => hero.object);
  }

  function status() {
    if (!wantedCount) return null;
    if (failed || missingCount === wantedCount) return 'unavailable';
    if (missingCount) return 'partial';
    return pending ? 'loading' : null;
  }

  return { update, dispose, visible, hit, reactionTargets, status };
}
