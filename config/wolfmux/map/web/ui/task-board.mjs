const BOARD = '/api/board';

export function boardPath({ team, agent, search, needs, page, task } = {}) {
  const params = new URLSearchParams();
  if (task) {
    params.set('task', task);
  } else {
    if (team) params.set('team', team);
    if (agent) params.set('agent', agent);
    if (search) params.set('search', search.trim());
    if (needs) params.set('needs', '1');
    if (page > 1) params.set('page', page);
  }
  return params.size ? BOARD + '?' + params : BOARD;
}

/** Use the Map's authenticated request function. The reader owns no DOM or layout. */
export function createTaskBoardReader(request, update,
  { interval = 4000, visibility = globalThis.document } = {}) {
  let active = false;
  let scope;
  let filters;
  let current;
  let timer;
  let pending;

  function stopPending() {
    clearTimeout(timer);
    pending?.abort();
    pending = undefined;
  }

  async function refresh() {
    if (!active || visibility?.hidden) return;
    stopPending();
    const controller = new AbortController();
    pending = controller;
    const { signal } = controller;
    const selection = { ...filters, ...scope };
    const path = boardPath(selection);
    let board;
    try {
      board = await request(path, signal);
    } catch (error) {
      if (signal.aborted) return;
      if (error?.status === 404 && (selection.team || selection.agent)) {
        close();
        update({ connection: 'gone' });
        return;
      }
    }
    if (signal.aborted) return;
    pending = undefined;
    const previous = current;
    if (board) current = board;
    timer = setTimeout(refresh, interval);
    update({ board: current, previous, connection: board ? 'live' : current ? 'stale' : 'unavailable' });
  }

  function visibilityChanged() {
    if (visibility.hidden) stopPending();
    else if (active) refresh();
  }

  function close() {
    active = false;
    current = undefined;
    visibility?.removeEventListener('visibilitychange', visibilityChanged);
    stopPending();
  }

  return {
    open(nextScope = {}) {
      active = true;
      scope = { ...nextScope };
      filters = {};
      current = undefined;
      visibility?.addEventListener('visibilitychange', visibilityChanged);
      return refresh();
    },
    setFilters(nextFilters) {
      if (!active) return;
      filters = {
        ...filters,
        ...nextFilters,
        page: nextFilters.page ?? 1,
      };
      current = undefined;
      return refresh();
    },
    refresh,
    async detail(key, signal) {
      const result = await request(boardPath({ task: key }), signal);
      return result.task;
    },
    close,
  };
}
