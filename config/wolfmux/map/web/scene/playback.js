const idleDelay = 20_000;
const replaySpacing = 5_000;
const recentWindow = 15 * 60_000;
const maxActive = 6;
const maxRemembered = 2048;
const eventLabels = new Set(['question', 'answer', 'merge ask', 'report', 'done', 'blocked', 'task', 'message']);

export function letterText(event, endpoint) {
  const humanExchange = event.from === 'human' || event.to === 'human';
  const sender = endpoint(event.from);
  const recipient = endpoint(event.to);
  const sameTeam = sender?.teamId && sender.teamId === recipient?.teamId;
  function name(id, person) {
    if (id === 'human') return 'you';
    if (humanExchange && person?.isCtoLead) return 'your CTO';
    const parts = typeof id === 'string' ? id.split('/').filter(Boolean) : [];
    const fallback = parts.slice(sameTeam ? -1 : -2).join(' ');
    const text = (sameTeam ? person?.role : person?.name) || fallback;
    return text.replace(/[/>]+/g, ' ').replace(/\s+/g, ' ').trim() || 'unknown';
  }
  const what = eventLabels.has(event.what) ? event.what
    : event.kind.startsWith('task_') ? 'task' : 'message';
  const title = (event.title ?? event.subject ?? '').replace(/\s+/g, ' ').trim();
  const route = `${name(event.from, sender)} → ${name(event.to, recipient)}`;
  return { caption: what === 'message' ? route : `${what} · ${route}`, title };
}

export function createPlayback({ play, invalidate, startAt, reduced = false, replayAllowed = true }) {
  const active = new Set();
  const pending = [];
  const seen = new Set();
  let recent = [];
  let replayIndex = 0;
  let nextReplay = startAt + idleDelay;
  let suspended = false;

  function finish(entry, cancel = false) {
    if (!active.delete(entry)) return;
    if (cancel) entry.effect.cancel?.();
    entry.effect.dispose?.();
    invalidate();
  }

  function start(event, replay) {
    let effect;
    try {
      effect = play(event, replay);
    } catch {
      return;
    }
    if (!effect) return;
    const entry = { event, replay, effect };
    active.add(entry);
    Promise.resolve(effect.done).then(() => finish(entry), () => finish(entry));
  }

  function cancelReplay() {
    for (const entry of active) {
      if (entry.replay) finish(entry, true);
    }
  }

  function setReplayAllowed(allowed, now) {
    if (replayAllowed === allowed) return;
    replayAllowed = allowed;
    if (!allowed) cancelReplay();
    nextReplay = now + idleDelay;
    invalidate();
  }

  function accept(events, now) {
    const accepted = [];
    for (const event of events) {
      if (event.key && seen.has(event.key)) continue;
      if (event.key) {
        seen.add(event.key);
        if (seen.size > maxRemembered) seen.delete(seen.values().next().value);
      }
      accepted.push(event);
    }
    if (accepted.length) {
      cancelReplay();
      nextReplay = now + idleDelay;
      replayIndex = 0;
      if (!reduced) pending.push(...accepted);
      invalidate();
    }
    return accepted;
  }

  function setRecent(events) {
    if (!Array.isArray(events)) return;
    const next = recent[replayIndex]?.key;
    recent = events;
    const index = next ? recent.findIndex(({ key }) => key === next) : -1;
    replayIndex = index >= 0 ? index : 0;
  }

  function tick(now, sampleTime) {
    if (reduced || suspended) return;
    while (pending.length && active.size < maxActive) start(pending.shift(), false);
    if (!replayAllowed || active.size || pending.length || now < nextReplay || !recent.length) return;

    for (let checked = 0; checked < recent.length; checked += 1) {
      const candidate = recent[replayIndex];
      replayIndex = (replayIndex + 1) % recent.length;
      const time = Date.parse(candidate.at);
      if (!Number.isFinite(time) || time < sampleTime - recentWindow) continue;
      nextReplay = now + (replayIndex ? replaySpacing : idleDelay);
      start(candidate, true);
      return;
    }
  }

  function cancelActive(preserve = false) {
    const interrupted = [];
    for (const entry of active) {
      if (preserve && !entry.replay) interrupted.push(entry.event);
      finish(entry, true);
    }
    if (preserve && interrupted.length) pending.unshift(...interrupted);
  }

  function suspend() {
    suspended = true;
    cancelActive(!reduced);
  }

  function resume(now) {
    suspended = false;
    nextReplay = now + idleDelay;
    invalidate();
  }

  function setReduced(value, now) {
    reduced = value;
    nextReplay = now + idleDelay;
    if (reduced) {
      pending.length = 0;
      cancelActive();
    }
    invalidate();
  }

  function dispose() {
    suspended = true;
    pending.length = 0;
    cancelActive();
  }

  const moving = () => !suspended && (active.size > 0 || pending.length > 0);
  return { active, accept, setRecent, setReplayAllowed, tick, suspend, resume, setReduced, dispose, moving };
}
