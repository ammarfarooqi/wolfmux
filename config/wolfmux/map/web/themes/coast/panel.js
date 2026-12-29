import { activity, lastWrite } from '../../scene/activity.js';
import {
  UNKNOWN, TROUBLE_TYPES, ageText, attentionTargets, describeEvent, groupDirectory, hasTeamData, isReadingStateProblem,
  mergeEvents, snapshotAge, sortTasks, stateLabel, timeSince, urgentCount,
} from '../../ui/model.mjs';

const paths={
  wolf:'M1 2 9 6 12 5 15 6 23 2 21 12 23 14 12 23 1 14 3 12ZM5 10 9 15 11 15 10 12ZM19 10 14 12 13 15 15 15ZM10 17 12 20 14 17Z',
  mail:'M3 5h18v14H3z M3 6l9 7 9-7', search:'M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0 M15 15l6 6',
  alert:'M12 2 1 21h22L12 2ZM12 9v5M12 17v.3', close:'M6 6l12 12M18 6 6 18',
  history:'M3 6v6h6 M3 12a9 9 0 1 1 3 7M12 7v5l3 2', plus:'M5 12h14M12 5v14', minus:'M5 12h14',
  fit:'M3 8V3h5M16 3h5v5M21 16v5h-5M8 21H3v-5 M9 12a3 3 0 1 0 6 0 3 3 0 1 0-6 0',
  back:'M20 12H4m7-7-7 7 7 7', go:'m9 6 6 6-6 6', crown:'M3 6l5 5 4-7 4 7 5-5-2 11H5z M6 20h12',
};
function node(tag, className, text) {
  const element = document.createElement(tag);
  if (className) element.className = 'bay-' + className;
  if (text != null) element.textContent = text;
  return element;
}

const div = (className, text) => node('div', className, text);
const count = (number, noun) => number + ' ' + noun + (number === 1 ? '' : 's');
const known = (value) => value ?? UNKNOWN;
const PROCESS_UNKNOWN = 'State not known yet';
const activityLabels = new Map([
  ['approval', 'Permission needed'], ['blocked', 'Blocked'], ['review', 'In review'],
  ['working', 'Wrote in the last minute'], ['stopped', 'Stopped'],
]);

function icon(type) {
  const namespace = 'http://www.w3.org/2000/svg';
  const svg = document.createElementNS(namespace, 'svg');
  const path = document.createElementNS(namespace, 'path');
  svg.setAttribute('viewBox', '0 0 24 24');
  svg.setAttribute('aria-hidden', 'true');
  path.setAttribute('d', paths[type]);
  path.setAttribute('fill-rule', 'evenodd');
  svg.append(path);
  return svg;
}

function section(title, text) {
  const block = div('section');
  block.append(div('kicker', title));
  if (text != null) block.append(div('task', text));
  return block;
}

function processTotals(agents) {
  let running = 0;
  let stopped = 0;
  let notKnown = 0;
  for (const agent of agents) {
    if (agent.state === 'running') running += 1;
    else if (agent.state === 'stopped') stopped += 1;
    else notKnown += 1;
  }
  return { running, stopped, notKnown, known: running + stopped > 0 || notKnown === 0 };
}

