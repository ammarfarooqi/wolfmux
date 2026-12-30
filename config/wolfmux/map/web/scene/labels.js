import { Box3, Matrix4, Vector3 } from '../vendor/three.module.min.js';

const padding = 4;
const bucketSize = 40;
const markReach = 132;
const compactMarkReach = 60;
const markClearance = 5;
const newMarkClearance = 7;
const growMarkClearance = 8;
const markOffsets = [];
for (let outward = 0; outward <= 120; outward += 12) {
  for (let along = -192; along <= 192; along += 12) markOffsets.push({ outward, along });
}
markOffsets.sort((a, b) => a.outward ** 2 + (a.along * .7) ** 2 - b.outward ** 2 - (b.along * .7) ** 2);
const nameSlots = [
  ['full', 'above'], ['short', 'above'], ['short', 'right'], ['short', 'left'],
  ['short', 'upperRight'], ['short', 'upperLeft'], ['short', 'below'],
  ['short', 'upperInsetRight'], ['short', 'upperInsetLeft'],
  ['short', 'lowerRight'], ['short', 'lowerLeft'],
  ['full', 'right'], ['full', 'left'], ['full', 'below'],
  ['short', 'high'], ['short', 'farRight'], ['short', 'farLeft'], ['short', 'low'],
];

function unionRect(a, b) {
  if (!a) return b;
  if (!b) return a;
  return {
    left: Math.min(a.left, b.left), top: Math.min(a.top, b.top),
    right: Math.max(a.right, b.right), bottom: Math.max(a.bottom, b.bottom),
  };
}

function nameRect(side, point, body, width, height) {
  const { x, y } = point;
  const top = Math.min(y - 8, body.top - 6) - height;
  const sideTop = Math.min(y, body.top + (body.bottom - body.top) * .25) - height / 2;
  let left = x - width / 2;
  let upper = top;
  if (side === 'right' || side === 'upperRight') {
    left = body.right + 6;
    if (side === 'right') upper = sideTop;
  } else if (side === 'left' || side === 'upperLeft') {
    left = body.left - width - 6;
    if (side === 'left') upper = sideTop;
  } else if (side === 'upperInsetRight') {
    left = body.right - width / 3;
  } else if (side === 'upperInsetLeft') {
    left = body.left - width * 2 / 3;
  } else if (side === 'lowerRight' || side === 'lowerLeft') {
    left = side === 'lowerRight' ? body.right + 6 : body.left - width - 6;
    upper = body.bottom - height;
  } else if (side === 'below' || side === 'low') {
    upper = body.bottom + 6 + (side === 'low' ? height : 0);
  } else if (side === 'high') {
    upper -= height;
  } else if (side === 'farRight' || side === 'farLeft') {
    left = side === 'farRight' ? body.right + width + 6 : body.left - width * 2 - 6;
    upper = sideTop;
  }
  left = Math.round(left);
  upper = Math.round(upper);
  return { left, top: upper, right: left + width, bottom: upper + height };
}

const offsets = [[0, 0]];
for (let ring = 1; ring <= 10; ring += 1) {
  for (let y = -ring; y <= ring; y += 1) {
    for (let x = -ring; x <= ring; x += 1) {
      if (Math.max(Math.abs(x), Math.abs(y)) === ring) offsets.push([x, y]);
    }
  }
}
offsets.sort(([ax, ay], [bx, by]) => ax * ax + ay * ay - bx * bx - by * by || ax - bx);

function overlaps(a, b) {
  return a.left < b.right + padding && a.right + padding > b.left &&
    a.top < b.bottom + padding && a.bottom + padding > b.top;
}

function* markSlots(width, height, reach) {
  for (const { outward, along } of markOffsets) {
    if (Math.hypot(outward, Math.max(0, Math.abs(along) - width / 2 + 8)) > reach) continue;
    yield ['above', outward, along];
  }
  for (const { outward, along } of markOffsets) {
    if (Math.hypot(outward, Math.max(0, Math.abs(along) - height / 2 + 8)) > reach) continue;
    yield ['right', outward, along];
    yield ['left', outward, along];
  }
  for (const { outward, along } of markOffsets) {
    if (Math.hypot(outward, Math.max(0, Math.abs(along) - width / 2 + 8)) > reach) continue;
    yield ['below', outward, along];
  }
}

function markLocation(body, width, height, [side, outward, along]) {
  const x = (body.left + body.right) / 2;
  const y = (body.top + body.bottom) / 2;
  const gap = 12 + outward;
  let fromX = x, fromY = y, left, top;
  if (side === 'above' || side === 'below') {
    fromY = side === 'above' ? body.top : body.bottom;
    left = x - width / 2 + along;
    top = side === 'above' ? fromY - height - gap : fromY + gap;
  } else {
    fromX = side === 'right' ? body.right : body.left;
    left = side === 'right' ? fromX + gap : fromX - width - gap;
    top = y - height / 2 + along;
  }
  left = Math.round(left);
  top = Math.round(top);
  return { rect: { left, top, right: left + width, bottom: top + height }, fromX, fromY };
}

