const panels = '.wm-overview, .wm-directory, .wm-activity, .wm-trouble, .wm-detail, .wm-dock, .wm-legend, .wm-needs';

export function overlayObstacle(node, area) {
  if (!node || node.hidden || getComputedStyle(node).visibility === 'hidden') return null;
  const rect = node.getBoundingClientRect();
  if (!rect.width || !rect.height) return null;
  return { left: rect.left - area.left, right: rect.right - area.left,
    top: rect.top - area.top, bottom: rect.bottom - area.top };
}

export function observeOverlay(overlay, canvasHost, change, selectors = panels) {
  if (!overlay) return { measure() {}, dispose() {} };

  const observed = new Set();
  const resize = new ResizeObserver(measure);
  const structure = new MutationObserver(measure);
  structure.observe(overlay, {
    subtree: true, childList: true, attributes: true, attributeFilter: ['hidden', 'class', 'style'],
  });

  function measure() {
    const area = canvasHost.getBoundingClientRect();
    if (!area.width || !area.height) return;
    const insets = { left: 0, right: 0, top: 0, bottom: 0 };
    const elements = new Set(overlay.querySelectorAll(selectors));
    for (const element of observed) {
      if (!elements.has(element)) {
        resize.unobserve(element);
        observed.delete(element);
      }
    }
    for (const element of elements) {
      if (!observed.has(element)) {
        resize.observe(element);
        observed.add(element);
      }
      const rect = element.getBoundingClientRect();
      if (!rect.width || !rect.height || getComputedStyle(element).visibility === 'hidden') continue;
      const centeredX = (rect.left + rect.right) / 2 - area.left;
      const centeredY = (rect.top + rect.bottom) / 2 - area.top;
      if (element.matches('.wm-overview, .wm-needs')) {
        insets.top = Math.max(insets.top, rect.bottom - area.top + 8);
      } else if (element.matches('.wm-activity, .wm-legend, .wm-dock')) {
        insets.bottom = Math.max(insets.bottom, area.bottom - rect.top + 8);
      } else if (rect.width >= area.width * 0.52) {
        if (centeredY < area.height / 2) insets.top = Math.max(insets.top, rect.bottom - area.top + 8);
        else insets.bottom = Math.max(insets.bottom, area.bottom - rect.top + 8);
      } else if (centeredX < area.width / 2) {
        insets.left = Math.max(insets.left, rect.right - area.left + 8);
      } else {
        insets.right = Math.max(insets.right, area.right - rect.left + 8);
      }
    }
    change(insets);
  }

  function dispose() {
    resize.disconnect();
    structure.disconnect();
  }

  return { measure, dispose };
}
