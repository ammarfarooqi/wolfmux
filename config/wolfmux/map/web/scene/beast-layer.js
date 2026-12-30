import {Matrix4, Vector3} from '../vendor/three.module.min.js';

const transitionSeconds = .18;
const enterSpan = 24;
const leaveSpan = 28;
const retryDelays = [250, 750, 1500];

export function createBeastLayer(slots, {
  load, invalidate, useEnvironment, crossfade, later = setTimeout, cancel = clearTimeout,
}) {
  const mounted = new Map();
  const failedVariants = new Set();
  const transform = new Matrix4(), local = new Matrix4();
  const center = new Vector3(), size = new Vector3();
  let bundle, pending, retry, releaseEnvironment;
  let attempt = 0, disposed = false, near = false;

  function request() {
    if (bundle || pending || retry !== undefined || attempt > retryDelays.length) return;
    const current = attempt++;
    pending = Promise.resolve().then(() => load(current)).then(loaded => {
      if (disposed) return;
      bundle = loaded;
      invalidate();
    }, () => {
      if (disposed || current === retryDelays.length) return;
      retry = later(() => {
        retry = undefined;
        if (!disposed) invalidate();
      }, retryDelays[current]);
    }).finally(() => { pending = undefined; });
  }

  function add(entry, slot, variant) {
    const key = slot.id + ':' + variant;
    if (entry.figures.has(variant) || failedVariants.has(key)) return false;
    if (typeof bundle.build !== 'function') {
      failedVariants.add(key);
      return true;
    }
    let model;
    try {
      model = bundle.build(slot.id, slot.id, variant);
    } catch {
      // A failed detail build keeps the already mounted fallback visible.
    }
    if (!model) {
      failedVariants.add(key);
      return true;
    }
    model.object.visible = false;
    model.object.traverse(node => {
      if (node.isMesh) node.castShadow = slot.fallback.castShadow;
    });
    slot.figure.add(model.object);
    entry.figures.set(variant, {model, fade: crossfade(model.object), alpha: 0});
    return true;
  }

  function drop(figure) {
    figure.fade.restore();
    figure.model.dispose();
  }

  function syncAttachments(slot, model) {
    const head = model?.parts?.head;
    const mouth = slot.mouth;
    if (mouth) {
      const {emitter, head: fallback, offset} = mouth;
      if (head) {
        if (emitter.parent !== slot.figure) slot.figure.add(emitter);
        head.updateWorldMatrix(true, false);
        transform.copy(slot.figure.matrixWorld).invert().multiply(head.matrixWorld)
          .multiply(local.makeTranslation(...offset));
        transform.decompose(emitter.position, emitter.quaternion, emitter.scale);
      } else if (emitter.parent !== fallback) {
        fallback.add(emitter);
        emitter.position.set(0, 0, 0);
        emitter.quaternion.identity();
        emitter.scale.setScalar(1);
      }
    }

    const proxy = slot.tailProxy;
    if (!proxy) return;
    const tail = model?.parts?.tail;
    proxy.visible = Boolean(slot.motion.flight && tail);
    if (!proxy.visible) return;

    // The legacy box covers the body but misses the swinging tip in flight.
    const bounds = model.boundsFor('tail');
    bounds.getCenter(center);
    bounds.getSize(size).addScalar(.10);
    tail.updateWorldMatrix(true, false);
    proxy.matrix.copy(proxy.parent.matrixWorld).invert().multiply(tail.matrixWorld)
      .multiply(transform.makeTranslation(center)).scale(size);
    proxy.matrixWorldNeedsUpdate = true;
  }

  function hide(entry) {
    syncAttachments(entry.slot);
    entry.fallback.show(1);
    for (const figure of entry.figures.values()) {
      if (figure.alpha === 0) continue;
      figure.alpha = 0;
      figure.fade.show(0);
    }
  }

  function update(span, delta, reduced) {
    if (disposed) return;
    const active = slots.filter(slot => slot.visible());
    if (active.length) request();
    near = span <= (near ? leaveSpan : enterSpan);
    const variant = near ? 'agent' : 'light';
    const next = new Set(active.map(slot => slot.id));
    for (const [id, entry] of mounted) {
      if (!next.has(id)) hide(entry);
    }
    let built = false, showing = false;
    if (bundle) for (const slot of active) {
      if (!mounted.has(slot.id)) {
        mounted.set(slot.id, {slot, fallback: crossfade(slot.fallback), figures: new Map()});
      }
      const entry = mounted.get(slot.id);
      // One cold weld per frame. Keep both instances warm until world disposal.
      if (!built) built = add(entry, slot, variant);

      // If the requested level is pending or failed, keep the existing figure.
      const target = entry.figures.has(variant) ? variant : entry.figures.keys().next().value;
      const step = reduced ? 1 : delta / transitionSeconds;
      let coverage = 0, strongest;
      for (const [level, figure] of entry.figures) {
        const goal = level === target ? 1 : 0;
        const before = figure.alpha;
        figure.alpha = goal ? Math.min(1, before + step) : Math.max(0, before - step);
        if (figure.alpha > 0) figure.model.setPose(slot.motion);
        if (goal || before > 0) figure.fade.show(figure.alpha);
        if (figure.alpha > (strongest?.alpha ?? 0)) strongest = figure;
        coverage += figure.alpha;
      }
      syncAttachments(slot, strongest?.alpha >= .5 ? strongest.model : undefined);
      entry.fallback.show(Math.max(0, 1 - coverage));
      showing ||= coverage > 0;
    }
    // Reduced motion may otherwise leave the remaining cold builds unrequested.
    if (built && reduced) invalidate();
    if (showing && !releaseEnvironment) releaseEnvironment = useEnvironment(bundle.environment);
    if (!showing && releaseEnvironment) {
      releaseEnvironment();
      releaseEnvironment = undefined;
    }
  }

  function dispose() {
    disposed = true;
    if (retry !== undefined) cancel(retry);
    for (const entry of mounted.values()) {
      hide(entry);
      for (const figure of entry.figures.values()) drop(figure);
    }
    mounted.clear();
    releaseEnvironment?.();
    releaseEnvironment = undefined;
  }

  function visible() {
    return [...mounted].flatMap(([id, entry]) => [...entry.figures]
      .filter(([,figure]) => figure.alpha>0)
      .map(([variant,figure]) => ({id,variant,alpha:figure.alpha})));
  }

  return {update,dispose,visible};
}
