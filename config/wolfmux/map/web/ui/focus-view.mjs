import { ageText, describeEvent, mergeEvents, sortTasks, stateLabel, timeSince, UNKNOWN } from './model.mjs';
import { roleJob } from '../scene/activity.js';
import { createSendBoxes } from './send-box.mjs';
import { workHistory, workStep } from './agent-work.mjs';

export function focusAgents(snapshot) {
  return new Map((snapshot?.projects ?? []).flatMap((project) =>
    project.teams.flatMap((team) => team.agents.map((agent) => [agent.id, { project, team, agent }]))));
}

export function nextFocusAgent(agents, id, direction) {
  const ids = [...agents.keys()];
  if (!ids.length) return null;
  const index = ids.indexOf(id);
  if (index < 0) return direction < 0 ? ids.at(-1) : ids[0];
  return ids[(index + direction + ids.length) % ids.length];
}

export function focusAgentEvents(events, id, limit = 5) {
  return mergeEvents([], events.filter((event) => [event.agent, event.by, event.from, event.to].includes(id)), limit);
}

export function focusTask(agent, full) {
  const tasks = sortTasks(agent.tasks ?? []);
  const task = tasks.find(({ status }) => status === 'in_progress') ?? tasks[0];
  if (!task) {
    return { text: agent.tasks_known === true ? 'No open tasks' : 'Task not known', at: undefined };
  }
  const title = task.title_truncated && full?.id === task.id && full.title?.startsWith(task.title) ?
    full.title : task.title;
  return {
    text: [task.id, title || UNKNOWN, stateLabel(task.status)].filter(Boolean).join(' · '),
    at: task.since,
  };
}

