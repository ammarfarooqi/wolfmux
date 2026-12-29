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
