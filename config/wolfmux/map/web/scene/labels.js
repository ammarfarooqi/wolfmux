const padding = 4;
const bucketSize = 40;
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

function covering(rect) {
  const keys = [];
  for (let x = Math.floor((rect.left - padding) / bucketSize); x <= Math.floor((rect.right + padding) / bucketSize); x += 1) {
    for (let y = Math.floor((rect.top - padding) / bucketSize); y <= Math.floor((rect.bottom + padding) / bucketSize); y += 1) {
      keys.push(x * 32768 + y);
    }
  }
  return keys;
}

export function createLabels(host, camera, { createLabel, interactive = false } = {}) {
  const layer = document.createElement('div');
  layer.className = 'wm-map-labels';
  if (!interactive) layer.setAttribute('aria-hidden', 'true');
  host.append(layer);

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

  function draw(items) {
    const occupied = new Map();
    const edge = camera.safeArea();

    function reserve(rect, keys = covering(rect)) {
      for (const key of keys) {
        if (!occupied.has(key)) occupied.set(key, []);
        occupied.get(key).push(rect);
      }
    }

    function fits(rect, clearAbove = Infinity) {
      return rect.left >= edge.left + 3 && rect.top >= edge.top + 3 &&
        rect.right <= edge.right - 3 && rect.bottom <= Math.min(clearAbove, edge.bottom - 3) &&
        !covering(rect).some((key) => occupied.get(key)?.some((other) => overlaps(rect, other)));
    }

    function show(item, node, rect) {
      reserve(rect);
      node.style.transform = `translate(${rect.left}px, ${rect.top}px)`;
      item.rect = rect;
      return node;
    }

    function nearestDistance(head, rect) {
      return Math.hypot(
        Math.max(rect.left - head.x, head.x - rect.right, 0),
        Math.max(rect.top - head.y, head.y - rect.bottom, 0),
      );
    }

    // Read sizes in one pass before updating transforms and visibility.
    const sorted = items.map((item) => ({
      item,
      w: item.skip ? 0 : item.node.offsetWidth,
      h: item.skip ? 0 : item.node.offsetHeight,
      sw: item.skip ? 0 : item.short?.offsetWidth,
      sh: item.skip ? 0 : item.short?.offsetHeight,
    })).sort((a, b) => b.item.priority - a.item.priority);
    const heads = sorted.filter(({ item }) => item.head)
      .map(({ item }) => ({ item, point: camera.screen(item.head) }));

    for (const { item } of sorted) {
      if (item.avoid) {
        const { x, y } = camera.screen(item.avoid);
        reserve({ left: x - 9, right: x + 9, top: y - 9, bottom: y + 9 });
      } else if (item.feet) {
        const { x, y } = camera.screen(item.feet);
        const top = camera.screen(item.head ?? item.position).y + padding;
        const half = Math.max(2, Math.min(6, (y - top) * 0.28));
        reserve({ left: x - half, right: x + half, top, bottom: y });
      }
    }

    for (const { item, w, h, sw, sh } of sorted) {
      const { x, y, outside } = camera.screen(item.position);
      let visible = null;
      item.rect = null;
      if (!item.skip && !outside && x >= edge.left - w && x <= edge.right + w &&
          y >= edge.top - h && y <= edge.bottom + h) {
        if (item.head) {
          const own = camera.screen(item.head);
          const variants = [[item.node, w, h, 8], [item.short, sw, sh, 8], [item.short, sw, sh, 4]];
          for (const [node, width, height, gap] of variants) {
            if (!node) continue;
            const left = Math.round(x - width / 2);
            const bottom = Math.round(y - gap);
            const rect = { left, top: bottom - height, right: left + width, bottom };
            if (!fits(rect)) continue;
            const distance = nearestDistance(own, rect);
            if (heads.some((entry) => entry.item !== item && nearestDistance(entry.point, rect) < distance)) continue;
            visible = show(item, node, rect);
            break;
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
      item.node.style.visibility = visible === item.node ? 'visible' : 'hidden';
      if (item.short) item.short.style.visibility = visible === item.short ? 'visible' : 'hidden';
      updateLeader(item, x, y);
    }
  }

  function updateLeader(item, x, y) {
    const rect = item.rect;
    if (!rect || !item.connect) {
      if (item.line) item.line.style.visibility = 'hidden';
      return;
    }
    const endX = Math.max(rect.left + 4, Math.min(rect.right - 4, x));
    const endY = Math.max(rect.top + 1, Math.min(rect.bottom - 1, y));
    const length = Math.hypot(endX - x, endY - y);
    if (length < (item.head ? 2 : 7)) {
      if (item.line) item.line.style.visibility = 'hidden';
      return;
    }
    if (!item.line) {
      item.line = document.createElement('span');
      item.line.className = 'wm-map-leader';
      layer.prepend(item.line);
    }
    const angle = Math.atan2(endY - y, endX - x);
    item.line.style.width = `${length}px`;
    item.line.style.transform = `translate(${x}px, ${y}px) rotate(${angle}rad)`;
    item.line.style.visibility = 'visible';
  }

  return { make, makeThemed, draw, dispose: () => layer.remove() };
}