function facingGaps(island, neighbours) {
  if (!island) return [];
  const { x, y } = island.center;
  const gaps = [];
  for (const other of neighbours) {
    if (other === island) continue;
    const dx = other.center.x - x;
    const dy = other.center.y - y;
    const distance = Math.hypot(dx, dy);
    if (!distance || distance > 3 * markReach) continue;
    const ux = dx / distance;
    const uy = dy / distance;
    const shore = Math.max(...island.points.map((point) => (point.x - x) * ux + (point.y - y) * uy));
    const halfWidth = Math.min(
      Math.max(...island.points.map((point) => Math.abs((point.y - y) * ux - (point.x - x) * uy))),
      Math.max(...other.points.map((point) => Math.abs((point.y - other.center.y) * ux - (point.x - other.center.x) * uy))),
    );
    gaps.push({ x, y, ux, uy, shore, halfWidth });
  }
  return gaps;
}

function fitsIslandGaps(rect, gaps) {
  const x = (rect.left + rect.right) / 2;
  const y = (rect.top + rect.bottom) / 2;
  return gaps.every((gap) => {
    const dx = x - gap.x;
    const dy = y - gap.y;
    return dx * gap.ux + dy * gap.uy <= gap.shore ||
      Math.abs(dy * gap.ux - dx * gap.uy) >= gap.halfWidth;
  });
}

