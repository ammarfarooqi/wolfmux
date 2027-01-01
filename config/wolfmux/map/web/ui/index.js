import { createLiveActivity } from './live-activity.mjs';
import {
  AGENT_DATA_OLD_AFTER, UNKNOWN, TROUBLE_TYPES, ageText, attentionTargets, describeEvent, groupDirectory, hasTeamData, isReadingStateProblem,
  createSnapshotFreshness, mergeEvents, messageConnectionText, sortTasks, stateLabel, timeSince,
} from './model.mjs';
import { alertCount, createWorkList, needsHuman, workCount } from './commands.mjs';
import { createSchedulesView } from './schedules.mjs';
import { createParcelActivity } from './parcel-line.mjs';
import { createHireView } from './hire.mjs';
import { createFocusView } from './focus-view.mjs';
import { createAgentPane } from './agent-pane.mjs';
import { createAgentWorkPoller } from './agent-work.mjs';
import { createChat } from './chat.mjs';
import { wolfMark } from './map-bar.mjs';
import {
  agentPullRequests, filterGithubEventBatch, githubAgentCard, githubDirectory, githubEventCopy, githubEventDetails,
  githubEventLines, updateGithubAges,
} from './github.mjs';

const MODEL_KEY = [
  ['opus', 'Opus', '◆'], ['fable', 'Fable', '▲'], ['sonnet', 'Sonnet', '●'],
  ['haiku', 'Haiku', '║'], ['gpt', 'GPT', '✚'], ['other', 'Other', '■'],
];

const ACTIVITY_KEY = [
  ['»', 'Wrote in the last minute', 'working'], ['!', 'Blocked', 'blocked'],
  ['?', 'Approval pending', 'approval'], ['✓', 'In review', 'review'],
  ['·', 'No write in the last minute', 'still'], ['–', 'Stopped', 'stopped'],
];

const STATIONS = [
  ['Lead', 'Planning table'], ['Code', 'Screen'], ['Review', 'Magnifier'], ['Security', 'Shield and lock'],
  ['Reading', 'Books'], ['Writing', 'Typewriter'], ['Design', 'Easel'], ['Mechanical', 'Tools and gears'],
  ['General', 'Plain desk'],
];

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
  const node = element('span', 'wm-state', value == null ? 'State not known yet' : stateLabel(value));
  if (typeof value === 'string') node.dataset.state = value;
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

function makeLegend(modelColors, modelBadges) {
  const { region, header } = section('wm-legend', 'Map key');
  header.append(element('p', '', 'Select an island or agent to see details'));
  const keys = element('div', 'wm-key-groups');

  const activity = element('div', 'wm-key-group');
  activity.append(element('h3', '', 'Agent activity'));
  const signals = list('wm-key-list');
  for (const [glyph, label, value] of ACTIVITY_KEY) {
    const entry = element('li');
    const mark = element('span', 'wm-signal-mark', glyph);
    mark.dataset.signal = value;
    mark.setAttribute('aria-hidden', 'true');
    entry.append(mark, label);
    signals.append(entry);
  }
  activity.append(signals);

  const models = element('div', 'wm-key-group');
  models.append(element('h3', '', 'Model outfits'));
  const clothes = list('wm-key-list wm-key-models');
  for (const [key, label, fallback] of MODEL_KEY) {
    const entry = element('li');
    const badge = element('span', 'wm-model-mark', modelBadges[key] ?? fallback);
    badge.dataset.model = key;
    badge.setAttribute('aria-hidden', 'true');
    if (modelColors[key]) badge.style.setProperty('--wm-outfit', modelColors[key]);
    entry.append(badge, label);
    clothes.append(entry);
  }
  models.append(clothes);

  const gear = element('div', 'wm-key-group wm-key-gear');
  const stations = element('details', 'wm-key-stations');
  const stationList = list('wm-station-list');
  for (const [kind, prop] of STATIONS) stationList.append(element('li', '', kind + ' · ' + prop));
  stations.append(element('summary', '', 'Desk: from task title, role or task class. Lock: security task.'), stationList);
  const backpack = element('p', 'wm-key-backpack');
  const gauge = element('span', 'wm-backpack-mark');
  gauge.setAttribute('aria-hidden', 'true');
  backpack.append(gauge, 'Backpack = context use');
  gear.append(stations, backpack);
  keys.append(activity, models, gear);
  region.append(keys);
  return region;
}

