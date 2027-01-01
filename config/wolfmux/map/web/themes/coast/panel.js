import { createLiveActivity } from '../../ui/live-activity.mjs';
import * as activitySignals from '../../scene/activity.js';
import {
  AGENT_DATA_OLD_AFTER, UNKNOWN, TROUBLE_TYPES, ageText, attentionTargets, groupDirectory, hasTeamData, isReadingStateProblem,
  createSnapshotFreshness, mergeEvents, messageConnectionText, sortTasks, stateLabel, timeSince,
} from '../../ui/model.mjs';
import { MOTION_EVENT_LIMIT, agentWorkSignal, motionEvent } from '../../ui/motion.mjs';
import { createAgentWorkPoller, workHistory, workStep } from '../../ui/agent-work.mjs';
import { createFocusPortrait } from './focus-portrait.mjs';
import { createFocusView, focusAgents } from '../../ui/focus-view.mjs';
import { createAgentPane } from '../../ui/agent-pane.mjs';
import { createChat } from '../../ui/chat.mjs';
import { createSendBoxes } from '../../ui/send-box.mjs';
import { createRulesView } from '../../ui/rules-view.mjs';
import { createSchedulesView } from '../../ui/schedules.mjs';
import { createSearchView } from '../../ui/search.mjs';
import { createHireView } from '../../ui/hire.mjs';
import { openNewTeam } from '../../ui/team-new.mjs';
import { openEndTeam } from '../../ui/team-end.mjs';
import { alertCount, createWorkList, workCount } from '../../ui/commands.mjs';
import { createParcelActivity } from '../../ui/parcel-line.mjs';
import {
  agentPullRequests, filterGithubEventBatch, githubAgentCard, githubAlertRow, githubDirectory, githubEventCopy,
  githubEventDetails, githubEventLines, updateGithubAges,
} from '../../ui/github.mjs';

const paths={
  wolf:'M1 2 9 6 12 5 15 6 23 2 21 12 23 14 12 23 1 14 3 12ZM5 10 9 15 11 15 10 12ZM19 10 14 12 13 15 15 15ZM10 17 12 20 14 17Z',
  mail:'M3 5h18v14H3z M3 6l9 7 9-7', search:'M17 10a7 7 0 1 1-14 0 7 7 0 1 1 14 0 M15 15l6 6',
  alert:'M12 2 1 21h22L12 2ZM12 9v5M12 17v.3', close:'M6 6l12 12M18 6 6 18',
  history:'M3 6v6h6 M3 12a9 9 0 1 1 3 7M12 7v5l3 2', plus:'M5 12h14M12 5v14', minus:'M5 12h14',
  fit:'M3 8V3h5M16 3h5v5M21 16v5h-5M8 21H3v-5 M9 12a3 3 0 1 0 6 0 3 3 0 1 0-6 0',
  back:'M20 12H4m7-7-7 7 7 7', go:'m9 6 6 6-6 6', crown:'M3 6l5 5 4-7 4 7 5-5-2 11H5z M6 20h12',
  edit:'M3 17v4h4L20 8l-4-4L3 17Zm11-11 4 4', terminal:'M4 5h16v14H4z M7 9l3 3-3 3 M13 15h4',
  book:'M12 5v15M3 5h5l4 2 4-2h5v14h-5l-4 2-4-2H3z', check:'m4 12 5 5 11-11',
  dots:'M5 12h.1M12 12h.1M19 12h.1',
};
function node(tag, className, text) {
  const element = document.createElement(tag);
  if (className) element.className = 'bay-' + className;
  if (text != null) element.textContent = text;
  return element;
}

const div = (className, text) => node('div', className, text);
function labelButton(element, label) {
  element.title = label;
  element.setAttribute('aria-label', label);
}

const count = (number, noun) => number + ' ' + noun + (number === 1 ? '' : 's');
const known = (value) => value ?? UNKNOWN;
const isAnswerWait = (step) => step.kind === 'waiting' && /^Waiting for an answer\b/.test(step.text);
const currentTask = (tasks) => tasks.find(({ status }) => status === 'in_progress') ?? tasks[0];

const messageReceiver = ({ project, team, agent }) => ({
  id: agent.id, project: project.name || project.id, team: team.name, role: agent.role, isLead: agent.kind === 'lead',
});
const PROCESS_UNKNOWN = 'State not known yet';
const attentionStates = new Set(['approval', 'blocked', 'review']);
const stripSize = 3;
const highlightDuration = 1400;
const SHOW_CAST_NOTICE = false;
const stepIcons = new Map([
  ['editing', 'edit'], ['running', 'terminal'], ['testing', 'check'], ['reading', 'book'],
  ['searching', 'search'], ['messaging', 'mail'], ['thinking', 'dots'], ['waiting', 'history'],
  ['finished', 'check'], ['other', 'dots'],
]);
const projectName = (project) => typeof project?.name === 'string' && project.name !== project.id ? project.name : '';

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

