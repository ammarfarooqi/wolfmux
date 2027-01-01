import { answerKey, createQuestions, questionTitle, unseenAnswer } from './questions.mjs';
import { githubAlertRow, githubSetupAlerts, mapWorkActor } from './github.mjs';
import { isReadingStateProblem } from './model.mjs';

const MAX_ITEMS = 20;
const POST_LIMIT = 10_000;
const POST_TIMED_OUT = Symbol('command list request timed out');
const CONFIRM_COMMAND = 'teamctl map confirm';
const CONTROL_CHARACTERS = /[\p{Cc}\p{Cf}\p{Cs}\p{Co}]/u;
const resultLabels = { done: 'Completed.', skipped: 'Skipped.', failed: 'Failed.', not_run: 'Did not run.' };
const humanWorkKinds = { human_ask: 'Question', approval: 'Permission requested', lead_down: 'Lead is down' };

export function needsHuman({ kind }) {
  return Object.hasOwn(humanWorkKinds, kind);
}

function needsHumanAlert(item) {
  return item.kind !== 'human_ask' && needsHuman(item);
}

export function workCount(snapshot, { includeQuestions = true } = {}) {
  return snapshot.trouble.filter(includeQuestions ? needsHuman : needsHumanAlert).length;
}

export function needsAlert(item) {
  return needsHumanAlert(item) || item.kind === 'github_pr';
}

export function drawerAlerts(snapshot) {
  const people = [];
  const pullRequests = [];
  for (const item of snapshot.trouble.filter(needsAlert)) {
    if (item.kind !== 'github_pr') people.push(item);
    else if (snapshot.github?.on) pullRequests.push(item);
  }
  return people.concat(pullRequests, githubSetupAlerts(snapshot.github));
}

export function alertCount(snapshot) {
  return drawerAlerts(snapshot).length;
}

export function reasonIsValid(reason) {
  const length = [...reason.trim()].length;
  return length >= 1 && length <= 1000 && !CONTROL_CHARACTERS.test(reason.replaceAll('\n', ''));
}

function terminalCommand(value) {
  return typeof value === 'string' && value.trim() && !CONTROL_CHARACTERS.test(value) ? value : CONFIRM_COMMAND;
}

function itemKey(item) {
  return JSON.stringify([item.project, item.agent, item.task]);
}

export function taskStatus(snapshot, item) {
  const isBlocked = snapshot.blocked?.some((row) => row.agent === item.agent && row.task === item.task);
  if (isBlocked) return 'blocked';
  for (const project of snapshot.projects ?? []) {
    for (const team of project.teams ?? []) {
      const agent = team.agents?.find(({ id }) => id === item.agent);
      if (!agent) continue;
      return agent.tasks?.find(({ id }) => id === item.task)?.status?.replaceAll('_', ' ') ?? 'unknown';
    }
  }
  return 'unknown';
}

function element(tag, className, value) {
  const node = document.createElement(tag);
  if (className) node.className = 'map-commands-' + className;
  if (value != null) node.textContent = value;
  return node;
}

function button(label, action, primary = false) {
  const node = element('button', primary ? 'primary' : 'button', label);
  node.type = 'button';
  node.addEventListener('click', action);
  return node;
}

function time(value) {
  const date = new Date(value);
  return value && Number.isFinite(date.getTime()) ? date.toLocaleString([], {
    month: 'short', day: 'numeric', hour: 'numeric', minute: '2-digit',
  }) : 'unknown';
}

function taskHeading(item) {
  const role = item.role ?? item.agent?.split('/').at(-1);
  const team = item.team?.split('/').at(-1);
  const title = element('strong', 'title', item.title || item.task);
  const meta = element('div', 'meta', [item.project, team, role, item.task].filter(Boolean).join(' / '));
  return [title, meta];
}

function describeBlock(item) {
  return [
    element('div', 'meta', 'Blocked since ' + time(item.since)),
    element('p', 'text', item.why || 'No reason recorded.'),
  ];
}

const itemErrors = {
  bad_reason: 'Enter a valid reason.',
  bad_item: 'Check this task before preparing again.',
  duplicate: 'This task appears twice.',
  not_blocked: 'This task is no longer blocked.',
  blocked_again: 'This task was blocked again since you looked.',
  no_such_task: 'This task could not be found.',
  other_assignee: 'This task has another assignee.',
  store_not_supported: 'This project does not support unblocking from the map.',
};

