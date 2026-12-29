const byName = new Intl.Collator('en', { numeric: true, sensitivity: 'base' });
export const UNKNOWN = 'not known';
export const EVENT_LIMIT = 40;

export const TROUBLE_TYPES = {
  blocked: { label: 'Blocked', icon: '!' },
  lead_down: { label: 'Lead down', icon: '↓' },
  approval: { label: 'Approval pending', icon: '?' },
  human_mail: { label: 'Unread mail', icon: '✉' },
};

const NEED_ORDER = ['approval', 'blocked', 'lead_down', 'human_mail'];

export function urgentCount(trouble) {
  return trouble.filter(({ kind }) => kind === 'approval' || kind === 'blocked' || kind === 'lead_down').length;
}

function timestamp(iso) {
  return typeof iso === 'string' ? Date.parse(iso) : NaN;
}

export function timeSince(iso, now = Date.now()) {
  const at = timestamp(iso);
  return Number.isFinite(at) ? Math.max(0, (now - at) / 1000) : null;
}

export function ageText(seconds) {
  if (!Number.isFinite(seconds)) return UNKNOWN;
  if (seconds < 5) return 'just now';
  if (seconds < 60) return Math.floor(seconds) + ' s ago';
  if (seconds < 3600) return Math.floor(seconds / 60) + ' min ago';
  if (seconds < 86400) return Math.floor(seconds / 3600) + ' hr ago';
  return Math.floor(seconds / 86400) + ' d ago';
}

export function snapshotAge(snapshot, receivedAt, now = Date.now()) {
  const sampledAge = timeSince(snapshot.at, now);
  if (!Number.isFinite(snapshot.stale_seconds)) return sampledAge;
  const elapsed = Math.max(0, (now - receivedAt) / 1000);
  return Math.max(sampledAge ?? 0, snapshot.stale_seconds + elapsed);
}

export function hasTeamData(snapshot) {
  return Boolean(snapshot && (!snapshot.problems.length || snapshot.projects.some(({ teams }) => teams.length)));
}

export function isReadingStateProblem({ project, what }) {
  return project == null && what === 'Live state is still being read.';
}

export function groupDirectory(projects, query = '') {
  const terms = query.toLowerCase().trim().split(/\s+/).filter(Boolean);
  const matches = (value) => terms.every((term) => value.includes(term));
  const groups = [];

  for (const project of projects) {
    for (const team of project.teams) {
      const teamText = [team.name, team.id, project.id].join(' ').toLowerCase();
      const members = team.agents
        .filter((agent) => matches([teamText, agent.role, agent.kind, agent.id, agent.model].join(' ').toLowerCase()))
        .sort((a, b) => Number(b.kind === 'lead') - Number(a.kind === 'lead') || byName.compare(a.role, b.role));
      if (!members.length && !matches(teamText)) continue;
      const active = team.agents.some((agent) => agent.state === 'running');
      groups.push({
        project,
        team,
        active,
        stoppedTeam: !active && team.state === 'stopped',
        running: members.filter((agent) => agent.state === 'running'),
        notKnown: members.filter((agent) => agent.state !== 'running' && agent.state !== 'stopped'),
        stopped: members.filter((agent) => agent.state === 'stopped'),
      });
    }
  }
  return groups.sort((a, b) => Number(a.stoppedTeam) - Number(b.stoppedTeam) || Number(b.active) - Number(a.active) ||
    Number(b.active && Boolean(b.team.is_hub)) - Number(a.active && Boolean(a.team.is_hub)) ||
    byName.compare(a.team.name, b.team.name) || byName.compare(a.project.id, b.project.id) ||
    byName.compare(a.team.id, b.team.id));
}

export function mergeEvents(previous, incoming, limit = EVENT_LIMIT) {
  const byKey = new Map(previous.map((event) => [event.key, event]));
  for (const event of incoming) byKey.set(event.key, event);
  return [...byKey.values()].sort((a, b) =>
    (timestamp(b.at) || 0) - (timestamp(a.at) || 0) || byName.compare(b.key, a.key)
  ).slice(0, limit);
}

export function sortTasks(tasks) {
  const order = ['blocked', 'review', 'in_progress', 'open'];
  return [...tasks].sort((a, b) => order.indexOf(a.status) - order.indexOf(b.status) ||
    (timestamp(b.since) || 0) - (timestamp(a.since) || 0) || byName.compare(a.id, b.id));
}

export function attentionTargets(trouble) {
  const sorted = trouble.filter(({ kind }) => NEED_ORDER.includes(kind))
    .sort((a, b) => NEED_ORDER.indexOf(a.kind) - NEED_ORDER.indexOf(b.kind) ||
      (timestamp(a.since) || Infinity) - (timestamp(b.since) || Infinity));
  const stops = new Map();
  for (const item of sorted) {
    let target;
    if (item.kind === 'human_mail') target = { human: true };
    else if (item.agent) target = { agent: item.agent };
    else if (item.team) target = { team: item.team };
    if (!target) continue;
    const key = JSON.stringify([item.kind, target]);
    const existing = stops.get(key);
    if (!existing) stops.set(key, { key, item, target });
    else if (target.human) {
      const previous = existing.item.count;
      const count = Number.isFinite(previous) && Number.isFinite(item.count) ? previous + item.count : null;
      existing.item = { ...existing.item, count };
    }
  }
  return [...stops.values()];
}

export function describeEvent(event, label) {
  const who = label(event.by ?? event.from);
  const subject = event.subject || UNKNOWN;
  if (event.kind === 'message') return label(event.from) + ' sent a message: ' + subject;
  if (event.kind === 'task_assigned') return label(event.from) + ' assigned: ' + subject;
  const verb = event.status === 'review' || event.status === 'closed' ? 'reported' : 'updated';
  return who + ' ' + verb + ': ' + subject;
}

export function stateLabel(state) {
  return typeof state === 'string' && state ? state[0].toUpperCase() + state.slice(1).replaceAll('_', ' ') : UNKNOWN;
}
