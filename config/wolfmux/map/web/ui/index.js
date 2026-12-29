import {
  UNKNOWN, TROUBLE_TYPES, ageText, groupDirectory, hasTeamData, mergeEvents, snapshotAge,
  sortTasks, sortTrouble, stateLabel, timeSince,
} from './model.mjs';

function element(tag, className, value) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (value != null) node.textContent = value;
  return node;
}

function action(className, label, activate) {
  const button = element('button', className, label);
  button.type = 'button';
  button.addEventListener('click', activate);
  return button;
}

function section(className, title) {
  const region = element('section', 'wm-surface ' + className);
  const header = element('header', 'wm-section-header');
  const heading = element('h2', 'wm-section-title', title);
  header.append(heading);
  region.append(header);
  region.setAttribute('aria-label', title);
  return { region, header, heading };
}

function list(className, ordered = false) {
  const node = element(ordered ? 'ol' : 'ul', className);
  node.setAttribute('role', 'list');
  return node;
}

function disclosure(key, label, expanded) {
  const group = element('details', 'wm-disclosure');
  const heading = element('summary', '', label);
  group.open = expanded;
  group.dataset.disclosure = key;
  heading.dataset.focusKey = key;
  group.append(heading);
  return group;
}

function replaceList(target, children, fallback) {
  const key = target.contains(document.activeElement) && document.activeElement.dataset.focusKey;
  target.replaceChildren(...children);
  if (!key) return;
  const replacement = [...target.querySelectorAll('[data-focus-key]')].find((node) => node.dataset.focusKey === key);
  if (replacement?.getClientRects().length) replacement.focus({ preventScroll: true });
  else fallback?.focus({ preventScroll: true });
}

function status(value) {
  const node = element('span', 'wm-state', stateLabel(value));
  if (value) node.dataset.state = value;
  return node;
}

function relativeTime(iso, now) {
  if (timeSince(iso, now) === null) return element('span', '', UNKNOWN);
  const node = element('time', '', ageText(timeSince(iso, now)));
  node.dateTime = iso;
  node.title = new Date(iso).toLocaleString();
  node.dataset.wmTime = '';
  return node;
}

function fact(label, value, className = '') {
  const item = element('div', className);
  const detail = element('dd');
  detail.append(value ?? UNKNOWN);
  item.append(element('dt', '', label), detail);
  return item;
}

function formatMemory(kb) {
  if (!Number.isFinite(kb)) return UNKNOWN;
  if (kb >= 1024 * 1024) return (kb / (1024 * 1024)).toFixed(1) + ' GiB';
  if (kb >= 1024) return (kb / 1024).toFixed(1) + ' MiB';
  return kb + ' KiB';
}

function renderAgent(agent, team, project, now) {
  const identity = element('div', 'wm-agent-identity');
  const projectPath = element('span', 'wm-project', project.root || UNKNOWN);
  const name = element('h3', 'wm-agent-name', agent.role);
  const byline = element('div', 'wm-agent-byline');
  byline.append(element('span', '', team.name), element('span', '', stateLabel(agent.kind)), status(agent.state));
  identity.append(projectPath, name, byline);

  const facts = element('dl', 'wm-facts');
  facts.append(
    fact('Model', agent.model || UNKNOWN),
    fact('Last wrote', relativeTime(agent.wrote_at, now)),
    fact('CPU', Number.isFinite(agent.cpu_percent) ? agent.cpu_percent + '%' : UNKNOWN),
    fact('Memory', formatMemory(agent.rss_kb)),
    fact('Branch', agent.branch || UNKNOWN, 'wm-branch'),
  );

  const context = element('div', 'wm-context');
  const contextHeader = element('div', 'wm-context-header');
  const known = Number.isFinite(agent.context_percent);
  contextHeader.append(element('h4', '', 'Context use'),
    element('span', '', known ? agent.context_percent + '%' : UNKNOWN));
  context.append(contextHeader);
  if (known) {
    const meter = element('meter');
    meter.min = 0;
    meter.max = 100;
    meter.value = agent.context_percent;
    meter.setAttribute('aria-label', 'Context used');
    context.append(meter);
  }

  const tasks = element('div', 'wm-tasks');
  const heading = element('h4', '', 'Open tasks');
  const taskList = list('wm-task-list');
  for (const task of sortTasks(agent.tasks)) {
    const row = element('li', 'wm-task');
    const metadata = element('div', 'wm-task-meta');
    metadata.append(element('span', 'wm-task-id', task.id), status(task.status));
    row.append(element('div', 'wm-task-title', task.title), metadata);
    taskList.append(row);
  }
  tasks.append(heading, taskList.children.length ? taskList : element('p', 'wm-empty', 'No open tasks'));
  return [identity, facts, context, tasks];
}