function renderAgent(agent, team, project, now) {
  const identity = element('div', 'wm-agent-identity');
  const projectName = element('span', 'wm-project', project.id || UNKNOWN);
  const name = element('h3', 'wm-agent-name', agent.role);
  const byline = element('div', 'wm-agent-byline');
  byline.append(element('span', '', team.name), element('span', '', stateLabel(agent.kind)), status(agent.state));
  identity.append(projectName, name, byline);

  const facts = element('dl', 'wm-facts');
  facts.append(
    fact('Model', agent.model || UNKNOWN),
    fact('Last wrote', relativeTime(agent.wrote_at, now)),
    fact('CPU', Number.isFinite(agent.cpu_percent) ? agent.cpu_percent.toLocaleString(undefined, {
      maximumFractionDigits: 1,
    }) + '%' : UNKNOWN),
    fact('Memory', formatMemory(agent.rss_kb)),
    fact('Branch', agent.branch || UNKNOWN, 'wm-branch'),
  );
  if (agent.approval) facts.append(fact('Approval pending', relativeTime(agent.approval.since, now), 'wm-branch'));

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
    metadata.append(element('span', 'wm-task-id', [task.id, stateLabel(task.class)].join(' · ')), status(task.status));
    row.append(element('div', 'wm-task-title', task.title), metadata);
    taskList.append(row);
  }
  tasks.append(heading, taskList.children.length ? taskList : element('p', 'wm-empty', 'No open tasks'));
  return [identity, facts, context, tasks];
}

function renderTeam(team, project, pickAgent) {
  const identity = element('div', 'wm-agent-identity');
  const state = element('div', 'wm-agent-byline');
  state.append(status(team.state));
  identity.append(element('span', 'wm-project', project.id || UNKNOWN),
    element('h3', 'wm-agent-name', team.name), state);

  const facts = element('dl', 'wm-facts wm-team-facts');
  for (const [key, label] of [
    ['open', 'Open'], ['in_progress', 'In progress'], ['blocked', 'Blocked'],
    ['review', 'In review'], ['done_today', 'Done today'],
  ]) facts.append(fact(label, team.counts?.[key]?.toString()));

  const focus = element('div', 'wm-tasks wm-current-focus');
  focus.append(element('h4', '', 'Current focus'));
  if (team.focus?.title) {
    const owner = team.agents.find(({ id }) => id === team.focus.agent);
    focus.append(element('p', 'wm-task-title', team.focus.title),
      element('p', 'wm-task-meta', [team.focus.id || UNKNOWN, owner?.role ?? UNKNOWN].join(' · ')));
  } else focus.append(element('p', 'wm-empty', UNKNOWN));

  const roster = element('div', 'wm-team-roster');
  roster.append(element('h4', '', 'Agents'));
  const members = list('wm-members');
  const [{ running, notKnown, stopped }] = groupDirectory([{ ...project, teams: [team] }]);
  for (const member of [...running, ...notKnown, ...stopped]) {
    const row = element('li');
    const button = action('wm-member', null, () => pickAgent(member.id, button));
    button.append(element('span', 'wm-role', member.role));
    if (member.kind === 'lead') button.append(element('span', 'wm-kind', 'Lead'));
    button.append(status(member.state));
    row.append(button);
    members.append(row);
  }
  roster.append(members.children.length ? members : element('p', 'wm-empty', 'No agents reported'));
  return [identity, facts, focus, roster];
}

function renderCourier(event, endpoint, now) {
  const subject = element('div', 'wm-agent-identity');
  subject.append(element('h3', 'wm-agent-name wm-courier-subject', event.subject || UNKNOWN));
  const facts = element('dl', 'wm-facts');
  if (event.kind === 'git_commit' || event.kind === 'git_push') {
    facts.append(fact('Branch associated with', endpoint(event.agent)), fact('When', relativeTime(event.at, now)),
      fact('Source', 'Local Git branch history'));
  } else {
    facts.append(fact('From', endpoint(event.from)), fact('To', endpoint(event.to)),
      fact('Sent', relativeTime(event.at, now)));
  }
  if (event.status) facts.append(fact('Task status', stateLabel(event.status)));
  if (event.by) facts.append(fact('Reported by', endpoint(event.by), 'wm-branch'));
  return [subject, facts];
}

