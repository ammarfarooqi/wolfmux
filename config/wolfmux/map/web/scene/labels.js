const padding = 4;
const bucketSize = 40;
const offsets = [
  [0, 0], [0, -1], [0, 1], [-1, 0], [1, 0], [0, -2], [0, 2],
];

function overlaps(a, b) {
  return a.left < b.right + padding && a.right + padding > b.left &&
    a.top < b.bottom + padding && a.bottom + padding > b.top;
}

function covering(rect) {
  const keys = [];
  for (let x = Math.floor((rect.left - padding) / bucketSize); x <= Math.floor((rect.right + padding) / bucketSize); x += 1) {
    for (let y = Math.floor((rect.top - padding) / bucketSize); y <= Math.floor((rect.bottom + padding) / bucketSize); y += 1) {
      keys.push(`${x},${y}`);
    }
  }
  return keys;
}

export function createLabels(host, camera) {
  const layer = document.createElement('div');
  layer.className = 'wm-map-labels';
  layer.setAttribute('aria-hidden', 'true');
  host.append(layer);

  function make(text, position, type, priority, title = text) {
    const node = document.createElement('span');
    node.className = `wm-map-label ${type}`;
    node.textContent = text;
    node.title = title;
    layer.append(node);
    return { node, position, priority };
  }

  function draw(items) {
    const occupied = new Map();
    const { width, height } = camera.viewport();
    // Read sizes in one pass before updating transforms and visibility.
    const sorted = items
      .map((item) => ({ item, w: item.node.offsetWidth, h: item.node.offsetHeight }))
      .sort((a, b) => b.item.priority - a.item.priority);

    for (const { item, w, h } of sorted) {
      const { x, y, outside } = camera.screen(item.position);
      let placed = false;
      if (!outside && x >= -w && x <= width + w && y >= -h && y <= height + h) {
        const candidates = item.priority >= 70 ? offsets : offsets.slice(0, 1);
        for (const [dx, dy] of candidates) {
          const left = Math.max(4, Math.min(width - w - 4, Math.round(x - w / 2 + dx * (w + padding))));
          const top = Math.round(y - h + dy * (h + padding));
          const rect = { left, top, right: left + w, bottom: top + h };
          if (top < 4 || rect.bottom > height - 4 || rect.right > width - 4) continue;
          const keys = covering(rect);
          if (keys.some((key) => occupied.get(key)?.some((other) => overlaps(rect, other)))) continue;
          for (const key of keys) {
            if (!occupied.has(key)) occupied.set(key, []);
            occupied.get(key).push(rect);
          }
          item.node.style.transform = `translate(${left}px, ${top}px)`;
          item.rect = rect;
          placed = true;
          break;
        }
      }
      if (!placed) item.rect = null;
      item.node.style.visibility = placed ? 'visible' : 'hidden';
    }
  }

  return { make, draw, dispose: () => layer.remove() };
}
