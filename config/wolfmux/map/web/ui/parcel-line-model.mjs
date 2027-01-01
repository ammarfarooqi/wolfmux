import { ageText, timeSince } from './model.mjs';

export const STOPS = [
  ['open', 'Arriving'],
  ['in_progress', 'In progress'],
  ['review', 'In review'],
  ['blocked', 'Blocked'],
  ['closed', 'Done'],
];
export const STOP_LABEL = Object.fromEntries(STOPS);

const eventFor = {
  open: 'whale.deliver', in_progress: 'courier.pickup', review: 'lion.review',
  blocked: 'dragon.block', closed: 'chest.coins',
};

export function parcelEvents(before, after) {
  if (!before || !after || before.done?.page !== after.done?.page) return [];
  const states = new Map(before.tasks.map(({ key, status }) => [key, status]));
  const events = [];
  for (const task of after.tasks) {
    const { key, status: to, project, title, since } = task;
    const from = states.get(key);
    if (from === to || (!from && (to !== 'open' || before.unavailable?.includes(project)))) continue;
    const type = from === 'blocked' && (to === 'open' || to === 'in_progress') ? 'courier.return' : eventFor[to];
    if (type) events.push({ type, key, from, to, title, since });
  }
  return events;
}

export function parcelQuestionEvents(before, after) {
  if (!before?.waitingReady || !after.waitingReady) return [];
  const known = new Set(before.waits.filter(({ kind }) => kind === 'question').map(({ key }) => key));
  return after.waits.filter(({ kind, key }) => kind === 'question' && !known.has(key)).map((request) => ({
    type: 'bell.question', key: request.project + '/' + request.id,
    from: 'open', to: 'table', title: request.title, since: request.since,
  }));
}

export function parcelEventBatch(events) {
  return events.length > 3 ?
    { effects: [], activity: [{ type: 'summary', count: events.length }] } : { effects: events, activity: events };
}

export function waitingMessage(view) {
  if (view?.waitingReady) return 'Nothing waits for you';
  if (view?.waitingAlertAge > 60) return 'Alerts last read ' + ageText(view.waitingAlertAge);
  return 'Waiting requests are not known yet';
}

function requestOwner({ project, asker }) {
  const [prefix, ...rest] = (asker ?? '').split(':');
  const home = rest.length ? prefix : project;
  const address = rest.length ? rest.join(':') : prefix;
  const dot = address.indexOf('.');
  const team = dot < 0 ? 'default' : address.slice(0, dot);
  const role = dot < 0 ? address : address.slice(dot + 1);
  return { team: home + '/' + team, agent: home + '/' + team + '/' + role, role };
}

export function parcelView(data, { attention, team, agent, now = Date.now() } = {}) {
  const tasks = new Map(data.tasks.map((task) => [task.key, task]));
  const stops = STOPS.map(([key, label]) => ({
    key, label, count: data.counts[key],
    tasks: data.tasks.filter(({ status }) => status === key),
  }));
  for (const stop of stops) {
    if (stop.key === 'closed') continue;
    const waiting = (task) => Number(Boolean(task.questions?.length || task.approval_since));
    stop.tasks.sort((a, b) => waiting(b) - waiting(a) || (a.priority ?? 5) - (b.priority ?? 5));
  }
  const waits = [];
  const matches = (owner) => (!team || owner.team === team) && (!agent || owner.agent === agent);
  for (const request of attention?.rows ?? []) {
    const owner = requestOwner(request);
    if (!matches(owner)) continue;
    waits.push({ ...request, kind: 'question', role: owner.role,
      task: tasks.get(request.project + '/' + request.task) });
  }
  for (const alert of attention?.alerts ?? []) {
    if (!matches(alert)) continue;
    waits.push({ ...alert, key: JSON.stringify([alert.team, alert.agent, alert.text, alert.since]),
      title: alert.text, role: alert.agent?.split('/').at(-1) });
  }
  waits.sort((a, b) => (Date.parse(a.since) || Infinity) - (Date.parse(b.since) || Infinity));
  const waitingAlertAge = timeSince(attention?.alertsAt, now);
  const waitingReady = Boolean(attention?.ready) && waitingAlertAge !== null && waitingAlertAge <= 60;
  return { stops, waits, waitingReady, waitingAlertAge,
    waitingTotal: team || agent ? attention?.ready ? waits.length : null : attention?.total ?? null };
}
