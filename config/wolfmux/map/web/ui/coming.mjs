const MINUTE = 60_000;
const FETCH_LIMIT = 10_000;
const TWO_HOURS = 120 * MINUTE;
const STATE_LABELS = {
  ready: 'Ready to try',
  building: 'Being built',
  review: 'In review',
  planned: 'Planned',
};

function validList(value) {
  return value && (value.updated === null || Number.isFinite(Date.parse(value.updated))) &&
    Array.isArray(value.items) && value.items.length <= 20 && value.items.every((item) =>
      item && typeof item.title === 'string' && typeof item.target === 'string' &&
      Object.hasOwn(STATE_LABELS, item.state));
}

const hourMinute = new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
const day = new Intl.DateTimeFormat(undefined, { weekday: 'short', month: 'short', day: 'numeric' });

export function createComingView(read, { doc = document, now = Date.now } = {}) {
  function element(tag, className, text) {
    const node = doc.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  const details = element('details', 'map-coming');
  const summary = element('summary', '', 'Coming ');
  const count = element('span', 'map-coming-count');
  summary.append(count);
  const items = element('ul', 'map-coming-items');
  items.tabIndex = 0;
  items.setAttribute('aria-label', 'Coming items');
  const footer = element('p', 'map-coming-updated');
  details.append(summary, items, footer);
  details.hidden = true;
  details.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape' || !details.open) return;
    event.preventDefault();
    event.stopPropagation();
    details.open = false;
    summary.focus();
  });

  let last;
  let active;

  function showAge() {
    if (!last) return;
    const stamp = last.updated === null ? NaN : Date.parse(last.updated);
    if (!Number.isFinite(stamp)) {
      footer.textContent = 'Update time unavailable';
      return;
    }
    const current = now();
    const sameDay = new Date(stamp).toDateString() === new Date(current).toDateString();
    const date = sameDay ? '' : day.format(stamp) + ' ';
    const age = current - stamp > TWO_HOURS ? ' · Over 2 hours old' : '';
    footer.textContent = 'Updated ' + date + hourMinute.format(stamp) + age;
  }

  function show(value) {
    last = value;
    count.textContent = String(value.items.length);
    items.replaceChildren(...value.items.map((item) => {
      const row = element('li', 'map-coming-item');
      row.append(element('strong', 'map-coming-title', item.title),
        element('span', 'map-coming-state', STATE_LABELS[item.state]),
        element('span', 'map-coming-target', item.target));
      return row;
    }));
    details.hidden = value.items.length === 0;
    if (details.hidden) details.open = false;
    showAge();
  }

  async function refresh(session) {
    const request = new AbortController();
    const { signal } = request;
    session.request = request;
    session.timer = setTimeout(() => refresh(session), MINUTE);
    const timeout = setTimeout(() => request.abort(), FETCH_LIMIT);
    session.timeout = timeout;
    showAge();
    try {
      const value = await read(signal);
      if (!signal.aborted && validList(value)) show(value);
    } catch {
      // The last display keeps its original update time.
    } finally {
      clearTimeout(timeout);
      if (session.request === request) session.request = null;
    }
  }

  return {
    element: details,
    start() {
      if (active) return;
      active = { request: null, timer: null, timeout: null };
      refresh(active);
    },
    pause() {
      if (!active) return;
      active.request?.abort();
      clearTimeout(active.timer);
      clearTimeout(active.timeout);
      active = null;
    },
  };
}
