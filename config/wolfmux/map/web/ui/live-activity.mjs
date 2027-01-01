import { ageText, timeSince } from './model.mjs';

const STEP_AGE_LIMIT = 10 * 60 * 1000;

const kinds = {
  step: 'Steps',
  message: 'Messages',
  question: 'Questions and answers',
  task: 'Tasks',
  git_commit: 'Commits',
  git_push: 'Pushes',
  github_pr: 'Pull requests',
  other: 'Other',
};

export function currentStep(agent) {
  const step = agent?.doing;
  return agent?.state === 'running' && typeof step?.text === 'string' && step.text.trim() &&
    Number.isFinite(Date.parse(step.at)) ? step : null;
}

function stepExpires(at) {
  return Date.parse(at) + STEP_AGE_LIMIT;
}

export function stepLabel(agent, now = Date.now()) {
  const step = currentStep(agent);
  if (!step) return '';
  const observedAt = typeof now === 'string' ? Date.parse(now) : now;
  const prefix = observedAt >= stepExpires(step.at) ? 'Last known step · ' : '';
  return prefix + step.text + ' · ' + ageText(timeSince(step.at, observedAt));
}

function kindOf(event) {
  if (['ask', 'question', 'answer', 'merge ask'].includes(event.what)) return 'question';
  if (event.kind.startsWith('task_')) return 'task';
  return Object.hasOwn(kinds, event.kind) ? event.kind : 'other';
}

function teamOf(id) {
  if (typeof id !== 'string') return null;
  const parts = id.split('/');
  return parts.length === 3 ? parts.slice(0, 2).join('/') : null;
}

export function activityEntries(snapshot, events, filters) {
  const steps = [];
  if (!filters.kind || filters.kind === 'step') {
    for (const {teams} of snapshot?.projects ?? []) {
      for (const team of teams) {
        if (filters.team && filters.team !== team.id) continue;
        for (const agent of team.agents) {
          if (filters.agent && filters.agent !== agent.id) continue;
          const step = currentStep(agent);
          if (step) steps.push({
            key: 'step:' + agent.id, kind: 'step', at: step.at,
            agent: agent.id, team: team.id, subject: step.text, role: agent.role,
          });
        }
      }
    }
  }
  steps.sort((a, b) => Date.parse(b.at) - Date.parse(a.at));
  return [...steps, ...events.filter((event) => {
    if (filters.kind && kindOf(event) !== filters.kind) return false;
    const agents = [event.agent, event.from, event.to, ...(event.agents ?? [])];
    if (filters.agent && !agents.includes(filters.agent)) return false;
    return !filters.team || [event.team, ...(event.teams ?? []), ...agents.map(teamOf)].includes(filters.team);
  })];
}

export function activityGroups(events, now = Date.now()) {
  const buckets = new Map();
  for (const event of events) {
    const bucket = event.kind === 'step' ? (now >= stepExpires(event.at) ? 'last-steps' : 'steps') :
      Math.floor(Date.parse(event.at) / 30000);
    const key = Number.isNaN(bucket) ? event.key : bucket;
    if (!buckets.has(key)) buckets.set(key, []);
    buckets.get(key).push(event);
  }
  return [...buckets].flatMap(([key, entries]) => {
    if (key === 'steps' || key === 'last-steps' || entries.length >= 8) return [{key, entries}];
    return entries.map((entry) => ({key: entry.key, entries: [entry]}));
  });
}

export function activityStatus(connection, lastUpdate, now = Date.now()) {
  if (connection !== 'lost') return connection === 'live' ? 'Live' : 'Connecting…';
  const age = Number.isFinite(lastUpdate) ? ageText(Math.max(0, (now - lastUpdate) / 1000)) : 'unknown';
  return 'Connection lost · Last update ' + age;
}

function node(tag, className, text) {
  const element = document.createElement(tag);
  if (className) element.className = className;
  if (text !== undefined) element.textContent = text;
  return element;
}

function replaceOptions(select, items, fallback) {
  const signature = JSON.stringify(items);
  if (select.dataset.options === signature) return;
  const previous = select.value;
  select.dataset.options = signature;
  select.replaceChildren(...[['', fallback], ...items].map(([id, label]) => {
    const option = node('option', '', label);
    option.value = id;
    return option;
  }));
  if (items.some(([id]) => id === previous)) select.value = previous;
}

function ageNode(iso) {
  const time = node('time', 'wm-live-time');
  time.dateTime = iso ?? '';
  const at = Date.parse(iso);
  if (Number.isFinite(at)) time.title = new Date(at).toLocaleString();
  return time;
}