export function createFocusView({ agents, events, sampleAt, work, figure, onTarget, onExit, requestSend }) {
  let id = null;
  let opener = null;
  let signature;
  let shownFigure;
  const modelNames = { gpt: 'GPT', opus: 'Claude Opus', sonnet: 'Claude Sonnet', haiku: 'Claude Haiku', sol: 'GPT-6.2 Sol' };
  const node = (tag, className, text) => {
    const element = document.createElement(tag);
    if (className) element.className = className;
    if (text != null) element.textContent = text;
    return element;
  };
  const button = (text, action) => {
    const control = node('button', '', text);
    control.type = 'button';
    control.addEventListener('click', action);
    return control;
  };
  const dialog = node('dialog', 'wm-focus-view');
  dialog.setAttribute('aria-labelledby', 'wm-focus-agent');
  const header = node('header', 'wm-focus-header');
  const nav = node('nav');
  nav.setAttribute('aria-label', 'Agents');
  const back = button('Back to Map', close);
  const previous = button('Previous', () => step(-1));
  const next = button('Next', () => step(1));
  previous.setAttribute('aria-keyshortcuts', 'Alt+ArrowLeft');
  next.setAttribute('aria-keyshortcuts', 'Alt+ArrowRight');
  previous.title = 'Previous agent (Option + Left Arrow)';
  next.title = 'Next agent (Option + Right Arrow)';
  nav.append(back, previous, next);
  header.append(nav);
  const name = node('h1', '', 'Agent');
  name.id = 'wm-focus-agent';
  name.tabIndex = -1;
  const identity = node('div', 'wm-focus-identity');
  const portrait = node('div', 'wm-focus-portrait');
  const byline = node('p');
  const title = node('div');
  title.append(name, byline);
  identity.append(portrait, title);
  const layout = node('div', 'wm-focus-layout');
  const details = node('div', 'wm-focus-details');
  const terminal = node('section', 'wm-focus-terminal');
  terminal.setAttribute('aria-label', 'Terminal and notes');
  terminal.append(node('h2', '', 'Terminal'));
  const tools = node('div');
  terminal.append(tools);
  const notes = node('section', 'wm-focus-notes');
  notes.append(node('h2', '', 'Send a note'));
  const composer = node('div');
  notes.append(composer);
  terminal.append(notes);
  const sendBoxes = createSendBoxes(requestSend, document, true, { note: true });
  function syncNotes(info) {
    sendBoxes.follow(info && {
      id: info.agent.id, project: info.project.name || info.project.id,
      team: info.team.name, role: info.agent.role, isLead: info.agent.kind === 'lead',
    });
    notes.hidden = !sendBoxes.section;
    if (composer.firstChild !== sendBoxes.section) {
      composer.replaceChildren(...(sendBoxes.section ? [sendBoxes.section] : []));
    }
  }
  layout.append(identity, details, terminal);
  const contents = node('div', 'wm-focus-content');
  contents.append(layout);
  dialog.append(header, contents);

  function withTime(parent, iso) {
    if (timeSince(iso, Date.now()) === null) return;
    const stamp = node('time', 'wm-focus-age');
    stamp.dateTime = iso;
    stamp.title = new Date(iso).toLocaleString();
    parent.append(stamp);
  }

  function updateAge() {
    if (!id) return;
    const now = Date.now();
    for (const stamp of details.querySelectorAll('time')) {
      const label = ageText(timeSince(stamp.dateTime, now));
      if (stamp.textContent !== label) stamp.textContent = label;
    }
  }

  function textSection(label, text, at) {
    const section = node('section', 'wm-focus-card');
    const heading = node('h2', '', label);
    const body = node('p', '', text);
    withTime(body, at);
    section.append(heading, body);
    return section;
  }

  function render() {
    if (!id) return;
    const info = agents().get(id);
    const agent = info?.agent;
    previous.disabled = next.disabled = agents().size < 2 && Boolean(info);
    const record = work(id);
    const sample = sampleAt();
    const latest = focusAgentEvents(events(), id);
    const data = JSON.stringify([info, record, latest, sample]);
    syncNotes(info);
    if (data === signature) {
      updateAge();
      return;
    }
    signature = data;
    name.textContent = agent?.role ?? 'Agent unavailable';
    const model = Object.hasOwn(modelNames, agent?.model) ? modelNames[agent.model] : agent?.model;
    byline.textContent = info ? [info.team.name, model, stateLabel(agent.state)].filter(Boolean).join(' · ') : '';
    const figureKey = agent ? JSON.stringify([id, roleJob(agent)]) : null;
    if (figureKey !== shownFigure) {
      shownFigure = figureKey;
      portrait.replaceChildren();
      portrait.hidden = !info || !figure;
      if (info && figure) {
        const show = (image) => {
          if (shownFigure !== figureKey || !dialog.open) return;
          portrait.replaceChildren(image ?? node('span', '', 'Figure unavailable'));
        };
        Promise.resolve(figure(info)).then(show, () => show(null));
      }
    }
    if (!agent) {
      details.replaceChildren(textSection('Agent details', 'Details unavailable'));
      return;
    }

    const answer = record?.answer;
    const observed = workStep(answer && Object.hasOwn(answer, 'doing') ? answer.doing : agent.doing);
    const step = textSection('Current step', observed?.text ?? 'No step known', observed?.at);
    if (agent.approval && observed?.kind !== 'waiting') {
      const waiting = node('p', 'wm-focus-wait', 'Waiting for permission');
      withTime(waiting, agent.approval.since);
      step.append(waiting);
    }
    if (record?.failed) step.append(node('p', 'wm-focus-age', 'Step refresh unavailable'));
    const task = focusTask(agent, answer?.open?.current_task_title);
    const taskLine = textSection('Task', task.text, task.at);
    const knownContext = Number.isInteger(agent.context_percent) && agent.context_percent >= 0 && agent.context_percent <= 100;
    const context = textSection('Context', knownContext ? agent.context_percent + '% used' : UNKNOWN, sample);
    if (knownContext) {
      const meter = node('meter');
      meter.min = 0;
      meter.max = 100;
      meter.value = agent.context_percent;
      meter.setAttribute('aria-label', 'Context used');
      context.append(meter);
    }
    const activity = node('section', 'wm-focus-card');
    activity.append(node('h2', '', 'Recent activity'));
    const records = [
      ...workHistory(answer?.steps).map((item) => ({ text: item.text, at: item.at })),
      ...latest.map((item) => ({
        text: describeEvent(item, (endpoint) => agents().get(endpoint)?.agent.role ?? endpoint ?? UNKNOWN),
        at: item.at,
      })),
    ].filter((item) => item.at !== observed?.at || item.text !== observed?.text)
      .sort((a, b) => Date.parse(b.at) - Date.parse(a.at)).slice(0, 5);
    if (records.length) {
      const list = node('ol');
      list.setAttribute('role', 'list');
      for (const item of records) {
        const row = node('li', '', item.text);
        withTime(row, item.at);
        list.append(row);
      }
      activity.append(list);
    } else activity.append(node('p', '', 'No recent activity known'));
    details.replaceChildren(step, taskLine, context, activity);
    updateAge();
  }

  function select(agentId) {
    id = agentId;
    signature = undefined;
    onTarget(agentId, tools);
    render();
    name.focus({ preventScroll: true });
    contents.scrollTop = 0;
  }

  function step(direction) {
    const target = nextFocusAgent(agents(), id, direction);
    if (target && target !== id) select(target);
  }

  function open(agentId, origin) {
    if (!agents().has(agentId) || dialog.open) return;
    opener = origin;
    dialog.showModal();
    select(agentId);
  }

  function close() {
    if (!id) return;
    id = null;
    shownFigure = undefined;
    portrait.replaceChildren();
    syncNotes(null);
    dialog.close();
    onExit();
    if (opener?.isConnected) opener.focus({ preventScroll: true });
    opener = null;
  }

  dialog.addEventListener('cancel', (event) => {
    event.preventDefault();
    close();
  });
  dialog.addEventListener('keydown', (event) => {
    if (event.isComposing || event.defaultPrevented) return;
    if (event.key === 'Escape') {
      event.preventDefault();
      event.stopPropagation();
      close();
      return;
    }
    if (!event.altKey || event.ctrlKey || event.metaKey || event.shiftKey ||
        event.target.closest('textarea, input, select, [contenteditable], .bay-agent-stage')) return;
    if (!['ArrowLeft', 'ArrowRight'].includes(event.key)) return;
    event.preventDefault();
    event.stopPropagation();
    step(event.key === 'ArrowLeft' ? -1 : 1);
  });

  return {
    dialog, open, close, render, updateAge,
    get target() { return id; },
    hasUnsentText: sendBoxes.hasUnsentText,
    dispose() {
      close();
      sendBoxes.dispose();
      dialog.remove();
    },
  };
}
