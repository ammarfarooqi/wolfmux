const taskOrder = ['in_progress', 'blocked', 'review', 'open'];
const taskClasses = new Set(['code', 'review', 'security', 'reading', 'writing', 'design', 'mechanical']);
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
  ['operator', new Set(['install', 'setup', 'release', 'launch', 'launcher', 'backups', 'config', 'integration'])],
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

export function activity(agent, at) {
  if (agent.state == null) return 'unknown';
  if (agent.state !== 'running') return 'stopped';
  const tasks = agent.tasks ?? [];
  if (tasks.some(({ status }) => status === 'blocked')) return 'blocked';
  if (agent.approval) return 'approval';
  const elapsed = Date.parse(at) - Date.parse(agent.wrote_at);
  if (elapsed >= 0 && elapsed <= 60_000) return 'working';
  if (tasks.some(({ status }) => status === 'review')) return 'review';
  return 'still';
}

export function work(agent) {
  if (agent.kind === 'lead') return 'lead';
  const task = currentTask(agent);
  const classWork = taskClasses.has(task?.class) ? task.class : 'general';
  return classifyWords(task?.title) ?? classifyWords(agent.role) ?? classWork;
}

export function job(agent) {
  if (agent.kind === 'lead') return 'lead';
  const tokens = (agent.role ?? '').toLowerCase().match(/[\p{L}\p{Nd}]+/gu) ?? [];
  const words = tokens.map((token) => /^pr\p{Nd}+$/u.test(token) ? 'rev' : token.replace(/\p{Nd}+$/u, ''));
  for (const [candidate, recognized] of roleJobs) {
    if (words.some((word) => recognized.has(word))) return candidate;
  }
  return taskJobs.get(currentTask(agent)?.class) ?? 'crew';
}

export function lastWrite(agent, at) {
  const elapsed = Date.parse(at) - Date.parse(agent.wrote_at);
  return Number.isFinite(elapsed) && elapsed >= 0
    ? `wrote ${Math.floor(elapsed / 60_000)} min ago` : 'last write not known';
}

export function taskTitle(agent, limit = 48) {
  const title = currentTask(agent)?.title ?? '';
  const chars = Array.from(title);
  return chars.length <= limit ? title : `${chars.slice(0, limit - 1).join('')}…`;
}
