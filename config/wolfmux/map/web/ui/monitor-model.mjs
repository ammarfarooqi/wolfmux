// What the Monitor shows about every agent, taken from the Map's snapshot. Nothing is guessed:
// a value the snapshot does not hold stays null, and the state "unknown" is its own state.

export const CONTEXT_HIGH = 80; // Over this share of the context counts as trouble.
export const QUIET_SECONDS = 15 * 60; // No write for this long with a task in progress counts as trouble.

const number = (value) => (typeof value === 'number' && Number.isFinite(value) ? value : null);
const text = (value) => (typeof value === 'string' && value && value !== '-' ? value : null);

const short = (count) => (!count ? null : !/^\d+$/.test(count) ? count : Number(count) >= 1e6
  ? `${(count / 1e6).toFixed(1)}M` : Number(count) >= 1000 ? `${Math.round(count / 1000)}k` : count);

// "137k/276k 49%" (dashboard), "137000/276000 49%" (Map feed), or a count with no known limit.
export function contextTokens(value) {
  const found = /^(\d+(?:\.\d+)?[kM]?)(?:\/(\d+(?:\.\d+)?[kM]?))?(?: +\d+%)?$/.exec(value ?? '');
  if (!found) return null;
  return found[2] ? `${short(found[1])} of ${short(found[2])} tokens` : `${short(found[1])} tokens`;
}

const BUSY_CPU = 5; // percent of one core

// Trouble of an agent that runs; lower comes first. A stopped agent with open work has a group of its own.
function problems({ state, contextPercent, tasks, approval, asksYou, wroteAt, cpu }, now, notes) {
  if (state === 'stopped') return [];
  const found = [];
  if (tasks.some((task) => task.status === 'blocked')) found.push([0, 'Blocked']);
  if (asksYou) found.push([1, 'Waits on you']);
  else if (approval) found.push([1, 'Waits on a person']);
  if (contextPercent != null && contextPercent > CONTEXT_HIGH) found.push([2, 'Context high']);
  if (state === 'running' && wroteAt && tasks.some((task) => task.status === 'in_progress') &&
      (now - Date.parse(wroteAt)) / 1000 > QUIET_SECONDS) {
    // A long build writes nothing either: while its processes work it is a fact to show, not trouble.
    const quiet = '15 min without writing';
    if (cpu != null && cpu >= BUSY_CPU) notes.push(quiet);
    else found.push([3, quiet]);
  }
  if (state === 'unknown') found.push([3, 'State not known']);
  return found;
}

// "home-4e7270" is the project "home": the six characters only keep folders apart.
export const projectName = (id) => String(id).replace(/-[0-9a-f]{6}$/, '');

function row(project, team, agent, asking, now) {
  const tasks = Array.isArray(agent.tasks) ? agent.tasks : [];
  const facts = {
    key: agent.id,
    project: projectName(project.id),
    projectId: project.id,
    teamId: team.id ?? `${project.id}/${team.name}`,
    team: team.name,
    role: agent.role,
    kind: agent.kind,
    state: agent.state === 'running' || agent.state === 'stopped' ? agent.state : 'unknown',
    model: text(agent.model_label) ?? text(agent.model),
    engine: text(agent.engine),
    contextPercent: number(agent.context_percent),
    contextTokens: contextTokens(agent.context_text),
    stoppedAs: text(agent.stopped_as),
    cpu: number(agent.cpu_percent),
    memoryKb: number(agent.rss_kb),
    wroteAt: Number.isFinite(Date.parse(agent.wrote_at)) ? agent.wrote_at : null,
    branch: text(agent.branch),
    about: text(agent.about),
    doing: agent.doing ?? null,
    approval: agent.approval ?? null,
    asksYou: asking.has(agent.id),
    tasks,
    task: tasks.find((task) => task.status === 'in_progress') ?? tasks[0] ?? null,
    openCount: tasks.length,
  };
  const notes = [];
  const found = problems(facts, now, notes);
  return { ...facts, rank: found.length ? Math.min(...found.map(([rank]) => rank)) : 9,
    reasons: found.map(([, reason]) => reason), notes };
}

export function agentRows(snapshot, now = Date.now()) {
  // A question addressed to the human is "you"; a permission prompt may be anybody's to answer.
  const asking = new Set((snapshot?.trouble ?? []).filter(({ kind }) => kind === 'human_ask').map(({ agent }) => agent));
  const approving = new Set((snapshot?.trouble ?? []).filter(({ kind }) => kind === 'approval').map(({ agent }) => agent));
  return (snapshot?.projects ?? []).flatMap((project) => (project.teams ?? []).flatMap((team) =>
    (team.agents ?? []).map((agent) => row(project, team, approving.has(agent.id) && !agent.approval ? { ...agent, approval: {} } : agent, asking, now))));
}

const byName = (a, b) => a.teamId.localeCompare(b.teamId) || a.role.localeCompare(b.role);

// Largest first, unknown last.
const largest = (value) => (a, b) => {
  const [x, y] = [value(a), value(b)];
  if (x == null || y == null) return (x == null) - (y == null) || byName(a, b);
  return y - x || byName(a, b);
};

export const SORTS = {
  worst: (a, b) => a.rank - b.rank || largest((item) => item.contextPercent)(a, b),
  context: largest((item) => item.contextPercent),
  memory: largest((item) => item.memoryKb),
  cpu: largest((item) => item.cpu),
  write: largest((item) => (item.wroteAt ? -Date.parse(item.wroteAt) : null)),
  name: byName,
};

export function visibleRows(rows, { sort = 'worst', team = '', engine = '', attention = false, query = '' } = {}) {
  const words = query.toLowerCase().split(/\s+/).filter(Boolean);
  return rows.filter((item) => {
    if (team && item.teamId !== team) return false;
    if (engine && item.engine !== engine) return false;
    if (attention && item.reasons.length === 0 && !(item.state === 'stopped' && item.openCount)) return false;
    const about = [item.project, item.team, item.role, item.model, item.engine, item.branch,
      item.task?.id, item.task?.title].filter(Boolean).join(' ').toLowerCase();
    return words.every((word) => about.includes(word));
  }).sort(SORTS[sort] ?? SORTS.worst);
}

// What runs (or may run), the stopped agents with work left, and the other stopped ones.
export function groupRows(rows, filters) {
  const shown = visibleRows(rows, filters);
  return {
    running: shown.filter((item) => item.state !== 'stopped'),
    stoppedWithWork: shown.filter((item) => item.state === 'stopped' && item.openCount > 0),
    stopped: shown.filter((item) => item.state === 'stopped' && item.openCount === 0),
  };
}
