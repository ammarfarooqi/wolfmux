const workKinds = new Set([
  'editing', 'running', 'testing', 'reading', 'searching', 'messaging', 'thinking', 'waiting', 'finished', 'other',
]);

export function workStep(value) {
  if (typeof value?.text !== 'string' || !value.text.trim()) return null;
  if (typeof value.at !== 'string' || !Number.isFinite(Date.parse(value.at))) return null;
  const kind = workKinds.has(value.kind) ? value.kind : 'other';
  const result = kind === 'testing' && ['passed', 'failed'].includes(value.result) ? value.result : null;
  return { kind, text: value.text, at: value.at, result };
}

export function workHistory(steps) {
  if (!Array.isArray(steps)) return [];
  const history = [];
  const genericCommand = (step) => step?.kind === 'running' && step.text === 'Running a command';
  for (const step of steps.map(workStep).filter(Boolean).slice(0, 5)) {
    const previous = history.at(-1);
    if (genericCommand(step) && genericCommand(previous)) previous.repeats = (previous.repeats ?? 1) + 1;
    else history.push(step);
  }
  return history.map(({ repeats, ...step }) => repeats ? { ...step, text: 'Ran ' + repeats + ' commands' } : step);
}

export function createAgentWorkPoller(requestAgent, onUpdate) {
  const pollInterval = 3000;
  const quickInterval = 250;
  const maxQuickRetries = 8;
  let record = null;
  let active = null;
  let quickRetries = 0;

  function stop() {
    if (!active) return;
    clearInterval(active.timer);
    clearTimeout(active.retryTimer);
    active.controller.abort();
    active = null;
  }

  function follow(agent, enabled) {
    if (agent !== (record?.agent ?? null)) {
      record = agent ? { agent, answer: null, failed: false } : null;
      quickRetries = 0;
    }
    const target = enabled && requestAgent ? agent : null;
    if (target === (active?.agent ?? null)) return;
    stop();
    if (!target) return;

    const controller = new AbortController();
    const session = { agent: target, controller, pending: false, timer: null, retryTimer: null };
    const { signal } = controller;
    active = session;

    async function poll() {
      if (session.pending || active !== session) return;
      session.pending = true;
      try {
        const answer = await requestAgent(target, signal);
        if (active !== session || signal.aborted || answer?.agent !== target) return;
        record = { agent: target, answer, failed: false };
      } catch {
        if (active !== session || signal.aborted) return;
        if (!record.answer && !record.failed && quickRetries < maxQuickRetries) {
          clearInterval(session.timer);
          session.timer = null;
          session.retryTimer = setTimeout(() => {
            if (active !== session) return;
            session.retryTimer = null;
            quickRetries += 1;
            void poll();
          }, quickInterval);
          return;
        }
        record = { ...record, failed: true };
      } finally {
        session.pending = false;
        if (active === session && session.timer === null && session.retryTimer === null) {
          session.timer = setInterval(poll, pollInterval);
        }
      }
      onUpdate();
    }

    session.timer = setInterval(poll, pollInterval);
    void poll();
  }

  return {
    follow,
    current(agent) {
      return record?.agent === agent ? record : null;
    },
    dispose() {
      stop();
      record = null;
    },
  };
}