export function createLabels(host, camera, { createLabel, interactive = false } = {}) {
  const layer = document.createElement('div');
  layer.className = 'wm-map-labels';
  if (!interactive) layer.setAttribute('aria-hidden', 'true');
  host.append(layer);
  let markLayer;

  function appendMark(node) {
    if (!markLayer) {
      markLayer = document.createElement('div');
      markLayer.className = 'wm-map-labels';
      host.append(markLayer);
    }
    markLayer.append(node);
  }

  const cachedBounds = new WeakMap();
  const skinBounds = new WeakMap();
  const rigMeshes = new WeakMap();
  const placements = new WeakMap();
  const markSizes = new WeakMap();
  const markState = new WeakMap();
  let visibleMarks = [];
  const hiddenDuringTurn = new WeakSet();
  const renderPositions = new WeakMap();
  const point = new Vector3();
  const inverse = new Matrix4();
  const matrix = new Matrix4();
  const meshBox = new Box3();
  const animatedBox = new Box3();
  const skinToWorld = new Matrix4();
  const viewProjection = new Matrix4();
  const previousProjection = new Matrix4();
  let projectionVersion = 0;
  let projectedWidth;
  let projectedHeight;

  function updateProjection() {
    if (!camera.camera) return;
    const { width, height } = camera.viewport();
    const view = camera.camera;
    viewProjection.multiplyMatrices(view.projectionMatrix, view.matrixWorldInverse);
    if (!viewProjection.equals(previousProjection) || projectedWidth !== width || projectedHeight !== height) {
      previousProjection.copy(viewProjection);
      projectedWidth = width;
      projectedHeight = height;
      projectionVersion += 1;
    }
  }

  // Measure the visual meshes once per root and activity pose. Project the
  // cached local envelope using the current root transform as the camera turns.
  function localBounds(root, pose) {
    let entry = cachedBounds.get(root);
    if (entry && entry.pose === pose) return entry;
    root.updateWorldMatrix(true, false);
    // SkinnedMesh refreshes its bind inverse in updateMatrixWorld().
    root.updateMatrixWorld(true);
    inverse.copy(root.matrixWorld).invert();
    const bounds = new Box3();
    root.traverseVisible(mesh => {
      if (!mesh.isMesh || !mesh.geometry || mesh.material?.visible === false) return;
      if (mesh.isSkinnedMesh) {
        meshBox.makeEmpty();
        for (let index = 0; index < mesh.geometry.attributes.position.count; index += 1) {
          meshBox.expandByPoint(mesh.getVertexPosition(index, point));
        }
      } else {
        if (!mesh.geometry.boundingBox) mesh.geometry.computeBoundingBox();
        meshBox.copy(mesh.geometry.boundingBox);
      }
      matrix.multiplyMatrices(inverse, mesh.matrixWorld);
      bounds.union(meshBox.applyMatrix4(matrix));
    });
    if (!bounds.isEmpty()) bounds.expandByScalar(.21);
    entry = { pose, bounds, matrixWorld: new Matrix4() };
    cachedBounds.set(root, entry);
    return entry;
  }

  function projectBounds(bounds, matrixWorld) {
    if (!bounds || bounds.max.x < bounds.min.x) return null;
    const { min, max } = bounds;
    const rect = { left: Infinity, top: Infinity, right: -Infinity, bottom: -Infinity };
    for (let corner = 0; corner < 8; corner += 1) {
      point.set(corner & 1 ? max.x : min.x, corner & 2 ? max.y : min.y, corner & 4 ? max.z : min.z);
      if (matrixWorld) point.applyMatrix4(matrixWorld);
      const { x, y, outside } = projectionVersion ? screenPoint(point) : camera.screen(point);
      if (outside || !Number.isFinite(x) || !Number.isFinite(y)) continue;
      rect.left = Math.min(rect.left, x);
      rect.right = Math.max(rect.right, x);
      rect.top = Math.min(rect.top, y);
      rect.bottom = Math.max(rect.bottom, y);
    }
    return rect.left <= rect.right ? rect : null;
  }

  function screenPoint(position) {
    position.applyMatrix4(viewProjection);
    return {
      x: (position.x + 1) * projectedWidth / 2,
      y: (1 - position.y) * projectedHeight / 2,
      outside: Math.abs(position.z) > 1,
    };
  }

  function projectFigure(object, pose) {
    if (!object?.visible) return null;
    const entry = localBounds(object, pose);
    object.updateWorldMatrix(true, false);
    if (projectionVersion && entry.projectionVersion === projectionVersion &&
        entry.matrixWorld.equals(object.matrixWorld)) return entry.rect;
    entry.projectionVersion = projectionVersion;
    entry.matrixWorld.copy(object.matrixWorld);
    entry.rect = projectBounds(entry.bounds, entry.matrixWorld);
    return entry.rect;
  }

  // Cache each moving joint's geometry in bind space. An animated landmark
  // can then reserve its wings and tail with a few matrix transforms.
  function projectSkin(mesh, parts) {
    if (!mesh?.isSkinnedMesh) return null;
    let skin = skinBounds.get(mesh);
    if (!skin) {
      const { position, skinIndex, skinWeight } = mesh.geometry.attributes;
      const { boneInverses } = mesh.skeleton;
      const bounds = boneInverses.map(() => new Box3());
      const supports = boneInverses.map(() => new Array(6));
      for (let vertex = 0; vertex < position.count; vertex += 1) {
        for (let influence = 0; influence < 4; influence += 1) {
          if (skinWeight.getComponent(vertex, influence) <= 0) continue;
          const index = skinIndex.getComponent(vertex, influence);
          point.fromBufferAttribute(position, vertex).applyMatrix4(mesh.bindMatrix)
            .applyMatrix4(boneInverses[index]);
          const box = bounds[index], extremes = supports[index];
          if (point.x < box.min.x) extremes[0] = vertex;
          if (point.x > box.max.x) extremes[1] = vertex;
          if (point.y < box.min.y) extremes[2] = vertex;
          if (point.y > box.max.y) extremes[3] = vertex;
          if (point.z < box.min.z) extremes[4] = vertex;
          if (point.z > box.max.z) extremes[5] = vertex;
          box.expandByPoint(point);
        }
      }
      skin = { bounds, supports: supports.map(indices => [...new Set(indices)].filter(Number.isInteger)) };
      skinBounds.set(mesh, skin);
    }
    const { bounds, supports } = skin;
    mesh.parent.updateWorldMatrix(true, false);
    mesh.updateMatrixWorld(true);
    skinToWorld.multiplyMatrices(mesh.matrixWorld, mesh.bindMatrixInverse);
    animatedBox.makeEmpty();
    let rect = null;
    for (const [index, bone] of mesh.skeleton.bones.entries()) {
      if (bounds[index].isEmpty()) continue;
      bone.updateWorldMatrix(true, false);
      matrix.multiplyMatrices(skinToWorld, bone.matrixWorld);
      if (!parts) {
        animatedBox.union(meshBox.copy(bounds[index]).applyMatrix4(matrix));
        continue;
      }
      const part = projectBounds(bounds[index], matrix);
      if (!part) continue;
      parts.push({ ...part, mesh, vertices: supports[index] });
      rect = unionRect(rect, part);
    }
    return parts ? rect : projectBounds(animatedBox);
  }

  function projectRig(item) {
    const { figureRig: root, figureEffect: effect } = item;
    const parts = item.figureParts ?? (item.figureParts = []);
    parts.length = 0;
    let rect = null;
    // Full beast variants are mounted as separate roots during a fade.
    for (const part of root.children) {
      if (!part.visible || part === effect) continue;
      let meshes = rigMeshes.get(part);
      if (!meshes) {
        meshes = [];
        part.traverse(node => { if (node.isSkinnedMesh) meshes.push(node); });
        rigMeshes.set(part, meshes);
      }
      for (const mesh of meshes) {
        let node = mesh;
        while (node && node !== root && node.visible && node !== effect) node = node.parent;
        if (node === root) rect = unionRect(rect, projectSkin(mesh, parts));
      }
    }
    return rect;
  }

  function figureRect(item, screen) {
    let rect = item.figureRect ?? projectSkin(item.figureSkin);
    if (item.figureRig) rect = unionRect(rect, projectRig(item));
    if (item.figureObject) rect = unionRect(rect, projectFigure(item.figureObject, item.figurePose));
    for (const object of item.figureObjects ?? []) {
      rect = unionRect(rect, projectFigure(object, item.figurePose));
    }
    rect ??= projectBounds(item.figureBounds);
    if (rect || !item.feet) return rect;

    const foot = camera.screen(item.feet);
    const head = item.head && item.head !== item.position ? camera.screen(item.head) : screen;
    if (foot.outside || head.outside) return null;
    const top = Math.min(head.y, foot.y);
    const bottom = Math.max(head.y, foot.y);
    const half = Math.max(3, (bottom - top) * .34);
    return {
      left: Math.min(head.x, foot.x) - half, right: Math.max(head.x, foot.x) + half,
      top, bottom,
    };
  }


  function make(text, position, type, priority, title = text) {
    const node = document.createElement('span');
    node.className = `wm-map-label ${type}`;
    node.textContent = text;
    node.title = title;
    layer.append(node);
    return { node, position, priority };
  }

  function makeThemed(kind, position, priority, activate) {
    const created = createLabel?.({ kind });
    let item;
    let name;
    let detail;
    if (created) {
      const { element } = created;
      ({ name, detail } = created);
      element.classList.add('wm-map-themed-label');
      layer.append(element);
      item = { node: element, position, priority };
    } else {
      item = make('', position, '', priority);
    }
    if (activate) {
      item.node.addEventListener('click', activate);
      if (!created) {
        item.node.classList.add('wm-map-clickable-label');
        item.node.setAttribute('role', 'button');
        item.node.tabIndex = 0;
        item.node.addEventListener('keydown', (event) => {
          if (!['Enter', ' '].includes(event.key)) return;
          event.preventDefault();
          activate();
        });
      }
    }
    item.setText = (title, summary, activity) => {
      if (name && detail) {
        if (name.textContent !== title) name.textContent = title;
        if (detail.textContent !== summary) detail.textContent = summary;
      } else {
        const text = [title, summary].filter(Boolean).join(' · ');
        if (item.node.textContent !== text) item.node.textContent = text;
      }
      if (activity) {
        if (item.node.dataset.activity !== activity) item.node.dataset.activity = activity;
      } else if (item.node.dataset.activity) {
        delete item.node.dataset.activity;
      }
    };
    return item;
  }

  function draw(items, { tags = [], marks = [], markIslands = [], markObstacles = [], reserved = [], obstacles = [], fallbackReserved } = {}) {
    updateProjection();
    visibleMarks = [];
    // Measure nodes and controls before this frame updates any label transforms.
    const size = (node) => ({ width: node.offsetWidth, height: node.offsetHeight });
    const measuredMarks = marks.map((mark) => {
      if (!markSizes.has(mark.node)) markSizes.set(mark.node, {
        full: size(mark.full ?? mark.node), compact: mark.compact && size(mark.compact),
      });
      if (!markState.has(mark)) markState.set(mark, { slot: null, form: 'full', miss: null });
      return [mark, markSizes.get(mark.node), markState.get(mark)];
    });
    const measuredTags = tags.map((tag) => [tag, tag.node.offsetWidth, tag.node.offsetHeight]);
    const measuredControls = marks.length ? fallbackReserved?.() : null;
    const occupied = new Map();
    const occupiedRects = [];
    let hasFallbackReservations = false;
    const turning = camera.moving?.();
    const edge = camera.safeArea();

    function reserve(rect) {
      occupiedRects.push(rect);
      const left = Math.floor((rect.left - padding) / bucketSize);
      const right = Math.floor((rect.right + padding) / bucketSize);
      const top = Math.floor((rect.top - padding) / bucketSize);
      const bottom = Math.floor((rect.bottom + padding) / bucketSize);
      for (let x = left; x <= right; x += 1) {
        for (let y = top; y <= bottom; y += 1) {
          const key = x * 32768 + y;
          const bucket = occupied.get(key);
          if (bucket) bucket.push(rect);
          else occupied.set(key, [rect]);
        }
      }
    }

    function reserveVisible(obstacle) {
      if (obstacle.right > edge.left && obstacle.left < edge.right &&
          obstacle.bottom > edge.top && obstacle.top < edge.bottom) {
        reserve({
          left: Math.max(edge.left, obstacle.left), right: Math.min(edge.right, obstacle.right),
          top: Math.max(edge.top, obstacle.top), bottom: Math.min(edge.bottom, obstacle.bottom),
        });
      }
    }
    reserved.forEach(reserveVisible);

    function fits(rect, clearAbove = Infinity, clearance = 0) {
      if (clearance) {
        rect = { left: rect.left - clearance, top: rect.top - clearance,
          right: rect.right + clearance, bottom: rect.bottom + clearance };
      }
      if (rect.left < edge.left + 3 || rect.top < edge.top + 3 ||
          rect.right > edge.right - 3 || rect.bottom > Math.min(clearAbove, edge.bottom - 3)) return false;
      const left = Math.floor(rect.left / bucketSize);
      const right = Math.floor(rect.right / bucketSize);
      const top = Math.floor(rect.top / bucketSize);
      const bottom = Math.floor(rect.bottom / bucketSize);
      for (let x = left; x <= right; x += 1) {
        for (let y = top; y <= bottom; y += 1) {
          const bucket = occupied.get(x * 32768 + y);
          if (!bucket) continue;
          for (const other of bucket) {
            if (overlaps(rect, other)) return false;
          }
        }
      }
      return true;
    }

    function reserveFallbackControls() {
      if (hasFallbackReservations) return;
      hasFallbackReservations = true;
      (measuredControls ?? fallbackReserved?.())?.forEach(reserveVisible);
    }

    // Free space can begin at the preferred point, an edge of the area,
    // or one of the obstacle boundaries. Find the nearest such position.
    function nearestSpace(preferred, clearance, reach) {
      const width = preferred.right - preferred.left;
      const height = preferred.bottom - preferred.top;
      const minX = Math.ceil(Math.max(edge.left + 3 + clearance, preferred.left - reach));
      const maxX = Math.floor(Math.min(edge.right - 3 - clearance - width, preferred.left + reach));
      const minY = Math.ceil(Math.max(edge.top + 3 + clearance, preferred.top - reach));
      const maxY = Math.floor(Math.min(edge.bottom - 3 - clearance - height, preferred.top + reach));
      if (minX > maxX || minY > maxY) return null;
      const clamp = (value, min, max) => Math.max(min, Math.min(max, value));
      const gap = padding + clearance;
      const idealX = clamp(preferred.left, minX, maxX);
      const idealY = clamp(preferred.top, minY, maxY);
      const nearby = occupiedRects.filter(rect => rect.right + gap > minX &&
        rect.left - gap < maxX + width && rect.bottom + gap > minY && rect.top - gap < maxY + height)
        .sort((a, b) => a.left - b.left);
      const tops = new Set([idealY, minY, maxY]);
      for (const rect of nearby) {
        tops.add(clamp(Math.floor(rect.top - gap - height), minY, maxY));
        tops.add(clamp(Math.ceil(rect.bottom + gap), minY, maxY));
      }
      let nearest = null;
      let distance = Infinity;
      for (const top of [...tops].sort((a, b) => Math.abs(a - idealY) - Math.abs(b - idealY))) {
        const dy = (top - idealY) ** 2;
        if (dy >= distance) break;
        let gapStart = minX;
        function considerGap(gapEnd) {
          if (gapEnd < gapStart) return;
          const left = clamp(idealX, gapStart, gapEnd);
          const score = dy + (left - idealX) ** 2;
          if (score >= distance) return;
          distance = score;
          nearest = { left, top, right: left + width, bottom: top + height };
        }
        for (const rect of nearby) {
          if (top >= rect.bottom + gap || top + height <= rect.top - gap) continue;
          considerGap(Math.min(maxX, Math.floor(rect.left - gap - width)));
          gapStart = Math.max(gapStart, Math.ceil(rect.right + gap));
          if (gapStart > maxX) break;
        }
        considerGap(maxX);
      }
      return nearest;
    }

    function show(item, node, rect) {
      reserve(rect);
      const previous = renderPositions.get(node);
      if (previous?.left !== rect.left || previous.top !== rect.top) {
        node.style.transform = `translate(${rect.left}px, ${rect.top}px)`;
        renderPositions.set(node, rect);
      }
      item.rect = rect;
      return node;
    }

    function visibility(node, value) {
      const style = value ? 'visible' : 'hidden';
      if (node.style.visibility !== style) node.style.visibility = style;
    }

    // Read sizes before writing transforms. All bodies, including those with
    // skipped names, reserve their pixels before any label takes a position.
    const sorted = [];
    const skipped = [];
    const markAnchors = marks.length ? new Set(marks.map(({ anchor }) => anchor)) : null;
    const markBodies = marks.length ? new Map() : null;
    const focused = document.activeElement;
    for (const item of items) {
      const hasMark = markAnchors?.has(item);
      const screen = item.skip && !item.feet && !hasMark ? null : camera.screen(item.position);
      const body = figureRect(item, screen);
      if (body) reserveVisible(body);
      if (hasMark && screen && !screen.outside) markBodies.set(item, body ?? {
        left: screen.x - 4, right: screen.x + 4, top: screen.y, bottom: screen.y + 8,
      });
      if (item.avoid) {
        const { x, y, outside } = camera.screen(item.avoid);
        if (!outside) reserveVisible({ left: x - 9, right: x + 9, top: y - 9, bottom: y + 9 });
      }
      const hasFocus = focused === item.node || focused === item.short;
      if (!item.skip) {
        sorted.push({
          item, screen, body, focusedNode: hasFocus ? focused : null,
          priority: hasFocus ? 110 : item.priority,
          w: item.node.offsetWidth, h: item.node.offsetHeight,
          sw: item.short?.offsetWidth, sh: item.short?.offsetHeight,
        });
      } else {
        skipped.push(item);
      }
    }
    for (const item of skipped) {
      if (item.rect) {
        item.rect = null;
        updateLeader(item, 0, 0);
      }
      visibility(item.node, false);
      if (item.short) visibility(item.short, false);
    }
    sorted.sort((a, b) => b.priority - a.priority);

    for (const { item, w, h, sw, sh, body, screen, priority, focusedNode } of sorted) {
      const { x, y, outside } = screen;
      let visible = null;
      let leader = false;
      let restoreFocus = false;
      const waitForTurn = turning && priority < 100 && hiddenDuringTurn.has(item);
      if (!turning) hiddenDuringTurn.delete(item);
      const wasVisible = Boolean(item.rect);
      item.rect = null;
      const onScreen = body && body.right > edge.left && body.left < edge.right &&
        body.bottom > edge.top && body.top < edge.bottom;
      const anchorInRange = !outside && x >= edge.left - w && x <= edge.right + w &&
        y >= edge.top - h && y <= edge.bottom + h;
      if (!waitForTurn && (anchorInRange || (onScreen && (item.attachToBody || priority >= 100)))) {
        if (item.head || item.attachToBody) {
          const protectedBody = body ?? { left: x, right: x, top: y, bottom: y };
          const point = body ? { x: item.attachToBody ? (body.left + body.right) / 2
            : Math.max(body.left, Math.min(body.right, x)), y: body.top } : screen;
          const previous = placements.get(item);
          // Require extra clearance when a previously hidden name reappears.
          const clearance = previous && !wasVisible && priority < 100 ? 6 : 0;
          const samePriority = previous?.priority === priority;
          const previousSlot = samePriority ? previous.slot : -1;
          const useFull = !item.short || focusedNode === item.node;
          const fallbackNode = useFull ? item.node : item.short;
          const preferred = nameRect('above', point, protectedBody, useFull ? w : sw, useFull ? h : sh);
          if (samePriority && previous.offset && previous.node === fallbackNode) {
            reserveFallbackControls();
            const { dx, dy } = previous.offset;
            const rect = { left: preferred.left + dx, top: preferred.top + dy,
              right: preferred.right + dx, bottom: preferred.bottom + dy };
            if (fits(rect, Infinity, clearance)) {
              visible = show(item, fallbackNode, rect);
              leader = true;
            }
          }
          const attempt = (index) => {
            const [size, side] = nameSlots[index];
            const full = size === 'full';
            const node = full ? item.node : item.short;
            if (!node || (focusedNode && node !== focusedNode)) return false;
            const rect = nameRect(side, point, protectedBody, full ? w : sw, full ? h : sh);
            if (!fits(rect, Infinity, clearance)) return false;
            visible = show(item, node, rect);
            leader = item.attachToBody || side !== 'above';
            if (previousSlot !== index) placements.set(item, { slot: index, priority });
            return true;
          };
          if (!visible && !(previousSlot >= 0 && attempt(previousSlot))) {
            const limit = priority >= 100 ? nameSlots.length : nameSlots.length - 4;
            for (let index = 0; index < limit && !visible; index += 1) attempt(index);
          }
          if (!visible) {
            reserveFallbackControls();
            const rect = nearestSpace(preferred, clearance, priority >= 100 ? Infinity : 190);
            if (rect) {
              visible = show(item, fallbackNode, rect);
              leader = true;
              placements.set(item, { slot: -1, priority, node: fallbackNode,
                offset: { dx: rect.left - preferred.left, dy: rect.top - preferred.top } });
            }
          }
          if (!visible && focusedNode === item.node && item.short) {
            const preferredShort = nameRect('above', point, protectedBody, sw, sh);
            const rect = nearestSpace(preferredShort, 0, Infinity);
            if (rect) {
              visible = show(item, item.short, rect);
              leader = true;
              restoreFocus = true;
              placements.set(item, { slot: -1, priority, node: item.short,
                offset: { dx: rect.left - preferredShort.left, dy: rect.top - preferredShort.top } });
            }
          }
        } else {
          const clearAbove = item.avoid ? camera.screen(item.avoid).y - 12 : Infinity;
          const candidates = item.priority >= 78 ? offsets : offsets.slice(0, 1);
          for (const [dx, dy] of candidates) {
            const left = Math.max(edge.left + 3, Math.min(edge.right - w - 3,
              Math.round(x - w / 2 + dx * Math.min(w + padding, 17))));
            const top = Math.round(y - h + dy * Math.min(h + padding, 13));
            const rect = { left, top, right: left + w, bottom: top + h };
            if (!fits(rect, clearAbove)) continue;
            visible = show(item, item.node, rect);
            break;
          }
        }
      }
      if (!visible && wasVisible && turning && priority < 100) hiddenDuringTurn.add(item);
      visibility(item.node, visible === item.node);
      if (item.short) visibility(item.short, visible === item.short);
      if (restoreFocus) item.short.focus?.({ preventScroll: true });
      let originX = x, originY = y;
      if (body && item.rect && (item.attachToBody || leader)) {
        const centerX = (item.rect.left + item.rect.right) / 2;
        const centerY = (item.rect.top + item.rect.bottom) / 2;
        let nearest = Infinity;
        let nearestPart;
        const parts = item.figureParts?.length ? item.figureParts : [body];
        for (const part of parts) {
          const partX = Math.max(part.left, Math.min(part.right, centerX));
          const partY = Math.max(part.top, Math.min(part.bottom, centerY));
          const distance = (partX - centerX) ** 2 + (partY - centerY) ** 2;
          if (distance >= nearest) continue;
          nearest = distance;
          nearestPart = part;
          originX = partX;
          originY = partY;
        }
        // Point to rendered geometry, not an unoccupied corner of its envelope.
        if (nearestPart?.vertices) {
          nearest = Infinity;
          const { mesh, vertices } = nearestPart;
          for (const vertex of vertices) {
            mesh.getVertexPosition(vertex, point).applyMatrix4(mesh.matrixWorld);
            const projected = projectionVersion ? screenPoint(point) : camera.screen(point);
            const distance = (projected.x - centerX) ** 2 + (projected.y - centerY) ** 2;
            if (projected.outside || !Number.isFinite(distance) || distance >= nearest) continue;
            nearest = distance;
            originX = projected.x;
            originY = projected.y;
          }
        }
      }
      updateLeader(item, originX, originY, leader);
    }

    obstacles.forEach(reserveVisible);
    let tagCount = 0;
    for (const [tag, width, height] of measuredTags) {
      tag.rect = null;
      if (!tag.skip && tagCount < 3) {
        const { x, y, outside } = camera.screen(tag.position);
        const gap = 12;
        const locations = [
          [x + gap, y - height / 2],
          [x - width - gap, y - height / 2],
          [x - width / 2, y - height - gap],
          [x - width / 2, y + gap],
        ];
        const order = tag.side === undefined ? [0, 1, 2, 3]
          : [tag.side, ...[0, 1, 2, 3].filter((side) => side !== tag.side)];
        if (!outside && x >= edge.left && x <= edge.right && y >= edge.top && y <= edge.bottom) {
          for (const side of order) {
            const [left, top] = locations[side].map(Math.round);
            const rect = { left, top, right: left + width, bottom: top + height };
            if (!fits(rect)) continue;
            show(tag, tag.node, rect);
            tag.side = side;
            tagCount += 1;
            break;
          }
        }
      }
      tag.node.style.visibility = tag.rect ? 'visible' : 'hidden';
    }

    if (!marks.length) return;
    reserveFallbackControls();
    for (const bounds of markObstacles) {
      const rect = projectBounds(bounds);
      if (rect) reserveVisible(rect);
    }
    const islandBounds = new Map();
    function projectIsland(island) {
      if (!island) return null;
      if (!islandBounds.has(island)) {
        const x = (island.min.x + island.max.x) / 2;
        const z = (island.min.z + island.max.z) / 2;
        const radiusX = (island.max.x - island.min.x) / 2;
        const radiusZ = (island.max.z - island.min.z) / 2;
        const outlines = [...new Set([island.min.y, island.max.y])].map((y) =>
          Array.from({ length: 12 }, (_, index) => {
            const angle = index * Math.PI / 6;
            return camera.screen(new Vector3(x + Math.cos(angle) * radiusX, y, z + Math.sin(angle) * radiusZ));
          }));
        islandBounds.set(island, {
          center: camera.screen(new Vector3(x, (island.min.y + island.max.y) / 2, z)),
          points: outlines.flat(),
        });
      }
      return islandBounds.get(island);
    }

    // Scene marks keep their agent's silhouette as the anchor. Place them only
    // after the existing names, warnings and event tags have claimed space.
    const islands = markIslands.map(projectIsland);
    const gapCache = new Map();
    const orderedMarks = [...measuredMarks.filter(([mark]) => mark.kind === 'alert'),
      ...measuredMarks.filter(([mark]) => mark.kind !== 'alert')];

    function fitMark(body, size, slot, gaps, clearance) {
      if (!slot || !size) return null;
      const location = markLocation(body, size.width, size.height, slot);
      return fits(location.rect, Infinity, clearance) && fitsIslandGaps(location.rect, gaps) ? location : null;
    }

    function findMarkSlot(body, size, gaps, reach) {
      if (!size) return null;
      size.slots ??= [...markSlots(size.width, size.height, reach)];
      for (const slot of size.slots) {
        const location = fitMark(body, size, slot, gaps, newMarkClearance);
        if (location) return { slot, location };
      }
      return null;
    }

    for (const [mark, sizes, state] of orderedMarks) {
      mark.rect = null;
      const body = markBodies.get(mark.anchor);
      if (body) {
        if (!gapCache.has(mark.island)) gapCache.set(mark.island, facingGaps(projectIsland(mark.island), islands));
        const gaps = gapCache.get(mark.island);
        let location = fitMark(body, sizes[state.form], state.slot, gaps, markClearance);
        if (location && state.form === 'compact') {
          // Expand in place only when space opens up with room to spare. A
          // replacement node can change size while the surroundings stay put.
          const larger = fitMark(body, sizes.full, state.slot, gaps, growMarkClearance);
          if (larger && !state.canGrow && state.content === mark.node) {
            state.form = 'full';
            location = larger;
          }
          state.canGrow = Boolean(larger);
        }
        if (!location) {
          state.slot = null;
          // Retry a miss only when local geometry changes by enough to make a
          // buffered slot plausible. Unrelated islands need not trigger a search.
          const { width, height } = sizes.full;
          const shortWidth = sizes.compact?.width ?? 0;
          const shortHeight = sizes.compact?.height ?? 0;
          const w = Math.max(width, shortWidth), h = Math.max(height, shortHeight);
          const region = { left: body.left - markReach - w, right: body.right + markReach + w,
            top: body.top - markReach - h, bottom: body.bottom + markReach + h };
          const key = `${width},${height},${shortWidth},${shortHeight}/` + [edge, body, ...occupiedRects.filter((rect) => overlaps(region, rect))]
            .flatMap(({ left, top, right, bottom }) => [left, top, right, bottom].map((value) => Math.round(value / 2)))
            .join(',') + '/' + gaps.map(({ x, y, ux, uy, shore, halfWidth }) =>
              [Math.round(x / 2), Math.round(y / 2), ux.toFixed(2), uy.toFixed(2), Math.round(shore / 2), Math.round(halfWidth / 2)].join(',')).join('/');
          if (key !== state.miss) {
            state.miss = key;
            const full = findMarkSlot(body, sizes.full, gaps, markReach);
            const found = full ?? findMarkSlot(body, sizes.compact, gaps, compactMarkReach);
            if (found) {
              state.slot = found.slot;
              state.form = full ? 'full' : 'compact';
              state.miss = null;
              state.canGrow = false;
              location = found.location;
            }
          }
        }
        if (location) {
          const [side] = state.slot;
          const { rect, fromX, fromY } = location;
          const { width, height } = sizes[state.form];
          if (mark.node.dataset.form !== state.form) {
            mark.node.dataset.form = state.form;
            mark.node.style.width = `${width}px`;
            mark.node.style.height = `${height}px`;
          }
          show(mark, mark.node, rect);
          visibleMarks.push(mark);
          if (mark.node.dataset.side !== side) mark.node.dataset.side = side;
          const lateral = side === 'left' || side === 'right';
          const rawArrow = lateral ? fromY - rect.top : fromX - rect.left;
          const arrow = Math.round(Math.max(8, Math.min((lateral ? height : width) - 8, rawArrow))) + 'px';
          if (mark.arrow !== arrow) {
            mark.arrow = arrow;
            mark.node.style.setProperty('--mark-arrow', arrow);
          }
          updateLeader(mark, fromX, fromY, state.form === 'full');
        }
      } else state.miss = null;
      state.content = mark.node;
      if (!mark.rect) updateLeader(mark, 0, 0);
      visibility(mark.node, Boolean(mark.rect));
    }
  }

  function updateLeader(item, x, y, placedBeside = false) {
    const rect = item.rect;
    if (!rect || (!item.connect && !placedBeside)) {
      if (item.line && item.line.style.visibility !== 'hidden') item.line.style.visibility = 'hidden';
      return;
    }
    const endX = Math.max(rect.left + 4, Math.min(rect.right - 4, x));
    const endY = Math.max(rect.top + 1, Math.min(rect.bottom - 1, y));
    const length = Math.hypot(endX - x, endY - y);
    if (length < (item.head ? 2 : 7)) {
      if (item.line && item.line.style.visibility !== 'hidden') item.line.style.visibility = 'hidden';
      return;
    }
    if (!item.line) {
      item.line = document.createElement('span');
      item.line.className = 'wm-map-leader';
      layer.prepend(item.line);
    }
    const previous = item.linePosition;
    if (previous?.x !== x || previous.y !== y || previous.endX !== endX || previous.endY !== endY) {
      const angle = Math.atan2(endY - y, endX - x);
      item.line.style.width = `${length}px`;
      item.line.style.transform = `translate(${x}px, ${y}px) rotate(${angle}rad)`;
      item.linePosition = { x, y, endX, endY };
    }
    if (item.line.style.visibility !== 'visible') item.line.style.visibility = 'visible';
  }

  function markTooltip({ x, y }) {
    return visibleMarks.find(({ rect }) => x >= rect.left && x <= rect.right && y >= rect.top && y <= rect.bottom)?.node.title;
  }

  return { make, makeThemed, appendMark, draw, markTooltip, dispose() { layer.remove(); markLayer?.remove(); } };
}