export function createPanel(host, { onSelect, onFocusTeam }) {
  let snapshot;
  let receivedAt;
  let selected = null;
  let events = [];
  let agents = new Map();
  let view = 'none';
  let connection = 'pending';
  let troubleSignature;
  let directorySignature;
  let problemSignature;
  let detailSignature;
  let activitySignature;
  let directoryWasFiltered = false;

  const prefix = host.id ? host.id + '-wm' : 'wm';
  const root = element('div', 'wm-ui');
  const overview = element('header', 'wm-surface wm-overview');
  const title = element('h1', '', 'Wolfmux Map');
  const unknownTeams = 'Teams not known yet';
  const totalsUnknown = element('p', 'wm-totals wm-totals-unknown', unknownTeams);
  const totals = element('dl', 'wm-totals');
  totals.hidden = true;
  const counts = ['Teams', 'Running', 'Stopped'].map((label) => {
    const number = element('dd', '', '—');
    number.setAttribute('aria-label', UNKNOWN);
    const item = element('div');
    item.append(element('dt', '', label), number);
    totals.append(item);
    return number;
  });
  const freshness = element('div', 'wm-freshness');
  const dataAge = element('span', 'wm-data-age', 'Update time ' + UNKNOWN);
  const connectionStatus = element('span', 'wm-connection', 'Connecting');
  connectionStatus.setAttribute('role', 'status');
  const problems = element('details', 'wm-problems');
  problems.hidden = true;
  const problemSummary = element('summary');
  const problemList = list('wm-problem-list');
  problems.append(problemSummary, problemList);
  freshness.append(dataAge, connectionStatus, problems);
  overview.append(title, totals, totalsUnknown, freshness);

  const directory = section('wm-directory', 'Directory');
  const search = element('input', 'wm-search');
  search.type = 'search';
  search.placeholder = 'Search teams and agents';
  search.setAttribute('aria-label', 'Search teams and agents');
  search.autocomplete = 'off';
  search.spellcheck = false;
  search.addEventListener('input', renderDirectory);
  directory.header.append(search);
  const groups = element('div', 'wm-groups wm-scroll');
  directory.region.append(groups);

  const activity = section('wm-activity', 'Activity');
  const eventList = list('wm-event-list wm-scroll', true);
  eventList.hidden = true;
  const eventEmpty = element('p', 'wm-empty', 'No recent activity');
  activity.region.append(eventList, eventEmpty);

  const trouble = section('wm-trouble', 'Needs attention');
  trouble.heading.tabIndex = -1;
  const troubleCount = element('span', 'wm-trouble-count');
  troubleCount.setAttribute('aria-hidden', 'true');
  const troubleList = list('wm-trouble-list wm-scroll');
  trouble.header.append(troubleCount);
  trouble.region.append(troubleList);
  trouble.region.hidden = true;

  const detail = section('wm-detail', 'Agent details');
  detail.heading.tabIndex = -1;
  const clear = action('wm-clear', 'Clear selection', () => {
    select(null);
    onSelect(null);
    search.focus({ preventScroll: true });
    if (document.activeElement !== search) tabs.get('directory').focus({ preventScroll: true });
  });
  const details = element('div', 'wm-detail-body wm-scroll');
  detail.header.append(clear);
  detail.region.append(details);

  const dock = element('nav', 'wm-surface wm-dock');
  dock.setAttribute('aria-label', 'Map panels');
  const tabs = new Map();
  for (const [key, label, target] of [
    ['directory', 'Directory', directory], ['activity', 'Activity', activity], ['detail', 'Agent details', detail],
  ]) {
    target.region.id = prefix + '-' + key;
    const button = action('wm-dock-button', label, () => {
      setView(view === key ? 'none' : key);
      if (view === 'directory') search.focus();
    });
    button.setAttribute('aria-controls', target.region.id);
    tabs.set(key, button);
    dock.append(button);
  }
  const left = element('div', 'wm-left');
  left.append(directory.region, activity.region);
  const right = element('div', 'wm-right');
  right.append(trouble.region, detail.region);
  root.append(overview, right, dock, left);
  host.append(root);
  setView('none');
  renderDirectory();
  renderDetail();

  function setView(value) {
    view = value;
    root.dataset.view = value;
    for (const [key, button] of tabs) button.setAttribute('aria-expanded', String(value === key));
    tabs.get('detail').hidden = !selected;
  }

  function goToAgent(id, origin) {
    select(id);
    onSelect(id);
    if (origin && !origin.getClientRects().length) {
      detail.heading.focus({ preventScroll: true });
    }
  }

  function goToTeam(id) {
    const focused = document.activeElement;
    onFocusTeam(id);
    if (view !== 'none') {
      setView('none');
      if (focused && !focused.getClientRects().length) tabs.get('directory').focus({ preventScroll: true });
    }
  }

  function renderDirectory() {
    const matches = groupDirectory(snapshot?.projects ?? [], search.value);
    const filtering = Boolean(search.value.trim());
    const known = hasTeamData(snapshot);
    const memberKeys = (members) => members.map(({ id, role, kind }) => [id, role, kind]);
    const groupKeys = matches.map(({ project, team, active, running, stopped }) => [
      project.root, team.id, team.name, team.state, active, memberKeys(running), memberKeys(stopped),
    ]);
    const issues = known ? [] : snapshot?.problems ?? [];
    const signature = JSON.stringify([known, issues, filtering, groupKeys]);
    if (signature === directorySignature) return;
    directorySignature = signature;
    const open = new Set(directoryWasFiltered ? [] :
      [...groups.querySelectorAll('details[open]')].map((node) => node.dataset.disclosure));
    directoryWasFiltered = filtering;

    function renderMembers(members) {
      const memberList = list('wm-members');
      for (const member of members) {
        const item = element('li');
        const button = action('wm-member', null, () => goToAgent(member.id, button));
        button.dataset.focusKey = member.id;
        button.dataset.agent = member.id;
        button.setAttribute('aria-pressed', String(member.id === selected));
        button.append(element('span', 'wm-role', member.role));
        if (member.kind === 'lead') button.append(element('span', 'wm-kind', 'Lead'));
        button.append(status(member.state));
        item.append(button);
        memberList.append(item);
      }
      return memberList;
    }

    function renderGroup({ project, team, running, stopped }) {
      const group = element('div', 'wm-group');
      const heading = element('h3');
      const teamButton = action('wm-team', null, () => goToTeam(team.id));
      const name = element('span', 'wm-team-name');
      const path = element('span', 'wm-project', project.root || UNKNOWN);
      name.append(element('span', '', team.name), path);
      teamButton.dataset.focusKey = team.id;
      teamButton.append(name, status(team.state));
      heading.append(teamButton);
      group.append(heading);

      if (running.length) group.append(renderMembers(running));
      if (stopped.length) {
        const key = 'stopped:' + team.id;
        const stoppedAgents = disclosure(key, stopped.length + (stopped.length === 1 ? ' stopped agent' : ' stopped agents'),
          filtering || open.has(key));
        stoppedAgents.classList.add('wm-stopped-agents');
        stoppedAgents.append(renderMembers(stopped));
        group.append(stoppedAgents);
      }
      return group;
    }

    function renderStoppedTeam(group) {
      const { project, team, stopped } = group;
      if (!stopped.length) return renderGroup(group);
      const key = 'stopped:' + team.id;
      const item = disclosure(key, null, filtering || open.has(key));
      item.classList.add('wm-group', 'wm-inactive-team');
      const summary = item.firstElementChild;
      const marker = element('span', 'wm-disclosure-marker', '▸');
      marker.setAttribute('aria-hidden', 'true');
      const name = element('span', 'wm-team-name');
      name.append(element('span', '', team.name), element('span', 'wm-project', project.root || UNKNOWN));
      const count = element('span', 'wm-state', stopped.length + ' stopped');
      summary.append(marker, name, count);
      summary.addEventListener('click', () => onFocusTeam(team.id));
      item.append(renderMembers(stopped));
      return item;
    }

    const rendered = matches.filter(({ active }) => active).map(renderGroup);
    const stoppedTeams = matches.filter(({ active }) => !active);
    if (stoppedTeams.length) {
      const inactive = disclosure('stopped-teams', 'Stopped teams (' + stoppedTeams.length + ')',
        filtering || open.has('stopped-teams'));
      inactive.classList.add('wm-stopped-teams');
      inactive.append(...stoppedTeams.map(renderStoppedTeam));
      rendered.push(inactive);
    }
    if (!rendered.length) {
      rendered.push(element('p', 'wm-empty', known ? 'No matching teams or agents' : unknownTeams));
      if (issues.length) {
        const pendingIssues = list('wm-pending-issues');
        pendingIssues.append(...problemRows(issues));
        rendered.push(pendingIssues);
      }
    }
    replaceList(groups, rendered, search);
  }

  function renderDetail(now = Date.now()) {
    const info = agents.get(selected);
    detail.region.hidden = !selected;
    const signature = JSON.stringify(info ? [info.agent, info.team.name, info.project.root] : selected);
    if (signature === detailSignature) return;
    detailSignature = signature;
    if (info) details.replaceChildren(...renderAgent(info.agent, info.team, info.project, now));
    else if (selected) details.replaceChildren(element('p', 'wm-empty', 'Agent details unavailable'));
    else details.replaceChildren();
  }

  function renderTrouble() {
    const items = sortTrouble(snapshot.trouble);
    const signature = JSON.stringify(items);
    if (signature === troubleSignature) return;
    troubleSignature = signature;
    trouble.region.hidden = !items.length;
    trouble.region.dataset.alert = String(items.some((item) => item.kind !== 'human_mail'));
    troubleCount.textContent = items.length;

    const rendered = items.map((item) => {
      const type = TROUBLE_TYPES[item.kind] ?? { icon: '!', label: stateLabel(item.kind) };
      const row = element('li');
      const targetAgent = item.agent;
      const targetTeam = item.team;
      const jump = () => {
        if (targetAgent) goToAgent(targetAgent);
        else if (targetTeam) goToTeam(targetTeam);
      };
      const content = targetAgent || targetTeam ? action('wm-trouble-entry', null, jump) :
        element('div', 'wm-trouble-entry');
      content.dataset.kind = item.kind;
      if (content.tagName === 'BUTTON') {
        content.dataset.focusKey = JSON.stringify([item.kind, targetAgent, targetTeam, item.text]);
      }
      const icon = element('span', 'wm-trouble-icon', type.icon);
      icon.setAttribute('aria-hidden', 'true');
      const words = element('span', 'wm-trouble-words');
      words.append(element('strong', '', type.label), element('span', 'wm-trouble-text', item.text));
      content.append(icon, words);
      if (item.count != null) content.append(element('span', 'wm-count', item.count));
      row.append(content);
      return row;
    });
    const directoryControl = search.getClientRects().length ? search : tabs.get('directory');
    replaceList(troubleList, rendered, items.length ? trouble.heading : directoryControl);
  }

  function eventEndpoint(id) {
    if (id === 'human') return 'Human';
    const info = agents.get(id);
    if (info) return info.team.name + '/' + info.agent.role;
    return id ?? UNKNOWN;
  }

  function renderActivity(now = Date.now()) {
    const labels = events.map((event) => [eventEndpoint(event.from), eventEndpoint(event.to)]);
    const signature = JSON.stringify([events, labels]);
    if (signature === activitySignature) return;
    activitySignature = signature;
    const kinds = { message: 'Message', task_assigned: 'Task assigned', task_status: 'Task status' };
    const rows = events.map((event, index) => {
      const row = element('li', 'wm-event');
      const meta = element('div', 'wm-event-meta');
      const kind = kinds[event.kind] ?? stateLabel(event.kind);
      meta.append(element('span', '', event.status ? kind + ' · ' + stateLabel(event.status) : kind),
        relativeTime(event.at, now));
      row.append(meta, element('div', 'wm-event-subject', event.subject || UNKNOWN),
        element('div', 'wm-event-route', labels[index].join(' → ')));
      return row;
    });
    eventList.replaceChildren(...rows);
    eventList.hidden = !rows.length;
    eventEmpty.hidden = Boolean(rows.length);
  }

  function renderProblems() {
    const signature = JSON.stringify(snapshot.problems);
    if (signature === problemSignature) return;
    problemSignature = signature;
    problems.hidden = !snapshot.problems.length;
    if (problems.hidden) problems.open = false;
    problemSummary.textContent = snapshot.problems.length + (snapshot.problems.length === 1 ? ' data issue' : ' data issues');
    problemList.replaceChildren(...problemRows(snapshot.problems));
  }

  function problemRows(issues) {
    return issues.map(({ project, what }) => element('li', '', project ? project + ' · ' + what : what));
  }

  function updateTimes(now) {
    const age = snapshot ? snapshotAge(snapshot, receivedAt, now) : null;
    dataAge.textContent = age === null ? 'Update time ' + UNKNOWN : 'Updated ' + ageText(age);
    for (const time of root.querySelectorAll('[data-wm-time]')) {
      time.textContent = ageText(timeSince(time.dateTime, now));
    }
  }

  function setSnapshot(value) {
    const now = Date.now();
    snapshot = value;
    receivedAt = now;
    agents = new Map();
    let teamCount = 0;
    let running = 0;
    let stopped = 0;
    for (const project of value.projects) {
      for (const team of project.teams) {
        teamCount += 1;
        for (const agent of team.agents) {
          agents.set(agent.id, { agent, team, project });
          if (agent.state === 'running') running += 1;
          if (agent.state === 'stopped') stopped += 1;
        }
      }
    }
    for (const [index, count] of [teamCount, running, stopped].entries()) {
      counts[index].textContent = count;
      counts[index].removeAttribute('aria-label');
    }
    totals.hidden = !hasTeamData(value);
    totalsUnknown.hidden = !totals.hidden;
    renderProblems();
    renderDirectory();
    renderTrouble();
    renderDetail(now);
    renderActivity(now);
    updateTimes(now);
  }

  function addEvents(incoming) {
    if (!incoming.length) return;
    events = mergeEvents(events, incoming);
    renderActivity();
  }

  function select(id) {
    if (id === selected) {
      if (id) setView('detail');
      return;
    }
    selected = id;
    details.scrollTop = 0;
    setView(id ? 'detail' : view === 'detail' ? 'none' : view);
    for (const button of groups.querySelectorAll('[data-agent]')) {
      button.setAttribute('aria-pressed', String(button.dataset.agent === selected));
    }
    renderDetail();
  }

  function setConnection(state, atIso) {
    if (connection !== state) {
      connection = state;
      connectionStatus.dataset.state = state;
      connectionStatus.textContent = state === 'lost' ? 'Connection lost' : 'Live';
      const lostAt = state === 'lost' ? atIso : null;
      connectionStatus.title = Number.isFinite(Date.parse(lostAt)) ?
        'Connection lost at ' + new Date(lostAt).toLocaleString() : '';
    }
    updateTimes(Date.now());
  }

  return { setSnapshot, addEvents, select, setConnection };
}
