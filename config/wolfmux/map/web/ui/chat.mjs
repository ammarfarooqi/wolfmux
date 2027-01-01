import { textProblem } from './send-box.mjs';
import { newId, sendMessage } from './send-outcome.mjs';

const READ_INTERVAL = 2000;
const SEEN_SLACK = 8; // Pixels: the padding and the borders around the messages.
const storedId = /^m[1-9][0-9]{0,18}$/;
const unsafe = /(?!\n)[\p{Cc}\p{Cf}\p{Cs}\p{Co}]/gu;
const clock = new Intl.DateTimeFormat(undefined, { hour: 'numeric', minute: '2-digit' });
const compareId = (a, b) => a.length - b.length || a.localeCompare(b);
const notes = {
  private: 'This thread is private.',
  beads: 'Chat is unavailable for projects using the Beads store.',
  store: 'The message store could not be read.',
  agent: 'This agent is no longer on the map.',
  forbidden: 'This page no longer has access to chat.',
};

function element(tag, name, text = '') {
  const node = document.createElement(tag);
  node.className = 'bay-chat-' + name;
  node.textContent = text;
  return node;
}

export function createChat(requestChat, requestSend) {
  if (!requestChat || !requestSend) return null;
  const section = element('section', 'thread');
  section.setAttribute('aria-label', 'Agent chat');
  const scroller = element('div', 'scroll');
  scroller.tabIndex = 0;
  scroller.setAttribute('aria-label', 'Chat history');
  const earlier = element('button', 'earlier', 'Show earlier');
  earlier.type = 'button';
  const log = element('ol', 'log');
  log.setAttribute('role', 'log');
  log.setAttribute('aria-label', 'Messages');
  const empty = element('p', 'empty', 'Write to this agent. Its answer appears here.');
  const receipt = element('p', 'state');
  scroller.append(earlier, empty, log);
  const news = element('button', 'news');
  news.type = 'button';
  const status = element('p', 'status');
  status.setAttribute('role', 'status');
  const freshness = element('p', 'status');
  freshness.setAttribute('role', 'status');
  freshness.textContent = 'Chat may be out of date.';
  freshness.hidden = true;
  const form = element('form', 'composer');
  const field = element('textarea', 'entry');
  field.rows = 2;
  field.placeholder = 'Write a message';
  field.setAttribute('aria-label', 'Message');
  field.autocomplete = 'off';
  field.spellcheck = false;
  field.translate = false;
  const send = element('button', 'send', 'Send');
  send.type = 'submit';
  const note = element('p', 'note', 'Sent as the map. Approves nothing.');
  note.id = 'bay-chat-note';
  field.setAttribute('aria-describedby', note.id);
  form.append(field, send);
  section.append(scroller, freshness, status, form, note);

  const threads = new Map();
  const rendered = new Map();
  let current = null;
  let visible = false;
  let request = null;
  let timer = null;
  let disposed = false;
  let accessDenied = false;
  // True until the reader moves the chat's end out of the drawer.
  let isFollowing = true;
  let drawer = null;

  function mayRead() { return !disposed && !accessDenied && !!current && visible && !section.hidden; }

  function historyIsVisible() {
    return mayRead() && !scroller.hidden && scroller.clientHeight > 0;
  }

  function rememberScroll() {
    if (!historyIsVisible()) return;
    current.scroll = scroller.scrollTop;
    current.atBottom = scroller.scrollHeight - scroller.clientHeight - current.scroll < 24;
    drawNews();
  }

  function restoreScroll() {
    if (!historyIsVisible()) return;
    scroller.scrollTop = current.atBottom ? scroller.scrollHeight : current.scroll;
    rememberScroll();
  }

  function newestAnswer() {
    return [...log.children].findLast((row) => row.dataset.direction === 'in');
  }

  // Seen is what stands inside both scrolling parts: all of the message, or as much as they can show at once.
  function isSeen(message) {
    if (!message || !drawer || !historyIsVisible()) return false;
    const row = message.getBoundingClientRect();
    const views = [scroller, drawer].map((node) => node.getBoundingClientRect());
    const top = Math.max(row.top, ...views.map((view) => view.top));
    const bottom = Math.min(row.bottom, ...views.map((view) => view.bottom));
    const most = Math.min(row.height, scroller.clientHeight, drawer.clientHeight);
    return bottom - top >= most - SEEN_SLACK;
  }

  function drawNews() {
    if (current?.hasNews && isSeen(newestAnswer())) current.hasNews = false;
    if (!mayRead() || !current.hasNews || !drawer) {
      news.remove();
      return;
    }
    news.textContent = 'New answer from ' + current.receiver.role;
    // It stands below the drawer's scrolling part, so it is in view wherever the reader is.
    if (news.previousElementSibling !== drawer) drawer.after(news);
  }

  function composerIsBelowDrawer() {
    return note.getBoundingClientRect().bottom > drawer.getBoundingClientRect().bottom;
  }

  function keepNewestInView() {
    if (!historyIsVisible()) return;
    restoreScroll();
    if (!current.atBottom || !isFollowing || !drawer) return;
    if (composerIsBelowDrawer()) reveal(log.lastElementChild);
  }

  const layout = new ResizeObserver(keepNewestInView);

  function noticeReader() {
    if (!historyIsVisible()) return;
    const end = scroller.getBoundingClientRect().bottom;
    const view = drawer.getBoundingClientRect();
    isFollowing = end > view.top && end <= view.bottom + 1;
    drawNews();
  }

  function watchDrawer() {
    const next = section.closest('.bay-scroll');
    if (next === drawer) return;
    layout.disconnect();
    drawer?.removeEventListener('scroll', noticeReader);
    drawer = next;
    if (!drawer) return;
    drawer.addEventListener('scroll', noticeReader, { passive: true });
    layout.observe(drawer);
    // What appears above the chat inside this part pushes the chat down.
    layout.observe([...drawer.children].find((child) => child.contains(section)));
  }

  function showNewest() {
    if (!current) return;
    current.atBottom = true;
    isFollowing = true;
    restoreScroll();
    reveal(newestAnswer());
    drawNews();
  }

  // With the message field too, if both fit; else the message alone.
  function reveal(message) {
    revealComposer(true);
    if (!isSeen(message)) message?.scrollIntoView({ block: 'nearest', inline: 'nearest' });
  }

  function revealComposer(force = false) {
    if (!mayRead() || (!force && !form.contains(document.activeElement))) return;
    watchDrawer();
    if (!drawer) return;
    if (force || composerIsBelowDrawer()) {
      section.scrollIntoView({ block: 'end', inline: 'nearest' });
    }
  }

  function drawControls(state) {
    if (state !== current || !state) return;
    let last;
    for (const message of state.messages.values()) {
      if (!last || compareId(message.id, last.id) > 0) last = message;
    }
    const receiptChanged = drawReceipt(state);
    empty.hidden = !state.verified || !!last;
    const freshnessChanged = freshness.hidden === state.stale;
    freshness.hidden = !state.stale;
    const words = (accessDenied && notes.forbidden) || state.error || state.sendStatus ||
      (!state.verified ? 'Loading messages…' : '');
    if (status.textContent !== words) {
      status.textContent = words;
      revealComposer();
    } else if (freshnessChanged) revealComposer();
    earlier.hidden = !state.older || !!state.error;
    earlier.disabled = state.wantEarlier || state.readingOlder;
    field.readOnly = !!state.attempt || state.sending;
    field.disabled = !state.verified || !!state.error;
    send.disabled = field.disabled || state.sending;
    send.textContent = state.attempt && !state.sending ? 'Retry' : 'Send';
    scroller.hidden = !state.verified || !!state.error;
    if (receiptChanged) restoreScroll();
  }

  // 'Sent' has the stored message as its record, 'Read' the agent's own read event.
  function drawReceipt(state) {
    const row = state.verified ? rendered.get(state.sent?.id) : null;
    const read = Date.parse(state.sent?.read);
    const words = Number.isFinite(read) ? `Read by ${state.receiver.role} · ${clock.format(read)}` : 'Sent';
    if (!row) {
      const wasShown = receipt.isConnected;
      receipt.remove();
      return wasShown;
    }
    if (receipt.parentElement === row && receipt.textContent === words) return false;
    receipt.textContent = words;
    row.append(receipt);
    return true;
  }

  function noteSent(state, sent) {
    if (!storedId.test(sent?.id)) return;
    // An answer that left the server before the last send still names the message before it.
    if (state.sent && compareId(sent.id, state.sent.id) < 0) return;
    if (state.sent?.id === sent.id && state.sent.read) return;
    state.sent = { id: sent.id, read: typeof sent.read === 'string' ? sent.read : null };
  }

  function addMessage(state, message) {
    if (!storedId.test(message?.id) || !['in', 'out'].includes(message?.direction) ||
        typeof message.text !== 'string') return;
    const previous = state.messages.get(message.id);
    const date = Date.parse(message.at);
    if (previous) {
      // The send response proves storage. The thread supplies its recorded time.
      if (previous.direction === message.direction && !Number.isFinite(Date.parse(previous.at)) &&
          Number.isFinite(date)) {
        previous.at = message.at;
        if (state === current) rendered.get(message.id)?.firstElementChild.append(' · ' + clock.format(date));
      }
      return;
    }
    state.messages.set(message.id, message);
    if (state !== current) return;
    const row = element('li', 'message');
    row.dataset.direction = message.direction;
    const stamp = element('div', 'stamp', message.direction === 'in' ? state.receiver.role : 'Map');
    if (Number.isFinite(date)) stamp.append(' · ' + clock.format(date));
    row.append(stamp, element('p', 'bubble', message.text.replace(unsafe, '')));
    const next = [...rendered.keys()].filter((id) => compareId(id, message.id) > 0).sort(compareId)[0];
    log.insertBefore(row, rendered.get(next) ?? null);
    rendered.set(message.id, row);
  }

  function insert(state, messages, earlierPage = false) {
    const shown = state === current && historyIsVisible();
    const top = shown ? scroller.scrollTop : state.scroll;
    const height = scroller.scrollHeight;
    for (const message of messages) addMessage(state, message);
    if (!shown) return;
    if (earlierPage) {
      state.atBottom = false;
      state.scroll = top + scroller.scrollHeight - height;
    }
    restoreScroll();
  }

  function schedule(delay = READ_INTERVAL) {
    clearTimeout(timer);
    if (mayRead() && !request) timer = setTimeout(() => read(), delay);
  }

  function clearThread(state) {
    state.messages.clear();
    state.verified = false;
    state.stale = false;
    state.older = false;
    state.wantEarlier = false;
    state.scroll = 0;
    state.atBottom = true;
    state.after = state.first = state.sent = null;
    state.hasNews = false;
  }

  function sync() {
    if (!mayRead()) {
      request?.controller.abort();
    } else {
      queueMicrotask(restoreScroll);
    }
    drawNews();
    schedule(0);
  }

  async function read() {
    if (!mayRead() || request) return;
    clearTimeout(timer);
    watchDrawer();
    const state = current;
    const revealing = !state.verified;
    const previousError = state.error;
    const earlierPage = state.wantEarlier;
    state.wantEarlier = false;
    const controller = new AbortController();
    request = { controller, state };
    state.readingOlder = earlierPage;
    drawControls(state);
    try {
      const cursor = earlierPage ? { before: state.first } : { after: state.after };
      const result = await requestChat(state.receiver.id, cursor, controller.signal);
      if (controller.signal.aborted || state !== current) return;
      const messages = result.messages;
      if (!Array.isArray(messages)) throw new Error('Unreadable thread');
      state.error = null;
      state.stale = false;
      state.verified = true;
      if (earlierPage || state.after === null) {
        state.older = result.more === true;
        if (messages.length) state.first = messages[0].id;
      } else if (!state.first && messages.length) state.first = messages[0].id;
      if (!earlierPage && messages.length) state.after = messages.at(-1).id;
      const hasAnswer = !revealing && !earlierPage &&
        messages.some(({ id, direction }) => direction === 'in' && !state.messages.has(id));
      noteSent(state, result.sent);
      insert(state, messages, earlierPage);
      drawControls(state);
      if (hasAnswer) state.hasNews = true;
      if (revealing) reveal(log.lastElementChild);
      else if (hasAnswer) keepNewestInView();
      drawNews();
    } catch (error) {
      if (controller.signal.aborted || state !== current) return;
      const refusal = ['private', 'agent', 'beads'].includes(error.why) ? error.why :
        error.status === 404 ? 'agent' : [401, 403].includes(error.status) ? 'forbidden' : null;
      state.stale = state.verified && !refusal;
      const why = refusal ?? (typeof error.why === 'string' ? error.why : '');
      state.error = state.stale ? null : Object.hasOwn(notes, why) ? notes[why] : notes.store;
      if (refusal) {
        if (refusal === 'forbidden') {
          accessDenied = true;
          for (const thread of threads.values()) clearThread(thread);
        } else clearThread(state);
        rendered.clear();
        log.replaceChildren();
      }
    } finally {
      state.readingOlder = false;
      request = null;
      drawControls(state);
      drawNews();
      if (revealing && state === current && state.error && state.error !== previousError) revealComposer(true);
      schedule(state === current && !state.wantEarlier && !controller.signal.aborted ? READ_INTERVAL : 0);
    }
  }

  earlier.addEventListener('click', () => {
    if (!current?.first) return;
    current.wantEarlier = true;
    drawControls(current);
    schedule(0);
  });
  scroller.addEventListener('scroll', rememberScroll, { passive: true });
  news.addEventListener('click', () => {
    showNewest();
    scroller.focus({ preventScroll: true });
  });
  field.addEventListener('input', () => {
    if (!current) return;
    current.draft = field.value;
    if (!current.attempt) current.sendStatus = '';
    drawControls(current);
  });
  field.addEventListener('keydown', (event) => {
    event.stopPropagation();
    if (event.key !== 'Enter' || event.shiftKey || event.isComposing || event.keyCode === 229) return;
    event.preventDefault();
    form.requestSubmit();
  });
  form.addEventListener('submit', async (event) => {
    event.preventDefault();
    const state = current;
    if (!mayRead() || !state.verified || state.error || state.sending) return;
    const repeated = !!state.attempt;
    const text = field.value.replaceAll('\t', '    ');
    const problem = repeated ? '' : textProblem(text, state.receiver.id);
    if (problem) {
      state.sendStatus = problem;
      drawControls(state);
      return;
    }
    state.attempt ??= { agent: state.receiver.id, text: text.trim(), id: newId() };
    state.sending = true;
    state.sendStatus = 'Sending…';
    drawControls(state);
    let stored;
    const outcome = await sendMessage(async (...args) => {
      stored = await requestSend(...args);
      return stored;
    }, state.attempt, { isLead: state.receiver.isLead, isRepeat: repeated });
    state.sending = false;
    state.sendStatus = outcome.tone === 'unknown' ? 'It’s unknown whether this message was stored.' :
      outcome.tone === 'bad' ? outcome.words : '';
    if (outcome.tone === 'good') {
      if (!disposed && state.verified) insert(state, [{
        id: stored.id, direction: 'out', text: state.attempt.text,
      }]);
      noteSent(state, { id: stored.id });
      state.draft = '';
      if (state === current) field.value = '';
    }
    if (outcome.tone !== 'unknown') state.attempt = null;
    drawControls(state);
  });
  form.addEventListener('focusin', () => revealComposer());

  const observer = new MutationObserver(sync);
  observer.observe(section, { attributes: true, attributeFilter: ['hidden'] });

  return {
    section,
    revealComposer,
    hasUnsentText: () => [...threads.values()].some(({ draft }) => Boolean(draft)),
    follow(receiver, active) {
      const next = receiver?.id ?? null;
      const changed = next !== (current?.receiver.id ?? null);
      const activeChanged = visible !== active;
      visible = active;
      if (changed) {
        request?.controller.abort();
        if (next && !threads.has(next)) threads.set(next, {
          receiver, messages: new Map(), draft: '', first: null, after: null,
          verified: false, stale: false, error: null, attempt: null, older: false, wantEarlier: false,
          sending: false, sendStatus: '', scroll: 0, atBottom: true, sent: null, hasNews: false,
        });
        current = threads.get(next) ?? null;
        // An agent that is opened shows its newest message.
        isFollowing = true;
        if (current) current.atBottom = true;
        rendered.clear();
        log.replaceChildren();
        field.value = current?.draft ?? '';
        if (current) {
          const messages = [...current.messages.values()].sort((a, b) => compareId(a.id, b.id));
          current.messages.clear();
          for (const message of messages) addMessage(current, message);
          drawControls(current);
        }
      }
      if (changed || activeChanged) sync();
    },
    dispose() {
      disposed = true;
      observer.disconnect();
      layout.disconnect();
      drawer?.removeEventListener('scroll', noticeReader);
      news.remove();
      request?.controller.abort();
      clearTimeout(timer);
      threads.clear();
      rendered.clear();
      current = null;
    },
  };
}