const answerErrors = {
  bad_reason: 'Enter an answer of up to 2,000 characters.',
  bad_item: 'Check this question before preparing again.',
  duplicate: 'This question appears twice.',
  not_open: 'This question is no longer open. Your draft has been kept.',
  changed: 'This question changed. Review it before preparing again.',
  no_such_ask: 'This question could not be found. Your draft has been kept.',
  store_not_supported: 'This project does not support answering from the map.',
};

function requestMessage(error) {
  if (error.status === 400) return 'This list is not valid.';
  if (error.status === 403) return 'The map key is no longer valid. Open the map again.';
  if (error.status === 404) return 'This list is no longer available.';
  if (error.status === 409 && error.data?.why === 'busy') return 'Another list is waiting.';
  if (error.status === 409 && error.data?.why === 'taken') return 'The terminal already took this list.';
  if (error.status === 409) return 'This list changed. Review it before preparing again.';
  if (error.status === 429) return 'Too many lists. Wait a moment.';
  if (error.status === 503 && error.data?.why === 'locked') return 'Another map is using the lists. Try again.';
  if (error.status === 503) return 'The store could not be read.';
  return 'Could not read the command list. Try again.';
}

// The app gives each risky answer a list of its own. Its id is the id of the first list and an ending.
function familyOf(id) {
  return id.replace(/-[0-9a-f]{12}$/, '');
}

function isDone(list) {
  return list.items.every(({ state }) => state === 'done' || state === 'sent');
}

function newId() {
  return Array.from(crypto.getRandomValues(new Uint8Array(16)), (byte) =>
    byte.toString(16).padStart(2, '0')).join('');
}

