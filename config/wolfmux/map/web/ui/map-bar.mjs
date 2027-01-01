const compactBar = '(max-width: 1100px)';

export function wolfMark(doc) {
  const ns = 'http://www.w3.org/2000/svg';
  const svg = doc.createElementNS(ns, 'svg');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('aria-hidden', 'true');
  svg.setAttribute('class', 'map-wolf');
  const path = doc.createElementNS(ns, 'path');
  path.setAttribute('fill', 'currentColor');
  path.setAttribute('d', 'M1 2 9 6 12 5 15 6 23 2 21 12 23 14 12 23 1 14 3 12ZM5 10 9 15 11 15 10 12ZM19 10 14 12 13 15 15 15ZM10 17 12 20 14 17Z');
  path.setAttribute('fill-rule', 'evenodd');
  svg.append(path);
  return svg;
}

export function unavailableMapDetail(doc) {
  const element = doc.createElement('details');
  element.className = 'bay-render-mode';
  const button = doc.createElement('summary');
  const note = doc.createElement('p');
  note.className = 'bay-render-menu';
  note.textContent = 'This theme has no adjustable 3D detail.';
  element.append(button, note);
  return { element, button };
}

const primary = ['board', 'messages', 'agents', 'search'];
const destinations = [
  ['board', 'Tasks and requests across teams'],
  ['messages', 'Threads and unread messages'],
  ['agents', 'Status and work across agents'],
  ['search', 'Teams, agents, tasks and shared records'],
  ['schedules', 'Scheduled work and its next run'],
  ['warnings', 'Token use and repeated activity'],
  ['rules', 'How Wolfmux handles permissions'],
  ['theme', 'Choose or edit the Map’s look'],
  ['detail', 'Choose the level of 3D detail'],
];

export function createMapBar(container, brand, attention, media = container.ownerDocument.defaultView.matchMedia(compactBar)) {
  const doc = container.ownerDocument;
  const bar = doc.createElement('nav');
  bar.className = 'map-bar';
  bar.setAttribute('aria-label', 'Map views');
  brand.classList.add('map-bar-brand');
  attention.classList.add('map-bar-button', 'map-bar-attention');

  const more = doc.createElement('div');
  more.className = 'map-bar-more';
  const toggle = doc.createElement('button');
  toggle.type = 'button';
  toggle.className = 'map-bar-button';
  toggle.textContent = 'More';
  toggle.setAttribute('aria-haspopup', 'menu');
  toggle.setAttribute('aria-expanded', 'false');
  toggle.setAttribute('aria-controls', 'map-more-menu');

  const menu = doc.createElement('div');
  menu.id = 'map-more-menu';
  menu.className = 'map-bar-menu';
  menu.hidden = true;
  menu.setAttribute('aria-label', 'More Map views');
  menu.setAttribute('role', 'menu');
  more.append(toggle, menu);
  container.prepend(bar);

  const entries = new Map();
  const menuItems = () => [...menu.querySelectorAll('[role="menuitem"]')].filter((node) => !node.disabled);

  function close(restore) {
    if (menu.hidden) return;
    menu.hidden = true;
    toggle.setAttribute('aria-expanded', 'false');
    if (restore) toggle.focus();
  }

  function open(last = false) {
    menu.hidden = false;
    toggle.setAttribute('aria-expanded', 'true');
    menuItems().at(last ? -1 : 0)?.focus();
  }

  function place() {
    const compact = media.matches;
    const active = doc.activeElement;
    const destinationsInOrder = [];
    for (const [id] of destinations) {
      const entry = entries.get(id);
      if (!entry) continue;
      const { button, description, node } = entry;
      const inMenu = compact || !primary.includes(id);
      description.hidden = !inMenu;
      if (inMenu) {
        button.setAttribute('role', 'menuitem');
        button.setAttribute('aria-describedby', description.id);
        button.tabIndex = -1;
        destinationsInOrder.push(node);
      } else {
        button.removeAttribute('role');
        button.removeAttribute('aria-describedby');
        button.removeAttribute('tabindex');
      }
    }
    menu.replaceChildren(...destinationsInOrder);
    const top = (id) => compact ? [] : [entries.get(id)?.node].filter(Boolean);
    bar.replaceChildren(brand, ...top('board'), ...top('messages'), ...top('agents'), more, ...top('search'), attention);
    if (active && bar.contains(active)) {
      if (menu.hidden && menu.contains(active)) toggle.focus();
      else active.focus();
    }
  }

  toggle.addEventListener('click', () => menu.hidden ? open() : close(true));
  toggle.addEventListener('keydown', (event) => {
    if (!['ArrowDown', 'ArrowUp', 'Enter', 'Escape'].includes(event.key)) return;
    if (event.key === 'Escape' && menu.hidden) return;
    event.preventDefault();
    event.stopPropagation();
    if (event.key === 'Escape' || (event.key === 'Enter' && !menu.hidden)) close(true);
    else open(event.key === 'ArrowUp');
  });

  menu.addEventListener('keydown', (event) => {
    const items = menuItems();
    const active = items.indexOf(event.target);
    if (event.key === 'Escape') {
      event.preventDefault();
      event.stopPropagation();
      close(true);
    } else if (active >= 0 && ['ArrowDown', 'ArrowUp', 'Home', 'End'].includes(event.key)) {
      event.preventDefault();
      const offset = event.key === 'ArrowDown' ? 1 : -1;
      const next = event.key === 'Home' ? 0 : event.key === 'End' ? items.length - 1 : (active + offset + items.length) % items.length;
      items[next]?.focus();
    }
  });
  menu.addEventListener('click', (event) => {
    const item = event.target.closest('[role="menuitem"]');
    if (item && item !== entries.get('detail')?.button) close(true);
  }, true);
  more.addEventListener('focusout', (event) => {
    if (event.relatedTarget && !more.contains(event.relatedTarget)) close(false);
  });
  doc.addEventListener('pointerdown', (event) => {
    if (!more.contains(event.target)) close(false);
  });
  media.addEventListener('change', place);
  place();

  return {
    set(id, button, node = button) {
      if (!button) return;
      const description = doc.createElement('span');
      description.className = 'map-bar-description';
      description.setAttribute('aria-hidden', 'true');
      description.id = 'map-more-' + id;
      description.textContent = destinations.find(([key]) => key === id)[1];
      button.classList.add('map-bar-button', 'map-bar-' + id);
      button.dataset.mapView = id;
      if (id === 'detail') button.prepend(doc.createTextNode('Map detail'));
      button.append(description);
      entries.set(id, { button, node, description });
      place();
    },
    focus(id) {
      const button = entries.get(id)?.button;
      (menu.contains(button) && menu.hidden ? toggle : button)?.focus();
    },
  };
}
