const byName = new Intl.Collator('en', { numeric: true, sensitivity: 'base' });
export const UNKNOWN = 'not known';
export const EVENT_LIMIT = 40;

export const TROUBLE_TYPES = {
  blocked: { label: 'Blocked', icon: '!' },
  lead_down: { label: 'Lead down', icon: '↓' },
  approval: { label: 'Approval pending', icon: '?' },
  human_ask: { label: 'Question', icon: '?' },
  human_mail: { label: 'Unread mail', icon: '✉' },
  github_pr: { label: 'Pull request alert', icon: '!' },
};

const NEED_ORDER = ['approval', 'human_ask', 'blocked', 'lead_down', 'human_mail'];
const GITHUB_EVENTS = {
  opened: 'Pull request opened', checks_failed: 'Checks failed', checks_passed: 'Checks passed',
  review_asked: 'Review asked', changes_requested: 'Changes requested', conflict: 'Merge conflict', merged: 'Merged',
};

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

export function messageConnectionText(state) {
  if (state === 'live') return 'Messages live';
  if (state === 'lost') return 'Messages disconnected';
  return 'Connecting messages';
}

export const AGENT_DATA_OLD_AFTER = 12;

export function createSnapshotFreshness(clock = () => performance.now(), openedAt = 0, wallClock = Date.now) {
  const timeout = 20_000;
  const oldAfter = 60;
  let openedOnServer;
  let latest;
  let fresh = false;

  function age(now) {
    // The navigation clock may pause during sleep, while the wall clock can be corrected.
    const elapsed = Math.max(0, now - latest.received, wallClock() - latest.wallReceived);
    return latest.age + elapsed / 1000;
  }

  return {
    observe(snapshot) {
      const received = clock();
      const observed = timestamp(snapshot.at);
      const servedAt = timestamp(snapshot.served_at);
      const stale = Number.isFinite(snapshot.stale_seconds) ? snapshot.stale_seconds : NaN;
      const served = Number.isFinite(servedAt) ? servedAt : observed + stale * 1000;
      if (!Number.isFinite(observed) || !Number.isFinite(served)) return fresh;
      // The first reply aligns the navigation clock with the clock that stamped the data.
      openedOnServer ??= served - (received - openedAt);
      const placeholder = snapshot.problems?.some((problem) => isReadingStateProblem(problem) ||
        (problem.project == null && problem.what?.startsWith('Live state could not be read.')));
      if (placeholder) return fresh;
      latest = { received, wallReceived: wallClock(), age: snapshotAge(snapshot, served, served) };
      // The dashboard records observation times to the second.
      if (observed >= Math.floor(openedOnServer / 1000) * 1000 - oldAfter * 1000) fresh = true;
      return fresh;
    },
    text({ label = 'Updated ', staleAfter = oldAfter } = {}) {
      const now = clock();
      if (!fresh && now - openedAt < timeout) return 'Loading the current state';
      if (!latest) return 'Current state is unavailable';
      const seconds = age(now);
      return (seconds >= staleAfter ? 'Old data · ' : '') + label + ageText(seconds);
    },
    isCurrent() {
      return fresh && latest !== undefined && age(clock()) < AGENT_DATA_OLD_AFTER;
    },
    timeUntilWarning() {
      return Math.max(0, timeout - (clock() - openedAt));
    },
  };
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
    else if (item.kind === 'human_ask') target = {};
    if (!target) continue;
    const key = JSON.stringify(item.kind === 'human_ask' ? [item.kind, item.key ?? item.id ?? item.subject, target] :
      [item.kind, target]);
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
  if (event.kind === 'github_pr') {
    return `${githubEventHeading(event)} · ${event.subject || UNKNOWN}` +
      (event.seen ? ' · seen' : '');
  }
  const who = label(event.by ?? event.from);
  const subject = event.subject || UNKNOWN;
  if (event.kind === 'message') return label(event.from) + ' sent a message: ' + subject;
  if (event.kind === 'task_assigned') return label(event.from) + ' assigned: ' + subject;
  const verb = event.status === 'review' || event.status === 'closed' ? 'reported' : 'updated';
  return who + ' ' + verb + ': ' + subject;
}

export function githubEventHeading(event) {
  const change = GITHUB_EVENTS[event.what] ?? 'Pull request updated';
  return `${change} · #${event.number}`;
}

export function stateLabel(state) {
  return typeof state === 'string' && state ? state[0].toUpperCase() + state.slice(1).replaceAll('_', ' ') : UNKNOWN;
}