export function createLiveActivity({eventButton, selectAgent}) {
  const panel = node('div', 'wm-live-activity');
  const controls = node('div', 'wm-live-filters');
  const status = node('span', 'wm-live-status');
  const statusText = node('span');
  const lastUpdateText = node('span');
  statusText.setAttribute('role', 'status');
  status.append(statusText, lastUpdateText);
  const stepStatus = node('div', 'wm-live-step-status');
  const stepStatusText = node('span');
  const stepStatusAge = node('span');
  stepStatus.hidden = true;
  stepStatusText.setAttribute('role', 'status');
  stepStatus.append(stepStatusText, stepStatusAge);
  const arrivals = node('span', 'wm-live-arrivals');
  arrivals.setAttribute('role', 'status');
  const overflow = node('div', 'wm-live-overflow');
  overflow.hidden = true;
  const list = node('ul', 'wm-live-items');
  list.setAttribute('role', 'list');
  const empty = node('p', 'wm-live-empty', 'No matching activity');
  const filters = {};
  const names = {team: 'Team', agent: 'Agent', kind: 'Kind'};
  for (const [name, title] of Object.entries(names)) {
    const label = node('label', '', title);
    const select = node('select');
    filters[name] = select;
    label.append(select);
    controls.append(label);
    select.addEventListener('change', () => render());
  }
  replaceOptions(filters.kind, Object.entries(kinds), 'All kinds');
  panel.append(controls, status, stepStatus, overflow, arrivals, list, empty);

  let snapshot, events = [], signature;
  let connection = 'pending';
  let stepsConnection = 'pending';
  let lastStepUpdate = null;
  let nextStepExpiry = Infinity;
  let lastUpdate = null;
  let times = [];
  let rows = [];
  let fresh = new Set();
  let freshUntil = 0;
  let activeArrivals = 0;
  let highlightChanged = false;
  let recentKeys = new Set();
  let initialized = false;
  const expanded = new Map();
  const openedAt = Date.now();

  function setItems(nextSnapshot, nextEvents, { highlight = true } = {}) {
    const incoming = nextEvents.filter(({key}) => !recentKeys.has(key));
    recentKeys = new Set(nextEvents.map(({key}) => key));
    const now = Date.now();
    // The first read can include history while the dashboard starts. Only newly
    // observed rows from this visit count as arrivals.
    const current = incoming.filter(({at}) => Date.parse(at) >= openedAt);
    if (initialized && highlight && current.length) {
      if (now >= freshUntil) {
        fresh = new Set();
        activeArrivals = 0;
      }
      for (const {key} of current) fresh.add(key);
      activeArrivals += current.length;
      freshUntil = now + 6000;
      highlightChanged = true;
    }
    initialized ||= Boolean(nextSnapshot);
    snapshot = nextSnapshot;
    events = nextEvents;
    if (panel.isConnected) render();
  }

  function render(now = Date.now()) {
    const teams = (snapshot?.projects ?? []).flatMap((project) => project.teams.map((team) => [project, team]));
    replaceOptions(filters.team, teams.map(([project, team]) => [team.id, (project.name || project.id) + ' / ' + team.name]), 'All teams');
    const available = teams.filter(([, team]) => !filters.team.value || team.id === filters.team.value);
    replaceOptions(filters.agent, available.flatMap(([project, team]) => team.agents.map((agent) =>
      [agent.id, filters.team.value ? agent.role : [project.name || project.id, team.name, agent.role].join(' / ')])),
    'All agents');

    const filterValues = Object.fromEntries(Object.entries(filters).map(([key, select]) => [key, select.value]));
    const entries = activityEntries(snapshot, events, filterValues);
    const groups = activityGroups(entries, now);
    const current = groups.find(({key}) => key === 'steps')?.entries ?? [];
    nextStepExpiry = Math.min(...current.map(({at}) => stepExpires(at)));
    const nextSignature = JSON.stringify(groups);
    if (signature !== nextSignature) {
      signature = nextSignature;
      const focusedKey = list.contains(document.activeElement) ? document.activeElement.dataset.activityKey : null;
      const previousScroll = list.scrollTop;
      for (const key of expanded.keys()) {
        if (!groups.some((group) => group.key === key) && !Object.values(filterValues).some(Boolean)) expanded.delete(key);
      }
      const wrappers = groups.map(renderGroup);
      list.replaceChildren(...wrappers);
      list.scrollTop = previousScroll;
      if (focusedKey) {
        const control = [...list.querySelectorAll('[data-activity-key]')].find((element) =>
          element.dataset.activityKey === focusedKey);
        const closedGroup = control?.closest('details:not([open])');
        const destination = closedGroup?.querySelector('summary') ?? control ?? filters.kind;
        destination.focus({ preventScroll: true });
      }
      times = [...list.querySelectorAll('time')].map((time) => ({
        time, group: time.closest('.wm-live-row')?.closest('details'),
      }));
      rows = [...list.querySelectorAll('.wm-live-row')];
      highlightChanged = true;
      empty.hidden = entries.length > 0;
      empty.textContent = Object.values(filterValues).some(Boolean) ? 'No matching activity' : 'No recent activity';
    }
    updateAge(now);
  }

  function renderGroup({key, entries}) {
    const current = key === 'steps';
    const lastKnown = key === 'last-steps';
    if (entries.length === 1 && !current && !lastKnown) return renderRow(entries[0]);
    const item = node('li');
    const group = node('details', 'wm-live-group');
    group.open = expanded.get(key) ?? false;
    group.dataset.activityGroup = String(key);
    const kind = current ? 'current step' : lastKnown ? 'last known step' : 'event';
    const summary = node('summary', '', entries.length + ' ' + kind + (entries.length === 1 ? '' : 's'));
    summary.dataset.activityKey = 'group:' + key;
    summary.append(ageNode(entries[0].at));
    const nested = node('ul', 'wm-live-group-rows');
    nested.setAttribute('role', 'list');
    nested.append(...entries.map(renderRow));
    group.append(summary, nested);
    item.append(group);
    group.addEventListener('toggle', () => {
      if (!list.contains(group)) return;
      expanded.set(key, group.open);
      if (group.open) updateAge();
    });
    return item;
  }

  function renderRow(entry) {
    const row = node('li', 'wm-live-row');
    row.dataset.eventKey = entry.key;
    let button;
    if (entry.kind === 'step') {
      button = node('button', 'wm-live-step', entry.role + ' · ' + entry.subject);
      button.type = 'button';
      button.addEventListener('click', (event) => selectAgent(entry.agent, event));
    } else {
      button = eventButton(entry);
    }
    button.dataset.activityKey = entry.key;
    row.append(ageNode(entry.at), button);
    return row;
  }

  function updateAge(now = Date.now()) {
    if (!panel.isConnected || document.hidden) return;
    if (now >= nextStepExpiry) {
      render(now);
      return;
    }
    const [connectionText, update] = activityStatus(connection, lastUpdate, now).split(' · ');
    const age = update ? ' · ' + update : '';
    if (statusText.textContent !== connectionText) statusText.textContent = connectionText;
    if (lastUpdateText.textContent !== age) lastUpdateText.textContent = age;
    stepStatus.hidden = stepsConnection !== 'lost';
    if (!stepStatus.hidden) {
      const known = Number.isFinite(lastStepUpdate);
      const text = known ? 'Steps not updated since ' + new Date(lastStepUpdate).toLocaleTimeString() :
        'Steps have not been updated yet';
      const age = known ? ' · ' + ageText(Math.max(0, (now - lastStepUpdate) / 1000)) : '';
      if (stepStatusText.textContent !== text) stepStatusText.textContent = text;
      if (stepStatusAge.textContent !== age) stepStatusAge.textContent = age;
    }
    if (activeArrivals && now >= freshUntil) {
      fresh.clear();
      activeArrivals = 0;
      highlightChanged = true;
    }
    const newest = activeArrivals ? activeArrivals + (activeArrivals === 1 ? ' new event' : ' new events') : '';
    if (arrivals.textContent !== newest) arrivals.textContent = newest;
    for (const { time, group } of times) {
      if (group && !group.open) continue;
      const next = ageText(timeSince(time.dateTime, now));
      if (time.textContent !== next) time.textContent = next;
    }
    if (highlightChanged) {
      highlightChanged = false;
      for (const row of rows) row.classList.toggle('wm-live-new', fresh.has(row.dataset.eventKey));
      for (const group of list.querySelectorAll('.wm-live-group')) {
        group.classList.toggle('wm-live-new', Boolean(group.querySelector('.wm-live-new')));
      }
    }
  }

  return {
    panel, render, setItems, updateAge,
    setConnection(value, at, agentState = value, snapshotAt) {
      connection = value;
      stepsConnection = agentState;
      if (Number.isFinite(at)) lastUpdate = at;
      const snapshotTime = Date.parse(snapshotAt);
      if (Number.isFinite(snapshotTime)) lastStepUpdate = snapshotTime;
      updateAge();
    },
    setOverflow(count) {
      overflow.hidden = !(count > 0);
      overflow.textContent = count > 0 ? count + ' without couriers' : '';
    },
  };
}
