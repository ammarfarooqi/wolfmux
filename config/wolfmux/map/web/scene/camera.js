import { Box3, Frustum, Matrix4, OrthographicCamera, PerspectiveCamera, Vector3 } from '../vendor/three.module.min.js';

function clamp(value, min, max) {
  return Math.min(max, Math.max(min, value));
}

export function createCamera(canvas, invalidate, click, { projection, limits = {} } = {}) {
  const themed = Boolean(projection);
  const camera = projection === 'perspective'
    ? new PerspectiveCamera(45, 1, 0.1, 6000)
    : new OrthographicCamera(-1, 1, 1, -1, 0.1, 6000);
  const frustum = new Frustum();
  const viewProjection = new Matrix4();
  const figureBounds = new Box3();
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
  let presetFlight = null;
  let panelWeight = 0;
  let eyeDistance = 150;
  let referenceSpan = 30;
  let fov = 45;

  function reservedWidth() {
    return themed && width >= 900 ? 360 * panelWeight : 0;
  }

  function applyPresetProjection() {
    const reserved = reservedWidth();
    const available = width - reserved;
    if (camera.isPerspectiveCamera) {
      camera.fov = fov;
      camera.aspect = available / height;
    } else {
      const half = span * Math.max(1, height * 1.6 / available) / 2;
      const side = half * available / height;
      Object.assign(camera, { left: -side, right: side, top: half, bottom: -half });
    }
    if (reserved) camera.setViewOffset(available, height, 0, 0, width, height);
    else camera.clearViewOffset();
  }

  function update() {
    if (themed) {
      applyPresetProjection();
    } else {
      const side = span * width / height / 2;
      const offsetX = (insets.right - insets.left) * span / height / 2;
      const offsetY = (insets.top - insets.bottom) * span / height / 2;
      camera.left = -side + offsetX;
      camera.right = side + offsetX;
      camera.top = span / 2 + offsetY;
      camera.bottom = -span / 2 + offsetY;
    }
    const distance = themed ? eyeDistance : Math.max(150, span * 2);
    camera.position.set(
      target.x + Math.sin(yaw) * Math.cos(pitch) * distance,
      target.y + Math.sin(pitch) * distance,
      target.z + Math.cos(yaw) * Math.cos(pitch) * distance,
    );
    camera.lookAt(target);
    camera.updateProjectionMatrix();
    camera.updateMatrixWorld();
    frustum.setFromProjectionMatrix(viewProjection.multiplyMatrices(camera.projectionMatrix, camera.matrixWorldInverse));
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
      right: Math.max(left + 1, width - Math.max(insets.right, reservedWidth())),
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
    const direction = camera.isPerspectiveCamera
      ? projected.clone().sub(camera.position).normalize()
      : camera.getWorldDirection(new Vector3());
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

  function preset(view, level, duration = 0) {
    const center = new Vector3(...view.target);
    const vector = new Vector3(...view.position).sub(center);
    const distance = Math.max(1, vector.length());
    const targetYaw = Math.atan2(vector.x, vector.z);
    const angle = Math.atan2(Math.sin(targetYaw - yaw), Math.cos(targetYaw - yaw));
    const zoom = view.zoom ?? 1;
    const values = {
      center,
      distance: camera.isPerspectiveCamera ? distance / zoom : distance,
      span: (view.viewHeight ?? span) / zoom,
      yaw: yaw + angle,
      pitch: Math.asin(clamp(vector.y / distance, -1, 1)),
      fov: view.fov ?? fov,
      right: level === 'machine' ? 0 : 1,
    };
    referenceSpan = values.span;
    flight = null;
    presetFlight = {
      to: values, from: { center: target.clone(), distance: eyeDistance, span, yaw, pitch, fov, right: panelWeight },
      start: performance.now(), duration,
    };
    if (!duration) step(presetFlight.start);
    invalidate();
  }

  function step(now) {
    if (presetFlight) {
      const { from, to, start, duration } = presetFlight;
      const phase = duration ? clamp((now - start) / duration, 0, 1) : 1;
      const ease = phase * phase * (3 - 2 * phase);
      const blend = (key) => from[key] + (to[key] - from[key]) * ease;
      target.lerpVectors(from.center, to.center, ease);
      eyeDistance = blend('distance');
      span = blend('span');
      yaw = blend('yaw');
      pitch = blend('pitch');
      fov = blend('fov');
      panelWeight = blend('right');
      update();
      if (phase === 1) presetFlight = null;
      return Boolean(presetFlight);
    }
    if (!flight) return false;
    const phase = clamp((now - flight.start) / flight.duration, 0, 1);
    const ease = phase * phase * (3 - 2 * phase);
    target.lerpVectors(flight.from, flight.center, ease);
    span = flight.span + (flight.size - flight.span) * ease;
    update();
    if (phase === 1) flight = null;
    return Boolean(flight);
  }

  function endFlight() {
    flight = null;
    presetFlight = null;
  }

  function local(event) {
    const rect = canvas.getBoundingClientRect();
    return { x: event.clientX - rect.left, y: event.clientY - rect.top };
  }

  function pan(before, after) {
    target.add(ground(before.x, before.y).sub(ground(after.x, after.y)));
    constrainPan();
    update();
  }

  function constrainPan() {
    if (!limits.panBox) return;
    const [minX, minZ, maxX, maxZ] = limits.panBox;
    target.x = clamp(target.x, minX, maxX);
    target.z = clamp(target.z, minZ, maxZ);
  }

  function zoom(factor, x, y) {
    const anchor = ground(x, y);
    if (camera.isPerspectiveCamera) {
      eyeDistance = clamp(eyeDistance * factor, limits.minDistance ?? 5, limits.maxDistance ?? 2000);
    } else {
      const min = themed && limits.maxZoom ? referenceSpan / limits.maxZoom : 5;
      const max = themed && limits.minZoom ? referenceSpan / limits.minZoom : 2000;
      span = clamp(span * factor, min, max);
    }
    update();
    target.add(anchor.sub(ground(x, y)));
    constrainPan();
    update();
  }

  function zoomBy(delta) {
    if (!Number.isFinite(delta) || delta === 0) return;
    endFlight();
    const area = safeArea();
    zoom(1.18 ** -delta, (area.left + area.right) / 2, (area.top + area.bottom) / 2);
    invalidate();
  }

  function rotate(x, y) {
    yaw -= x * 0.008;
    pitch = clamp(pitch + y * 0.006,
      limits.maxPolar === undefined ? 0.3 : Math.PI / 2 - limits.maxPolar,
      limits.minPolar === undefined ? 1.49 : Math.PI / 2 - limits.minPolar);

    update();
  }

  function pair() {
    const [a, b] = pointers.values();
    return { x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, distance: Math.hypot(a.x - b.x, a.y - b.y) };
  }

  canvas.addEventListener('pointerdown', (event) => {
    if (event.button > 2) return;
    endFlight();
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
    if (!gesture.moved && event.type === 'pointerup' && event.button === 0) click(local(event), event);
    gesture = null;
    invalidate();
  }

  for (const event of ['pointerup', 'pointercancel', 'lostpointercapture']) {
    canvas.addEventListener(event, release, options);
  }
  canvas.addEventListener('contextmenu', (event) => event.preventDefault(), options);
  canvas.addEventListener('wheel', (event) => {
    event.preventDefault();
    endFlight();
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
    endFlight();
    event.preventDefault();
    invalidate();
  }, options);

  return {
    camera, resize, fit, ground, screen, setInsets, safeArea, step, preset, zoomBy,
    // A visible wing or tail can extend past the seat's pick proxy.
    intersectsViewport: (bounds) => frustum.intersectsBox(figureBounds.copy(bounds).expandByScalar(2.25)),
    viewSize: () => {
      const area = safeArea();
      return Math.min(area.right - area.left, area.bottom - area.top) * span / height;
    },
    viewport: () => ({ width, height }),
    moving: () => Boolean(flight || presetFlight || pointers.size),
    dispose: () => listeners.abort(),
  };
}
