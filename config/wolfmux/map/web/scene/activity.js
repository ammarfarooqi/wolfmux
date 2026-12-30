const taskOrder = ['in_progress', 'blocked', 'review', 'open'];
const taskClasses = new Set(['code', 'review', 'security', 'reading', 'writing', 'design', 'mechanical']);
const stepKinds = new Set([
  'editing', 'running', 'testing', 'reading', 'searching', 'messaging',
  'thinking', 'waiting', 'finished', 'other',
]);
const wordClasses = new Map([
  ['ui', 'design'], ['screen', 'design'], ['design', 'design'], ['look', 'design'],
  ['search', 'reading'], ['read', 'reading'], ['scout', 'reading'], ['map', 'reading'],
  ['review', 'review'], ['rev', 'review'], ['check', 'review'],
  ['docs', 'writing'], ['write', 'writing'], ['letters', 'writing'],
  ['build', 'code'], ['fix', 'code'], ['server', 'code'], ['api', 'code'], ['backend', 'code'],
  ['install', 'mechanical'], ['config', 'mechanical'], ['release', 'mechanical'],
]);

function classifyWords(text) {
  const words = (text ?? '').toLowerCase().match(/[a-z0-9]+/g) ?? [];
  return words.map((word) => wordClasses.get(word)).find(Boolean);
}

const roleJobs = [
  ['security', new Set(['sec', 'security', 'dbsec', 'mapsec', 'redteam'])],
  ['checker', new Set(['check', 'checks', 'checker', 'accesscheck', 'filescheck', 'rulescheck', 'audit'])],
  ['reviewer', new Set(['rev', 'review', 'reviewer'])],
  ['designer', new Set(['design', 'designer', 'redesign', 'msgdesign', 'look', 'icons', 'motion', 'hero'])],
  ['comms', new Set(['comms', 'communication', 'letters'])],
  ['writer', new Set(['docs', 'writer', 'legaldraft', 'seo'])],
  ['reader', new Set(['reader', 'scout', 'explore', 'mapper', 'search'])],
  ['operator', new Set(['operator', 'ops', 'install', 'setup', 'release', 'launch', 'launcher', 'backups', 'config', 'integration'])],
  ['builder', new Set(['build', 'builder', 'dev', 'fixer', 'server', 'backend', 'web', 'ui', 'msgui',
    'searchui', 'autoui', 'feed', 'panel', 'scene', 'api', 'storage'])],
];
const taskJobs = new Map([
  ['code', 'builder'], ['review', 'reviewer'], ['security', 'security'], ['design', 'designer'],
  ['reading', 'reader'], ['writing', 'writer'], ['mechanical', 'operator'],
]);


export function currentTask(agent) {
  for (const status of taskOrder) {
    const task = (agent.tasks ?? []).find((entry) => entry.status === status);
    if (task) return task;
  }
  return null;
}

function timestamp(value) {
  return typeof value === 'number' ? value : Date.parse(value);
}

export function activity(agent, at) {
  if (agent.state == null) return 'unknown';
  if (agent.state === 'stopped') return 'stopped';
  if (agent.state !== 'running') return 'unknown';
  const elapsed = timestamp(at) - timestamp(agent.wrote_at);
  if (!Number.isFinite(elapsed) || elapsed < 0) return 'unknown';
  if (elapsed <= 60_000) return 'working';
  return elapsed > 600_000 ? 'asleep' : 'quiet';
}

// A confirmed wait takes precedence over the age of the last transcript write.
export function figurePose({ activity, attention, stepKind, approval }) {
  if (activity === 'stopped') return activity;
  // A blocked task can be unrelated to a recent write. A live request
  // for permission or an explicit waiting step always parks the tools.
  if (approval || attention === 'approval' || stepKind === 'waiting') return 'waiting';
  if (attention === 'blocked' && activity !== 'working') return 'waiting';
  return activity;
}

export function stepKind(agent) {
  if (agent.state !== 'running') return null;
  const kind = agent.doing?.kind;
  if (typeof kind !== 'string' || !kind) return null;
  return stepKinds.has(kind) ? kind : 'other';
}

export function nextActivityAt(agent, at) {
  if (agent.state !== 'running') return Infinity;
  const wrote = timestamp(agent.wrote_at);
  if (!Number.isFinite(wrote) || !Number.isFinite(at)) return Infinity;
  if (at < wrote) return wrote;
  if (at <= wrote + 60_000) return wrote + 60_001;
  if (at <= wrote + 600_000) return wrote + 600_001;
  return Infinity;
}

export function attention(agent) {
  const tasks = agent.tasks ?? [];
  if (tasks.some(({ status }) => status === 'blocked')) return 'blocked';
  if (agent.approval) return 'approval';
  if (tasks.some(({ status }) => status === 'review')) return 'review';
  return null;
}

export function createSampleClock() {
  let sample = -Infinity;
  let origin = NaN;
  let received = 0;

  function now(clock) {
    return origin + Math.max(0, clock - received);
  }

  return {
    update(at, clock) {
      const next = timestamp(at);
      if (!Number.isFinite(next) || next <= sample) return;
      const predicted = now(clock);
      origin = Number.isFinite(predicted) ? Math.max(predicted, next) : next;
      sample = next;
      received = clock;
    },
    now,
  };
}

export function work(agent) {
  if (agent.kind === 'lead') return 'lead';
  const task = currentTask(agent);
  const classWork = taskClasses.has(task?.class) ? task.class : 'general';
  return classifyWords(task?.title) ?? classifyWords(agent.role) ?? classWork;
}

export function roleJob(agent) {
  if (agent.kind === 'lead') return 'lead';
  const tokens = (agent.role ?? '').toLowerCase().match(/[\p{L}\p{Nd}]+/gu) ?? [];
  const words = tokens.map((token) => /^pr\p{Nd}+$/u.test(token) ? 'rev' : token.replace(/\p{Nd}+$/u, ''));
  for (const [candidate, recognized] of roleJobs) {
    if (words.some((word) => recognized.has(word))) return candidate;
  }
  return null;
}

export function job(agent) {
  return roleJob(agent) ?? taskJobs.get(currentTask(agent)?.class) ?? 'crew';
}

export function lastWrite(agent, at) {
  const elapsed = timestamp(at) - timestamp(agent.wrote_at);
  if (!Number.isFinite(elapsed) || elapsed < 0) return 'last write not known';
  return elapsed < 60_000 ? `wrote ${Math.floor(elapsed / 1000)} s ago`
    : `wrote ${Math.floor(elapsed / 60_000)} min ago`;
}

export function taskTitle(agent, limit = 48) {
  const title = currentTask(agent)?.title ?? '';
  const chars = Array.from(title);
  return chars.length <= limit ? title : `${chars.slice(0, limit - 1).join('')}…`;
}
