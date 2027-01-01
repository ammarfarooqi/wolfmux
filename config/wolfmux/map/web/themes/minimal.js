// The Minimal theme: teams, work and context as plain page elements. No WebGL, no
// animation frames, and a card is rebuilt only when what it shows has changed.
import { observeOverlay } from '../scene/overlay.js';
import { minimalModel } from './minimal-model.mjs';

const GLYPHS = { working: '»', quiet: '·', asleep: 'z', stopped: '–', unknown: '?' };

function element(tag, className, value) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (value != null) node.textContent = value;
  return node;
}

function press(className, key, activate) {
  const button = element('button', className);
  button.type = 'button';
  button.dataset.key = key;
  button.addEventListener('click', activate);
  return button;
}

export function createMinimalScene(host, { onSelect, onSelectTeam, overlay }) {
  const view = element('div', 'mini');
  const heading = element('h1', 'mini-heading', 'Teams');
  const sampled = element('p', 'mini-sampled');
  const list = element('ul', 'mini-teams');
  view.append(heading, sampled, list);
  host.append(view);
  const cards = new Map();
  let selected = null;

  const observer = observeOverlay(overlay, host, (insets) => {
    for (const [side, size] of Object.entries(insets)) view.style.setProperty('--mini-' + side, size + 'px');
  }, '.wm-overview, .wm-controls, .wm-directory, .wm-activity, .wm-trouble, .wm-detail, .wm-dock');

  function agentItem(row) {
    const item = element('li');
    const button = press('mini-agent', row.id, (event) => onSelect?.(row.id, event));
    button.dataset.signal = row.signal;
    const who = element('span', 'mini-who', row.role + (row.lead && row.role !== 'lead' ? ' · lead' : ''));
    if (row.lead) {
      const star = element('span', 'mini-lead', '★ ');
      star.setAttribute('aria-hidden', 'true');
      who.prepend(star);
    }
    const glyph = element('span', 'mini-glyph', row.person ? '!' : GLYPHS[row.signal] ?? '»');
    glyph.setAttribute('aria-hidden', 'true');
    const signal = element('span', 'mini-signal', row.label);
    if (row.waits) signal.append(' · ', element(row.person ? 'strong' : 'span', '', row.waits));
    const context = element('span', 'mini-context',
      row.context === null ? 'Context not known' : `Context ${row.context}%`);
    if (row.context !== null) {
      const bar = element('span', 'mini-bar');
      bar.setAttribute('aria-hidden', 'true');
      const fill = element('span');
      fill.style.width = row.context + '%';
      bar.append(fill);
      context.append(bar);
    }
    if (row.person) button.classList.add('mini-person');
    else if (row.signal === 'working') button.classList.add('mini-working');
    if (row.brief) {
      // One short line: who, since when, and the context only if it is known.
      button.classList.add('mini-brief');
      const known = row.context === null ? '' : ` · Context ${row.context}%`;
      button.append(glyph, element('span', 'mini-line'));
      button.lastChild.append(who, signal, known);
    } else {
      button.append(glyph, who, element('span', 'mini-task', row.task), signal, context);
    }
    item.append(button);
    return item;
  }

  function fill(card, team) {
    const focused = card.contains(document.activeElement) ? document.activeElement.dataset.key : null;
    const title = element('h2');
    const name = press('mini-team-name', team.id, (event) => onSelectTeam?.(team.id, event));
    name.textContent = team.name;
    title.append(name);
    const about = [team.state, ...team.notes, team.stopped ? `${team.stopped} stopped` : ''].filter(Boolean);
    const agents = element('ul', 'mini-agents');
    agents.append(...team.agents.map(agentItem));
    card.replaceChildren(title, element('p', 'mini-about', [team.project, ...about].join(' · ')), agents);
    if (focused) [...card.querySelectorAll('[data-key]')].find((node) => node.dataset.key === focused)?.focus();
  }

  function mark() {
    for (const button of list.querySelectorAll('.mini-agent')) {
      button.setAttribute('aria-pressed', String(button.dataset.key === selected));
    }
  }

  return {
    // main.js listens for a lost WebGL context on this. There is none to lose.
    canvas: view,
    setSnapshot(snapshot) {
      const teams = minimalModel(snapshot);
      const at = Date.parse(snapshot.at);
      sampled.textContent = !teams.length ? 'No teams to show.'
        : Number.isFinite(at) ? 'As of ' + new Date(at).toLocaleTimeString() : 'Age of this data not known';
      const seen = new Set();
      teams.forEach((team, index) => {
        seen.add(team.id);
        const shown = JSON.stringify(team);
        let entry = cards.get(team.id);
        if (!entry) {
          entry = { node: element('li', 'mini-team'), shown: '' };
          cards.set(team.id, entry);
        }
        if (list.children[index] !== entry.node) list.insertBefore(entry.node, list.children[index] ?? null);
        if (entry.shown !== shown) {
          entry.shown = shown;
          fill(entry.node, team);
        }
      });
      for (const [id, entry] of cards) {
        if (seen.has(id)) continue;
        entry.node.remove();
        cards.delete(id);
      }
      mark();
    },
    playEvents: (events) => events,
    select(id) { selected = id; mark(); },
    focusTeam(id) { cards.get(id)?.node.scrollIntoView({ block: 'nearest' }); },
    flyTo() {},
    zoom() {},
    dispose() {
      observer.dispose();
      view.remove();
    },
  };
}