export function createPanel(host, { onSelect, onFocusTeam, onFlyTo, onZoom } = {}) {
  const ui = div('ui');
  const top = div('header');
  const controls = div('controls');
  const foot = div('footer');
  const zoom = div('footer');
  zoom.classList.add('bay-zoom', 'bay-card');
  ui.append(top, controls, foot, zoom);
  host.append(ui);

  const focusKeys = new WeakMap();
  const headingId = (host.id || 'coast-map') + '-coast-heading';
  let snapshot = { projects: [], trouble: [], problems: [] };
  let receivedAt;
  let teams = new Map();
  let agents = new Map();
  let events = [];
  let selected = null;
  let teamId = null;
  let inspectedEvent = null;
  let view = null;
  let query = '';
  let connection = 'pending';
  let overflow = 0;
  let needs = [];
  let lastNeed = null;
  let drawer;
  let shown;
  let statusLine;
  let showStopped = false;
  const sampledAt = () => Date.parse(snapshot?.at ?? '');
  const homeView = () => selected ? 'agent' : teamId ? 'team' : null;
  const dashboardKnown = () => receivedAt !== undefined && hasTeamData(snapshot);
  const readingState = () => snapshot.problems.some(isReadingStateProblem);
  const attentionKnown = () => dashboardKnown() && !readingState();

  function button(key, className, label, activate, ...parts) {
    const element = node('button', className);
    element.type = 'button';
    if (label) {
      element.title = label;
      element.setAttribute('aria-label', label);
    }
    element.append(...parts);
    element.addEventListener('click', activate);
    focusKeys.set(element, key);
    return element;
  }

  function row(key, title, sub, activate, state = '', signal = '') {
    const body = div('copy');
    const line = div('split');
    line.append(node('strong', 'clip', title));
    if (state) line.append(node('span', 'state', state));
    body.append(line);
    if (sub) {
      const note = div('sub', sub);
      note.classList.add('bay-clip');
      body.append(note);
    }
    const element = button(key, 'row', null, activate, body);
    if (signal) element.dataset.activity = signal;
    return element;
  }

  function endpoint(id) {
    if (id === 'human') return 'You';
    const info = agents.get(id);
    if (!info) return typeof id === 'string' && id ? id : UNKNOWN;
    return info.team.name + '/' + info.agent.role + ' · ' + info.project.id;
  }

  function eventActor(id) {
    return agents.get(id)?.agent.role ?? endpoint(id);
  }

  function go(target) {
    if (onFlyTo) onFlyTo(target);
    else if (target.agent) onSelect?.(target.agent);
    else onFocusTeam?.(target.team ?? null);
  }

  function home() {
    selected = teamId = view = null;
    showStopped = false;
    if (onZoom) onZoom('machine');
    else onFocusTeam?.(null);
    render();
  }

  function flyAgent(id, focus = 'drawer-heading') {
    const info = agents.get(id);
    if (!info) return;
    selected = id;
    teamId = info.team.id;
    view = 'agent';
    go({ agent: id });
    render(focus);
  }

  function flyTeam(id, focus = 'drawer-heading') {
    if (!teams.has(id)) return;
    if (teamId !== id) showStopped = false;
    selected = null;
    teamId = id;
    view = 'team';
    go({ team: id });
    render(focus);
  }

  function open(target) {
    const closing = view === target;
    view = closing ? homeView() : target;
    render(closing ? target : target === 'find' ? 'search' : 'drawer-heading');
  }

  function closeDrawer() {
    const previous = view;
    if (previous === 'agent' && teamId) {
      flyTeam(teamId);
      return;
    }
    if (previous === 'team') {
      home();
      return;
    }
    view = homeView();
    render(previous === 'event' ? 'recent' : previous);
  }

  function visitNeed() {
    if (!needs.length) {
      open('urgent');
      return;
    }
    const next = needs[(needs.findIndex(({ key }) => key === lastNeed) + 1) % needs.length];
    lastNeed = next.key;
    if (next.target.agent && agents.has(next.target.agent)) flyAgent(next.target.agent, 'urgent');
    else if (next.target.team && teams.has(next.target.team)) flyTeam(next.target.team, 'urgent');
    else {
      view = next.target.human ? 'mail' : 'urgent';
      go(next.target);
      render('urgent');
    }
  }

  function agentSignal(agent) {
    if (agent.state == null) return { signal: '', label: PROCESS_UNKNOWN };
    const signal = activity(agent, snapshot.at);
    return { signal, label: activityLabels.get(signal) ?? lastWrite(agent, snapshot.at) };
  }

  function roster(agent) {
    const { signal, label } = agentSignal(agent);
    const task = sortTasks(agent.tasks)[0];
    const element = row('agent:' + agent.id, agent.role, task?.title || (agent.kind === 'lead' ? 'Team lead' : 'No open task'),
      () => flyAgent(agent.id), label, signal);
    if (agent.kind === 'lead') {
      const mark = icon('crown');
      mark.classList.add('bay-warm');
      element.prepend(mark);
    }
    return element;
  }

  function teamBody(info, list) {
    const { team, project } = info;
    const totals = processTotals(team.agents);
    const statbar = div('statbar');
    const stats = [
      ['Running', totals.known ? totals.running : null], ['In progress', team.counts?.in_progress],
      ['In review', team.counts?.review], ['Done today', team.counts?.done_today],
    ];
    for (const [label, number] of stats) {
      const stat = div();
      stat.append(node('b', '', known(number)), label);
      statbar.append(stat);
    }
    drawer.insertBefore(statbar, list);
    if (team.state == null) list.append(section('Team state', PROCESS_UNKNOWN));
    if (team.state === 'orphaned') list.append(section('Lead down', 'The team lead is stopped.'));

    const remaining = [
      ['Open', team.counts?.open], ['Blocked', team.counts?.blocked],
      ['Stopped', totals.known ? totals.stopped : null],
    ].map(([label, number]) => label + ' ' + known(number));
    if (totals.notKnown) remaining.push(totals.notKnown + ' not known yet');
    list.append(section('Task and agent counts', remaining.join(' · ')));
    const focus = section('Current focus', team.focus?.title ?? UNKNOWN);
    if (team.focus?.title) {
      const role = agents.get(team.focus.agent)?.agent.role;
      focus.append(div('sub', [known(team.focus.id), known(role)].join(' · ')));
    }
    list.append(focus);

    const [{ running, stopped, notKnown }] = groupDirectory([{ ...project, teams: [team] }]);
    for (const agent of [...running, ...notKnown]) list.append(roster(agent));
    if (stopped.length && team.state !== 'stopped') {
      list.append(row('stopped-roster', count(stopped.length, 'stopped agent'), '', () => {
        showStopped = !showStopped;
        render();
      }, showStopped ? 'Hide' : 'Show'));
    }
    if (showStopped || team.state === 'stopped') for (const agent of stopped) list.append(roster(agent));
    if (!team.agents.length) list.append(section('Agents', 'No agents reported'));
  }

  function agentBody(info, list) {
    const { agent, project } = info;
    const { signal, label } = agentSignal(agent);
    const identity = section(agent.kind === 'lead' ? 'Team lead' : 'Worker', known(agent.model));
    const last = ageText(timeSince(agent.wrote_at, sampledAt()));
    identity.append(div('sub', 'Project ' + project.id + ' · Last write ' + last));
    const state = div('state', label);
    if (signal) identity.dataset.activity = signal;
    state.style.float = 'right';
    identity.prepend(state);
    list.append(identity);
    if (agent.approval) list.append(section('Permission needed', 'Requested ' + ageText(timeSince(agent.approval.since, sampledAt()))));
    for (const task of sortTasks(agent.tasks)) {
      const heading = stateLabel(task.status);
      const taskId = typeof task.id === 'string' ? task.id.trim() : '';
      const block = section(taskId ? heading + ' · ' + taskId : heading, task.title);
      if (task.status === 'blocked') block.firstChild.classList.add('bay-bad');
      const age = ageText(timeSince(task.since, sampledAt()));
      const taskClass = typeof task.class === 'string' ? task.class.trim() : '';
      block.append(div('sub', taskClass ? stateLabel(taskClass) + ' · ' + age : age));
      list.append(block);
    }
    if (!agent.tasks.length) list.append(section('Tasks', 'No open task'));

    const context = agent.context_percent;
    const contextKnown = Number.isFinite(context);
    const contextClass = context >= 85 ? 'bad' : 'good';
    const usage = section('Context used');
    usage.firstChild.classList.add('bay-split');
    usage.firstChild.append(node('span', contextClass, contextKnown ? context + '%' : UNKNOWN));
    if (contextKnown) {
      const meter = div('meter');
      const fill = div(contextClass);
      fill.style.width = Math.max(0, Math.min(100, context)) + '%';
      meter.append(fill);
      meter.setAttribute('role', 'meter');
      meter.setAttribute('aria-label', 'Context used');
      meter.setAttribute('aria-valuemin', '0');
      meter.setAttribute('aria-valuemax', '100');
      meter.setAttribute('aria-valuenow', String(Math.max(0, Math.min(100, context))));
      usage.append(meter);
    }
    const cpu = Number.isFinite(agent.cpu_percent) ? agent.cpu_percent.toLocaleString(undefined, {
      maximumFractionDigits: 1,
    }) + '%' : UNKNOWN;
    const memory = Number.isFinite(agent.rss_kb) ? (agent.rss_kb / 1024).toFixed(1) + ' MiB' : UNKNOWN;
    usage.append(div('sub', 'CPU ' + cpu + ' · Memory ' + memory));
    list.append(usage, section('Branch', known(agent.branch)));
  }

  function renderDirectory(list) {
    list.replaceChildren();
    const filtered = Boolean(query.trim());
    for (const { project, team, running, stopped, notKnown } of groupDirectory(snapshot.projects, query)) {
      const status = team.state == null ? PROCESS_UNKNOWN : team.state === 'stopped' ? 'Parked' :
        processTotals(team.agents).running + ' running';
      list.append(row('team:' + team.id, team.name, project.id, () => flyTeam(team.id), status));
      if (filtered) for (const agent of [...running, ...notKnown, ...stopped]) list.append(roster(agent));
    }
    if (!list.childElementCount) list.append(section(dashboardKnown() ? 'No matching teams or agents' : 'Teams not known yet'));
    for (const issue of snapshot.problems.filter((problem) => !isReadingStateProblem(problem))) {
      list.append(section(issue.project || 'Data issue', issue.what));
    }
  }

  function inspectEvent(event, focus = false) {
    if (!event) return;
    inspectedEvent = event;
    view = 'event';
    render(focus ? 'drawer-heading' : undefined);
  }

  function eventBody(event, list) {
    list.append(section('Subject', known(event.subject)), section('From', endpoint(event.from)), section('To', endpoint(event.to)));
    const eventDate = new Date(event.at);
    list.append(section('Time', Number.isFinite(eventDate.valueOf()) ? eventDate.toLocaleString() : UNKNOWN));
    if (event.by) list.append(section('Reported by', endpoint(event.by)));
    if (event.status) list.append(section('Task status', stateLabel(event.status)));
  }

  function mailCount() {
    const messages = needs.find(({ target }) => target.human);
    return messages ? messages.item.count : attentionKnown() ? 0 : null;
  }

  function displayDrawer() {
    const team = teams.get(teamId);
    const agent = agents.get(selected);
    const names = {
      team: [team?.project.id, team?.team.name], agent: [agent?.team.name, agent?.agent.role],
      find: ['Teams & agents', 'Directory'], urgent: ['Needs you', 'Attention'],
      mail: ['You', 'Unread mail'], history: ['This session', 'Activity'], event: ['This session', 'Courier details'],
    };
    const info = names[view];
    const previousScroll = shown === view ? drawer?.querySelector('.bay-scroll')?.scrollTop : 0;
    drawer?.remove();
    shown = view;
    if (!info?.[1]) {
      drawer = null;
      return;
    }

    drawer = div('drawer');
    drawer.classList.add('bay-card');
    drawer.setAttribute('role', 'region');
    drawer.setAttribute('aria-labelledby', headingId);
    const title = div('heading');
    const text = div();
    const list = div('scroll');
    const heading = node('h2', '', info[1]);
    heading.id = headingId;
    heading.tabIndex = -1;
    focusKeys.set(heading, 'drawer-heading');
    text.append(div('kicker', info[0]), heading);
    const back = view === 'agent';
    title.append(text, button('drawer-close', '', back ? 'Back to team' : 'Close', closeDrawer, icon(back ? 'back' : 'close')));
    drawer.append(title, list);

    if (view === 'team') teamBody(team, list);
    if (view === 'agent') agentBody(agent, list);
    if (view === 'event') eventBody(inspectedEvent, list);
    if (view === 'find') {
      const search = node('input', 'find');
      search.type = 'search';
      search.placeholder = 'Find a project, team or agent';
      search.value = query;
      search.setAttribute('aria-label', search.placeholder);
      focusKeys.set(search, 'search');
      search.addEventListener('input', () => {
        query = search.value;
        renderDirectory(list);
      });
      drawer.insertBefore(search, list);
      renderDirectory(list);
    }
    if (view === 'urgent') {
      for (const [index, item] of snapshot.trouble.entries()) {
        if (item.kind === 'human_mail' || !Object.hasOwn(TROUBLE_TYPES, item.kind)) continue;
        const targetName = teams.get(item.team)?.team.name || agents.get(item.agent)?.agent.role;
        const label = TROUBLE_TYPES[item.kind].label;
        if (agents.has(item.agent)) list.append(row('need:' + index, label, item.text, () => flyAgent(item.agent), targetName));
        else if (teams.has(item.team)) list.append(row('need:' + index, label, item.text, () => flyTeam(item.team), targetName));
        else list.append(section(label, item.text || 'Target ' + UNKNOWN));
      }
      if (!list.childElementCount) list.append(section('No urgent items reported'));
    }
    if (view === 'mail') {
      const number = mailCount();
      list.append(section('Messages for you', known(number)));
      if (needs.some(({ target }) => target.human)) {
        list.append(row('lighthouse', 'Find You', 'Lighthouse', () => go({ human: true })));
      }
      list.append(section('Recent subjects'));
    }
    if (view === 'history' && overflow) list.append(section('More activity', overflow + ' without couriers'));
    if (view === 'mail' || view === 'history') {
      const items = events.filter((event) => view !== 'mail' || (event.kind === 'message' && event.to === 'human'));
      if (!items.length) list.append(section('No events received this session'));
      for (const event of items) {
        list.append(row('event:' + event.key, describeEvent(event, eventActor), '', () => inspectEvent(event, true)));
      }
    }
    ui.append(drawer);
    list.scrollTop = previousScroll || 0;
  }

  function updateStatusLine() {
    if (!statusLine) return;
    const age = snapshotAge(snapshot, receivedAt);
    const freshness = age === null ? 'Update time ' + UNKNOWN : 'Updated ' + ageText(age);
    const status = connection === 'lost' ? 'Connection lost' : connection === 'live' ? 'Live' : 'Connecting';
    const issues = snapshot.problems.filter((issue) => !isReadingStateProblem(issue)).length;
    const notes = [freshness, status];
    if (readingState()) notes.push('Reading live state...');
    if (issues) notes.push(count(issues, 'data issue'));
    const text = notes.join(' · ');
    if (statusLine.textContent !== text) statusLine.textContent = text;
  }

  function render(preferredFocus) {
    const focused = document.activeElement;
    const before = focusKeys.get(focused);
    const position = before === 'search' ? [focused.selectionStart, focused.selectionEnd] : null;
    const summary = div();
    const total = processTotals([...agents.values()].map(({ agent }) => agent));
    const teamStates = [...teams.values()].map(({ team }) => team.state);
    const active = teamStates.filter((state) => state === 'running' || state === 'orphaned').length;
    let caption = 'Teams not known yet';
    if (dashboardKnown()) {
      caption = teamStates.length && teamStates.every((state) => state == null) ?
        count(teams.size, 'recorded team') : count(active, 'active team');
      caption += total.known ? ' · ' + total.running + ' running · ' + total.stopped + ' stopped' :
        ' · ' + PROCESS_UNKNOWN;
      if (total.notKnown) caption += ' · ' + total.notKnown + ' not known yet';
    }
    statusLine = node('span');
    if (snapshot.problems.some((issue) => !isReadingStateProblem(issue))) {
      statusLine.title = 'Data issues are listed in the directory';
    }
    updateStatusLine();
    summary.append(node('strong', '', 'Wolfmux'), node('span', '', caption), statusLine);
    const brand = button('home', 'brand', 'Whole machine', home, icon('wolf'), summary);
    brand.classList.add('bay-card');
    top.replaceChildren(brand);

    const number = urgentCount(snapshot.trouble);
    const unread = mailCount();
    const knownUrgency = number > 0 || attentionKnown();
    const jump = button('urgent', 'card', 'What needs me ' + (knownUrgency ? number : 'not known yet'),
      visitNeed, icon('alert'), node('span', 'word', 'What needs me'), node('span', 'pill', knownUrgency ? number : '—'));
    if (number) jump.classList.add('bay-urgent');
    const messages = Number.isFinite(unread) ? count(unread, 'message') + ' for you' : 'Messages for you ' + UNKNOWN;
    controls.replaceChildren(
      button('find', 'card', 'Find teams and agents', () => open('find'), icon('search')),
      jump,
      button('mail', 'card', messages, () => open('mail'), icon('mail'), node('span', 'pill', unread ?? '—')),
    );
    foot.replaceChildren(button('history', 'card', overflow ? 'Activity, ' + overflow + ' without couriers' : 'Activity',
      () => open('history'), icon('history'), overflow ? 'Activity +' + overflow : 'Activity'));
    const recent = events[0];
    if (recent) {
      const latest = button('recent', 'recent', 'Inspect latest event', () => inspectEvent(recent, true),
        node('strong', 'clip', describeEvent(recent, eventActor)), div('clip', endpoint(recent.from) + ' → ' + endpoint(recent.to)));
      latest.classList.add('bay-card');
      foot.append(latest);
    }
    displayDrawer();

    const wanted = preferredFocus ?? before;
    if (wanted) {
      const replacement = [...ui.querySelectorAll('button, input, h2')].find((element) => focusKeys.get(element) === wanted);
      const fallback = drawer?.querySelector('h2') ?? controls.querySelector('button');
      (replacement ?? fallback)?.focus({ preventScroll: true });
      if (position && replacement?.type === 'search') replacement.setSelectionRange(...position);
    }
  }

  ui.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && drawer) {
      event.stopPropagation();
      closeDrawer();
    }
  });
  zoom.append(button('zoom-out', '', 'Zoom out', () => onZoom?.(-1), icon('minus')),
    button('zoom-home', '', 'Whole machine', home, icon('fit')),
    button('zoom-in', '', 'Zoom in', () => onZoom?.(1), icon('plus')));
  render();

  return {
    setSnapshot(value) {
      snapshot = value;
      receivedAt = Date.now();
      teams = new Map();
      agents = new Map();
      for (const project of value.projects) {
        for (const team of project.teams) {
          teams.set(team.id, { project, team });
          for (const agent of team.agents) agents.set(agent.id, { project, team, agent });
        }
      }
      needs = attentionTargets(value.trouble);
      render();
    },
    addEvents(incoming) {
      if (!incoming.length) return;
      events = mergeEvents(events, incoming);
      render();
    },
    select(id) {
      selected = id;
      if (id) teamId = agents.get(id)?.team.id;
      view = homeView();
      render();
    },
    selectTeam(id) {
      selected = null;
      if (teamId !== id) showStopped = false;
      teamId = id;
      view = homeView();
      render();
    },
    setConnection(state) {
      connection = state;
      updateStatusLine();
    },
    setOverflow(count) {
      if (overflow === count) return;
      overflow = count;
      render();
    },
    inspectEvent,
    dispose() {
      ui.remove();
    },
  };
}
