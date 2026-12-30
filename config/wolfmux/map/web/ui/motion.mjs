import { ageText } from './model.mjs';

export const MOTION_EVENT_LIMIT = 80;

const clock = new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
const eventWords = new Set(['question', 'answer', 'merge ask', 'report', 'done', 'blocked', 'task', 'message']);
const runningStates = new Set(['working', 'quiet', 'asleep']);

function dateValue(value) {
  const timestamp = Date.parse(value ?? '');
  return Number.isFinite(timestamp) ? new Date(timestamp) : null;
}

function eventTime(value) {
  const date = dateValue(value);
  return {
    clock: date ? clock.format(date) : '—',
    full: date ? date.toLocaleString(undefined, { hourCycle: 'h23' }) : 'Time not known',
  };
}

function eventTitle(event) {
  if (typeof event.title === 'string' && event.title.trim()) return event.title.trim();
  if (typeof event.subject !== 'string') return 'Title not known';
  const prefix = /^(?:(?:re|fwd?|answer)\s*:\s*|\[?[mt]\d+\]?(?:\s*[:–-]\s*|\s+))+/i;
  return event.subject.trim().replace(prefix, '').replace(/\s+/g, ' ').trim() || 'Title not known';
}

function eventPerson(id, resolve, withHuman) {
  if (id === 'human') return { name: 'you' };
  if (id === 'wolfmux') return { name: 'Wolfmux' };
  const info = resolve(id);
  if (info?.team.name && info.agent.role) {
    if (withHuman && info.team.is_hub && info.agent.kind === 'lead') return { name: 'your CTO' };
    return { name: info.team.name + ' ' + info.agent.role, role: info.agent.role, team: info.team.id };
  }
  const parts = typeof id === 'string' ? id.split('/') : [];
  if (parts.length !== 3 || !parts.every(Boolean)) return null;
  return { name: parts.slice(1).join(' '), role: parts[2], team: parts.slice(0, 2).join('/') };
}

function eventAction(kind, from, to) {
  if (kind === 'task_blocked' || kind === 'task_unblocked') {
    const affected = to || from;
    return affected ? affected + (kind === 'task_blocked' ? ' is blocked' : ' can go on') : '';
  }
  if (!from) return '';
  switch (kind) {
    case 'task_assigned': return to ? from + ' gave ' + to + ' a task' : from + ' assigned a task';
    case 'task_claimed': return from + ' took the task';
    case 'task_delivered': return from + ' delivered';
    case 'task_accepted': return to ? from + ' accepted ' + to + '’s work' : from + ' accepted the work';
    case 'task_reopened': return to ? from + ' sent ' + to + '’s work back' : from + ' sent the work back';
    case 'agent_started': return from + ' started';
    case 'agent_stopped': return from + ' stopped';
    case 'agent_rotated': return from + ' began a fresh conversation';
    default: return '';
  }
}

export function motionEvent(event, resolve) {
  const withHuman = event.from === 'human' || event.to === 'human';
  const from = eventPerson(event.from, resolve, withHuman);
  const to = eventPerson(event.to, resolve, withHuman);
  const sameTeam = Boolean(from?.team && from.team === to?.team);
  const sender = from?.name;
  const recipient = sameTeam ? to.role : to?.name;
  const action = eventAction(event.kind, sender, recipient);
  const title = eventTitle(event);
  let route = sender ?? '';
  if (recipient) route = route ? route + ' → ' + recipient : 'to ' + recipient;
  return {
    ...eventTime(event.at),
    from: from?.name,
    to: to?.name,
    route: action || route,
    action: Boolean(action),
    what: eventWords.has(event.what) ? event.what : 'message',
    title,
    showTitle: !(action && event.kind === 'agent_rotated' && title.toLowerCase() === 'began a fresh conversation'),
    task: typeof event.task === 'string' && event.task ? event.task : null,
  };
}

export function agentWorkSignal(agent, at, engineState) {
  if (agent.state === 'stopped') return { signal: 'stopped', label: 'Stopped' };
  if (agent.state !== 'running') return { signal: 'unknown', label: 'State not known yet' };
  const elapsed = (Date.parse(at ?? '') - Date.parse(agent.wrote_at ?? '')) / 1000;
  if (!Number.isFinite(elapsed) || elapsed < 0) return { signal: 'unknown', label: 'Last write not known' };

  // The compatibility path also accepts snapshots from the previous scene activity vocabulary.
  const signal = runningStates.has(engineState) ? engineState :
    elapsed <= 60 ? 'working' : elapsed > 600 ? 'asleep' : 'quiet';
  const age = ageText(elapsed);
  if (signal === 'working') return { signal, label: 'Working: wrote ' + age };
  if (signal === 'asleep') return { signal, label: 'Asleep: last wrote ' + age };
  const hasTask = agent.tasks?.some(({ status }) => status === 'in_progress');
  return { signal, label: (hasTask ? 'Has a task, last wrote ' : 'Quiet: last wrote ') + age };
}
