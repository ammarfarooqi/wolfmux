const MAX_ANSWER = 2000;
const POLL_MS = 5000;
const FIRST_REQUESTS = 5;
const activeTaskStates = new Set(['open', 'in_progress', 'blocked', 'review']);
export const answerKey = ({ project, id }) => JSON.stringify([project, id]);
export const questionTitle = ({ action, title, subject, id }) => action || title || subject || id || 'Question';
export const attentionTotal = (questions, alerts) => questions == null || alerts == null ? null : questions + alerts;
export const unseenAnswer = (name) => 'The answer has a character that cannot be shown (' + name + ').';

const RULES_MISSING = 'The page could not load its character rules. Reload the page.';
const MAX_CODE_POINT = 0x10FFFF;

// The ranges of code points that the server refuses, or null unless every row is sound. The server's table
// is never empty, so an empty one is not read as "nothing is refused".
export function characterRules(table) {
  const isRange = (row) => Array.isArray(row) && row.length === 2 && row.every(Number.isInteger) &&
    0 <= row[0] && row[0] <= row[1] && row[1] <= MAX_CODE_POINT;
  return Array.isArray(table) && table.length > 0 && table.every(isRange) ? table : null;
}

// `refused` comes from characterRules. The page has no rule of its own, so without it no answer passes.
export function answerProblem(answer, refused) {
  if (!refused) return RULES_MISSING;
  // Check the original text before trimming, as the server does. An answer may have more than one line.
  const code = [...answer.replaceAll('\n', '')].map((character) => character.codePointAt(0))
    .find((point) => refused.some(([first, last]) => first <= point && point <= last));
  if (code !== undefined) return unseenAnswer('U+' + code.toString(16).toUpperCase().padStart(4, '0'));
  const length = [...answer.trim()].length;
  return length >= 1 && length <= MAX_ANSWER ? '' : 'Enter an answer of up to 2,000 characters.';
}

// The draft goes out as written: the server judges it first and only then drops the outer space.
export const requestItem = ({ row, answer }) => ({
  project: row.project, id: row.id, digest: row.digest, answer,
});

function validKey(row) {
  return typeof row?.project === 'string' && typeof row.id === 'string' && /^m[0-9]+$/.test(row.id) &&
    typeof row.digest === 'string' && /^[a-f0-9]{64}$/i.test(row.digest);
}

function validQuestion(row) {
  return validKey(row) && typeof row.body === 'string' &&
    (row.status === undefined || row.status === 'open') &&
    (row.waiting_on === undefined || row.waiting_on === 'human');
}

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) node.className = className;
  if (text != null) node.textContent = text;
  return node;
}

function button(text, action) {
  const node = element('button', 'map-commands-button', text);
  node.type = 'button';
  node.addEventListener('click', action);
  return node;
}

function when(value) {
  if (typeof value !== 'string') return '';
  const date = new Date(value);
  if (!Number.isFinite(date.getTime())) return '';
  const time = date.toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });
  const today = new Date();
  if (date.toDateString() === today.toDateString()) return time;
  const yesterday = new Date(today);
  yesterday.setDate(today.getDate() - 1);
  if (date.toDateString() === yesterday.toDateString()) return 'yesterday at ' + time;
  const year = date.getFullYear() === today.getFullYear() ? undefined : 'numeric';
  return date.toLocaleDateString(undefined, { month: 'short', day: 'numeric', year }) + ' at ' + time;
}

function questionCard(question, legacy) {
  const title = questionTitle(question);
  const card = element('section', 'map-commands-task map-questions-card');
  card.setAttribute('aria-label', title);
  card.dataset.questionKey = answerKey(question);
  card.toggleAttribute('data-legacy', legacy);
  card.tabIndex = -1;
  card.append(element('h3', 'map-questions-card-title', title));
  if (legacy) return card;
  if (question.why) card.append(element('p', 'map-questions-why', question.why));
  if (Array.isArray(question.context) && question.context.length) {
    const context = element('ul', 'map-questions-context');
    for (const line of question.context) context.append(element('li', '', line));
    card.append(context);
  }
  return card;
}

