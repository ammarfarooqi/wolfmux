const taskOrder = ['in_progress', 'blocked', 'review', 'open'];
const taskClasses = new Set(['code', 'review', 'security', 'reading', 'writing', 'design', 'mechanical']);
const roleClasses = new Map([
  ['rev', 'review'], ['review', 'review'], ['reviewer', 'review'],
  ['sec', 'security'], ['security', 'security'],
  ['read', 'reading'], ['reader', 'reading'], ['scout', 'reading'],
  ['write', 'writing'], ['writer', 'writing'], ['docs', 'writing'], ['letters', 'writing'],
  ['design', 'design'], ['designer', 'design'], ['look', 'design'], ['hero', 'design'],
  ['build', 'code'], ['builder', 'code'], ['fix', 'code'], ['fixer', 'code'],
]);

export function currentTask(agent) {
  for (const status of taskOrder) {
    const task = (agent.tasks ?? []).find((entry) => entry.status === status);
    if (task) return task;
  }
  return null;
}

export function activity(agent, at) {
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
  const taskClass = currentTask(agent)?.class;
  if (taskClass) return taskClasses.has(taskClass) ? taskClass : 'general';
  const words = (agent.role ?? '').replace(/([a-z])([A-Z])/g, '$1 $2').toLowerCase().split(/[^a-z]+/);
  return words.map((word) => roleClasses.get(word)).find(Boolean) ?? 'general';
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