export function createPanel(host, {
  onSelect, onFocusTeam, onFlyTo = () => {}, modelColors = {}, modelBadges = {}, coming, messages,
  requestAsks, requestCommands, submitCommands, terminalAccess, requestSchedules, parcelLine,
  sharedNavigation, requestHire, requestAgent, requestLive, requestChat, requestSend, onZoom,
}) {
  let snapshot;
  const snapshotFreshness = createSnapshotFreshness();
  let selected = null;
  let selectedTeam = null;
  let selectedEvent = null;
  let events = [];
  let githubEventsId;
  let agents = new Map();
  let teams = new Map();
  let needs = [];
  let lastNeed = null;
  let connection = 'pending';
  let directorySignature;
  let problemSignature;
  let detailSignature;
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
  const unknownStateTotal = element('div', 'wm-total-unknown-state');
  const unknownStateCount = element('dd');
  unknownStateTotal.append(element('dt', '', 'not known yet'), unknownStateCount);
  const freshness = element('div', 'wm-freshness');
  const dataAge = element('span', 'wm-data-age', snapshotFreshness.text());
  const connectionStatus = element('span', 'wm-connection', messageConnectionText('pending'));
  connectionStatus.setAttribute('role', 'status');
  const problems = element('details', 'wm-problems');
  problems.hidden = true;
  const problemSummary = element('summary');
  const problemList = list('wm-problem-list');
  problems.append(problemSummary, problemList);
  freshness.append(dataAge, connectionStatus, problems);
  overview.append(title, totals, totalsUnknown, freshness);
  const navigationHost = element('div', 'wm-map-header');
  if (sharedNavigation) {
    const home = action('wm-home', '', () => {
      setSelection(null, null, null);
      onZoom?.('machine');
    });
    home.setAttribute('aria-label', 'Whole machine');
    home.append(wolfMark(host.ownerDocument));
    const summary = element('div', 'wm-bar-summary');
    summary.append(title, totals, totalsUnknown, freshness);
    overview.append(home, summary);
  }

  const hire = requestHire && createHireView({
    request: requestHire, watch: (dialog) => terminalAccess?.watchDialog(dialog),
  });
  const chat = sharedNavigation ? createChat(requestChat, requestSend) : null;
  const agentPane = sharedNavigation ? createAgentPane(requestLive, terminalAccess, chat) : null;
  const agentWork = sharedNavigation ? createAgentWorkPoller(requestAgent, () => focus.render()) : null;
  let pageActive = false;
  const focus = sharedNavigation ? createFocusView({
    agents: () => agents, events: () => events, sampleAt: () => snapshot?.at, requestSend,
    work: (id) => agentWork.current(id),
    onTarget(_id, tools) {
      tools.append(agentPane.section);
      refreshFocus();
    },
    onExit: refreshFocus,
  }) : null;
  const focusWindow = host.ownerDocument.defaultView;
  if (focus) {
    root.append(focus.dialog);
    terminalAccess?.watchDialog(focus.dialog);
    focusWindow.addEventListener('focus', agentPane.focusChanged);
    focusWindow.addEventListener('blur', agentPane.focusChanged);
  }

  function refreshFocus() {
    if (!focus) return;
    const info = agents.get(focus.target);
    const receiver = info && { id: info.agent.id, role: info.agent.role, team: info.team.name,
      project: info.project.name ?? info.project.id, isLead: info.agent.kind === 'lead' };
    const target = info && { ...receiver, project: info.project.id };
    agentWork.follow(target?.id ?? null, pageActive);
    agentPane.follow(target, receiver, pageActive && Boolean(target), { focus: true });
  }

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
  const liveActivity = createLiveActivity({
    eventButton: activityButton,
    selectAgent(id, event) {
      select(id);
      onSelect?.(id, event);
      detail.heading.focus({ preventScroll: true });
    },
  });
  const overflow = element('span', 'wm-overflow');
  overflow.hidden = true;
  activity.region.append(liveActivity.panel, overflow);
  const parcelActivity = parcelLine && createParcelActivity();
  if (parcelActivity) activity.region.append(parcelActivity.root);

  const controls = element('div', 'wm-controls');
  const needsControl = element('div', 'wm-needs');
  const unread = element('span', 'wm-surface wm-unread', '— messages for you');
  unread.setAttribute('role', 'group');
  unread.setAttribute('aria-label', 'Messages for you not known yet');
  const needsRow = element('div', 'wm-needs-row');
  needsRow.append(unread);
  needsControl.append(needsRow);

  directory.region.id = prefix + '-directory';
  const directoryButton = action('wm-surface wm-drawer-button', 'Directory', () =>
    setDirectory(directory.region.hidden, true));
  directoryButton.setAttribute('aria-controls', directory.region.id);
  const closeDirectory = action('wm-clear', 'Close', () => setDirectory(false, true));
  closeDirectory.setAttribute('aria-label', 'Close directory');
  const directoryTitle = element('div', 'wm-directory-title');
  directoryTitle.append(directory.heading, closeDirectory);
  directory.header.prepend(directoryTitle);
  controls.append(needsControl, directoryButton);
  const schedules = !sharedNavigation && requestSchedules && createSchedulesView(requestSchedules);
  if (schedules) controls.append(schedules.button);
  if (!sharedNavigation && parcelLine) controls.append(parcelLine.entry());
  const alertDrawer = section('wm-detail wm-alert-drawer', 'Approvals and alerts');
  const alertBody = element('div', 'wm-detail-body wm-scroll');
  const alertsButton = action('wm-surface map-alerts-entry', '', () => setAlertDrawer(alertDrawer.region.hidden));
  const closeAlerts = action('wm-clear', 'Close', () => setAlertDrawer(false));
  alertDrawer.region.hidden = true;
  alertDrawer.heading.tabIndex = -1;
  alertDrawer.header.append(closeAlerts);
  alertDrawer.region.append(alertBody);
  alertsButton.hidden = true;
  const commands = requestAsks && requestCommands && submitCommands ? createWorkList({
    read: requestCommands, submit: submitCommands, readAsks: requestAsks, onQuestions: renderDetail,
    open: () => setAlertDrawer(true),
  }) : null;
  const needsButton = commands ? null : action('wm-surface wm-need-button', 'What needs me ', visitNeed);
  const needsCount = commands ? null : element('span', 'wm-need-count', '—');
  const needsCurrent = commands ? null : element('p', 'wm-surface wm-need-current');
  const navigation = { root, container: navigationHost, brand: overview, attention: commands?.questions.entry ?? needsButton };
  if (commands) {
    needsRow.prepend(commands.questions.entry);
    needsControl.append(alertsButton);
    root.append(commands.questions.dialog);
    commands.mount(alertBody);
    terminalAccess?.watchDialog(commands.questions.dialog);
  } else {
    needsButton.disabled = true;
    needsButton.setAttribute('aria-label', 'What needs me not known yet');
    needsButton.append(needsCount);
    needsRow.prepend(needsButton);
    needsCurrent.setAttribute('role', 'status');
    needsCurrent.hidden = true;
    needsControl.append(needsCurrent);
  }

  const detail = section('wm-detail', 'Agent details');
  detail.heading.tabIndex = -1;
  const clear = action('wm-clear', 'Clear selection', () => {
    select(null);
    onSelect(null);
    if (sharedNavigation) navigation.focusSearch?.();
    else if (directory.region.hidden) directoryButton.focus({ preventScroll: true });
    else search.focus({ preventScroll: true });
  });
  const details = element('div', 'wm-detail-body wm-scroll');
  detail.header.append(clear);
  detail.region.append(details);

  const legend = makeLegend(modelColors, modelBadges);
  root.append(overview, controls, directory.region, detail.region, legend, activity.region);
  if (sharedNavigation) {
    overview.remove();
    root.prepend(navigationHost);
    controls.hidden = true;
  }
  if (commands) root.append(alertDrawer.region);
  if (coming) root.append(coming);
  if (!sharedNavigation && messages) {
    controls.append(messages.button);
    root.append(messages.dialog);
  }
  if (schedules) root.append(schedules.dialog);
  host.append(root);
  setDirectory(false);
  renderDirectory();
  renderDetail();

  root.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && !alertDrawer.region.hidden) {
      setAlertDrawer(false);
      event.stopPropagation();
    } else if (event.key === 'Escape' && !directory.region.hidden) {
      setDirectory(false, true);
      event.stopPropagation();
    }
  });

  function setAlertDrawer(open) {
    if (open) {
      setDirectory(false);
      commands?.mount(alertBody);
    }
    alertDrawer.region.hidden = !open;
    alertsButton.setAttribute('aria-expanded', String(open));
    commands?.afterDrawer(open);
    const target = open ? alertDrawer.heading : alertsButton.hidden ? commands?.questions.entry : alertsButton;
    target?.focus({ preventScroll: true });
  }

  function setDirectory(open, focus = false) {
    if (open && !alertDrawer.region.hidden) setAlertDrawer(false);
    directory.region.hidden = !open;
    directoryButton.setAttribute('aria-expanded', String(open));
    if (focus) (open ? search : directoryButton).focus({ preventScroll: true });
  }

  function goToAgent(id, origin) {
    if (origin && directory.region.contains(origin)) setDirectory(false);
    select(id);
    onSelect(id);
    if (origin && (!origin.isConnected || !origin.getClientRects().length)) {
      detail.heading.focus({ preventScroll: true });
    }
  }

  function goToTeam(id) {
    setDirectory(false);
    selectTeam(id);
    onFocusTeam(id);
    detail.heading.focus({ preventScroll: true });
  }

  function renderDirectory() {
    const matches = groupDirectory(snapshot?.projects ?? [], search.value);
    const filtering = Boolean(search.value.trim());
    const known = hasTeamData(snapshot);
    const memberKeys = (members) => members.map(({ id, role, kind }) => [id, role, kind]);
    const groupKeys = matches.map(({ project, team, stoppedTeam, running, notKnown, stopped }) => [
      project.id, team.id, team.name, team.state, stoppedTeam, memberKeys(running), memberKeys(notKnown), memberKeys(stopped),
    ]);
    const issues = known ? [] : snapshot?.problems ?? [];
    const github = snapshot?.github?.on ? [snapshot.github, snapshot.prs, search.value, [...agents.keys()],
      snapshot.projects.map(({ id, name }) => [id, name])] : null;
    const signature = JSON.stringify([known, issues, filtering, groupKeys, github]);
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

    function renderGroup({ project, team, running, notKnown, stopped }) {
      const group = element('div', 'wm-group');
      const heading = element('h3');
      const teamButton = action('wm-team', null, () => goToTeam(team.id));
      const name = element('span', 'wm-team-name');
      name.append(element('span', '', team.name), element('span', 'wm-project', project.id || UNKNOWN));
      teamButton.dataset.focusKey = team.id;
      teamButton.append(name, status(team.state));
      heading.append(teamButton);
      group.append(heading);

      if (running.length || notKnown.length) group.append(renderMembers([...running, ...notKnown]));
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
      const { project, team, notKnown, stopped } = group;
      if (!stopped.length && !notKnown.length) return renderGroup(group);
      const key = 'stopped:' + team.id;
      const item = disclosure(key, null, filtering || open.has(key));
      item.classList.add('wm-group', 'wm-inactive-team');
      const summary = item.firstElementChild;
      const marker = element('span', 'wm-disclosure-marker', '▸');
      marker.setAttribute('aria-hidden', 'true');
      const name = element('span', 'wm-team-name');
      name.append(element('span', '', team.name), element('span', 'wm-project', project.id || UNKNOWN));
      const label = [stopped.length ? stopped.length + ' stopped' : '',
        notKnown.length ? notKnown.length + ' not known yet' : ''].filter(Boolean).join(' · ');
      const count = element('span', 'wm-state', label);
      summary.append(marker, name, count);
      summary.addEventListener('click', () => onFocusTeam(team.id));
      item.append(renderMembers([...notKnown, ...stopped]));
      return item;
    }

    const rendered = matches.filter(({ stoppedTeam }) => !stoppedTeam).map(renderGroup);
    const stoppedTeams = matches.filter(({ stoppedTeam }) => stoppedTeam);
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
    const githubSection = githubDirectory(snapshot, search.value);
    if (githubSection) {
      for (const link of githubSection.querySelectorAll('[data-github-link]')) link.dataset.focusKey = link.dataset.githubLink;
      rendered.push(githubSection);
    }
    replaceList(groups, rendered, search);
  }

  function renderDetail(now = Date.now()) {
    const agentInfo = agents.get(selected);
    const waiting = agentInfo && commands?.questions.waitingLink(agentInfo.project.id, agentInfo.team.id, agentInfo.agent.role);
    const teamInfo = teams.get(selectedTeam);
    const githubEvent = selectedEvent?.kind === 'github_pr';
    const gitEvent = /^git_/.test(selectedEvent?.kind ?? '');
    const title = githubEvent ? 'Pull request activity' : gitEvent ? 'Git activity' : selectedEvent ? 'Courier details' :
      selectedTeam ? 'Team details' : 'Agent details';
    detail.region.hidden = !(selected || selectedTeam || selectedEvent);
    detail.region.setAttribute('aria-label', title);
    detail.heading.textContent = title;
    const eventLabels = githubEvent ? githubEventLines(selectedEvent, snapshot) :
      selectedEvent ? [selectedEvent.from, selectedEvent.to, selectedEvent.by].map(eventEndpoint) : [];
    const prs = agentInfo ? agentPullRequests(snapshot, agentInfo.agent.id) : [];
    const signature = JSON.stringify([selected, selectedTeam, agentInfo?.agent, agentInfo?.team.name,
      agentInfo?.project.id, teamInfo?.team, teamInfo?.project.id, selectedEvent, eventLabels, waiting?.dataset.questionKey,
      prs, prs.length ? snapshot.github : null]);
    if (signature === detailSignature) return;
    detailSignature = signature;
    if (githubEvent) {
      const card = githubEventDetails(selectedEvent, snapshot);
      for (const link of card.querySelectorAll('[data-github-link]')) link.dataset.focusKey = link.dataset.githubLink;
      replaceList(details, [card], detail.heading);
    }
    else if (selectedEvent) details.replaceChildren(...renderCourier(selectedEvent, eventEndpoint, now));
    else if (agentInfo) {
      const parts = renderAgent(agentInfo.agent, agentInfo.team, agentInfo.project, now);
      if (focus) parts[0].append(action('wm-clear wm-focus-entry', 'Focus', (event) =>
        focus.open(agentInfo.agent.id, event.currentTarget)));
      if (parcelLine) parts[0].append(parcelLine.entry({ team: agentInfo.team.id, agent: agentInfo.agent.id,
        name: agentInfo.team.name + ' / ' + agentInfo.agent.role }, 'Task board'));
      if (waiting) parts[0].append(waiting);
      if (prs.length) parts.splice(1, 0, githubAgentCard(snapshot.github, prs));
      for (const link of parts.flatMap((part) => [...part.querySelectorAll('[data-github-link]')])) {
        link.dataset.focusKey = link.dataset.githubLink;
      }
      replaceList(details, parts, detail.heading);
    }
    else if (teamInfo) {
      const parts = renderTeam(teamInfo.team, teamInfo.project, goToAgent);
      if (hire || parcelLine) {
        const actions = element('div', 'wm-team-actions');
        if (hire) actions.append(action('wm-surface wm-add-agent', 'Add agent',
          () => hire.open(teamInfo.project.id, teamInfo.team.name)));
        if (parcelLine) actions.append(parcelLine.entry({ team: teamInfo.team.id, name: teamInfo.team.name }, 'Task board'));
        parts[0].append(actions);
      }
      replaceList(details, parts, detail.heading);
    }
    else if (!detail.region.hidden) details.replaceChildren(element('p', 'wm-empty', 'Details ' + UNKNOWN));
    else details.replaceChildren();
  }

  function renderNeeds() {
    const [mail] = attentionTargets(snapshot.trouble.filter(({ kind }) => kind === 'human_mail'));
    const known = hasTeamData(snapshot) && !snapshot.problems.some(isReadingStateProblem);
    const unreadCount = mail ? mail.item.count : known ? 0 : null;
    if (sharedNavigation) messages?.setUnread(unreadCount);
    if (Number.isFinite(unreadCount)) {
      unread.textContent = unreadCount + (unreadCount === 1 ? ' message for you' : ' messages for you');
      unread.removeAttribute('aria-label');
    } else {
      unread.textContent = '— messages for you';
      unread.setAttribute('aria-label', 'Messages for you not known yet');
    }
    if (commands) {
      const alerts = alertCount(snapshot);
      alertsButton.textContent = 'Approvals and alerts (' + alerts + ')';
      alertsButton.hidden = alerts === 0;
      return;
    }
    const previous = needs.find(({ key }) => key === lastNeed);
    needs = attentionTargets(snapshot.trouble.filter(needsHuman));
    const urgent = workCount(snapshot);
    if (known || urgent) {
      needsCount.textContent = urgent;
      needsButton.removeAttribute('aria-label');
    } else {
      needsCount.textContent = '—';
      needsButton.setAttribute('aria-label', 'What needs me not known yet');
    }
    needsButton.disabled = !needs.length;
    needsControl.dataset.attention = String(urgent > 0);
    const current = needs.find(({ key }) => key === lastNeed);
    if (!current) {
      lastNeed = null;
      needsCurrent.hidden = true;
    } else if (current.item.text !== previous?.item.text || current.item.count !== previous?.item.count) {
      showNeed(current);
    }
    if (urgent && !needs.length) {
      needsCurrent.textContent = 'Attention targets ' + UNKNOWN;
      needsCurrent.hidden = false;
    }
  }

  function showNeed({ item }) {
    const { label, icon } = TROUBLE_TYPES[item.kind];
    const description = item.subject || item.text;
    const mark = element('span', 'wm-need-icon', icon);
    mark.setAttribute('aria-hidden', 'true');
    needsCurrent.replaceChildren(mark, label + (description ? ' · ' + description : ''));
    needsCurrent.hidden = false;
  }

  function visitNeed() {
    if (!needs.length) return;
    const currentIndex = needs.findIndex(({ key }) => key === lastNeed);
    const next = needs[(currentIndex + 1) % needs.length];
    lastNeed = next.key;
    setDirectory(false);
    if (next.target.agent) select(next.target.agent);
    else if (next.target.team) selectTeam(next.target.team);
    else select(null);
    onFlyTo(next.target);
    showNeed(next);
  }

  function eventEndpoint(id) {
    if (id === 'human') return 'You';
    const info = agents.get(id);
    if (info) return info.team.name + '/' + info.agent.role;
    return typeof id === 'string' && id ? id : UNKNOWN;
  }

  function activityActor(id) {
    return agents.get(id)?.agent.role ?? eventEndpoint(id);
  }

  function activityButton(event) {
    const button = action('wm-event-button', null, () => {
      inspectEvent(event);
      detail.heading.focus({ preventScroll: true });
    });
    button.dataset.focusKey = event.key;
    const label = /^git_/.test(event.kind) ? [activityActor(event.agent), event.subject].filter(Boolean).join(' · ') :
      describeEvent(event, activityActor);
    button.append(event.kind === 'github_pr' ? githubEventCopy(event, snapshot) :
      element('span', 'wm-event-subject', label));
    return button;
  }

  function renderActivity(highlight) {
    liveActivity.setItems(snapshot, mergeEvents(events, snapshot?.activity_events ?? [], 100), { highlight });
  }

  function renderProblems() {
    const signature = JSON.stringify(snapshot.problems);
    if (signature === problemSignature) return;
    problemSignature = signature;
    const issues = snapshot.problems.filter((issue) => !isReadingStateProblem(issue));
    problems.hidden = !issues.length;
    if (problems.hidden) problems.open = false;
    problemSummary.textContent = issues.length + (issues.length === 1 ? ' data issue' : ' data issues');
    problemList.replaceChildren(...problemRows(issues));
  }

  function problemRows(issues) {
    return issues.map(({ project, what }) => element('li', '', project ? project + ' · ' + what : what));
  }

  function updateAge() {
    const text = snapshotFreshness.text({ label: 'Agents ', staleAfter: AGENT_DATA_OLD_AFTER });
    if (dataAge.textContent !== text) dataAge.textContent = text;
    updateGithubAges(root);
    liveActivity.updateAge();
  }

  function updateTimes(now) {
    updateAge();
    for (const time of root.querySelectorAll('[data-wm-time]')) {
      time.textContent = ageText(timeSince(time.dateTime, now));
    }
  }

  function setSnapshot(value) {
    const now = Date.now();
    snapshot = value;
    const eventsId = value.github?.events_id;
    if (!value.github?.on || (eventsId !== undefined && eventsId !== githubEventsId)) {
      events = events.filter(({ kind }) => kind !== 'github_pr');
      if (selectedEvent?.kind === 'github_pr') selectedEvent = null;
    }
    if (eventsId !== undefined) githubEventsId = eventsId;
    events = mergeEvents(events, (value.recent_events ?? []).filter(({ kind }) => kind !== 'github_pr' || value.github?.on), 100);
    commands?.snapshot(value);
    snapshotFreshness.observe(value);
    agents = new Map();
    teams = new Map();
    let running = 0;
    let stopped = 0;
    let notKnown = 0;
    for (const project of value.projects) {
      for (const team of project.teams) {
        teams.set(team.id, { team, project });
        for (const agent of team.agents) {
          agents.set(agent.id, { agent, team, project });
          if (agent.state === 'running') running += 1;
          else if (agent.state === 'stopped') stopped += 1;
          else notKnown += 1;
        }
      }
    }
    const noKnownStates = notKnown > 0 && running + stopped === 0;
    const totalsByLabel = [teams.size, noKnownStates ? null : running, noKnownStates ? null : stopped];
    for (const [index, count] of totalsByLabel.entries()) {
      counts[index].textContent = count ?? '—';
      if (count === null) counts[index].setAttribute('aria-label', 'not known yet');
      else counts[index].removeAttribute('aria-label');
    }
    if (notKnown) {
      if (!unknownStateTotal.isConnected) totals.append(unknownStateTotal);
      unknownStateCount.textContent = notKnown;
    } else unknownStateTotal.remove();
    totals.hidden = !hasTeamData(value);
    totalsUnknown.hidden = !totals.hidden;
    renderProblems();
    renderDirectory();
    renderNeeds();
    renderDetail(now);
    refreshFocus();
    focus?.render();
    renderActivity();
    updateTimes(now);
  }

  function addEvents(incoming, { highlight = true, githubEventsId: responseId } = {}) {
    incoming = filterGithubEventBatch(incoming, snapshot?.github?.on, githubEventsId, responseId);
    if (!incoming.length) return;
    events = mergeEvents(events, incoming, 100);
    renderActivity(highlight);
    focus?.render();
  }

  function setSelection(agentId, teamId, event) {
    const changed = selected !== agentId || selectedTeam !== teamId || selectedEvent !== event;
    selected = agentId;
    selectedTeam = teamId;
    selectedEvent = event;
    if (changed) details.scrollTop = 0;
    for (const button of groups.querySelectorAll('[data-agent]')) {
      button.setAttribute('aria-pressed', String(button.dataset.agent === selected));
    }
    renderDetail();
  }

  function select(id) {
    setSelection(id, null, null);
  }

  function selectTeam(id) {
    setSelection(null, id, null);
  }

  function inspectEvent(event) {
    setSelection(null, null, event);
  }

  function setOverflow(count) {
    overflow.hidden = !(count > 0);
    overflow.textContent = count + ' without couriers';
    overflow.title = 'Events received after the courier queue filled';
  }

  function setConnection(state, atIso, agentState = state, lastEventUpdate) {
    liveActivity.setConnection(state, lastEventUpdate, agentState, atIso);
    const status = messageConnectionText(state) + (agentState === 'lost' ? ' · Agent refresh unavailable' : '');
    if (connection !== state || connectionStatus.textContent !== status) {
      connection = state;
      connectionStatus.dataset.state = state;
      connectionStatus.textContent = status;
      const lastSample = agentState === 'lost' ? atIso : null;
      connectionStatus.title = Number.isFinite(Date.parse(lastSample)) ?
        'Agents last sampled at ' + new Date(lastSample).toLocaleString() : '';
    }
    updateTimes(Date.now());
  }

  return {
    navigation,
    jumpFromSearch(target) {
      if (target.agent) {
        onFlyTo(target);
        goToAgent(target.agent);
        detail.heading.focus({ preventScroll: true });
      } else if (target.team) goToTeam(target.team);
    },
    setSnapshot, addEvents, select, selectTeam, inspectEvent, setOverflow, setConnection, updateAge,
    hasUnsentText: () => Boolean(focus?.hasUnsentText() || chat?.hasUnsentText() || commands?.hasUnsentText()),
    showParcelQuestion: (trigger, key) => commands?.questions.show(trigger, key),
    parcelRequests: () => commands?.parcelRequests(),
    showParcelAlerts: () => setAlertDrawer(true),
    showParcelActivity() {
      activity.heading.tabIndex = -1;
      activity.heading.focus();
    },
    addParcelEvents: (events) => parcelActivity?.add(events),
    setQuestionsActive(active) {
      commands?.questions.setActive(active);
      pageActive = active;
      refreshFocus();
    },
    dispose() {
      focus?.dispose();
      agentWork?.dispose();
      if (agentPane) {
        focusWindow.removeEventListener('focus', agentPane.focusChanged);
        focusWindow.removeEventListener('blur', agentPane.focusChanged);
      }
      agentPane?.dispose();
      commands?.dispose();
    },
  };
}