export function createQuestions({ read, open, close, changed, maxItems, openAlerts }) {
  const entry = button('', () => show(entry));
  entry.className = 'map-questions-entry';
  entry.setAttribute('aria-haspopup', 'dialog');
  const entryText = element('span', 'map-questions-entry-label', 'What needs me');
  const entryCount = element('span', 'map-questions-count');
  const alertIndicator = element('span', 'map-questions-alert-indicator');
  alertIndicator.id = 'map-questions-alert-indicator';
  alertIndicator.hidden = true;
  const alertText = element('span', 'map-questions-alert-text');
  alertIndicator.append(alertText);
  entry.append(entryText, entryCount, alertIndicator);
  const dialog = element('dialog', 'map-questions-dialog');
  const heading = element('h2', '', 'What needs me');
  heading.id = 'map-questions-heading';
  dialog.setAttribute('aria-labelledby', heading.id);
  const header = element('header', 'map-questions-header');
  const headerTitle = element('div', 'map-questions-header-title');
  const headerCount = element('span', 'map-questions-count');
  headerTitle.append(heading, headerCount);
  const closeButton = button('×', () => dialog.close());
  closeButton.setAttribute('aria-label', 'Close questions');
  const content = element('div', 'map-questions-scroll');
  const footer = element('footer', 'map-questions-ready');
  footer.hidden = true;
  function clearFooter() {
    footer.replaceChildren();
    footer.hidden = true;
  }
  let opener;
  let followClose;
  let pointer;
  const rememberPointer = (event) => {
    pointer = event.pointerType === 'touch' ? undefined : { x: event.clientX, y: event.clientY };
  };
  content.addEventListener('pointerenter', rememberPointer);
  content.addEventListener('pointermove', rememberPointer);
  content.addEventListener('pointerleave', () => { pointer = undefined; });
  header.append(headerTitle, closeButton);
  dialog.append(header, content, footer);
  dialog.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape') return;
    event.stopPropagation();
    if (!event.isComposing) {
      event.preventDefault();
      dialog.close();
    }
  });
  dialog.addEventListener('close', () => {
    if (dialog.open) return;
    dialogRows.clear();
    focusLookup = undefined;
    detailsOpen.clear();
    clearFooter();
    pointer = undefined;
    restoreViewport(null);
    close();
    const follow = followClose;
    followClose = undefined;
    if (follow) {
      opener = undefined;
      follow();
      return;
    }
    const key = opener?.dataset.questionKey;
    const current = key && [...document.querySelectorAll('.map-questions-waiting, [data-parcel-question]')]
      .find((link) => link.dataset.questionKey === key);
    (opener?.isConnected ? opener : current || entry).focus({ preventScroll: true });
    opener = undefined;
  });

  const drafts = new Map();
  const writers = new Map();
  const previousReplies = new Map();
  const retryOptions = new Map();
  const detailsOpen = new Set();
  // The feed orders requests by deadline and age. Keep the slots from the moment the dialog opens.
  let questions = new Map();
  let dialogRows = new Map();
  let receipts = new Map();
  const localReceipts = new Map();
  let count = null;
  let waitingWork = null;
  let queue;
  let focusLookup;
  let refused = null;
  let loaded = false;
  let more = false;
  let openingRead = false;
  let expandedRequests = false;
  let unread = new Set();
  let error = '';
  let active = false;
  let fetching;
  let poll;

  function label() {
    const total = attentionTotal(loaded ? count ?? questions.size : null, waitingWork);
    const ready = total !== null;
    const value = ready ? String(total) + (count === null && more ? '+' : '') : '—';
    entryCount.textContent = value;
    headerCount.textContent = value;
    entry.toggleAttribute('data-has-requests', ready && total > 0);
    entry.setAttribute('aria-label', 'What needs me ' + (ready ? value : 'not known yet') +
      (unread.size ? ', some projects could not be read' : ''));
  }
  label();

  async function refresh() {
    if (!active || fetching) return;
    clearTimeout(poll);
    const controller = new AbortController();
    const lookup = focusLookup;
    fetching = controller;
    let timeout = false;
    const timer = setTimeout(() => {
      timeout = true;
      controller.abort();
    }, POLL_MS);
    try {
      const data = await read(controller.signal, lookup);
      if (controller.signal.aborted) return;
      if (!Array.isArray(data?.asks) || !data.asks.every(validQuestion)) throw new Error('Invalid question list');
      questions = new Map(data.asks.map((row) => [answerKey(row), row]));
      queue = Array.isArray(data.summary) ? data.summary.map((row) => ({
        key: answerKey(row), id: row.id, project: row.project, asker: row.asker,
        task: row.task, title: questionTitle(row), since: row.at,
      })) : undefined;
      if (lookup && focusLookup === lookup && validQuestion(data.focus) && answerKey(data.focus) === lookup) {
        questions.set(lookup, data.focus);
        dialogRows.set(lookup, data.focus);
        expandedRequests = true;
      }
      receipts = new Map((Array.isArray(data.receipts) ? data.receipts : []).filter(validKey)
        .map((row) => [answerKey(row), row]));
      count = Number.isSafeInteger(data.count) && data.count >= questions.size ? data.count : null;
      for (const [key, receipt] of localReceipts) {
        if (receipts.has(key)) localReceipts.delete(key);
        else markConfirmed(key, receipt);
      }
      if (dialog.open && openingRead) {
        dialogRows = new Map(questions);
        openingRead = false;
      }
      loaded = true;
      refused = characterRules(data.refused_characters);
      more = data.more === true;
      unread = new Set(Array.isArray(data.unread) ? data.unread.filter((project) => typeof project === 'string') : []);
      error = '';
    } catch {
      if (!controller.signal.aborted || timeout) error = 'Could not read questions.';
    } finally {
      clearTimeout(timer);
      if (fetching === controller) {
        fetching = undefined;
        label();
        changed();
        if (dialog.open && lookup && focusLookup === lookup && document.activeElement === closeButton) {
          [...content.querySelectorAll('[data-question-key]')]
            .find((item) => item.dataset.questionKey === lookup)?.focus();
        }
        if (active) poll = setTimeout(refresh, POLL_MS);
      }
    }
  }

  function chosen() {
    return [...drafts].filter(([key, draft]) => {
      const question = questions.get(key);
      return question?.digest === draft.row.digest && !question.answer_unavailable_reason;
    });
  }

  function hasUnaddedReply() {
    return [...writers].some(([key, { digest, text }]) => {
      const question = questions.get(key);
      const draft = drafts.get(key);
      return Boolean(text && question?.digest === digest && dialogRows.get(key)?.digest === digest &&
        !question.answer_unavailable_reason && (draft?.row.digest !== digest || draft.answer !== text));
    });
  }

  function markConfirmed(key, receipt) {
    const request = questions.get(key);
    if (request && request.digest !== receipt.digest) return;
    if (questions.delete(key) && count !== null) count -= 1;
    receipts.set(key, receipt);
  }

  function picks() {
    return chosen().map(([, draft]) => ({ ...requestItem(draft), kind: draft.kind }));
  }

  const spaceBefore = '--questions-space-before';
  const spaceAfter = '--questions-space-after';
  const slotKey = (card) => card.dataset.questionKey ?? card.dataset.workKey;
  const viewportCards = () => [...content.querySelectorAll('[data-question-key], [data-work-key]')];
  let slotWidth = 0;

  function releaseSlot(card) {
    card.removeAttribute('data-frozen-size');
    card.style.removeProperty('block-size');
  }

  function clearViewportSpace() {
    content.style.removeProperty(spaceBefore);
    content.style.removeProperty(spaceAfter);
  }

  function measureSlotWidth() {
    const width = dialog.getBoundingClientRect().width;
    if (width && width !== slotWidth) {
      slotWidth = width;
      clearViewportSpace();
      for (const card of content.querySelectorAll('[data-frozen-size]')) releaseSlot(card);
    }
    return width;
  }

  const resizeObserver = new ResizeObserver(measureSlotWidth);
  resizeObserver.observe(dialog);

  function captureViewport(background) {
    const width = measureSlotWidth();
    const cards = viewportCards();
    if (!cards.length) return null;
    const position = { width, scroll: content.scrollTop, height: content.scrollHeight, viewport: content.clientHeight };
    const retained = background ? cards : cards.filter((card) => card.hasAttribute('data-frozen-size'));
    position.sizes = new Map(retained.map((card) => [slotKey(card), {
      height: card.getBoundingClientRect().height, scroll: card.scrollTop,
    }]));

    const bounds = content.getBoundingClientRect();
    function visibleCard(node) {
      const card = node?.closest('[data-question-key], [data-work-key]');
      if (!card || !content.contains(card)) return null;
      const { top, bottom } = card.getBoundingClientRect();
      return top < bounds.bottom && bottom > bounds.top ? card : null;
    }
    const hit = pointer && content.matches(':hover') ? document.elementFromPoint(pointer.x, pointer.y) : null;
    const hovered = visibleCard(hit);
    const focused = visibleCard(document.activeElement);
    const card = hovered || focused || cards.find(visibleCard);
    if (card) {
      const control = (hovered ? hit : focused && document.activeElement)?.closest('[data-question-choice]');
      position.anchor = {
        key: slotKey(card),
        choice: control?.dataset.questionChoice,
        top: (control || card).getBoundingClientRect().top,
      };
    }
    return position;
  }

  function restoreViewport(position) {
    clearViewportSpace();
    if (!position || position.width !== measureSlotWidth()) return;

    // Measure the natural layout, then leave enough room to hold the anchor in view.
    // Space after the cards also keeps a disappearing notice from clamping the scroll.
    const cards = viewportCards();
    for (const card of cards) {
      const { height, scroll } = position.sizes?.get(slotKey(card)) ?? {};
      if (height > 0 && card.getBoundingClientRect().height !== height) {
        card.style.blockSize = height + 'px';
        card.dataset.frozenSize = '';
        card.scrollTop = scroll;
      }
    }
    let scroll = position.scroll;
    if (position.anchor) {
      const { key, choice, top } = position.anchor;
      const card = cards.find((node) => slotKey(node) === key);
      const control = choice && card?.querySelector('[data-question-choice="' + choice + '"]');
      if (card) scroll = content.scrollTop + (control || card).getBoundingClientRect().top - top;
    }
    const target = Math.max(0, Math.ceil(scroll));
    if (target > scroll) content.style.setProperty(spaceBefore, target - scroll + 'px');
    const height = Math.max(position.height, Math.ceil(target) + Math.max(position.viewport, content.clientHeight));
    const extra = height - content.scrollHeight;
    if (extra > 0) content.style.setProperty(spaceAfter, extra + 'px');
    content.scrollTop = target;
  }

  function show(trigger, key) {
    if (dialog.open) return;
    opener = trigger;
    dialogRows = new Map(questions);
    focusLookup = key;
    if (fetching) {
      fetching.abort();
      fetching = undefined;
    }
    openingRead = !loaded;
    expandedRequests = key != null && [...dialogRows.keys()].indexOf(key) >= FIRST_REQUESTS;
    dialog.showModal();
    open(content);
    const card = key && [...content.querySelectorAll('[data-question-key]')]
      .find((item) => item.dataset.questionKey === key);
    (card || closeButton).focus();
    refresh();
  }

  return {
    entry, dialog, footer, show, refresh, clearFooter,
    parcelRequests: () => ({
      rows: queue ?? [], total: attentionTotal(loaded ? count ?? questions.size : null, waitingWork),
      ready: Array.isArray(queue) && !error && !unread.size && waitingWork !== null,
      unread: [...unread],
    }),
    hasUnsentText: () => [...writers.values()].some(({ text }) => Boolean(text)) ||
      [...drafts.values()].some(({ answer }) => Boolean(answer)),
    setAlerts(value, pending) {
      alertIndicator.hidden = value === 0;
      alertText.textContent = value === 1 ? '1 approval or alert' : value + ' approvals and alerts';
      if (value) entry.setAttribute('aria-describedby', alertIndicator.id);
      else entry.removeAttribute('aria-describedby');
      if (waitingWork !== pending) {
        waitingWork = pending;
        label();
      }
    },
    waitingLink(project, team, role) {
      if (!loaded || error || unread.has(project)) return null;
      const teamName = team.split('/').at(-1);
      const asker = teamName === 'default' ? role : teamName + '.' + role;
      const question = [...questions.values()].find((row) => row.project === project && row.asker === asker &&
        (row.task ? activeTaskStates.has(row.task_state) : row.task_state !== 'closed'));
      if (!question) return null;
      const link = element('a', 'map-questions-waiting', 'Waiting for an answer');
      link.href = '#map-questions-heading';
      link.setAttribute('aria-haspopup', 'dialog');
      link.dataset.questionKey = answerKey(question);
      link.addEventListener('click', (event) => {
        event.preventDefault();
        show(link, answerKey(question));
      });
      return link;
    },
    setActive(value) {
      if (active === value) return;
      active = value;
      if (active) refresh();
      else {
        clearTimeout(poll);
        fetching?.abort();
        fetching = undefined;
      }
    },
    dispose() {
      clearTimeout(poll);
      resizeObserver.disconnect();
      active = false;
      fetching?.abort();
      fetching = undefined;
      dialog.remove();
      entry.remove();
    },
    signature() {
      return [loaded, count, waitingWork, more, [...unread], refused, error, [...questions.values()], [...receipts.values()],
        Math.floor(Date.now() / 60_000)];
    },
    captureViewport,
    restoreViewport,
    picks,
    ready() {
      const picked = chosen();
      return loaded && !error && !hasUnaddedReply() && picked.length > 0 && picked.length <= maxItems &&
        picked.every(([, { answer }]) => !answerProblem(answer, refused));
    },
    keepPrepared(items) {
      for (const row of items) {
        const key = answerKey(row);
        const draft = drafts.get(key);
        if (draft?.row.digest === row.digest && draft.answer === row.answer && draft.kind === row.kind) drafts.delete(key);
      }
    },
    settleAnswers(requests, results) {
      const prepared = new Map(requests.map((item) => [answerKey(item), item]));
      let sent = 0;
      for (const item of results) {
        const key = answerKey(item);
        const request = prepared.get(key);
        if (!request) continue;
        if (!['done', 'sent'].includes(item.state)) {
          if (request.kind === 'option') retryOptions.set(key, request.digest);
          else if (!writers.has(key)) writers.set(key, { digest: request.digest, text: request.answer });
          continue;
        }
        if (typeof item.answer !== 'string' || !item.answer.trim()) continue;
        const writer = writers.get(key);
        if (writer?.digest === request.digest && writer.text === request.answer) writers.delete(key);
        const receipt = {
          project: request.project, id: request.id, digest: request.digest,
          status: 'answered', answer: item.answer, answered_at: item.at,
        };
        localReceipts.set(key, receipt);
        markConfirmed(key, receipt);
        sent += 1;
      }
      label();
      return sent > 0 && sent === results.length;
    },
    form({ track, editor, redraw, focus, prepare, canPrepare, posting, problems, alerts, confirmationHint }) {
      const form = [];
      const handoff = loaded && !error && !dialogRows.size && !questions.size && waitingWork > 0;
      let alertLink;
      if (alerts) {
        const list = button('Approvals and alerts (' + alerts + ')', () => {
          followClose = openAlerts;
          dialog.close();
        });
        list.classList.add('map-questions-alert-link');
        alertLink = track(list, 'alerts');
        if (!handoff) form.push(alertLink);
      }
      if (error) {
        const status = element('p', 'map-commands-error', error);
        status.setAttribute('role', 'status');
        form.push(status, track(button('Retry reading questions', refresh), 'retry-questions'));
      }
      if (!loaded && !error) form.push(element('p', 'map-commands-hint', 'Reading questions…'));
      if (loaded && !refused) form.push(element('p', 'map-commands-error', RULES_MISSING));
      if (unread.size) form.push(element('p', 'map-commands-error',
        'Questions may be missing. Could not read ' + [...unread].join(', ') + '.'));
      if (loaded && !error && !dialogRows.size) {
        const empty = element('div', 'map-questions-empty');
        if (handoff && alertLink) {
          const line = element('p', 'map-questions-alert-handoff', 'See waiting items in ');
          line.append(alertLink, '.');
          empty.append(line);
        } else if (questions.size) {
          empty.append(element('p', '', 'Reopen What needs me to see the new requests.'));
        } else if (unread.size || alerts) {
          empty.append(element('p', '', unread.size ?
            'No open questions in the projects read.' : 'No questions waiting.'));
        } else {
          const mark = element('span', 'map-questions-empty-mark', '✓');
          mark.setAttribute('aria-hidden', 'true');
          empty.append(mark, element('h3', '', 'You’re all caught up'),
            element('p', '', 'No one needs your answer right now.'));
        }
        form.push(empty);
      }

      const readyBar = element('div', 'map-questions-ready-content');
      const readyCopy = element('div', 'map-questions-ready-copy');
      const readyCount = element('strong', '', '');
      const readyStatus = element('p', '');
      readyCopy.append(readyCount, readyStatus);
      readyBar.append(readyCopy, prepare);
      function updatePreparation() {
        const picked = chosen();
        const unadded = hasUnaddedReply();
        readyCount.textContent = picked.length + (picked.length === 1 ? ' answer ready, ' : ' answers ready, ') + 'not sent yet';
        const invalid = picked.map(([, { answer }]) => answerProblem(answer, refused)).find(Boolean);
        readyStatus.textContent = unadded ? 'Add your written reply before preparing answers.' :
          invalid || confirmationHint;
        prepare.disabled = !canPrepare();
        if (picked.length || (unadded && refused)) {
          if (!footer.contains(readyBar)) footer.replaceChildren(readyBar);
          footer.hidden = false;
        } else clearFooter();
      }

      const selected = chosen().length;
      const editorHeights = new Map([...content.querySelectorAll('[data-question-key] textarea[style]')]
        .map((input) => [input.closest('[data-question-key]').dataset.questionKey, input.style.height]));
      const rows = [...dialogRows];
      const cards = element('div', 'map-questions-cards');
      for (const [key, question] of rows.slice(0, expandedRequests ? rows.length : FIRST_REQUESTS)) {
        cards.append(renderCard(key, question));
      }
      if (cards.childElementCount) form.push(cards);
      const folded = rows.length - FIRST_REQUESTS;
      if (folded > 0) {
        const moreButton = track(button(expandedRequests ? 'Show fewer requests' :
          'Show ' + folded + ' more requests', () => {
          expandedRequests = !expandedRequests;
          focus('more-requests');
        }), 'more-requests');
        moreButton.classList.add('map-questions-more');
        moreButton.setAttribute('aria-expanded', String(expandedRequests));
        form.push(moreButton);
      }
      if (more) form.push(element('p', 'map-commands-hint', 'More open questions will appear as these are answered.'));
      updatePreparation();
      return form;

      function renderCard(key, question) {
        const legacy = !question.action;
        const title = questionTitle(question);
        const latest = questions.get(key);
        const changed = latest && latest.digest !== question.digest;
        const draft = drafts.get(key);
        const current = draft?.row.digest === question.digest;
        const writer = writers.get(key);
        const writing = writer?.digest === question.digest;
        const receipt = !latest && receipts.get(key)?.digest === question.digest ? receipts.get(key) : null;
        const sent = receipt?.status === 'answered' && typeof receipt.answer === 'string' && Boolean(receipt.answer.trim());
        const unavailable = Boolean(error || !latest || changed || latest.answer_unavailable_reason);
        const atLimit = selected >= maxItems && !current;
        const disabled = posting || unavailable || atLimit;
        const card = track(questionCard(question, legacy), 'question:' + key);
        const since = when(question.at);
        const team = question.team_label || question.asker;
        const meta = [team, since ? 'since ' + since : ''].filter(Boolean).join(', ');
        if (legacy) {
          if (meta) card.append(element('p', 'map-questions-card-meta', meta));
          card.append(element('p', 'map-questions-legacy-note', 'Sent before action lines were required'));
        }
        if ((latest ?? question).task_state === 'closed') {
          card.append(element('p', 'map-questions-card-meta', 'Linked task closed'));
        }

        const deadline = when(question.deadline_at);
        if (!legacy) {
          const timing = element('p', 'map-questions-timing');
          timing.dataset.timing = sent ? 'sent' : receipt ? 'closed' :
            deadline && question.fallback ? 'deadline' : 'waiting';
          const mark = element('span', 'map-questions-mark', sent ? '✓' : '◷');
          mark.setAttribute('aria-hidden', 'true');
          timing.append(mark);
          const message = element('span');
          if (sent) message.textContent = receipt.next_step || 'The team received your answer.';
          else if (receipt) message.textContent = receipt.next_step || ({
            answered: 'This question was answered.', withdrawn: 'This request was withdrawn.',
            expired: 'This request expired.',
          }[receipt.status] ?? 'This question closed.');
          else if (deadline && question.fallback) {
            message.append(element('strong', '', 'No reply by ' + deadline + '?'), ' ' + question.fallback);
          } else message.textContent = 'Waits until you answer';
          timing.append(message);
          card.append(timing);
        }

        const choices = !legacy && Array.isArray(question.options) ?
          question.options.filter((choice) => typeof choice?.label === 'string' && typeof choice.effect === 'string') : [];
        const chosenIndex = sent ? choices.findIndex(({ label }) => label === receipt.answer) :
          current ? draft.index : -1;
        if (choices.length) {
          const options = element('div', 'map-questions-choices');
          options.setAttribute('role', 'group');
          options.setAttribute('aria-label', 'Choose a reply');
          options.toggleAttribute('data-stacked', choices.some(({ label, effect }) =>
            [...label].length > 12 || [...effect].length > 22));
          options.toggleAttribute('data-staged', current && draft.kind === 'option');
          options.toggleAttribute('data-closed', Boolean(receipt || unavailable));
          choices.forEach(({ label, effect }, index) => {
            const selected = chosenIndex === index;
            const recommended = index === 0;
            const option = track(button('', () => {
              const written = writers.get(key);
              if (written?.text) previousReplies.set(key, written);
              drafts.set(key, { row: question, kind: 'option', answer: label, index });
              writers.delete(key);
              retryOptions.delete(key);
              redraw();
            }), 'choice:' + key + ':' + index);
            option.className = 'map-questions-option';
            option.setAttribute('aria-pressed', String(selected));
            option.dataset.questionChoice = String(index);
            option.toggleAttribute('data-recommended', recommended);
            option.disabled = disabled || Boolean(answerProblem(label, refused));
            const heading = element('span', 'map-questions-option-heading');
            const name = element('span', 'map-questions-option-label');
            if (selected && !sent) {
              const check = element('span', 'map-questions-choice-check', '✓ ');
              check.setAttribute('aria-hidden', 'true');
              name.append(check);
            }
            name.append(label);
            heading.append(name);
            if (sent && selected) heading.append(element('span', 'map-questions-recommend', '✓ Chosen'));
            else if (!sent && recommended) heading.append(element('span', 'map-questions-recommend', 'Recommended'));
            option.append(heading, element('span', 'map-questions-option-effect', effect));
            const sentAt = sent && selected ? when(receipt.answered_at) : '';
            if (sentAt) option.append(element('span', 'map-questions-option-time', 'Sent at ' + sentAt));
            else if (deadline && question.fallback && index === question.default_option_index) {
              const timing = element('span', 'map-questions-option-time', 'Applies at ' + deadline);
              timing.hidden = sent;
              option.append(timing);
            }
            options.append(option);
          });
          card.append(options);
        }

        const actions = element('div', 'map-questions-card-actions');
        const remove = track(button('Remove', () => {
          drafts.delete(key);
          writers.delete(key);
          focus(unavailable ? 'question:' + key : choices.length ? 'choice:' + key + ':0' : 'answer:' + key);
        }), 'remove:' + key);
        remove.setAttribute('aria-label', 'Remove reply for ' + title);
        remove.disabled = posting;
        remove.hidden = !current && !(writing && writer.text);
        if (sent) {
          const announcement = element('p', 'map-questions-sent',
            chosenIndex >= 0 ? 'You chose ' + receipt.answer + ' · Answer sent' : 'Answer sent');
          announcement.setAttribute('role', 'status');
          actions.append(announcement);
        } else if (choices.length && !writing) {
          const write = track(button('Write my own reply', () => {
            writers.set(key, { digest: question.digest, text: current && draft.kind === 'written' ? draft.answer : '' });
            retryOptions.delete(key);
            releaseSlot(card);
            focus('answer:' + key);
          }), 'write:' + key);
          write.disabled = disabled;
          actions.append(write, remove);
          if (unavailable && current && draft.kind === 'option') {
            actions.append(element('p', 'map-questions-card-meta', 'Draft: ' + draft.answer));
          }
        }

        function replyEditor() {
          const label = question.reply_label || 'Your reply';
          const value = writing ? writer.text : current && draft.kind === 'written' ? draft.answer : '';
          const field = editor(label, value, (answer) => {
            writers.set(key, { digest: question.digest, text: answer });
            const staged = drafts.get(key);
            if (staged?.row.digest === question.digest && staged.answer !== answer) {
              drafts.delete(key);
              const option = card.querySelector('[data-question-choice][aria-pressed=true]');
              if (option) {
                option.setAttribute('aria-pressed', 'false');
                option.parentElement.removeAttribute('data-staged');
                option.querySelector('.map-questions-choice-check')?.remove();
              }
            }
            remove.hidden = !answer && drafts.get(key)?.row.digest !== question.digest;
            updateReply();
            updatePreparation();
          }, 'answer:' + key);
          const input = field.querySelector('textarea');
          input.placeholder = question.reply_hint || '';
          input.readOnly = unavailable;
          const height = editorHeights.get(key);
          if (height) input.style.height = height;
          const hint = element('p', 'map-questions-input-hint');
          hint.id = 'question-reply-' + [...dialogRows.keys()].indexOf(key);
          input.setAttribute('aria-describedby', hint.id);
          const add = track(button('Add reply', () => {
            const answer = input.value;
            if (disabled || answerProblem(answer, refused)) return;
            writers.set(key, { digest: question.digest, text: answer });
            drafts.set(key, { row: question, kind: 'written', answer });
            redraw();
          }), 'stage:' + key);
          add.classList.add('map-questions-add');
          function updateReply() {
            const value = input.value;
            const problem = value.length ? answerProblem(value, refused) : 'Enter text to continue';
            const staged = drafts.get(key)?.row.digest === question.digest && drafts.get(key)?.answer === value;
            hint.textContent = problem === RULES_MISSING ? '' : problem || (staged ? 'Reply added' : 'Reply not added');
            add.disabled = disabled || Boolean(problem) || staged;
          }
          const controls = element('div', 'map-questions-writing-controls');
          controls.append(hint, add);
          if (legacy || !choices.length || writing) controls.append(remove);
          const form = element('div', 'map-questions-writing');
          form.append(field, controls);
          updateReply();
          return form;
        }

        if (!legacy && !sent && ((!receipt && !choices.length) || writing)) card.append(replyEditor());
        if (actions.childElementCount) card.append(actions);

        const status = element('div', 'map-questions-card-status');
        if (changed) {
          const notice = element('div', 'map-questions-status');
          notice.append(element('p', '', 'This question changed. Review it and choose your answer again.'));
          notice.append(track(button('Review updated request', () => {
            dialogRows.set(key, latest);
            releaseSlot(card);
            focus('question:' + key);
          }), 'review:' + key));
          status.append(notice);
        } else {
          const reason = latest?.answer_unavailable_reason ||
            (error || unread.has(question.project) ? 'Could not check this question.' :
              !latest && !receipt ? more ? 'This question is outside the current list.' : 'This question closed.' : '');
          if (reason) {
            status.append(element('p', 'map-questions-status', reason +
              (draft || writer?.text ? ' Your draft is saved here.' : '')));
          }
        }
        if (retryOptions.get(key) === question.digest && !unavailable && !current && !writing) {
          status.append(element('p', 'map-questions-status', 'Pick a reply again.'));
        }
        if (problems.has(key)) status.append(element('p', 'map-questions-status', problems.get(key)));

        const details = element('details', 'map-questions-card-details');
        details.open = detailsOpen.has(key);
        const toggle = track(element('summary', 'map-questions-card-summary'), 'details:' + key);
        if (!legacy && meta) toggle.append(element('span', 'map-questions-card-meta', meta));
        toggle.append(element('span', 'map-questions-detail-label', 'Details'));
        const body = element('div', 'map-questions-detail-body');
        const references = element('dl', 'map-questions-references');
        for (const [label, value] of [['Request', question.id], ['Task', question.task], ['Pull request', question.pull_request]]) {
          if (!value) continue;
          const ref = element('div');
          ref.append(element('dt', '', label), element('dd', '', value));
          references.append(ref);
        }
        body.append(references);
        if (legacy) body.append(element('p', 'map-questions-detail-title', title));
        body.append(element('p', 'map-questions-detail-label-text', 'Original note'),
          element('p', 'map-questions-original', question.body));
        const saved = previousReplies.get(key);
        const earlierWriter = writer && !writing ? writer : saved;
        const previousDraft = earlierWriter?.text || (draft && !current ? draft.answer : '');
        if (previousDraft) {
          body.append(element('p', 'map-questions-detail-label-text', 'Previous draft'),
            element('p', 'map-questions-original', previousDraft));
          if (saved && earlierWriter === saved && saved.digest === question.digest && !unavailable) {
            const restore = track(button('Use previous draft', () => {
              drafts.delete(key);
              writers.set(key, saved);
              previousReplies.delete(key);
              retryOptions.delete(key);
              releaseSlot(card);
              focus('answer:' + key);
            }), 'previous-draft:' + key);
            restore.disabled = disabled;
            body.append(restore);
          }
        }
        if (sent) {
          body.append(element('p', 'map-questions-detail-label-text', 'Sent reply'),
            element('p', 'map-questions-original', receipt.answer));
        }
        if (legacy && (!receipt || (writing && !sent))) body.append(replyEditor());
        details.append(toggle, body);
        details.addEventListener('toggle', () => {
          if (!details.isConnected || details.open === detailsOpen.has(key)) return;
          if (details.open) detailsOpen.add(key);
          else detailsOpen.delete(key);
          releaseSlot(card);
        });
        card.append(details);
        if (status.childElementCount) card.append(status);
        return card;
      }
    },
  };
}