export function createPanel(host, {
  onSelect, onFocusTeam, onFlyTo, onZoom, onLocateEvent, requestAgent, requestLive, requestSend, requestChat, requestRules, coming, messages, displayMode,
  terminalAccess, parcelLine,
  requestCommands, submitCommands, requestAsks, requestSearch, requestSchedules, requestHire, sharedNavigation,
  requestTeamOptions, mapActs,
  visibleSignals = () => [], getAnimalActivity = () => null,
} = {}) {
  const ui = div('ui');
  const top = div('header');
  const brandSlot = div('brand-slot');
  const alertsSlot = div('alerts-slot');
  top.append(brandSlot);
  const controls = div('controls');
  const foot = div('footer');
  const strip = div('event-strip');
  const parcelActivity = parcelLine && createParcelActivity();
  strip.classList.add('bay-card');
  strip.setAttribute('role', 'group');
  strip.setAttribute('aria-label', 'Latest activity');
  const zoom = div('footer');
  zoom.classList.add('bay-zoom', 'bay-card');
  ui.append(top, controls, foot, zoom);
  if (!sharedNavigation && requestRules) {
    const rules = createRulesView(requestRules);
    top.append(rules.button);
    ui.append(rules.dialog);
    terminalAccess?.watchDialog(rules.dialog);
  }
  if (!sharedNavigation && requestSearch) {
    const teamIn = (project, name) => [...teams].find(([, entry]) =>
      entry.project.id === project && entry.team.name === name)?.[0];
    const search = createSearchView(requestSearch, {
      hasTeam: (project, name) => teamIn(project, name) !== undefined,
      onTeam: (project, name) => flyTeam(teamIn(project, name)),
    });
    top.append(search.button);
    ui.append(search.dialog);
    terminalAccess?.watchDialog(search.dialog);
  }
  const hire = requestHire ? createHireView({ request: requestHire, watch: (dialog) => terminalAccess?.watchDialog(dialog) }) : null;
  if (coming) ui.append(coming);
  if (!sharedNavigation && messages) {
    messages.button.className += ' bay-rules-trigger bay-card';
    top.append(messages.button);
    ui.append(messages.dialog);
    terminalAccess?.watchDialog(messages.dialog);
  }
  if (!sharedNavigation && requestSchedules) {
    const schedules = createSchedulesView(requestSchedules);
    schedules.button.className += ' bay-rules-trigger bay-card';
    top.append(schedules.button);
    ui.append(schedules.dialog);
    terminalAccess?.watchDialog(schedules.dialog);
  }
  if (!sharedNavigation) {
    if (displayMode) top.append(displayMode);
    if (parcelLine) top.append(parcelLine.entry());
    top.append(alertsSlot);
  }
  host.append(ui);

  const focusKeys = new WeakMap();
  const headingId = (host.id || 'coast-map') + '-coast-heading';
  let snapshot = { projects: [], trouble: [], problems: [] };
  let receivedAt;
  let teams = new Map();
  let agents = new Map();
  let events = [];
  let githubEventsId;
  let selected = null;
  let teamId = null;
  let inspectedEvent = null;
  let inspectedSignal = null;
  let signalBody, signalState;
  let eventOrigin = null;
  let zoomLevel = 'machine';
  let view = null;
  let query = '';
  let connection = 'pending';
  let agentConnection = 'pending';
  let overflow = 0;
  let needs = [];
  let lastNeed = null;
  let drawer;
  let shown;
  let shownAgent;
  let agentDetailsExpanded = false;
  let showFullStep = false;
  let statusLine;
  const freshness = createSnapshotFreshness();
  let showStopped = false;
  let highlightedEvents = new Set();
  let highlightTimer;
  let pageActive = true;
  const agentWork = createAgentWorkPoller(requestAgent, refreshAgentDrawer);
  const chat = createChat(requestChat, requestSend);
  const agentPane = createAgentPane(requestLive, terminalAccess, chat);
  const syncTerminalFocus = () => agentPane.focusChanged();
  const sendBoxes = createSendBoxes(requestSend, document, !chat);
  const focusPortrait = createFocusPortrait();
  const focus = createFocusView({
    agents: () => agents,
    events: () => events,
    sampleAt: () => snapshot.at,
    work: (id) => agentWork.current(id),
    figure: focusPortrait.show, requestSend,
    onTarget(_id, tools) {
      agentPane.follow(null, null, false);
      if (!tools.contains(agentPane.section)) tools.append(agentPane.section);
      syncAgentWork();
    },
    onExit() {
      focusPortrait.dispose();
      agentPane.follow(null, null, false);
      render('focus-agent');
    },
  });
  ui.append(focus.dialog);
  terminalAccess?.watchDialog(focus.dialog);
  const commands = requestCommands && submitCommands ? createWorkList({
    read: requestCommands, submit: submitCommands, readAsks: requestAsks,
    open: () => {
      if (view !== 'urgent') open('urgent');
      else restoreFocus('drawer-heading');
    },
    onQuestions: () => updateQuestionLink(drawer?.querySelector('.map-questions-wait-slot'), agents.get(selected)),
  }) : null;
  if (commands?.questions) {
    commands.questions.entry.prepend(icon('alert'));
    focusKeys.set(commands.questions.entry, 'urgent');
    ui.append(commands.questions.dialog);
    terminalAccess?.watchDialog(commands.questions.dialog);
  }
  focusKeys.set(agentPane.resume, 'live-button');
  focusKeys.set(agentPane.hide, 'hide-screen');
  focusKeys.set(agentPane.screen, 'live-screen');
  focusKeys.set(agentPane.privateButton, 'private-screen');
  const sampledAt = () => Date.parse(snapshot?.at ?? '');
  const homeView = () => selected ? 'agent' : teamId ? 'team' : null;
  const dashboardKnown = () => receivedAt !== undefined && hasTeamData(snapshot);
  const readingState = () => snapshot.problems.some(isReadingStateProblem);
  const attentionKnown = () => dashboardKnown() && !readingState();

  function button(key, className, label, activate, ...parts) {
    const element = node('button', className);
    element.type = 'button';
    if (label) labelButton(element, label);
    element.append(...parts);
    element.addEventListener('click', activate);
    focusKeys.set(element, key);
    return element;
  }

  const needPill = commands?.questions ? null : node('span', 'pill');
  const need = commands?.questions?.entry ?? button('urgent', 'card', null, visitNeed,
    icon('alert'), node('span', 'word', 'What needs me'), needPill);
  const navigation = { root: ui, container: top, brand: brandSlot, attention: need };
  const mailPill = node('span', 'pill');
  const mail = button('mail', 'card', null, () => open('mail'), icon('mail'), mailPill);
  if (!sharedNavigation) controls.append(button('find', 'card', 'Find teams and agents', () => open('find'), icon('search')), need, mail);
  const canAct = (act) => Boolean(mapActs?.canAct(act));
  const newTeam = button('new-team', 'card', 'New team', () => openNewTeam({
    requestOptions: requestTeamOptions, act: mapActs.act, project: teams.get(teamId)?.project.id ?? '',
    teamNames: (id) => snapshot.projects.find((project) => project.id === id)?.teams.map((team) => team.name) ?? [],
  }), icon('plus'), node('span', 'word', 'New team'));
  newTeam.hidden = !canAct('team-found');
  controls.append(newTeam);
  const alertsButton = button('alerts', 'alerts-entry', null, () => open('urgent'));
  const activityText = document.createTextNode('Activity');
  const activity = button('history', 'card', 'Activity', () => open('history'), icon('history'), activityText);
  foot.append(activity);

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

  const liveActivity = createLiveActivity({
    eventButton: (event) => eventLine(event, 'log', 'history'),
    selectAgent: (id, event) => flyAgent(id, 'drawer-heading', event),
  });
  const eventData = (event) => motionEvent(event, (id) => agents.get(id));

  function syncAgentWork() {
    const target = focus.target ?? (view === 'agent' ? selected : null);
    const agentId = agents.has(target) ? target : null;
    const active = pageActive && !document.hidden;
    agentWork.follow(agentId, active);
    const info = agentId ? agents.get(agentId) : null;
    const receiver = info ? messageReceiver(info) : null;
    sendBoxes.follow(receiver);
    agentPane.follow(info ? {
      id: agentId, project: info.project.id, team: info.team.name, role: info.agent.role,
    } : null, receiver, active, { focus: Boolean(focus.target) });
  }

  function hidePage() {
    pageActive = false;
    syncAgentWork();
  }

  function showPage() {
    pageActive = true;
    syncAgentWork();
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

  function flyAgent(id, focus = 'drawer-heading', event) {
    const info = agents.get(id);
    if (!info) return;
    selected = id;
    teamId = info.team.id;
    view = 'agent';
    go({ agent: id });
    render(focus);
    if (event?.isTrusted) agentPane.chooseScreen(id);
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
    render(closing ? drawerOpener(target) : target === 'find' ? 'search' : 'drawer-heading');
  }

  function drawerOpener(view) {
    if (view === 'urgent' && commands?.questions) return 'alerts';
    return view === 'event' ? 'history' : view;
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
    if (previous === 'event' && eventOrigin) {
      view = eventOrigin.view ?? homeView();
      render(eventOrigin.key);
      return;
    }
    view = homeView();
    render(drawerOpener(previous));
  }

  function visitNeed() {
    if (commands || !needs.length) {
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
    const engineState = activitySignals.activity(agent, snapshot.at);
    const state = agentWorkSignal(agent, snapshot.at, engineState);
    const attention = activitySignals.attention?.(agent) ?? engineState;
    return { ...state, signal: attentionStates.has(attention) ? attention : state.signal };
  }

  function roster(agent) {
    const { signal, label } = agentSignal(agent);
    const task = sortTasks(agent.tasks)[0];
    const element = row('agent:' + agent.id, agent.role, task?.title || (agent.kind === 'lead' ? 'Team lead' : 'No open task'),
      (event) => flyAgent(agent.id, 'drawer-heading', event), label, signal);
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
    if (hire || parcelLine) {
      const actions = div('team-actions');
      if (hire) actions.append(button('add-agent', 'add-agent', null, () => hire.open(project.id, team.name), 'Add agent'));
      if (parcelLine) actions.append(parcelLine.entry({ team: team.id, name: team.name }, 'Task board'));
      drawer.insertBefore(actions, list);
    }
    if (canAct('team-end') && team.name !== 'cto' && (totals.running || !totals.known)) {
      list.append(button('end-team', 'row', null, () => openEndTeam({
        act: mapActs.act, project: project.id, projectName: known(project.name), team: team.name, totals,
      }), div('copy', 'End team…')));
    }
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

  function workRow(step, text = div('task', step.text)) {
    const row = div('work-step');
    const mark = icon(stepIcons.get(step.kind));
    mark.classList.add('bay-work-icon');
    const copy = div('work-copy');
    const time = node('time', 'sub', ageText(timeSince(step.at)));
    time.dateTime = new Date(step.at).toISOString();
    copy.append(text, time);
    if (step.result) copy.append(div('sub', step.result === 'passed' ? 'Tests passed' : 'Tests failed'));
    row.append(mark, copy);
    return row;
  }

  function producedBody(produced) {
    const result = section('Produced on this task');
    const fileCount = produced?.files_count;
    result.append(div('task', Number.isInteger(fileCount) && fileCount >= 0 ?
      fileCount + (fileCount === 1 ? ' file touched' : ' files touched') : 'Files touched not known'));
    if (produced?.uncommitted_only) result.append(div('sub', 'Uncommitted files only'));
    else {
      const files = Array.isArray(produced?.files) ? produced.files.filter((name) => typeof name === 'string').slice(0, 20) : [];
      if (files.length) result.append(div('sub', files.join(', ')));
      const commits = produced?.commits_ahead;
      result.append(div('sub', Number.isInteger(commits) && commits >= 0 ? count(commits, 'commit') + ' ahead' : 'Commits ahead not known'));
    }
    const test = produced?.last_test;
    if (test?.result === 'passed' || test?.result === 'failed') {
      const outcome = test.result === 'passed' ? 'Last test passed' : 'Last test failed';
      result.append(div('sub', outcome + ' · ' + ageText(timeSince(test.at))));
    } else result.append(div('sub', 'No test result known'));
    return result;
  }

  function mailBody(label, message) {
    if (!message) return section(label, 'No message known');
    const block = section(label);
    appendMail(block, message);
    return block;
  }

  function appendMail(block, message) {
    const entry = eventData({ from: message.who, title: message.title, what: message.what, at: message.at });
    const metadata = [entry.from, entry.what !== 'message' ? entry.what : '', ageText(timeSince(message.at))];
    block.append(div('task', entry.title), div('sub', metadata.filter(Boolean).join(' · ')));
  }

  function leadOpenWork(open, list) {
    const mail = section('Open mail', Number.isInteger(open?.mail) && open.mail >= 0 ?
      count(open.mail, 'message') : UNKNOWN);
    const mailItems = Array.isArray(open?.mail_items) ? open.mail_items.filter(Boolean).slice(0, 3) : [];
    for (const item of mailItems) appendMail(mail, item);
    const asks = section('Open asks', Number.isInteger(open?.asks) && open.asks >= 0 ?
      count(open.asks, 'ask') : UNKNOWN);
    const askItems = Array.isArray(open?.ask_items) ? open.ask_items.filter(Boolean).slice(0, 3) : [];
    for (const item of askItems) {
      const entry = eventData({ from: item.who, title: item.title, at: item.at });
      const direction = item.direction === 'asked' ? 'Asked of this agent' : '';
      const metadata = [direction, entry.from, ageText(timeSince(item.at))];
      asks.append(div('task', entry.title), div('sub', metadata.filter(Boolean).join(' · ')));
    }
    list.append(mail, asks);
  }

  function metricsBody(agent, expanded) {
    const details = node('details', 'agent-metrics');
    details.classList.add('bay-section');
    details.open = expanded;
    const summary = node('summary', 'kicker', 'Context, CPU, memory and branch');
    focusKeys.set(summary, 'agent-metrics');
    details.append(summary);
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
    details.append(usage, section('Branch', known(agent.branch)));
    return details;
  }

  function updateQuestionLink(slot, info) {
    if (!slot || !info) return;
    const link = commands?.questions?.waitingLink(info.project.id, info.team.id, info.agent.role);
    if (slot.firstElementChild?.dataset.questionKey !== link?.dataset.questionKey) {
      if (link) focusKeys.set(link, 'waiting-answer');
      slot.replaceChildren(...(link ? [link] : []));
    }
    slot.hidden = !link;
  }

  function currentAgentStep(agent, answer) {
    return workStep(answer && Object.hasOwn(answer, 'doing') ? answer.doing : agent.doing);
  }

  function currentStepLink(step, waiting = false) {
    const link = node('a', waiting ? 'task bay-agent-waiting' : 'task', step.text);
    link.classList.add('bay-agent-step-link');
    if (waiting && step.text === 'Waiting for an answer') link.classList.add('bay-agent-waiting-generic');
    link.href = '#' + headingId + '-step';
    focusKeys.set(link, 'agent-step-link');
    link.addEventListener('click', (event) => {
      event.preventDefault();
      showFullStep = true;
      refreshAgentDrawer();
      drawer?.querySelector('.bay-current-step-record')?.focus();
    });
    return link;
  }

  function agentNow(info, detailsButton, activity) {
    const { agent } = info;
    const { signal, label } = agentSignal(agent);
    const current = agentWork.current(agent.id);
    const answer = current?.answer;
    const doing = div('work-now');
    doing.append(div('kicker', 'Doing now'));
    const currentStep = currentAgentStep(agent, answer);
    const answerWait = currentStep && isAnswerWait(currentStep);
    const step = answerWait ? null : currentStep;
    let state = label;
    if (step?.kind === 'finished') {
      const elapsed = (sampledAt() - Date.parse(agent.wrote_at ?? '')) / 1000;
      state = Number.isFinite(elapsed) && elapsed >= 0 ? 'Last wrote ' + ageText(elapsed) : 'Last write not known';
    } else if (signal) {
      doing.dataset.activity = signal;
      activity.dataset.activity = signal;
    }
    if (step) doing.append(workRow(step, currentStepLink(step)));
    else if (answerWait) doing.append(currentStepLink(currentStep, true));
    else doing.append(div('task', 'No step known'));
    const repeatsProcessState = agent.state !== 'running' && step?.kind !== 'finished';
    activity.append(div(repeatsProcessState ? 'state bay-agent-fact-inactive' : 'state', state));
    if (current?.failed) {
      const note = answer ? 'Work details unavailable · last updated ' + ageText(timeSince(answer.at)) : 'Work details unavailable';
      activity.append(div('sub', note));
    }
    doing.append(detailsButton);
    return doing;
  }

  function agentAlerts(info) {
    const { agent } = info;
    const alerts = div('agent-summary-alerts');
    if (agent.state !== 'running') {
      alerts.append(node('span', 'agent-compact-state', agent.state ? stateLabel(agent.state) : PROCESS_UNKNOWN));
    }
    if (agent.approval) {
      const approval = node('span', 'agent-approval', 'Permission needed');
      approval.append(node('span', 'agent-approval-when', ' · requested ' + ageText(timeSince(agent.approval.since))));
      alerts.append(approval);
    }
    if (commands?.questions) {
      const question = div();
      question.classList.add('map-questions-wait-slot');
      updateQuestionLink(question, info);
      alerts.append(question);
    }
    return alerts;
  }

  function setAgentDetails(summary, expanded) {
    const toggle = summary.querySelector('.bay-agent-summary-details');
    const details = summary.querySelector('.bay-agent-summary-extra');
    agentDetailsExpanded = expanded;
    summary.toggleAttribute('data-expanded', expanded);
    toggle.setAttribute('aria-expanded', String(expanded));
    toggle.textContent = expanded ? 'Less' : 'Details';
    if (expanded) details.tabIndex = 0;
    else details.removeAttribute('tabindex');
  }

  function agentSummary(info) {
    const { agent, team } = info;
    const summary = div('agent-summary');
    const details = div('agent-summary-extra');
    details.id = headingId + '-agent-details';
    details.setAttribute('role', 'region');
    details.setAttribute('aria-label', 'Agent details');
    focusKeys.set(details, 'agent-summary-extra');
    const detailsButton = button('agent-summary-details', 'agent-summary-details', 'Agent details',
      () => setAgentDetails(summary, !agentDetailsExpanded));
    detailsButton.setAttribute('aria-controls', details.id);
    const task = currentTask(agent.tasks);
    if (task) {
      const line = div('agent-summary-task');
      const title = node('a', 'agent-summary-title', task.title?.trim() ? task.title : 'Task title not known');
      title.href = '#' + headingId + '-task';
      title.title = title.textContent;
      focusKeys.set(title, 'agent-summary-task');
      title.addEventListener('click', (event) => {
        event.preventDefault();
        drawer?.querySelector('.bay-current-task-record')?.focus();
      });
      line.append(title);
      const tags = div('agent-summary-tags');
      if (task.id) tags.append(node('small', '', task.id));
      if (task.status && task.status !== 'in_progress') tags.append(node('small', '', stateLabel(task.status)));
      if (agent.tasks.length > 1) tags.append(node('small', '', '+' + (agent.tasks.length - 1) + ' more'));
      if (tags.childElementCount) line.append(tags);
      summary.append(line);
    } else {
      const knownTaskList = Number.isInteger(team.counts?.open);
      summary.append(div('agent-summary-empty', knownTaskList ? 'No task on record' : 'Tasks not known'));
    }
    const metadata = div('agent-summary-metadata');
    if (typeof agent.about === 'string' && agent.about.trim()) metadata.append(node('p', 'agent-summary-about', agent.about));
    const facts = div('agent-summary-facts');
    if (typeof agent.model === 'string' && agent.model.trim()) facts.append(node('span', '', agent.model));
    if (agent.state) {
      facts.append(node('span', agent.state === 'running' ? '' : 'agent-fact-inactive', stateLabel(agent.state)));
    }
    const created = Date.parse(agent.created_at ?? '');
    if (Number.isFinite(created)) {
      const since = node('time', '', 'Agent created ' + ageText(timeSince(agent.created_at)));
      since.dateTime = agent.created_at;
      since.title = new Date(created).toLocaleString();
      facts.append(since);
    }
    if (agent.kind === 'lead') {
      facts.append(node('span', '', 'Team lead'));
    } else if (agent.kind === 'worker' && team.lead_role) {
      facts.append(node('span', '', 'Team lead ' + team.lead_role));
    }
    if (facts.childElementCount) metadata.append(facts);
    const activity = div('agent-summary-activity-details');
    details.append(metadata, activity);
    if (parcelLine) details.append(parcelLine.entry({ team: team.id, agent: agent.id,
      name: team.name + ' / ' + agent.role }, 'Task board'));
    summary.append(agentNow(info, detailsButton, activity), agentAlerts(info), details);
    setAgentDetails(summary, agentDetailsExpanded);
    return summary;
  }

  function agentRecord({ agent }, list, expandedMetrics) {
    const answer = agentWork.current(agent.id)?.answer;
    const currentStep = showFullStep && currentAgentStep(agent, answer);
    if (currentStep) {
      const block = section('Current step', currentStep.text);
      block.id = headingId + '-step';
      block.classList.add('bay-current-step-record');
      block.tabIndex = -1;
      focusKeys.set(block, 'agent-current-step-record');
      list.append(block);
    }
    if (answer) {
      const history = section('Last 5 steps');
      const steps = workHistory(answer.steps).filter((step) => !isAnswerWait(step));
      if (steps.length) for (const previous of steps) history.append(workRow(previous));
      else history.append(div('task', 'No earlier steps known'));
      list.append(history, producedBody(answer.produced), mailBody('Last message sent', answer.sent),
        mailBody('Last message received', answer.received));
    } else if (!agentWork.current(agent.id)?.failed) {
      list.append(div('section', 'Reading work details…'));
    }

    const primary = currentTask(agent.tasks);
    const fullTitle = answer?.open?.current_task_title;
    for (const task of sortTasks(agent.tasks)) {
      const heading = stateLabel(task.status);
      const taskId = typeof task.id === 'string' ? task.id.trim() : '';
      const matchingTitle = task === primary && task.title_truncated && fullTitle?.id === task.id &&
        typeof fullTitle?.title === 'string' && fullTitle.title.startsWith(task.title);
      const block = section(taskId ? heading + ' · ' + taskId : heading, matchingTitle ? fullTitle.title : task.title);
      if (task === primary) {
        block.id = headingId + '-task';
        block.classList.add('bay-current-task-record');
        block.tabIndex = -1;
        focusKeys.set(block, 'agent-current-task-record');
      }
      if (task.status === 'blocked') block.firstChild.classList.add('bay-bad');
      const age = ageText(timeSince(task.since, sampledAt()));
      const taskClass = typeof task.class === 'string' ? task.class.trim() : '';
      block.append(div('sub', taskClass ? stateLabel(taskClass) + ' · ' + age : age));
      if (task.status === 'blocked') commands?.addTaskAction(block, agent.id, task.id);
      list.append(block);
    }
    if (!agent.tasks.length && agent.kind === 'lead' && answer && Object.hasOwn(answer, 'open')) {
      leadOpenWork(answer.open, list);
    }
    list.append(metricsBody(agent, expandedMetrics));
  }

  function renderDirectory(list) {
    list.replaceChildren();
    const filtered = Boolean(query.trim());
    for (const { project, team, running, stopped, notKnown } of groupDirectory(snapshot.projects, query)) {
      const status = team.state == null ? PROCESS_UNKNOWN : team.state === 'stopped' ? 'Parked' :
        processTotals(team.agents).running + ' running';
      list.append(row('team:' + team.id, team.name, projectName(project), () => flyTeam(team.id), status));
      if (filtered) for (const agent of [...running, ...notKnown, ...stopped]) list.append(roster(agent));
    }
    const term = query.trim().toLowerCase();
    const signals = visibleSignals().filter(({ title }) => title.toLowerCase().includes(term));
    if (signals.length) {
      const links = section('Map signals');
      for (const signal of signals) links.append(row('signal-' + signal.id, signal.title, '', () => inspectSignal(signal)));
      list.append(links);
    }
    if (!list.childElementCount) list.append(section(dashboardKnown() ? 'No matching teams or agents' : 'Teams not known yet'));
    for (const issue of snapshot.problems.filter((problem) => !isReadingStateProblem(problem))) {
      list.append(section('Data issue', issue.what));
    }
    const github = githubDirectory(snapshot, query);
    if (github) list.append(trackGithubLinks(github));
  }

  function trackGithubLinks(section) {
    for (const link of section.querySelectorAll('[data-github-link]')) {
      focusKeys.set(link, 'github:' + link.dataset.githubLink);
    }
    return section;
  }

  function agentGithubSection(agent) {
    const prs = agentPullRequests(snapshot, agent.id);
    return prs.length ? trackGithubLinks(githubAgentCard(snapshot.github, prs)) : null;
  }

  function inspectEvent(event, origin = null) {
    if (!event) return;
    inspectedEvent = event;
    eventOrigin = origin;
    view = 'event';
    render(origin ? 'drawer-heading' : undefined);
  }

  function inspectSignal(signal) {
    inspectedSignal = signal;
    view = 'signal';
    render('drawer-heading');
  }

  function hasCurrentData() {
    return connection === 'live' && agentConnection === 'live' && freshness.isCurrent();
  }

  function refreshSignalActivity() {
    if (view !== 'signal' || !signalBody) return;
    const animal = inspectedSignal.id;
    const rest = matchMedia('(prefers-reduced-motion: reduce)').matches ? 'The ' + animal + ' rests with reduced motion.' :
      !hasCurrentData() ? 'The ' + animal + ' rests until the map is current.' : '';
    const activity = rest ? null : getAnimalActivity(animal);
    const team = teams.get(activity?.team)?.team;
    const event = activity?.id && events.find((entry) =>
      (entry.task === activity.id || entry.ref === activity.id) && (entry.subject || entry.title) === activity.subject &&
      [entry.from, entry.to].some((id) => agents.get(id)?.team.id === activity.team));
    const question = activity?.id && commands?.questions && snapshot.trouble.some((item) =>
      item.kind === 'human_ask' && item.id === activity.id && item.team === activity.team);
    const state = JSON.stringify([animal, rest, activity, team?.name, event?.key, Boolean(question)]);
    if (state === signalState) return;
    signalState = state;

    if (!activity) {
      signalBody.replaceChildren(div('task', rest || 'Nothing right now.'));
      return;
    }
    const details = [activity.id, activity.subject].filter(Boolean).join(' · ');
    const text = [team?.name ?? activity.team, details].filter(Boolean);
    signalBody.replaceChildren(...text.map((line, index) => div(index ? 'sub' : 'task', line)));
    if (question) signalBody.append(row('signal-activity', 'Open questions', '', () => commands.questions.entry.click()));
    else if (event) signalBody.append(row('signal-activity', 'View activity', '', () =>
      locateEvent(event, { key: 'signal-activity', view: 'signal' })));
    else if (team) signalBody.append(row('signal-activity', 'Open team', '', () => flyTeam(team.id)));
  }

  function eventBody(event, list) {
    if (event.kind === 'git_commit' || event.kind === 'git_push') {
      list.append(section('What', event.subject), section('When', eventData(event).full),
        section('Source', 'Local Git branch history'));
      return;
    }
    if (event.kind === 'github_pr') {
      list.append(trackGithubLinks(githubEventDetails(event, snapshot)));
      return;
    }
    const entry = eventData(event);
    if (entry.from) list.append(section('From', entry.from));
    if (entry.to) list.append(section('To', entry.to));
    list.append(section('When', entry.full), section('What', entry.what), section('Title', entry.title),
      section('Task', entry.task ?? 'No linked task'));
  }

  function locateEvent(event, origin) {
    if (onLocateEvent) onLocateEvent(event);
    else {
      const endpoint = [event.to, event.from].find((id) => id === 'human' || agents.has(id));
      if (endpoint) go(endpoint === 'human' ? { human: true } : { agent: endpoint });
    }
    inspectEvent(event, origin);
  }

  function eventLine(event, source, previousView = null) {
    const entry = eventData(event);
    const clock = previousView === 'history' ? [] : [node('span', 'event-time', entry.clock)];
    const key = source + ':' + event.key;
    let line;
    if (event.kind === 'github_pr') {
      const { heading, detail } = githubEventLines(event, snapshot);
      const copy = source === 'strip' ? node('span', 'event-title', heading + ' · ' + detail) : githubEventCopy(event, snapshot);
      line = button(key, 'event-line', null, () => inspectEvent(event, { key, view: previousView }),
        ...clock, copy);
      line.classList.add('bay-github-event');
    } else if (event.kind === 'git_commit' || event.kind === 'git_push') {
      const owner = agents.get(event.agent)?.agent.role;
      line = button(key, 'event-line', null, () => inspectEvent(event, { key, view: previousView }),
        ...clock, node('span', 'event-title', [owner, event.subject].filter(Boolean).join(' · ')));
    } else {
      const word = entry.what === 'message' ? '' : entry.what;
      const separator = entry.action ? (entry.showTitle ? ': ' : '') :
        (entry.route ? ' · ' : '') + (word ? word + ' · ' : '');
      line = button(key, 'event-line', null, () => locateEvent(event, { key, view: previousView }),
        ...clock,
        node('span', 'event-route', entry.route),
        node('span', 'event-what', separator),
        node('span', 'event-title', entry.showTitle ? entry.title : ''));
    }
    if (source === 'strip' && highlightedEvents.has(event.key)) line.classList.add('bay-event-new');
    return line;
  }

  function addLogEvents(incoming, highlight = false) {
    if (!incoming?.length) return;
    if (highlight) {
      const knownKeys = new Set(events.map(({ key }) => key));
      const freshKeys = incoming.filter(({ key }) => !knownKeys.has(key)).map(({ key }) => key);
      if (freshKeys.length) {
        highlightedEvents = new Set(freshKeys);
        clearTimeout(highlightTimer);
        highlightTimer = setTimeout(() => {
          highlightedEvents.clear();
          for (const line of strip.querySelectorAll('.bay-event-new')) line.classList.remove('bay-event-new');
        }, highlightDuration);
      }
    }
    events = mergeEvents(events, incoming, MOTION_EVENT_LIMIT);
  }

  function mailCount() {
    const messages = needs.find(({ target }) => target.human);
    return messages ? messages.item.count : attentionKnown() ? 0 : null;
  }

  // Keep the agent tools mounted so text input, focus and the terminal stream survive a redraw.
  function redrawAroundTools(info, tools, expandedMetrics) {
    const previous = drawer.querySelector('.bay-agent-summary');
    const summary = agentSummary(info);
    if (!previous.isEqualNode(summary)) {
      const scroll = previous.querySelector('.bay-agent-summary-extra').scrollTop;
      previous.replaceWith(summary);
      summary.querySelector('.bay-agent-summary-extra').scrollTop = scroll;
    }
    const below = div();
    agentRecord(info, below, expandedMetrics);
    for (const child of [...tools[0].parentElement.children]) if (!tools.includes(child)) child.remove();
    const github = agentGithubSection(info.agent);
    if (github) tools[0].before(github);
    tools.at(-1).after(...below.childNodes);
  }

  function drawerScroller() {
    return drawer?.classList.contains('bay-agent-drawer') && getComputedStyle(drawer).overflowY === 'auto' ?
      drawer : drawer?.querySelector('.bay-scroll');
  }

  function displayDrawer() {
    const team = teams.get(teamId);
    const agent = agents.get(selected);
    const names = {
      team: [projectName(team?.project), team?.team.name], agent: [agent?.team.name, agent?.agent.role],
      find: ['Teams & agents', 'Directory'],
      urgent: commands?.questions ? ['', 'Approvals and alerts'] : commands ? ['', 'What needs me'] : ['Needs you', 'Attention'],
      mail: ['You', 'Unread mail'], history: ['Recent events', 'Activity'], event: ['Recent events', 'Event details'],
      signal: ['Map signal', inspectedSignal?.title], human: ['', 'You'],
    };
    const info = names[view];
    const sameView = shown === view && (view !== 'agent' || shownAgent === selected);
    if (sameView && view === 'history' && drawer?.contains(liveActivity.panel)) return;
    if (sameView && view === 'signal' && drawer?.dataset.signal === inspectedSignal?.id) {
      refreshSignalActivity();
      return;
    }
    // The work list updates its content itself. Detaching its drawer would also end text composition.
    if (sameView && view === 'urgent' && commands && drawer) return;
    const scroller = sameView ? drawerScroller() : null;
    const previousScroll = scroller?.scrollTop ?? 0;
    const expandedMetrics = sameView && Boolean(drawer?.querySelector('.bay-agent-metrics')?.open);
    const tools = [agentPane.section, sendBoxes.section, sendBoxes.ping].filter(Boolean);
    if (sameView && agent && tools.length && tools.every((tool) => drawer?.contains(tool))) {
      redrawAroundTools(agent, tools, expandedMetrics);
      scroller.scrollTop = previousScroll;
      chat?.revealComposer();
      return;
    }
    commands?.beforeDrawer();
    drawer?.remove();
    if (!sameView) {
      agentDetailsExpanded = false;
      showFullStep = false;
    }
    shown = view;
    shownAgent = view === 'agent' ? selected : null;
    if (!info?.[1]) {
      drawer = null;
      commands?.afterDrawer(false);
      return;
    }

    drawer = div('drawer');
    drawer.classList.add('bay-card');
    drawer.classList.toggle('bay-agent-drawer', view === 'agent');
    drawer.setAttribute('role', 'region');
    drawer.setAttribute('aria-labelledby', headingId);
    const title = div('heading');
    const text = div();
    const list = div('scroll');
    const heading = node('h2', '', info[1]);
    heading.id = headingId;
    heading.tabIndex = -1;
    focusKeys.set(heading, 'drawer-heading');
    if (info[0]) text.append(div('kicker', info[0]));
    text.append(heading);
    const back = view === 'agent';
    title.append(text, button('drawer-close', '', back ? 'Back to team' : 'Close', closeDrawer, icon(back ? 'back' : 'close')));
    drawer.append(title);
    if (view === 'agent') {
      const entry = button('focus-agent', 'focus-entry', 'Focus', (event) => {
        focus.open(agent.agent.id, event.currentTarget);
      }, 'Focus');
      entry.classList.add('wm-focus-entry');
      title.insertBefore(entry, title.lastElementChild);
      drawer.append(agentSummary(agent));
    }
    drawer.append(list);

    if (view === 'team') teamBody(team, list);
    if (view === 'agent') {
      const github = agentGithubSection(agent.agent);
      if (github) list.append(github);
      list.append(...tools);
      agentRecord(agent, list, expandedMetrics);
    }
    if (view === 'event') eventBody(inspectedEvent, list);
    if (view === 'signal') {
      drawer.dataset.signal = inspectedSignal.id;
      const current = section('Right now');
      signalBody = div('signal-current');
      signalBody.setAttribute('aria-live', 'polite');
      signalState = undefined;
      current.append(signalBody);
      list.append(section('What it means', inspectedSignal.caption), current);
      refreshSignalActivity();
    }
    if (view === 'human') list.append(section('Map operator', 'Your inbox and the things that need your attention are in the top bar.'));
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
    if (view === 'urgent' && commands) commands.mount(list);
    else if (view === 'urgent') {
      for (const [index, item] of snapshot.trouble.entries()) {
        if (item.kind === 'human_mail' || item.kind === 'github_pr' || !Object.hasOwn(TROUBLE_TYPES, item.kind)) continue;
        const targetName = teams.get(item.team)?.team.name || agents.get(item.agent)?.agent.role;
        const label = TROUBLE_TYPES[item.kind].label;
        if (agents.has(item.agent)) list.append(row('need:' + index, label, item.text,
          (event) => flyAgent(item.agent, 'drawer-heading', event), targetName));
        else if (teams.has(item.team)) list.append(row('need:' + index, label, item.text, () => flyTeam(item.team), targetName));
        else list.append(section(label, item.text || 'Target ' + UNKNOWN));
      }
      if (snapshot.github?.on) {
        for (const item of snapshot.trouble.filter(({ kind }) => kind === 'github_pr')) {
          list.append(trackGithubLinks(githubAlertRow(item, snapshot)));
        }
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
    if (view === 'history') {
      if (parcelActivity) list.append(parcelActivity.root);
      const log = div('event-log');
      log.append(liveActivity.panel);
      list.append(log);
    }
    if (view === 'mail') {
      const items = events.filter((event) => event.kind === 'message' && event.to === 'human');
      if (!items.length) list.append(section('No recent activity'));
      const log = div('event-log');
      log.setAttribute('role', 'group');
      log.setAttribute('aria-label', 'Recent mail');
      for (const event of items) {
        log.append(eventLine(event, 'log', view));
      }
      if (items.length) list.append(log);
    }
    ui.append(drawer);
    if (view === 'history') liveActivity.render();
    if (previousScroll) drawerScroller().scrollTop = previousScroll;
    commands?.afterDrawer(view === 'urgent');
  }

  function updateStatusLine() {
    if (!statusLine) return;
    const issues = snapshot.problems.filter((issue) => !isReadingStateProblem(issue)).length;
    const notes = [messageConnectionText(connection), freshness.text({ label: 'Agents ', staleAfter: AGENT_DATA_OLD_AFTER })];
    if (agentConnection === 'lost') notes.push('Agent refresh unavailable');
    if (issues) notes.push(count(issues, 'data issue'));
    const text = notes.join(' · ');
    if (statusLine.textContent !== text) statusLine.textContent = text;
    updateGithubAges(ui);
    liveActivity.updateAge();
    refreshSignalActivity();
  }

  function restoreFocus(key, selection) {
    if (!key) return;
    const replacement = [...ui.querySelectorAll('button, a, input, h2, summary, pre, [tabindex]')]
      .find((element) => focusKeys.get(element) === key);
    const fallback = drawer?.querySelector('h2') ?? controls.querySelector('button');
    const visible = replacement?.getClientRects().length ? replacement : fallback;
    if (visible) visible.focus({ preventScroll: true });
    else navigation.focusSearch?.();
    if (selection && replacement?.type === 'search') replacement.setSelectionRange(...selection);
  }

  function refreshAgentDrawer() {
    syncAgentWork();
    if (focus.target) return focus.render();
    const focused = document.activeElement;
    const key = drawer?.contains(focused) ? focusKeys.get(focused) : null;
    displayDrawer();
    restoreFocus(key);
  }

  function render(preferredFocus) {
    syncAgentWork();
    if (focus.target) return focus.render();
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
      statusLine.title = sharedNavigation ? 'Data issues are listed in Search' : 'Data issues are listed in the directory';
    }
    updateStatusLine();
    summary.append(node('strong', '', 'Wolfmux'), node('span', '', caption), statusLine);
    if (SHOW_CAST_NOTICE) summary.append(node('span', 'cast-notice', 'New figures are being made. These are the old ones.'));
    const brand = button('home', 'brand', 'Whole machine', home, icon('wolf'), summary);
    brand.classList.add('bay-card');
    brandSlot.replaceChildren(brand);

    const unread = mailCount();
    if (needPill) {
      const number = workCount(snapshot);
      const knownUrgency = number > 0 || attentionKnown();
      labelButton(need, 'What needs me ' + (knownUrgency ? number : 'not known yet'));
      needPill.textContent = knownUrgency ? number : '—';
      need.classList.toggle('bay-urgent', number > 0);
    }
    const alerts = commands?.questions ? alertCount(snapshot) : 0;
    if (alerts) {
      const alertLabel = 'Approvals and alerts (' + alerts + ')';
      labelButton(alertsButton, alertLabel);
      if (alertsButton.textContent !== alertLabel) alertsButton.textContent = alertLabel;
      if (!alertsButton.parentElement) alertsSlot.append(alertsButton);
    } else alertsButton.remove();
    const mailLabel = Number.isFinite(unread) ? count(unread, 'message') + ' for you' : 'Messages for you ' + UNKNOWN;
    labelButton(mail, mailLabel);
    mailPill.textContent = unread ?? '—';
    if (sharedNavigation) messages?.setUnread(unread);
    labelButton(activity, overflow ? 'Activity, ' + overflow + ' without couriers' : 'Activity');
    activityText.data = overflow ? 'Activity +' + overflow : 'Activity';
    if (zoomLevel === 'machine') {
      const latest = events.slice(0, stripSize);
      strip.replaceChildren(...(latest.length ? latest.map((event) => eventLine(event, 'strip')) :
        [node('span', 'event-title', 'No recent activity')]));
      if (!strip.parentElement) foot.append(strip);
    } else strip.remove();
    displayDrawer();

    restoreFocus(preferredFocus ?? before, position);
  }

  ui.addEventListener('keydown', (event) => {
    if (event.key === 'Escape' && drawer) {
      event.stopPropagation();
      closeDrawer();
    }
  });
  ui.addEventListener('map-terminal-input', (event) => {
    if (!agentDetailsExpanded || !drawer?.contains(event.target) ||
        !matchMedia('(max-height:500px) and (orientation:landscape)').matches) return;
    const summary = drawer.querySelector('.bay-agent-summary');
    if (summary) setAgentDetails(summary, false);
  });
  document.addEventListener('visibilitychange', syncAgentWork);
  window.addEventListener('pagehide', hidePage);
  window.addEventListener('pageshow', showPage);
  window.addEventListener('focus', syncTerminalFocus);
  window.addEventListener('blur', syncTerminalFocus);
  zoom.append(button('zoom-out', '', 'Zoom out', () => onZoom?.(-1), icon('minus')),
    button('zoom-home', '', 'Whole machine', home, icon('fit')),
    button('zoom-in', '', 'Zoom in', () => onZoom?.(1), icon('plus')));
  render();

  return {
    navigation,
    showRecentMail() { if (view !== 'mail') open('mail'); },
    jumpFromSearch(target, event) {
      if (target.agent) flyAgent(target.agent, 'drawer-heading', event);
      else if (target.team) flyTeam(target.team);
      else if (target.signal) inspectSignal(target.signal);
    },
    hasUnsentText: () => Boolean(focus.hasUnsentText() || chat?.hasUnsentText() || sendBoxes.hasUnsentText() || commands?.hasUnsentText()),
    showParcelQuestion: (trigger, key) => commands?.questions.show(trigger, key),
    parcelRequests: () => commands?.parcelRequests(),
    showParcelAlerts: () => { if (view !== 'urgent') open('urgent'); },
    showParcelActivity: () => { if (view !== 'history') open('history'); },
    addParcelEvents: (events) => parcelActivity?.add(events),
    setSnapshot(value) {
      snapshot = value;
      const eventsId = value.github?.events_id;
      if (!value.github?.on || (eventsId !== undefined && eventsId !== githubEventsId)) {
        for (const event of events) if (event.kind === 'github_pr') highlightedEvents.delete(event.key);
        events = events.filter(({ kind }) => kind !== 'github_pr');
        if (view === 'event' && inspectedEvent?.kind === 'github_pr') {
          inspectedEvent = null;
          view = 'history';
        }
      }
      if (eventsId !== undefined) githubEventsId = eventsId;
      receivedAt = Date.now();
      freshness.observe(value);
      teams = new Map();
      agents = focusAgents(value);
      for (const project of value.projects) {
        for (const team of project.teams) {
          teams.set(team.id, { project, team });
        }
      }
      needs = attentionTargets(value.trouble);
      commands?.snapshot(value);
      addLogEvents(value.recent_events?.filter(({ kind }) => kind !== 'github_pr' || value.github?.on));
      liveActivity.setItems(snapshot, mergeEvents(events, snapshot.activity_events ?? [], 100));
      newTeam.hidden = !canAct('team-found');
      render();
    },
    setQuestionsActive(active) {
      commands?.questions?.setActive(active);
    },
    addEvents(incoming, { highlight = true, githubEventsId: responseId } = {}) {
      incoming = filterGithubEventBatch(incoming, snapshot.github?.on, githubEventsId, responseId);
      if (!incoming.length) return;
      addLogEvents(incoming, highlight);
      liveActivity.setItems(snapshot, mergeEvents(events, snapshot.activity_events ?? [], 100), { highlight });
      render();
    },
    setZoom(level) {
      if (zoomLevel === level) return;
      zoomLevel = level;
      render();
    },
    select(id, event) {
      selected = id;
      if (id) teamId = agents.get(id)?.team.id;
      view = homeView();
      render();
      if (event?.isTrusted) agentPane.chooseScreen(id);
    },
    selectTeam(id) {
      selected = null;
      if (teamId !== id) showStopped = false;
      teamId = id;
      view = homeView();
      render();
    },
    setConnection(state, at, agentState = state, lastEventUpdate) {
      liveActivity.setConnection(state, lastEventUpdate, agentState, at);
      connection = state;
      agentConnection = agentState;
      updateStatusLine();
    },
    updateAge() {
      updateStatusLine();
      focus.updateAge();
    },
    hasCurrentData,
    setOverflow(count) {
      if (overflow === count) return;
      overflow = count;
      liveActivity.setOverflow(count);
      render();
    },
    inspectEvent,
    inspectSignal,
    inspectHuman() {
      view = 'human';
      render('drawer-heading');
    },
    dispose() {
      clearTimeout(highlightTimer);
      document.removeEventListener('visibilitychange', syncAgentWork);
      window.removeEventListener('pagehide', hidePage);
      window.removeEventListener('pageshow', showPage);
      window.removeEventListener('focus', syncTerminalFocus);
      window.removeEventListener('blur', syncTerminalFocus);
      focus.dispose();
      focusPortrait.dispose();
      agentWork.dispose();
      agentPane.dispose();
      sendBoxes.dispose();
      chat?.dispose();
      commands?.dispose();
      ui.remove();
    },
  };
}
