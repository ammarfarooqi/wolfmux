import { ageText, timeSince } from './model.mjs';
import { createTaskBoardReader } from './task-board.mjs';
import {
  STOPS, STOP_LABEL, parcelEventBatch, parcelEvents, parcelQuestionEvents, parcelView, waitingMessage,
} from './parcel-line-model.mjs';

const ACTIVITY_TEXT = {
  'whale.deliver': 'arrived', 'courier.pickup': 'started', 'dragon.block': 'became blocked',
  'courier.return': 'was unblocked', 'lion.review': 'went to review', 'chest.coins': 'was closed',
  'bell.question': 'is waiting for your answer',
};
const STOP_ICON = {
  open: 'M3 7l9-5 9 5v10l-9 5-9-5V7l9 5 9-5M12 12v10M7.5 4.5l9 5v4',
  in_progress: 'M14 6l4 4 4-4a6 6 0 0 1-8 8L7 21a2.8 2.8 0 0 1-4-4l7-7a6 6 0 0 1 8-8Z',
  review: 'M2 12Q12-3 22 12Q12 27 2 12M15 12a3 3 0 1 1-6 0a3 3 0 1 1 6 0',
  blocked: 'M5 10h14v11H5zM8 10V7a4 4 0 0 1 8 0v3M12 14v3',
  closed: 'M4 13l5 5L20 6',
};

function activityText(event) {
  return event.type === 'summary' ? event.count + ' tasks changed' :
    event.key.split('/').at(-1) + ' ' + ACTIVITY_TEXT[event.type];
}

function captionText(event) {
  return event.title ? event.title + ' · ' + ACTIVITY_TEXT[event.type] : activityText(event);
}

function element(tag, className, text) {
  const el = document.createElement(tag);
  if (className) el.className = className;
  if (text != null) el.textContent = text;
  return el;
}

function button(text, activate, key) {
  const el = element('button', '', text);
  el.type = 'button';
  if (key) el.dataset.parcelFocus = key;
  el.addEventListener('click', (event) => activate(event.currentTarget));
  return el;
}

function stopIcon(key) {
  const namespace = 'http://www.w3.org/2000/svg';
  const icon = document.createElementNS(namespace, 'svg');
  icon.setAttribute('viewBox', '0 0 24 24');
  icon.setAttribute('width', '18');
  icon.setAttribute('height', '18');
  icon.setAttribute('aria-hidden', 'true');
  icon.setAttribute('fill', 'none');
  icon.setAttribute('stroke', 'currentColor');
  icon.setAttribute('stroke-width', '2.2');
  icon.setAttribute('stroke-linecap', 'round');
  icon.setAttribute('stroke-linejoin', 'round');
  const path = document.createElementNS(namespace, 'path');
  path.setAttribute('d', STOP_ICON[key]);
  icon.append(path);
  return icon;
}

function replaceContent(container, children, fallback) {
  const focused = document.activeElement;
  const key = container.contains(focused) && focused.dataset.parcelFocus;
  container.replaceChildren(...children);
  if (key) {
    const replacement = [...container.querySelectorAll('[data-parcel-focus]')]
      .find((item) => item.dataset.parcelFocus === key && !item.disabled);
    (replacement || fallback)?.focus({ preventScroll: true });
  }
}

function replaceOptions(select, label, entries) {
  const previous = select.value;
  const choices = [['', label], ...entries];
  if (select.options.length === choices.length && choices.every(([value, text], index) =>
    value === select.options[index].value && text === select.options[index].text)) return;
  select.replaceChildren(...choices.map(([value, name]) => new Option(name, value)));
  if (choices.some(([value]) => value === previous)) select.value = previous;
}

function scopeFromAddress(value) {
  if (value === 'all') return {};
  const parts = value?.split('/');
  if (!parts?.every(Boolean)) return;
  if (parts.length === 2) return { team: value, name: parts[1] };
  if (parts.length === 3) return { team: parts.slice(0, 2).join('/'), agent: value, name: parts.slice(1).join(' / ') };
}

function writeScopeAddress(value) {
  const url = new URL(window.location.href);
  if (value) url.searchParams.set('board', value);
  else url.searchParams.delete('board');
  window.history.replaceState(window.history.state, '', url);
}

