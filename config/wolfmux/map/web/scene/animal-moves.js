const repeatDragon = 25_000;
const queueAge = 20_000;
const taskKey = (team, id) => JSON.stringify([team, id]);

function activity(team, id, subject) {
  return Object.freeze({ team: team ?? null, id: id ?? null, subject: subject ?? null });
}

function earlier(previous, candidate) {
  const since = Date.parse(candidate.since);
  const time = Number.isFinite(since) ? since : Infinity;
  return !previous || time < previous.time ? { ...candidate, time } : previous;
}

function sameProblem(a, b) {
  return a?.label.team === b?.label.team && a?.label.id === b?.label.id && a?.since === b?.since;
}

export function createAnimalMoves({ clock, wallClock, invoke, wake = () => {} }) {
  let enabled = false;
  let connected = null;
  let replayAllowed = false;
  let liveSince = Infinity;
  let sample = -Infinity;
  let snapshotAfter = -Infinity;
  let agents = new Map();
  let teams = new Map();
  let snapshotProblems = [];
  let blockedTasks = new Map();
  let oldest = null;
  let active = null;
  let dragon = null;
  let lastFire = null;
  let lastFireSample = -Infinity;
  const transitions = new Map();
  const humanAsks = new Map();
  const pending = new Map();

  function forgetDragon() {
    dragon = null;
    lastFire = null;
  }

  function finish(effect, outcome) {
    if (active !== effect) return;
    active = null;
    if (outcome === 'cancelled') effect.handle.cancel();
    if (outcome === 'completed' && effect.move === 'dragonRest') forgetDragon();
    wake();
  }

  function start(animal, move, args, label, replay = null) {
    const handle = invoke(move, args);
    if (!handle) return false;
    if (handle.skipped) {
      if (move === 'dragonRest' && handle.completed) forgetDragon();
      return false;
    }
    const effect = { animal, move, handle, label, replay };
    active = effect;
    Promise.resolve(handle.done).then(
      completed => finish(effect, completed === false ? 'interrupted' : 'completed'),
      () => finish(effect, 'interrupted'),
    );
    return true;
  }

  function cancelReplay() {
    if (active?.replay) finish(active, 'cancelled');
    for (const [animal, queued] of pending) {
      if (queued.replay) pending.delete(animal);
    }
  }

  function setReplayAllowed(allowed) {
    replayAllowed = allowed;
    if (!allowed) cancelReplay();
  }

  function ready() {
    return enabled && connected && Number.isFinite(sample) && sample >= snapshotAfter;
  }

  function requireFreshSnapshot() {
    snapshotAfter = Math.max(wallClock(), sample + 1);
    oldest = null;
    transitions.clear();
    humanAsks.clear();
    pending.clear();
    if (active) finish(active, 'cancelled');
    lastFire = null;
  }

  function setEnabled(next) {
    if (next === enabled) return;
    enabled = next;
    liveSince = enabled && connected ? wallClock() : Infinity;
    if (!enabled || snapshotAfter !== -Infinity) requireFreshSnapshot();
  }

  function resetWorld() {
    setEnabled(false);
    forgetDragon();
  }

  function setConnection(next) {
    if (next === connected) return;
    connected = next;
    liveSince = connected && enabled ? wallClock() : Infinity;
    if (!connected) requireFreshSnapshot();
  }

  function addTask(team, id, subject, since) {
    if (!teams.has(team) || !id) return;
    blockedTasks.set(taskKey(team, id), { label: activity(team, id, subject), since });
  }

  function updateOldest() {
    oldest = null;
    for (const problem of snapshotProblems) oldest = earlier(oldest, problem);
    for (const [key, problem] of blockedTasks) {
      if (!transitions.has(key)) oldest = earlier(oldest, problem);
    }
    for (const problem of transitions.values()) {
      if (problem.blocked && teams.has(problem.label.team)) oldest = earlier(oldest, problem);
    }
  }

  function setSnapshot(snapshot) {
    const at = Date.parse(snapshot.at);
    if (!enabled || !Number.isFinite(at) || at < Math.max(sample, snapshotAfter)) return;
    sample = at;
    for (const [key, change] of transitions) {
      if (change.at <= sample) transitions.delete(key);
    }
    teams = new Map();
    agents = new Map();
    blockedTasks = new Map();
    for (const project of snapshot.projects ?? []) {
      for (const team of project.teams ?? []) {
        teams.set(team.id, project.id);
        for (const agent of team.agents ?? []) {
          agents.set(agent.id, { team: team.id, cto: team.name === 'cto', lead: agent.kind === 'lead' });
          for (const task of agent.tasks ?? []) {
            if (task.status === 'blocked') addTask(team.id, task.id, task.title, task.since);
          }
        }
      }
    }
    for (const row of snapshot.blocked ?? []) addTask(row.team, row.task, row.title, row.since);

    snapshotProblems = [];
    const blockedDates = new Set([...blockedTasks.values()].map(({ label, since }) => taskKey(label.team, since)));
    const asks = new Map();
    for (const item of snapshot.trouble ?? []) {
      const member = agents.get(item.agent ?? item.asker);
      const team = item.team ?? member?.team;
      if (!teams.has(team)) continue;
      const approvalId = item.kind === 'approval' ? /^Approval (A\d+) pending$/.exec(item.text)?.[1] : null;
      const id = item.id ?? approvalId;
      const problem = { label: activity(team, id, item.subject ?? item.text), since: item.since };
      if (item.kind === 'approval') {
        snapshotProblems.push(problem);
      } else if (item.kind === 'blocked') {
        if (!blockedDates.has(taskKey(team, item.since))) snapshotProblems.push(problem);
      } else if (item.kind === 'human_ask') {
        const project = teams.get(team);
        if (!asks.has(project)) asks.set(project, new Map());
        asks.get(project).set(item.key ?? id ?? team, problem);
      }
    }

    const projects = new Set();
    for (const project of snapshot.projects ?? []) {
      projects.add(project.id);
      const observed = asks.get(project.id);
      if (Number.isInteger(project.human_ask_count)) {
        humanAsks.set(project.id, observed ?? new Map());
      } else if (observed) {
        humanAsks.set(project.id, new Map([...(humanAsks.get(project.id) ?? []), ...observed]));
      }
      for (const problem of humanAsks.get(project.id)?.values() ?? []) {
        if (teams.has(problem.label.team)) snapshotProblems.push(problem);
      }
    }
    for (const project of humanAsks.keys()) {
      if (!projects.has(project)) humanAsks.delete(project);
    }
    updateOldest();
  }

  function event(event, replay = false) {
    if (!ready() || (replay && !replayAllowed)) return;
    const at = Date.parse(event.at);
    if (!Number.isFinite(at) || (!replay && at < liveSince)) return;
    if (!replay) {
      cancelReplay();
      if (at > sample && event.task && ['task_blocked', 'task_unblocked'].includes(event.kind)) {
        const member = agents.get(event.to);
        if (member) {
          transitions.set(taskKey(member.team, event.task), {
            label: activity(member.team, event.task, event.subject || event.title),
            at, since: event.at, blocked: event.kind === 'task_blocked',
          });
          updateOldest();
        }
      }
    }

    const sender = agents.get(event.from);
    if (event.kind === 'task_accepted') {
      const team = agents.get(event.to)?.team ?? sender?.team;
      enqueue('whale', 'whaleDance', activity(team, event.task ?? event.ref, event.subject || event.title));
    } else if (sender?.cto && sender.lead && ['task_assigned', 'message'].includes(event.kind)) {
      const id = event.kind === 'message' ? event.ref : event.task ?? event.ref;
      enqueue('lion', 'lionRoar', activity(sender.team, id, event.subject || event.title));
    }

    function enqueue(animal, move, label) {
      const previous = pending.get(animal);
      if (previous && ((replay && !previous.replay) || (replay === Boolean(previous.replay) && at < previous.at))) return;
      // An intentional replay opens its own window. A live event keeps aging
      // while it waits for a courier, even before it reaches this scheduler.
      const age = replay ? 0 : Math.max(0, wallClock() - at);
      pending.set(animal, { at, expires: clock() + queueAge - age, move, label, replay: replay ? event : null });
    }
  }

  function tick() {
    if (!ready()) return;
    const now = clock();
    const repeatDue = lastFire === null || (sample > lastFireSample && now - lastFire >= repeatDragon);
    const dragonDue = oldest && (!sameProblem(oldest, dragon) || repeatDue);
    if (active?.replay && dragonDue) cancelReplay();
    if (active) return;
    if (dragonDue) {
      cancelReplay();
      if (start('dragon', 'dragonFire', [oldest.label.team], oldest.label)) {
        dragon = oldest;
        lastFire = now;
        lastFireSample = sample;
        return;
      }
    } else if (!oldest && dragon && start('dragon', 'dragonRest', [], null)) return;
    for (const animal of ['whale', 'lion']) {
      const entry = pending.get(animal);
      if (!entry) continue;
      pending.delete(animal);
      if (now < entry.expires && start(animal, entry.move, [], entry.label, entry.replay)) return;
    }
  }

  function getAnimalActivity(animal) {
    if (!ready()) return null;
    if (animal === 'dragon') return lastFire !== null && sameProblem(dragon, oldest) ? dragon.label : null;
    return active?.animal === animal ? active.label : null;
  }

  const replayEvent = () => active?.replay ?? null;
  return { setEnabled, resetWorld, setConnection, setSnapshot, event, tick,
    setReplayAllowed, cancelReplay, replayEvent, getAnimalActivity };
}
