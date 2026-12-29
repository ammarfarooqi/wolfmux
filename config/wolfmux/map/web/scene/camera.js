import { OrthographicCamera, Vector3 } from '../vendor/three.module.min.js';

function clamp(value, min, max) {
  return Math.min(max, Math.max(min, value));
}

export function createCamera(canvas, invalidate, click) {
  const camera = new OrthographicCamera(-1, 1, 1, -1, 0.1, 6000);
  const target = new Vector3();
  const pointers = new Map();
  const listeners = new AbortController();
  const options = { signal: listeners.signal };
  let width = 1;
  let height = 1;
  let span = 30;
  let insets = { left: 0, right: 0, top: 0, bottom: 0 };
  let yaw = 0.59;
  let pitch = 0.79;
  let gesture = null;
  let flight = null;

  function update() {
    const side = span * width / height / 2;
    const offsetX = (insets.right - insets.left) * span / height / 2;
    const offsetY = (insets.top - insets.bottom) * span / height / 2;
    camera.left = -side + offsetX;
    camera.right = side + offsetX;
    camera.top = span / 2 + offsetY;
    camera.bottom = -span / 2 + offsetY;
    const distance = Math.max(150, span * 2);
    camera.position.set(
      target.x + Math.sin(yaw) * Math.cos(pitch) * distance,
      Math.sin(pitch) * distance,
      target.z + Math.cos(yaw) * Math.cos(pitch) * distance,
    );
    camera.lookAt(target);
    camera.updateProjectionMatrix();
    camera.updateMatrixWorld();
  }

  function resize(w, h) {
    width = Math.max(1, w);
    height = Math.max(1, h);
    update();
  }

  function setInsets(next) {
    if (Object.keys(insets).every((key) => insets[key] === next[key])) return false;
    insets = next;
    update();
    return true;
  }

  function safeArea() {
    const left = Math.min(insets.left, width - 1);
    const top = Math.min(insets.top, height - 1);
    return {
      left, top,
      right: Math.max(left + 1, width - insets.right),
      bottom: Math.max(top + 1, height - insets.bottom),
    };
  }

  function screen(point) {
    const projected = point.clone().project(camera);
    return {
      x: (projected.x + 1) * width / 2,
      y: (1 - projected.y) * height / 2,
      outside: Math.abs(projected.z) > 1,
    };
  }

  function ground(x, y) {
    const projected = new Vector3(x / width * 2 - 1, 1 - y / height * 2, 0);
    projected.unproject(camera);
    const direction = camera.getWorldDirection(new Vector3());
    return projected.addScaledVector(direction, -projected.y / direction.y);
  }

  function fittedView(bounds, centered) {
    const center = new Vector3(
      centered ? 0 : (bounds.minX + bounds.maxX) / 2,
      0,
      centered ? 0 : (bounds.minZ + bounds.maxZ) / 2,
    );
    const rotation = camera.matrixWorldInverse.clone().setPosition(0, 0, 0);
    let extentX = 0;
    let extentY = 0;
    for (const x of [bounds.minX, bounds.maxX]) {
      for (const z of [bounds.minZ, bounds.maxZ]) {
        for (const y of [0, bounds.height ?? 2]) {
          const point = new Vector3(x, y, z).sub(center).applyMatrix4(rotation);
          extentX = Math.max(extentX, Math.abs(point.x));
          extentY = Math.max(extentY, Math.abs(point.y));
        }
      }
    }
    const usable = safeArea();
    const size = Math.max(7, 2.24 * Math.max(
      extentY * height / Math.max(height * 0.22, usable.bottom - usable.top),
      extentX * height / Math.max(width * 0.22, usable.right - usable.left),
    ));
    return { center, size };
  }

  function fit(bounds, centered = false, duration = 0) {
    const view = fittedView(bounds, centered);
    if (duration) {
      flight = { ...view, from: target.clone(), span, start: performance.now(), duration };
    } else {
      flight = null;
      target.copy(view.center);
      span = view.size;
      update();
    }
    invalidate();
  }

  function step(now) {
    if (!flight) return false;
    const phase = clamp((now - flight.start) / flight.duration, 0, 1);
    const ease = phase * phase * (3 - 2 * phase);
    target.lerpVectors(flight.from, flight.center, ease);
    span = flight.span + (flight.size - flight.span) * ease;
    update();
    if (phase === 1) flight = null;
    return Boolean(flight);
  }

  function local(event) {
    const rect = canvas.getBoundingClientRect();
    return { x: event.clientX - rect.left, y: event.clientY - rect.top };
  }

  function pan(before, after) {
    target.add(ground(before.x, before.y).sub(ground(after.x, after.y)));
    update();
  }

  function zoom(factor, x, y) {
    const anchor = ground(x, y);
    span = clamp(span * factor, 5, 2000);
    update();
    target.add(anchor.sub(ground(x, y)));
    update();
  }

  function rotate(x, y) {
    yaw -= x * 0.008;
    pitch = clamp(pitch + y * 0.006, 0.3, 1.49);
    update();
  }

  function pair() {
    const [a, b] = pointers.values();
    return { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, distance: Math.hypot(a.x - b.x, a.y - b.y) };
  }

  canvas.addEventListener('pointerdown', (event) => {
    if (event.button > 2) return;
    flight = null;
    const point = local(event);
    pointers.set(event.pointerId, point);
    if (!gesture) {
      gesture = { start: point, moved: false, rotate: event.shiftKey || event.button === 2 };
    } else {
      gesture.moved = true;
    }
    canvas.setPointerCapture(event.pointerId);
  }, options);

  canvas.addEventListener('pointermove', (event) => {
    const previous = pointers.get(event.pointerId);
    if (!previous) return;
    const point = local(event);
    const before = pointers.size > 1 ? pair() : null;
    pointers.set(event.pointerId, point);
    if (!gesture.moved && Math.hypot(point.x - gesture.start.x, point.y - gesture.start.y) < 4) return;
    gesture.moved = true;

    if (before) {
      const after = pair();
      pan(before, after);
      zoom(Math.max(1, before.distance) / Math.max(1, after.distance), after.x, after.y);
    } else if (gesture.rotate) {
      rotate(point.x - previous.x, point.y - previous.y);
    } else {
      pan(previous, point);
    }
    invalidate();
  }, options);

  function release(event) {
    if (!pointers.delete(event.pointerId)) return;
    if (pointers.size) return;
    if (!gesture.moved && event.type === 'pointerup' && event.button === 0) click(local(event));
    gesture = null;
  }

  for (const event of ['pointerup', 'pointercancel', 'lostpointercapture']) {
    canvas.addEventListener(event, release, options);
  }
  canvas.addEventListener('contextmenu', (event) => event.preventDefault(), options);
  canvas.addEventListener('wheel', (event) => {
    event.preventDefault();
    flight = null;
    const pixels = event.deltaY * (event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? height : 1);
    const { x, y } = local(event);
    zoom(Math.exp(clamp(pixels * 0.0017, -1, 1)), x, y);
    invalidate();
  }, { ...options, passive: false });

  canvas.addEventListener('keydown', (event) => {
    const directions = { ArrowLeft: [-1, 0], ArrowRight: [1, 0], ArrowUp: [0, -1], ArrowDown: [0, 1] };
    const direction = directions[event.key];
    if (direction) {
      const [x, y] = direction;
      if (event.shiftKey) rotate(x * 18, y * 12);
      else pan({ x: width / 2, y: height / 2 }, { x: width / 2 - x * 40, y: height / 2 - y * 40 });
    } else if (['+', '=', '-'].includes(event.key)) {
      zoom(event.key === '-' ? 1.18 : 1 / 1.18, width / 2, height / 2);
    } else {
      return;
    }
    flight = null;
    event.preventDefault();
    invalidate();
  }, options);

  return {
    camera, resize, fit, ground, screen, setInsets, safeArea, step,
    viewSize: () => {
      const area = safeArea();
      return Math.min(area.right - area.left, area.bottom - area.top) * span / height;
    },
    viewport: () => ({ width, height }),
    dispose: () => listeners.abort(),
  };
}