export function createParcelActivity() {
  const root = element('section', 'parcel-activity');
  const list = element('ol');
  root.append(element('h3', '', 'Parcel Line changes'), list);
  root.hidden = true;
  let recent = [];
  return {
    root,
    add(events) {
      recent = [...events].reverse().concat(recent).slice(0, 12);
      list.replaceChildren(...recent.map((event) => element('li', '',
        activityText(event) + (event.title ? ' · ' + event.title : ''))));
      root.hidden = !recent.length;
    },
  };
}

export function createParcelLine({ request, showQuestion, getRequests, showAlerts, showActivity, onEvents, watchDialog,
  sceneFactory }) {
  const dialog = element('dialog', 'parcel-line');
  dialog.setAttribute('aria-labelledby', 'parcel-line-title');
  const toolbar = element('header', 'parcel-toolbar');
  const heading = element('h1', '', 'Parcel Line');
  heading.id = 'parcel-line-title';
  heading.tabIndex = -1;
  const back = button('Back to Map', () => dialog.close());
  back.className = 'parcel-back';
  const scopePicker = element('select', 'parcel-scope');
  scopePicker.setAttribute('aria-label', 'Board scope');
  const filters = element('div', 'parcel-filters');
  filters.id = 'parcel-filters';
  filters.hidden = true;
  const filterToggle = button('Filter', () => {
    filters.hidden = !filters.hidden;
    filterToggle.setAttribute('aria-expanded', String(!filters.hidden));
  });
  filterToggle.setAttribute('aria-expanded', 'false');
  filterToggle.setAttribute('aria-controls', filters.id);
  const activityEntry = button('Activity', () => {
    dialog.addEventListener('close', () => showActivity?.(), { once: true });
    dialog.close();
  });
  const team = element('select');
  const agent = element('select');
  const search = element('input');
  search.type = 'search';
  search.placeholder = 'Find a task or agent';
  search.maxLength = 100;
  search.setAttribute('aria-label', 'Find a task or agent');
  team.setAttribute('aria-label', 'Team');
  agent.setAttribute('aria-label', 'Agent');
  const clear = button('Clear filters', () => {
    team.value = agent.value = search.value = '';
    applyFilters();
  });
  clear.hidden = true;
  toolbar.append(heading, scopePicker, search, filterToggle, activityEntry, back);
  filters.append(team, agent, clear);
  const info = element('span', 'parcel-connection');
  info.setAttribute('role', 'status');
  const recoverScope = button('All teams', () => {
    start({});
    scopePicker.focus({ preventScroll: true });
  });
  recoverScope.hidden = true;
  const changeLine = element('span', 'parcel-change');
  changeLine.hidden = true;
  changeLine.setAttribute('aria-hidden', 'true');
  toolbar.append(changeLine, info, recoverScope);

  const stage = element('section', 'parcel-stage');
  stage.setAttribute('aria-label', 'Task stops');
  const world = element('div', 'parcel-world');
  world.setAttribute('aria-hidden', 'true');
  stage.append(world);
  const signs = new Map();
  for (const [key, label] of STOPS) {
    const stop = element('section', 'parcel-stop');
    stop.dataset.stop = key;
    const bar = element('header', 'parcel-stop-bar');
    const title = element('h2', '', label);
    const count = element('span', 'parcel-count', '—');
    const visit = button('See all', (trigger) => openList(key, trigger), 'stop-' + key);
    visit.setAttribute('aria-label', 'See all ' + label.toLowerCase() + ' tasks');
    visit.disabled = true;
    bar.append(stopIcon(key), title, count, visit);
    const rows = element('ul', 'parcel-preview');
    stop.append(bar, rows);
    stage.append(stop);
    signs.set(key, { count, rows, visit });
  }

  const table = element('section', 'parcel-table');
  const tableTitle = element('h2', '', 'Waiting on you');
  const requestEntry = button('See all', (trigger) => {
    beginSheet(trigger);
    sheet.dataset.view = 'waits';
    sheetTitle.textContent = 'Waiting on you';
    sheetBack.hidden = true;
    renderWaitingSheet();
    sheetTitle.focus();
  });
  const waitHeading = element('header');
  const waitingCount = element('span', 'parcel-wait-count', '—');
  const waitingAge = element('span', '', '');
  waitHeading.append(tableTitle, waitingCount, waitingAge);
  requestEntry.className = 'parcel-wait-more';
  const waitRows = element('ul', 'parcel-wait-rows');
  table.append(waitHeading, waitRows, requestEntry);

  const announcement = element('p', 'parcel-sr');
  announcement.setAttribute('role', 'status');
  const main = element('div', 'parcel-body');
  main.append(table, stage);
  dialog.append(toolbar, filters, main, announcement);

  const sheet = element('dialog', 'parcel-sheet');
  sheet.setAttribute('aria-labelledby', 'parcel-sheet-title');
  const sheetHeader = element('header');
  const sheetTitle = element('h2');
  sheetTitle.id = 'parcel-sheet-title';
  sheetTitle.tabIndex = -1;
  const sheetBack = button('Back to tasks', () => listStop && showList(listStop));
  const closeSheet = button('Close', () => sheet.close());
  sheetHeader.append(sheetTitle, sheetBack, closeSheet);
  const sheetBody = element('div', 'parcel-sheet-body');
  sheet.append(sheetHeader, sheetBody);
  watchDialog?.(dialog);
  watchDialog?.(sheet);
  document.body.append(dialog, sheet);

  let scope = {};
  let scopes = new Map();
  let opener;
  let sheetOpener;
  let model;
  let board;
  let scene;
  let sceneLoad;
  let listStop;
  let taskRequest;
  let typing;
  const reader = createTaskBoardReader(request, update);

  function populateFilters() {
    const directory = board?.directory ?? [];
    const repeated = new Set(directory.filter((entry, index) =>
      directory.findIndex(({ name }) => name === entry.name) !== index).map(({ name }) => name));
    replaceOptions(team, 'All teams', directory.map(({ id, name, project }) =>
      [id, repeated.has(name) ? name + ' · ' + project : name]));
    const matching = directory.filter(({ id }) => !scope.team && !team.value || id === (scope.team || team.value));
    replaceOptions(agent, 'All agents', matching.flatMap(({ agents, name }) =>
      agents.map(({ id, role }) => [id, matching.length > 1 ? role + ' · ' + name : role])));
  }

  function selectScope() {
    const current = scope.agent || scope.team || '';
    const entries = [...scopes];
    if (current && !scopes.has(current)) entries.push([current, scope]);
    replaceOptions(scopePicker, 'All teams', entries.map(([key, { name }]) => [key, name]));
    scopePicker.value = current;
  }

  function populateScopes(directory) {
    const names = new Set();
    const repeated = new Set();
    for (const { name } of directory) {
      if (names.has(name)) repeated.add(name);
      names.add(name);
    }
    scopes = new Map(directory.flatMap(({ id, agents, project, name }) => {
      const label = repeated.has(name) ? name + ' · ' + project : name;
      return [[id, { team: id, name: label }], ...agents.map(({ id: agent, role }) =>
        [agent, { team: id, agent, name: label + ' / ' + role }])];
    }));
    selectScope();
  }

  function applyFilters() {
    stopTyping();
    scene?.stopEvents?.();
    clear.hidden = !team.value && !agent.value && !search.value.trim();
    reader.setFilters({ team: team.value, agent: agent.value, search: search.value });
  }

  function stopTyping() {
    clearTimeout(typing);
    typing = undefined;
  }

  function reset() {
    stopTyping();
    board = undefined;
    model = undefined;
    scene?.stopEvents?.();
    scene?.showState();
    team.value = agent.value = search.value = '';
    filters.hidden = clear.hidden = true;
    filterToggle.setAttribute('aria-expanded', 'false');
    announcement.textContent = '';
    changeLine.hidden = true;
    info.textContent = 'Reading tasks…';
    recoverScope.hidden = true;
    populateFilters();
    for (const { visit, count, rows } of signs.values()) {
      visit.disabled = true;
      count.textContent = '—';
      rows.replaceChildren();
    }
    waitingCount.textContent = '—';
    waitingAge.textContent = '';
    waitRows.replaceChildren();
  }

  function start(nextScope, trigger) {
    const opening = !dialog.open;
    scope = nextScope;
    stage.dataset.scope = scope.agent ? 'agent' : scope.team ? 'team' : 'all';
    reset();
    selectScope();
    team.hidden = Boolean(scope.team || scope.agent);
    agent.hidden = Boolean(scope.agent);
    writeScopeAddress(scope.agent || scope.team || 'all');
    if (opening) {
      opener = trigger;
      back.textContent = !trigger ? 'Back to Map' : scope.agent ? 'Back to agent' : scope.team ? 'Back to team' : 'Back to Map';
      dialog.showModal();
      heading.focus({ preventScroll: true });
      if (sceneFactory) scene = sceneFactory(world);
      else {
        const loading = import('../scene/parcel-line/scene.mjs');
        sceneLoad = loading;
        loading.then(({ createParcelScene }) => {
          if (!dialog.open || sceneLoad !== loading) return;
          scene = createParcelScene(world);
          scene.showState(model);
        }).catch(() => {
          if (sceneLoad === loading) world.replaceChildren();
        });
      }
    }
    dialog.scrollTop = 0;
    const fixed = {};
    if (scope.team) fixed.team = scope.team;
    if (scope.agent) fixed.agent = scope.agent;
    reader.open(fixed);
  }

  function taskButton(task, where) {
    const item = button('', (trigger) => openTask(task.key, trigger), where + '-' + task.key);
    item.className = 'parcel-task';
    const title = element('strong', '', task.title || 'Task title unknown');
    const metadata = [task.role, task.team_name, task.id].filter(Boolean).join(' · ');
    item.append(title, element('span', '', metadata));
    if (where === 'list') item.append(element('span', '', task.since ?
      'Entered this state ' + ageText(timeSince(task.since)) : 'Time in state unknown'));
    if (task.blockers?.length) item.append(element('small', '', 'Waits for ' + task.blockers.join(', ')));
    else if (task.questions?.length) item.append(element('small', '', 'Question waiting'));
    return item;
  }

  function taskRows(tasks, where) {
    return tasks.map((task) => {
      const row = element('li');
      row.append(taskButton(task, where));
      return row;
    });
  }

  function waitingRows(waits) {
    return waits.map((wait) => {
      const question = wait.kind === 'question';
      const identity = wait.role || wait.task?.role;
      const title = wait.title || wait.task?.title || 'Question';
      const item = button('', (trigger) => {
        if (question) showQuestion?.(trigger, wait.key);
        else openAlerts();
      }, 'wait-' + wait.key);
      item.className = 'parcel-wait';
      if (question) {
        item.dataset.parcelQuestion = '';
        item.dataset.questionKey = wait.key;
      }
      item.append(element('span', '', [identity, wait.task?.team_name, wait.since ? ageText(timeSince(wait.since)) : null]
        .filter(Boolean).join(' · ')), element('strong', '', title),
      element('span', 'parcel-wait-action', question ? 'Answer' : 'View alert'));
      const row = element('li');
      row.append(item);
      return row;
    });
  }

  function fillWaits() {
    const { waits, waitingTotal, waitingReady, waitingAlertAge } = model;
    waitingCount.textContent = waitingTotal == null || !waitingReady && waitingAlertAge === null && waitingTotal === 0 ?
      '—' : (waitingReady ? '' : '≥') + waitingTotal.toLocaleString();
    waitingAge.textContent = waitingAlertAge > 60 ? 'Alerts last read ' + ageText(waitingAlertAge) : '';
    table.dataset.waits = String(Math.min(waits.length, 3));
    const rows = waitingRows(waits.slice(0, 3));
    requestEntry.disabled = !waits.length;
    replaceContent(waitRows, rows.length ? rows : [element('li', 'parcel-empty', waitingMessage(model))], requestEntry);
    if (sheet.open && sheet.dataset.view === 'waits') renderWaitingSheet();
  }

  function renderWaitingSheet() {
    const rows = element('ul', 'parcel-sheet-tasks');
    rows.append(...waitingRows(model?.waits ?? []));
    replaceContent(sheetBody, rows.children.length ? [rows] : [element('p', '', waitingMessage(model))], closeSheet);
  }

  function showEvents(events) {
    changeLine.hidden = true;
    if (!events.length) return;
    const { effects, activity } = parcelEventBatch(events);
    onEvents?.(activity);
    announcement.textContent = activity.map(activityText).join('. ');
    const captions = [];
    if (!effects.length) {
      scene?.stopEvents?.();
      captions.push(captionText(activity[0]));
    }
    for (const event of effects) {
      const label = captionText(event);
      if (!scene?.playEvent(event, label)) captions.push(label);
      dialog.dispatchEvent(new CustomEvent('parcel-sound', {
        bubbles: true, detail: { type: event.type, hook: event.type, key: event.key },
      }));
    }
    if (captions.length) {
      changeLine.textContent = captions.join(' · ');
      changeLine.hidden = false;
    }
  }

  function update({ board: data, previous, connection }) {
    if (!dialog.open || document.hidden) return;
    if (connection === 'gone') {
      if (sheet.open) sheet.close();
      reset();
      info.textContent = 'This team is not on the Map any more';
      recoverScope.hidden = false;
      return;
    }
    if (!data) {
      info.textContent = 'Tasks unavailable. Reconnecting…';
      return;
    }
    board = data;
    populateScopes(data.directory ?? []);
    const previousModel = model;
    model = parcelView(data, { attention: getRequests?.(), team: scope.team || team.value,
      agent: scope.agent || agent.value });
    populateFilters();
    const when = ageText(timeSince(data.at));
    const suffix = data.unavailable.length ? ' · Could not read ' + data.unavailable.join(', ') : '';
    info.textContent = (connection === 'stale' ? 'Reconnecting · last read ' : 'Read ') + when + suffix;
    for (const { key, count, tasks } of model.stops) {
      const sign = signs.get(key);
      sign.count.textContent = (data.unavailable.length ? '≥' : '') + count.toLocaleString();
      sign.visit.disabled = false;
      if (key !== 'closed') {
        const shown = tasks.slice(0, 1);
        replaceContent(sign.rows, shown.length ? taskRows(shown, 'preview') : [
          element('li', 'parcel-empty', data.unavailable.length ? 'No tasks available' : 'No tasks here'),
        ], sign.visit);
      }
    }
    fillWaits();
    if (sheet.open && listStop && !taskRequest && sheet.dataset.view === 'list') renderList();
    if (connection === 'live' && previous) {
      showEvents([...parcelEvents(previous, data), ...parcelQuestionEvents(previousModel, model)]);
    }
    scene?.showState(model);
  }

  function beginSheet(trigger) {
    if (sheet.open) return;
    listStop = undefined;
    sheetOpener = trigger;
    sheet.showModal();
  }

  function openList(key, trigger) {
    beginSheet(trigger);
    showList(key);
  }

  function showList(key) {
    taskRequest?.abort();
    taskRequest = undefined;
    listStop = key;
    sheet.dataset.view = 'list';
    sheetTitle.textContent = STOP_LABEL[key];
    sheetBack.hidden = true;
    renderList();
    sheetTitle.focus();
  }

  function renderList() {
    const stop = model?.stops.find(({ key }) => key === listStop);
    if (!stop) return;
    const list = element('ul', 'parcel-sheet-tasks');
    list.append(...taskRows(stop.tasks, 'list'));
    const children = list.children.length ? [list] : [element('p', '', board.unavailable.length ?
      'No tasks available for this stop' : 'No tasks match these filters')];
    if (listStop === 'closed' && board.done.pages > 1) {
      const paging = element('nav', 'parcel-paging');
      paging.setAttribute('aria-label', 'Done pages');
      const { page, pages } = board.done;
      const previous = button('Previous', () => reader.setFilters({ page: page - 1 }), 'previous');
      const next = button('Next', () => reader.setFilters({ page: page + 1 }), 'next');
      previous.disabled = page <= 1;
      next.disabled = page >= pages;
      paging.append(previous, element('span', '', 'Page ' + page + ' of ' + pages), next);
      children.unshift(paging);
    }
    replaceContent(sheetBody, children, closeSheet);
  }

  function taskDetails(task) {
    sheetTitle.textContent = task.title || 'Task title unknown';
    const metadata = [task.id, STOP_LABEL[task.status], task.role, task.team_name,
      Number.isInteger(task.priority) ? 'P' + task.priority : null, task.class].filter(Boolean);
    const status = element('p', 'parcel-status', metadata.join(' · '));
    const age = element('p', '', task.since ? 'Entered this state ' + ageText(timeSince(task.since)) : 'Time in state unknown');
    const content = [status, age];
    if (task.block_reason) content.push(element('p', 'parcel-reason', task.block_reason));
    if (task.failed) content.push(element('p', '', 'Closed as failed'));
    if (task.blockers?.length) {
      const blockers = element('ul', 'parcel-dependencies');
      for (const id of task.blockers) {
        const row = element('li');
        row.append(button('Open ' + id, (trigger) => openTask(task.project + '/' + id, trigger), 'dependency-' + id));
        blockers.append(row);
      }
      content.push(element('h3', '', 'Waiting on tasks'), blockers);
    }
    for (const question of task.questions ?? []) {
      content.push(button('Read question ' + question.id, (trigger) =>
        showQuestion?.(trigger, JSON.stringify([task.project, question.id]))));
    }
    if (task.approval_since) content.push(button('View agent’s permission request', openAlerts));
    sheetBody.replaceChildren(...content);
  }

  function openAlerts() {
    if (sheet.open) sheet.close();
    dialog.addEventListener('close', () => showAlerts?.(), { once: true });
    dialog.close();
  }

  async function openTask(key, trigger) {
    beginSheet(trigger);
    taskRequest?.abort();
    const controller = new AbortController();
    taskRequest = controller;
    sheet.dataset.view = 'task';
    sheetBack.hidden = !listStop;
    sheetTitle.textContent = key.split('/').at(-1);
    sheetTitle.focus();
    sheetBody.replaceChildren(element('p', '', 'Reading task…'));
    try {
      const task = await reader.detail(key, controller.signal);
      if (!controller.signal.aborted) taskDetails(task);
    } catch {
      if (!controller.signal.aborted) sheetBody.replaceChildren(element('p', '', 'Task unavailable'));
    } finally {
      if (taskRequest === controller) taskRequest = undefined;
    }
  }

  scopePicker.addEventListener('change', () => start(scopes.get(scopePicker.value) ?? {}));
  team.addEventListener('change', () => { agent.value = ''; populateFilters(); applyFilters(); });
  agent.addEventListener('change', applyFilters);
  search.addEventListener('input', () => {
    stopTyping();
    typing = setTimeout(applyFilters, 180);
  });
  dialog.addEventListener('keydown', (event) => {
    if (event.key === '/' && !event.altKey && !event.ctrlKey && !event.metaKey && !event.isComposing &&
      !event.target.matches('input, select, textarea')) {
      event.preventDefault();
      search.focus();
    }
  });
  dialog.addEventListener('close', () => {
    if (dialog.open) return;
    if (sheet.open) sheet.close();
    stopTyping();
    reader.close();
    writeScopeAddress();
    scene?.dispose();
    scene = undefined;
    sceneLoad = undefined;
    const replacement = [...document.querySelectorAll('[data-parcel-entry]')]
      .find((entry) => entry.dataset.parcelEntry === opener?.dataset.parcelEntry);
    (opener?.isConnected ? opener : replacement ?? document.querySelector('[data-parcel-entry="all"]'))
      ?.focus({ preventScroll: true });
  });
  sheet.addEventListener('close', () => {
    if (sheet.open) return;
    const fallback = signs.get(listStop)?.visit ?? heading;
    listStop = undefined;
    taskRequest?.abort();
    taskRequest = undefined;
    if (dialog.open) (sheetOpener?.isConnected ? sheetOpener : fallback)?.focus({ preventScroll: true });
  });

  return {
    restore() {
      const saved = scopeFromAddress(new URLSearchParams(window.location.search).get('board'));
      if (saved) start(saved);
    },
    entry(scope = {}, label = 'Parcel Line') {
      const entry = button(label, (trigger) => start(scope, trigger), 'parcel-entry');
      entry.className = 'parcel-entry';
      entry.dataset.parcelEntry = scope.agent || scope.team || 'all';
      entry.setAttribute('aria-haspopup', 'dialog');
      return entry;
    },
  };
}