export function createWorkList({ read, submit, open, readAsks, onQuestions }) {
  const root = element('div', 'workbench');
  const stylesheet = document.createElement('link');
  stylesheet.rel = 'stylesheet';
  stylesheet.href = new URL('./commands.css', import.meta.url).href;
  document.head.append(stylesheet);

  const draft = new Map();
  const problems = new Map();
  const focusKeys = new WeakMap();
  let snapshot = { projects: [], trouble: [] };
  let blocked = [];
  let sharedReason = '';
  let updateText = '';
  let requestText = '';
  let readError = '';
  let waiting = null;
  let confirmCommand = CONFIRM_COMMAND;
  let recent = [];
  let result = null;
  let ownId = null;
  const ended = new Set();
  // Only the Mac app has this. It shows the list itself and asks for the finger; the page can only ask it to.
  const app = globalThis.webkit?.messageHandlers?.confirmAnswers;
  let touch = null;
  let attempt = null;
  let preparedAnswers = null;
  let posting = false;
  let loaded = false;
  let visible = false;
  let disposed = false;
  let timer;
  let reading;
  let writing;
  let savedFocus;
  let lastContent;
  let composingField;
  let compositionTimer;
  let deferredRender;
  let surface = 'unblock';
  let drawerHost;
  let drawerVisible = false;
  let drawerViewport;
  let drawerPointer;
  let waitingOpen = false;
  let answerViewport;
  const waitingRows = new Map();
  const rememberPointer = (event) => {
    drawerPointer = event.pointerType === 'touch' ? undefined : { x: event.clientX, y: event.clientY };
  };
  root.addEventListener('pointerenter', rememberPointer);
  root.addEventListener('pointermove', rememberPointer);
  root.addEventListener('pointerleave', () => { drawerPointer = undefined; });
  const questions = readAsks && createQuestions({
    read: readAsks, maxItems: MAX_ITEMS, openAlerts: open,
    changed() {
      renderIfChanged();
      onQuestions?.();
    },
    open(parent) {
      leaveComposer();
      surface = 'answer';
      parent.append(root);
      renderIfChanged();
      setVisible(true);
    },
    close() {
      leaveComposer();
      setWaitingOpen(false);
      answerViewport = null;
      surface = 'unblock';
      if (drawerVisible && drawerHost?.isConnected) drawerHost.append(root);
      else root.remove();
      renderIfChanged();
      setVisible(drawerVisible);
    },
  });

  function rememberFocus() {
    const node = document.activeElement;
    if (!root.contains(node) && !(surface === 'answer' && questions.footer.contains(node))) return;
    savedFocus = {
      key: focusKeys.get(node), start: node.selectionStart, end: node.selectionEnd,
      card: focusKeys.get(node.closest('[data-question-key], [data-work-key]')),
    };
  }

  function restoreFocus() {
    const saved = savedFocus;
    savedFocus = null;
    if (!saved?.key || !root.isConnected) return;
    const controls = [...root.querySelectorAll('button, input, textarea, summary, h3, section[tabindex], a[href]')];
    if (surface === 'answer') controls.push(...questions.footer.querySelectorAll('button'));
    const original = controls.find((candidate) => focusKeys.get(candidate) === saved.key);
    const closedDraft = !original && saved.key.startsWith('answer:') ?
      controls.find((candidate) => focusKeys.get(candidate) === 'remove:' + saved.key.slice(7)) : null;
    const target = original ?? closedDraft;
    const card = saved.card ?? focusKeys.get(target?.closest('[data-question-key], [data-work-key]'));
    const node = target && !target.disabled ? target : card &&
      controls.find((candidate) => focusKeys.get(candidate) === card);
    if (!node) return;
    node.focus({ preventScroll: true });
    if (node === original && saved.start != null) node.setSelectionRange(saved.start, saved.end);
  }

  function track(node, key) {
    focusKeys.set(node, key);
    return node;
  }

  function captureDrawerViewport() {
    if (!drawerVisible || !drawerHost?.isConnected || root.parentElement !== drawerHost) return null;
    const bounds = drawerHost.getBoundingClientRect();
    const cards = [...root.querySelectorAll('[data-work-key]')];
    function visibleCard(node) {
      const card = node?.closest('[data-work-key]');
      if (!card || !root.contains(card)) return null;
      const { top, bottom } = card.getBoundingClientRect();
      return top < bounds.bottom && bottom > bounds.top ? card : null;
    }
    const hit = drawerPointer && root.matches(':hover') ? document.elementFromPoint(drawerPointer.x, drawerPointer.y) : null;
    const card = visibleCard(hit) || visibleCard(document.activeElement) || cards.find(visibleCard);
    return {
      blockSize: bounds.height, height: drawerHost.scrollHeight, scroll: drawerHost.scrollTop,
      key: card?.dataset.workKey, top: card?.getBoundingClientRect().top,
    };
  }

  function restoreDrawerViewport(position) {
    if (!drawerHost?.isConnected || root.parentElement !== drawerHost) return;
    drawerHost.style.blockSize = position ? position.blockSize + 'px' : '';
    root.style.removeProperty('--waiting-space-before');
    root.style.removeProperty('--waiting-space-after');
    if (!position) return;

    const card = [...root.querySelectorAll('[data-work-key]')].find((node) => node.dataset.workKey === position.key);
    const wanted = card ? drawerHost.scrollTop + card.getBoundingClientRect().top - position.top : position.scroll;
    const scroll = Math.max(0, Math.ceil(wanted));
    // A bottom-anchored drawer must hold its height. Keep any subpixel remainder in the padding.
    if (scroll > wanted) root.style.setProperty('--waiting-space-before', scroll - wanted + 'px');
    const extra = Math.max(position.height, scroll + drawerHost.clientHeight) - drawerHost.scrollHeight;
    if (extra > 0) root.style.setProperty('--waiting-space-after', extra + 'px');
    drawerHost.scrollTop = scroll;
  }

  function focus(key) {
    savedFocus = { key };
    render({ capture: false });
  }

  function clearComposition() {
    clearTimeout(compositionTimer);
    compositionTimer = undefined;
    composingField = undefined;
  }

  function leaveComposer() {
    if (!composingField) return;
    composingField.blur();
    clearComposition();
  }

  function editor(name, value, change, key) {
    const field = element('label', 'editor', name);
    const input = track(element('textarea', 'input'), key);
    input.rows = 2;
    input.value = value;
    input.disabled = posting;
    input.addEventListener('input', () => change(input.value));
    input.addEventListener('compositionstart', () => {
      clearComposition();
      composingField = input;
    });
    function finishComposition() {
      if (composingField !== input) return;
      clearTimeout(compositionTimer);
      // The final input can follow compositionend; let it save the committed text first.
      compositionTimer = setTimeout(() => {
        clearComposition();
        if (deferredRender) render(deferredRender);
      }, 0);
    }
    input.addEventListener('compositionend', finishComposition);
    input.addEventListener('blur', finishComposition);
    input.addEventListener('keydown', (event) => {
      if (event.key === 'Escape' && (composingField === input || event.isComposing || event.keyCode === 229)) {
        event.stopPropagation();
      }
    });
    field.append(input);
    return field;
  }

  function selectedItems() {
    return [...draft.values()].map(({ row, reason }) => ({
      agent: row.agent, task: row.task, since: row.since, reason: (reason ?? sharedReason).trim(),
    }));
  }

  function ready() {
    return !posting && loaded && draft.size > 0 &&
      [...draft.values()].every(({ reason }) => reasonIsValid(reason ?? sharedReason));
  }

  function toggle(row, checked) {
    const key = itemKey(row);
    if (checked && draft.size === MAX_ITEMS && !draft.has(key)) {
      updateText = 'Choose up to 20 tasks per list.';
      render();
      return;
    }
    if (checked && !draft.has(key)) draft.set(key, { row, reason: null });
    if (!checked) draft.delete(key);
    problems.delete(key);
    requestText = '';
    render();
  }

  function setWaitingOpen(value) {
    if (waitingOpen === value) return;
    waitingOpen = value;
    waitingRows.clear();
  }

  function waitingView() {
    if (!blocked.length && !waitingRows.size) return null;
    const group = element('section', 'waiting');
    const fold = track(button('Waiting on others (' + blocked.length + ')', () => {
      setWaitingOpen(!waitingOpen);
      focus('waiting-fold');
    }), 'waiting-fold');
    const marker = element('span', '', waitingOpen ? '▾' : '▸');
    marker.setAttribute('aria-hidden', 'true');
    fold.append(marker);
    const body = element('div', 'waiting-body');
    body.id = 'map-commands-waiting-tasks';
    fold.setAttribute('aria-expanded', String(waitingOpen));
    fold.setAttribute('aria-controls', body.id);
    fold.dataset.workKey = 'waiting-fold';
    body.hidden = !waitingOpen;
    group.append(fold, body);
    if (!waitingOpen) return group;

    const live = new Map(blocked.map((row) => [itemKey(row), row]));
    for (const [key, row] of live) waitingRows.set(key, row);
    const tasks = element('div', 'tasks');
    const prepare = track(button('Prepare', () => prepareList('unblock'), true), 'prepare');
    const validation = element('p', 'hint');
    const count = element('p', 'hint');
    function updateForm() {
      prepare.disabled = !ready();
      count.textContent = draft.size + ' selected';
      const reasons = [...draft.values()].map(({ reason }) => reason ?? sharedReason);
      validation.textContent = reasons.some((reason) => reason.trim() && !reasonIsValid(reason)) ?
        'Use up to 1,000 characters, without hidden control characters.' : '';
    }
    for (const [key, row] of waitingRows) {
      const selection = draft.get(key);
      const card = track(element('section', 'task'), 'blocked-card:' + key);
      card.dataset.workKey = 'blocked:' + key;
      card.tabIndex = -1;
      const unavailable = !live.has(key);
      const header = element(row.agent && row.since ? 'label' : 'div', 'check');
      if (row.agent && row.since) {
        const checkbox = track(element('input', 'tick'), 'tick:' + key);
        checkbox.type = 'checkbox';
        checkbox.checked = Boolean(selection);
        checkbox.disabled = unavailable || posting || (!selection && draft.size >= MAX_ITEMS);
        checkbox.addEventListener('change', () => toggle(row, checkbox.checked));
        header.append(checkbox);
      }
      const text = element('span', 'task-label');
      text.append(...taskHeading(row));
      header.append(text);
      card.append(header, ...describeBlock(row));
      if (unavailable) card.append(element('p', 'hint', 'This task is no longer blocked.'));
      else if (!row.agent) card.append(element('p', 'hint', 'Nobody is assigned. The lead must assign it first.'));
      else if (selection && row.agent_running === false) card.append(element('p', 'hint',
        'The task will be unblocked, but nobody is working on it until the agent runs.'));
      if (problems.has(key)) card.append(element('p', 'error', problems.get(key)));
      if (selection) {
        if (selection.reason === null) {
          card.append(track(button('Change reason for this task', () => {
            selection.reason = sharedReason;
            savedFocus = { key: 'reason:' + key };
            render({ capture: false });
          }), 'override:' + key));
        } else {
          card.append(editor('Reason for ' + row.task, selection.reason, (value) => {
            selection.reason = value;
            updateForm();
          }, 'reason:' + key), track(button('Use shared reason', () => {
            selection.reason = null;
            savedFocus = { key: 'override:' + key };
            render({ capture: false });
          }), 'use-shared:' + key));
        }
      }
      tasks.append(card);
    }
    if (draft.size) {
      const reason = editor('Reason for selected tasks', sharedReason, (value) => {
        sharedReason = value;
        updateForm();
      }, 'shared');
      const footer = element('div', 'actions');
      footer.append(count, reason, validation, prepare);
      body.append(footer);
    }
    body.append(tasks);
    updateForm();
    return group;
  }

  function otherWork() {
    const items = questions ? drawerAlerts(snapshot) : snapshot.trouble.filter(needsHuman);
    return items.map((item) => {
      const card = element('section', 'task');
      card.dataset.workKey = JSON.stringify([item.kind, item.key ?? item.id ?? item.text, item.agent, item.team]);
      if (item.kind === 'github_pr' || item.kind === 'github_status') {
        card.append(githubAlertRow(item, snapshot));
        const link = card.querySelector('a');
        if (link) track(link, 'github:' + item.key);
        return card;
      }
      card.append(element('strong', 'title', humanWorkKinds[item.kind]));
      if (item.subject || item.text) card.append(element('p', 'text', item.subject || item.text));
      for (const detail of [item.asker, mapWorkActor(snapshot, item), item.since && time(item.since)]) {
        if (detail) card.append(element('div', 'meta', detail));
      }
      return card;
    });
  }

  function listItems(list, prepared) {
    const rows = element('ol', 'receipt-list');
    const answering = list.kind === 'answer';
    for (const item of list.items) {
      const row = element('li', 'task');
      if (answering) {
        row.append(element('strong', 'title', questionTitle(item)),
          element('div', 'meta', [item.asker, item.project].filter(Boolean).join(' · ')),
          element('div', 'meta', 'Answer'), element('p', 'text', item.answer));
      } else row.append(...taskHeading(item));
      if (prepared) {
        if (!answering) row.append(...describeBlock(item), element('div', 'meta', 'Unblock with'),
          element('p', 'text', item.reason));
      } else {
        const label = answering ? {
          done: 'Sent.', sent: 'Sent.', skipped: 'Skipped.', failed: 'Failed.',
          not_run: list.state === 'expired' ? 'Expired before confirmation.' : 'Did not send.',
          expired: 'Expired before confirmation.',
        }[item.state] : resultLabels[item.state];
        const detail = item.state === 'done' || item.state === 'sent' || item.text === label ? '' : item.text;
        const text = answering ? [label, detail].filter(Boolean).join(' ')
          : item.text || label;
        if (text) row.append(element('p', 'text', text));
        if (item.state === 'unknown') {
          row.append(element('p', 'hint', answering ? 'It is not known whether this answer was sent.' :
            'Not known whether this ran. The task is now: ' + taskStatus(snapshot, item) + '.'));
        }
        if (item.at) row.append(element('div', 'meta', time(item.at)));
      }
      rows.append(row);
    }
    return rows;
  }

  function isOwn(id) {
    return Boolean(ownId && id) && familyOf(id) === ownId;
  }

  async function askApp(question) {
    try {
      return await app.postMessage(question);
    } catch {
      return 'failed';
    }
  }

  function touchActions() {
    const hint = element('p', 'hint');
    hint.setAttribute('role', 'status');
    const confirm = track(button('Confirm with Touch ID', async () => {
      const answer = await askApp('open');
      if (answer !== 'ready') hint.textContent = 'The app could not open the list. Try again.';
    }, true), 'touch');
    return [element('p', 'text', 'Nothing is sent until you confirm it with your finger.'), confirm, hint];
  }

  function preparedView(list) {
    const nodes = [];
    if (!isOwn(list.id)) nodes.push(element('p', 'hint', 'Another list is waiting. Confirm only if you ticked this list.'));
    const count = list.items.length;
    const answering = list.kind === 'answer';
    const description = list.state === 'taken' ?
      (touch === 'ready' ? 'This list is being handled.' : 'The terminal is handling this list.') :
      answering ? 'Ready to send ' + count + (count === 1 ? ' answer' : ' answers') + ' after you confirm:' :
        'This will unblock ' + count + (count === 1 ? ' task as you:' : ' tasks as you:');
    const heading = track(element('h3', 'heading', description), 'prepared');
    heading.tabIndex = -1;
    nodes.push(heading, listItems(list, true),
      element('div', 'check-number', 'Check number ' + list.check),
      element('p', 'meta', 'Expires ' + time(list.expires)));
    if (list.state === 'waiting') {
      const actions = element('div', 'actions');
      const discard = track(button('Discard list', () => discardList(list.id)), 'discard');
      discard.disabled = posting;
      if (touch === 'ready') {
        actions.append(...touchActions(), discard);
        nodes.push(actions);
        return nodes;
      }
      const text = confirmCommand;
      const command = element('code', 'command', text);
      const copyInfo = element('p', 'hint');
      copyInfo.setAttribute('role', 'status');
      const copy = track(button('Copy command', async () => {
        try {
          await navigator.clipboard.writeText(text);
          copyInfo.textContent = 'Copied.';
        } catch {
          const range = document.createRange();
          range.selectNodeContents(command);
          window.getSelection()?.removeAllRanges();
          window.getSelection()?.addRange(range);
          copyInfo.textContent = 'Command selected. Copy it with your keyboard.';
        }
      }, true), 'copy');
      if (touch === 'setup') actions.append(element('p', 'text',
        'To confirm with Touch ID instead, choose Set Up Touch ID in the Wolfmux Map menu.'));
      if (answering) actions.append(element('p', 'text', 'Nothing is sent until you confirm in your own Terminal.'));
      actions.append(element('p', 'text', 'Open a new Terminal window. Paste the command and press Return. '
        + 'Check the list and check number, then type the word you see in Terminal.'), command, copy, copyInfo, discard);
      nodes.push(actions);
    }
    return nodes;
  }

  function resultsView(list) {
    const suffix = { finished: '', refused: ' · Confirmation refused', discarded: ' · Discarded',
      expired: ' · Expired', unknown: ' · Terminal stopped' };
    const heading = track(element('h3', 'heading', 'Results' + (suffix[list.state] ?? '')), 'results');
    heading.tabIndex = -1;
    const others = recent.filter((part) => part.id !== list.id && familyOf(part.id) === familyOf(list.id) && !isDone(part));
    return [
      heading,
      element('div', 'meta', 'Check number ' + list.check),
      ...[list, ...others].map((part) => listItems(part, false)),
      track(button(surface === 'answer' ? 'Back to questions' : 'Back to tasks', () => {
        result = null;
        requestText = '';
        render();
      }, true), 'back'),
    ];
  }

  function render({ capture = true, background = false } = {}) {
    if (composingField?.isConnected) {
      deferredRender = { capture, background };
      return;
    }
    if (composingField) clearComposition();
    deferredRender = undefined;
    if (capture && !savedFocus) rememberFocus();
    const content = [];
    const answering = surface === 'answer';
    const shownResult = result && (answering || result.kind !== 'answer') ? result : null;
    const draftingAnswers = answering && !waiting && !shownResult;
    const draftingUnblocks = !answering && !waiting && !shownResult;
    const currentViewport = answering ? questions.captureViewport(background || !draftingAnswers) : null;
    if (answering && !draftingAnswers && currentViewport) answerViewport = currentViewport;
    const viewport = draftingAnswers ? currentViewport ?? answerViewport : null;
    if (draftingAnswers) answerViewport = null;
    else questions?.clearFooter();
    const unblockViewport = draftingUnblocks && background ? captureDrawerViewport() : null;
    let notice;
    if (updateText || requestText || readError) {
      notice = element('p', 'notice', [updateText, requestText, readError].filter(Boolean).join(' '));
      notice.setAttribute('role', 'status');
      if (!draftingAnswers) content.push(notice);
    }
    if (waiting) content.push(...preparedView(waiting));
    else if (shownResult) content.push(...resultsView(shownResult));
    else if (answering) {
      const touchReady = touch === 'ready';
      const confirmationHint = touchReady ? 'Next, check your answers and send them.' :
        !app || touch === 'setup' ? 'Next, confirm in Terminal.' : 'Next, check and confirm.';
      const prepareLabel = touchReady ? 'Check and send…' : 'Prepare answers';
      content.push(...questions.form({
        track, editor, redraw: render, focus, posting, problems,
        alerts: alertCount(snapshot), confirmationHint,
        prepare: track(button(prepareLabel, () => prepareList('answer'), true), 'prepare-answers'),
        canPrepare: () => !posting && loaded && questions.ready(),
      }));
    }
    else if (!loaded) content.push(readError ? track(button('Try again', refresh, true), 'refresh') :
      element('p', 'hint', 'Reading prepared lists…'));
    if (draftingAnswers && notice) content.push(notice);
    const other = answering ? [] : otherWork();
    content.push(...other);
    if (draftingUnblocks && !other.length) content.push(element('p', 'hint',
      questions ? 'No approvals or alerts.' : 'Nothing needs you right now.'));
    const history = recent.filter(({ kind }) => (kind === 'answer') === answering);
    if (!waiting && !shownResult && history.length) {
      const previous = element('details', 'previous');
      previous.append(track(element('summary', 'title', 'Previous lists'), 'previous'));
      for (const list of history) {
        previous.append(button('View results for ' + list.check, () => {
          result = list;
          focus('results');
        }));
      }
      if (root.querySelector('.map-commands-previous')?.open) previous.open = true;
      content.push(previous);
    }
    if (draftingAnswers || (draftingUnblocks && !questions)) {
      const group = waitingView();
      if (group) content.push(group);
    }
    root.replaceChildren(...content);
    if (answering) questions.restoreViewport(viewport);
    else restoreDrawerViewport(unblockViewport);
    restoreFocus();
  }

  function finishList(completed) {
    const ownAnswers = preparedAnswers && isOwn(completed.id) ? preparedAnswers.picks : null;
    ended.add(completed.id);
    let allSent = false;
    if (completed.kind === 'answer' && completed.state === 'finished') {
      if (ownAnswers) allSent = questions?.settleAnswers(ownAnswers, completed.items);
      questions?.refresh();
    }
    // What went wrong in one part of a list stays in view; resultsView() adds the other parts to it.
    const keepsResult = result && familyOf(result.id) === familyOf(completed.id) && !isDone(result);
    if (!keepsResult) result = allSent ? null : completed;
    if (result && surface === 'answer' && (root.contains(document.activeElement) || savedFocus?.key === 'prepared')) {
      savedFocus = { key: 'results' };
    }
  }

  function receive(data) {
    confirmCommand = terminalCommand(data.confirm_command);
    const next = data.waiting ?? null;
    const nextRecent = data.recent ?? [];
    // The newest comes first there. More than one part can have ended since the last look.
    for (const list of nextRecent.toReversed()) {
      if (!ended.has(list.id) && (list.id === waiting?.id || isOwn(list.id))) finishList(list);
    }
    if (ended.has(ownId) && !isOwn(next?.id)) {
      ownId = null;
      preparedAnswers = null;
    }
    if (result) result = nextRecent.find(({ id }) => id === result.id) ?? result;
    if (next && next.id === attempt?.id) keepPrepared(next);
    waiting = next;
    recent = nextRecent;
    loaded = true;
    readError = '';
    renderIfChanged();
  }

  function renderIfChanged({ background = true } = {}) {
    const selected = surface === 'answer' ? [questions.signature(), blocked, alertCount(snapshot)] :
      [blocked, snapshot.trouble, snapshot.github, snapshot.prs?.map(({ project, repo, number, state, draft, checked_at, checks }) =>
        [project, repo, number, state, draft, checked_at, checks?.failed]),
      snapshot.trouble.filter(needsAlert).map((item) => mapWorkActor(snapshot, item, item.kind === 'github_pr'))];
    const data = JSON.stringify([surface, selected, waiting, confirmCommand, touch, recent, result,
      result?.kind !== 'answer' && result?.items.map((item) => item.state === 'unknown' && taskStatus(snapshot, item)),
      loaded, posting, updateText, requestText, readError, [...problems]]);
    if (data === lastContent) return;
    lastContent = data;
    render({ background });
  }

  function pollLater() {
    clearTimeout(timer);
    if (!disposed && (visible || waiting)) timer = setTimeout(refresh, 2500);
  }

  async function refresh() {
    if (disposed || posting || reading) return;
    reading = new AbortController();
    const { signal } = reading;
    try {
      const asked = app && askApp('state');
      const data = await read(signal);
      if (app) touch = await asked;
      if (!signal.aborted) receive(data);
    } catch (error) {
      if (!signal.aborted) {
        if (!loaded || error.status === 403 || waiting) readError = requestMessage(error);
        renderIfChanged();
      }
    } finally {
      if (reading?.signal === signal) reading = null;
      pollLater();
    }
  }

  function keepPrepared(list) {
    if (root.contains(document.activeElement) || (surface === 'answer' && list.kind === 'answer' && visible)) {
      savedFocus = { key: 'prepared' };
    }
    ownId = list.id;
    if (list.kind === 'answer') {
      const picks = attempt?.picks ?? [];
      preparedAnswers = { picks };
      questions?.keepPrepared(picks);
    }
    else {
      draft.clear();
      sharedReason = '';
    }
    problems.clear();
    attempt = null;
    updateText = '';
    if (list.state === 'waiting' || list.state === 'taken') waiting = list;
    else finishList(list);
  }

  async function post(payload, apply, onError) {
    if (posting || disposed) return;
    posting = true;
    reading?.abort();
    reading = null;
    clearTimeout(timer);
    const controller = new AbortController();
    writing = controller;
    const { signal } = controller;
    const timeout = setTimeout(() => controller.abort(POST_TIMED_OUT), POST_LIMIT);
    const cancelled = new Promise((resolve) => signal.addEventListener('abort', () => resolve(null), { once: true }));
    requestText = '';
    renderIfChanged();
    try {
      const answer = await Promise.race([submit(payload, signal), cancelled]);
      if (!signal.aborted) {
        confirmCommand = terminalCommand(answer.confirm_command);
        apply(answer.list);
      }
    } catch (error) {
      if (!signal.aborted) {
        requestText = requestMessage(error);
        onError?.(error);
      }
    } finally {
      clearTimeout(timeout);
      if (signal.reason === POST_TIMED_OUT) requestText = 'The map did not answer in time. Try again.';
      writing = null;
      posting = false;
      if (!disposed) {
        renderIfChanged();
        refresh();
      }
    }
  }

  function prepareList(kind) {
    const answering = kind === 'answer';
    if (posting || !loaded || waiting || !(answering ? questions.ready() : ready())) return;
    const picks = answering ? questions.picks() : null;
    const items = picks ? picks.map(({ kind, ...item }) => item) : selectedItems();
    const keys = answering ? items.map(answerKey) : [...draft.keys()];
    if (attempt?.kind !== kind || JSON.stringify(attempt.items) !== JSON.stringify(items)) {
      attempt = { id: newId(), kind, items, picks };
    }
    const payload = { id: attempt.id, kind, items };
    const errors = answering ? answerErrors : itemErrors;
    problems.clear();
    post(payload, keepPrepared, (error) => {
      for (const item of error.data?.items ?? []) {
        const text = answering && item.code === 'unseen_answer' ? unseenAnswer(item.character) :
          Object.hasOwn(errors, item.code) && errors[item.code];
        if (keys[item.n] && text) problems.set(keys[item.n], text);
      }
      if (error.status === 409 && error.data?.why === 'id_reused') attempt = null;
    });
  }

  function discardList(id) {
    post({ id, kind: 'discard' }, (list) => {
      waiting = null;
      finishList(list);
    });
  }

  function setVisible(value) {
    if (visible === value) return;
    visible = value;
    if (visible) refresh();
    else pollLater();
  }

  return {
    questions,
    parcelRequests() {
      if (!questions) return null;
      const alertsAt = snapshot.problems?.some(isReadingStateProblem) ? undefined : snapshot.at;
      return { ...questions.parcelRequests(), alerts: snapshot.trouble.filter(needsHumanAlert), alertsAt };
    },
    hasUnsentText: () => Boolean(sharedReason || [...draft.values()].some(({ reason }) => Boolean(reason)) || questions?.hasUnsentText()),
    snapshot(value) {
      snapshot = value;
      // The question list supplies its own total, including rows outside the visible page.
      questions?.setAlerts(alertCount(value), workCount(value, { includeQuestions: false }));
      if (Array.isArray(value.blocked)) {
        blocked = value.blocked;
        const current = new Map(blocked.map((row) => [itemKey(row), row]));
        for (const [key, selection] of draft) {
          const row = current.get(key);
          if (!row || row.since !== selection.row.since) {
            draft.delete(key);
            problems.delete(key);
            updateText = 'A task changed and its tick was removed. Check the list again.';
          } else selection.row = row;
        }
      }
      renderIfChanged();
    },
    beforeDrawer() {
      if (surface === 'unblock') {
        rememberFocus();
        leaveComposer();
        drawerViewport = captureDrawerViewport();
      }
    },
    mount(parent) {
      drawerHost = parent;
      if (surface === 'unblock') parent.append(root);
    },
    afterDrawer(isVisible) {
      if (!isVisible && drawerVisible) {
        setWaitingOpen(false);
        lastContent = null;
      }
      drawerVisible = isVisible;
      if (surface === 'answer') return;
      if (isVisible && !lastContent) renderIfChanged({ background: false });
      if (!isVisible && deferredRender) render(deferredRender);
      if (isVisible && drawerViewport) restoreDrawerViewport(drawerViewport);
      drawerViewport = null;
      restoreFocus();
      setVisible(isVisible);
    },
    addTaskAction(parent, agent, task) {
      const row = blocked.find((item) => item.agent === agent && item.task === task && item.since);
      if (!row) return;
      const action = button('Unblock', () => {
        if (!posting) {
          result = null;
          setWaitingOpen(true);
          toggle(row, true);
        }
        if (questions) {
          questions.show(action);
          if (!waiting) focus('tick:' + itemKey(row));
        } else open?.();
      }, true);
      parent.append(action);
    },
    dispose() {
      disposed = true;
      clearTimeout(timer);
      clearComposition();
      deferredRender = undefined;
      reading?.abort();
      writing?.abort();
      questions?.dispose();
      stylesheet.remove();
    },
  };
}
