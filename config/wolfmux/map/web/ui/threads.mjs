// The Messages view: the messages of all projects as threads. Reading here marks nothing as read.
// Every string of a store goes in with textContent. The reply box is the chat of the agent pane.
import { createChat } from './chat.mjs';

const REFRESH = 5000;
const SEARCH_PAUSE = 250;
const PAGE = 50;
const MOST = 500;
const PROBLEMS = {
  beads: 'uses the Beads store: its messages are not shown',
  store: 'could not be read',
};

export function ageWords(at, now) {
  const then = Date.parse(at);
  if (!Number.isFinite(then)) return 'time unknown';
  const minutes = Math.floor(Math.max(0, now - then) / 60_000);
  if (minutes < 1) return 'just now';
  if (minutes < 60) return `${minutes} min ago`;
  if (minutes < 48 * 60) return `${Math.floor(minutes / 60)} h ago`;
  return `${Math.floor(minutes / (24 * 60))} d ago`;
}

export function whoWords(address, you) {
  if (address === you) return 'you';
  if (address === '@map') return 'the Map';
  return address || 'unknown';
}

export const projectWords = (key) => key.replace(/-[0-9a-f]{6}$/, '');

export function listQuery({ q, team, agent, unread, limit }) {
  const params = new URLSearchParams();
  if (q.trim()) params.set('q', q.trim());
  if (team) params.set('team', team);
  if (agent) params.set('agent', agent);
  if (unread) params.set('unread', '1');
  if (limit > PAGE) params.set('limit', String(limit));
  return params.toString();
}

export function createMessagesView(read, {
  requestChat, requestSend, doc = document, now = Date.now, chatFactory = createChat,
} = {}) {
  function element(tag, className, text) {
    const node = doc.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }
  function button(text, className, action) {
    const node = element('button', className, text);
    node.type = 'button';
    node.addEventListener('click', action);
    return node;
  }

  const entry = button('Messages', 'wm-threads-open', () => open());
  const unreadBadge = element('span', 'map-bar-count');
  entry.setAttribute('aria-haspopup', 'dialog');
  const dialog = element('dialog', 'wm-threads');
  const title = element('h2', '', 'Messages');
  title.id = 'wm-threads-title';
  dialog.setAttribute('aria-labelledby', title.id);
  const head = element('header', 'wm-threads-head');
  head.append(title, button('Close', 'wm-threads-close', () => dialog.close()));

  const filters = element('div', 'wm-threads-filters');
  const search = element('input', 'wm-threads-search');
  search.type = 'search';
  search.placeholder = 'Search words';
  search.maxLength = 256;
  search.setAttribute('aria-label', 'Search messages');
  const teams = element('select');
  teams.setAttribute('aria-label', 'Team');
  const agents = element('select');
  agents.setAttribute('aria-label', 'Agent');
  const unreadLabel = element('label', 'wm-threads-only');
  const unread = element('input');
  unread.type = 'checkbox';
  unreadLabel.append(unread, element('span', '', 'Unread or waiting'));
  filters.append(search, teams, agents, unreadLabel);

  const status = element('p', 'wm-threads-status');
  status.setAttribute('role', 'status');
  const panes = element('div', 'wm-threads-panes');
  const listPane = element('div', 'wm-threads-list');
  const list = element('ul');
  list.setAttribute('aria-label', 'Threads, newest first');
  const listNote = element('p', 'wm-threads-note');
  const more = button('Show more', 'wm-threads-more', () => {
    wanted.limit = Math.min(MOST, wanted.limit + PAGE);
    stale = true;
    void refresh();
  });
  more.hidden = true;
  listPane.append(list, listNote, more);

  const view = element('section', 'wm-threads-view');
  view.setAttribute('aria-label', 'Thread');
  const back = button('Back to list', 'wm-threads-back', () => choose(null));
  const heading = element('h3');
  heading.tabIndex = -1;
  const messages = element('ol', 'wm-threads-messages');
  const threadNote = element('p', 'wm-threads-note');
  const replyBox = element('div', 'wm-threads-reply');
  const sentNote = element('p', 'wm-threads-note');
  sentNote.setAttribute('role', 'status');
  const replyWords = element('p', 'wm-threads-note');
  const replyTargets = element('div', 'wm-threads-targets');
  const chatHost = element('div', 'wm-threads-chat');
  replyBox.append(replyWords, replyTargets, chatHost, sentNote);
  // The thread scrolls; the reply box stays at the bottom of the sheet.
  const scroll = element('div', 'wm-threads-scroll');
  scroll.tabIndex = 0;
  scroll.setAttribute('aria-label', 'Messages of the thread');
  scroll.append(messages, threadNote);
  view.append(back, heading, scroll, replyBox);
  panes.append(listPane, view);
  dialog.append(head, filters, status, panes);

  // The same send, only noticed here: the thread above shows no bubble for it.
  const send = requestSend && (async (message, signal) => {
    const stored = await requestSend(message, signal);
    sentNote.textContent = `Sent to ${target?.id === message.agent ? target.role : 'the agent'}. ` +
      'It is a message of its own, in the list.';
    stale = true;
    void refresh();
    return stored;
  });
  const chat = chatFactory(requestChat, send);
  if (chat) {
    // The agent pane has a chat of its own: the two notes need their own names.
    const note = chat.section.querySelector?.('.bay-chat-note');
    if (note) {
      note.id = 'wm-threads-chat-note';
      chat.section.querySelector('textarea').setAttribute('aria-describedby', note.id);
    }
    chat.section.hidden = true;
    chatHost.append(chat.section);
  }

  const wanted = { q: '', team: '', agent: '', unread: false, limit: PAGE };
  let chosen = null;
  let target = null;
  let timer = null;
  let typing = null;
  let request = null;
  let lastRead = null;
  let lastSearch = null;
  let drawnList = '';
  let drawnThread = '';
  let drawnTargets = '';
  // A search reads bodies: it runs when the words or a filter change, not with every poll.
  let stale = true;
  let shownList = null;
  const rows = new Map();

  function options(select, all, found, value, words, field) {
    // A chosen team or agent that is no longer among what is read stays chosen, and says so.
    let items = found;
    if (value && !found.some(({ id }) => id === value)) {
      const [project, ...name] = value.split('/');
      items = [...found, { id: value, project, [field]: name.join('/') }];
    }
    const signature = JSON.stringify(items.map(({ id }) => id));
    if (select.dataset.signature === signature) return;
    select.dataset.signature = signature;
    const first = element('option', '', all);
    first.value = '';
    select.replaceChildren(first, ...items.map((item) => {
      const option = element('option', '', words(item));
      option.value = item.id;
      return option;
    }));
    select.value = value;
  }

  function badges(row) {
    const found = [];
    // Words, not colour, say what is new.
    if (row.waiting) found.push(element('strong', 'wm-threads-waiting', 'Needs your answer'));
    if (row.unread) {
      found.push(element('strong', 'wm-threads-unread',
        row.unread === true ? 'Unread' : `${row.unread} unread`));
    }
    return found;
  }

  function drawList(value) {
    options(teams, 'All teams', value.teams, wanted.team,
      (item) => `${projectWords(item.project)} · ${item.team}`, 'team');
    options(agents, 'All agents', value.agents, wanted.agent,
      (item) => `${projectWords(item.project)} · ${whoWords(item.agent, value.you)}`, 'agent');
    const notes = value.problems.map(({ project, what }) =>
      `${projectWords(project)} ${PROBLEMS[what] ?? PROBLEMS.store}.`);
    if (value.older.length) {
      notes.push(`Only the newest messages are read of: ${value.older.map(projectWords).join(', ')}.`);
    }
    if (value.short?.length) {
      notes.push(`Old Map conversations are not searched to their start: ${value.short.map(projectWords).join(', ')}.`);
    }
    if (wanted.q.trim()) {
      notes.push(`Searched ${ageWords(new Date(lastSearch).toISOString(), now())}. ` +
        'Change the words or a filter to search again.');
    }
    if (!value.threads.length) {
      notes.unshift(wanted.q || wanted.team || wanted.agent || wanted.unread
        ? 'No thread matches.' : 'No messages yet.');
    }
    listNote.textContent = notes.join(' ');
    more.hidden = !value.more || wanted.limit >= MOST;

    // The ages are part of what is drawn, so a row is rebuilt when its age changes.
    const signature = JSON.stringify(value.threads.map((row) => [row, ageWords(row.at, now())]));
    if (signature === drawnList) return;
    drawnList = signature;
    const focused = [...rows].find(([, node]) => node === doc.activeElement)?.[0];
    rows.clear();
    list.replaceChildren(...value.threads.map((row) => {
      const item = element('li');
      const link = button(undefined, 'wm-threads-row', () => choose(row.key));
      link.setAttribute('aria-current', String(row.key === chosen));
      const top = element('span', 'wm-threads-subject', row.subject || 'No subject');
      const meta = element('span', 'wm-threads-meta',
        `${projectWords(row.project)} · ${whoWords(row.from, value.you)} to ${whoWords(row.to, value.you)}` +
        ` · ${ageWords(row.at, now())}` + (row.count > 1 ? ` · ${row.count} messages` : ''));
      link.append(top, meta, ...badges(row));
      rows.set(row.key, link);
      item.append(link);
      return item;
    }));
    if (focused) rows.get(focused)?.focus();
  }

  function drawTargets(value) {
    // A store that could not be read says nothing about who is there: keep what is shown.
    if (value.problem) return;
    const signature = JSON.stringify(value.reply.map(({ id }) => id));
    if (signature === drawnTargets) return;
    drawnTargets = signature;
    if (!chat) {
      replyWords.textContent = 'Writing is not available on this page.';
      return;
    }
    replyWords.textContent = value.reply.length
      ? 'A reply goes to one agent as the map. It starts its own message there and approves nothing.'
      : 'No agent of this thread is on the map, so there is nobody to write to.';
    replyTargets.replaceChildren(...value.reply.map((receiver) => {
      const pick = button(`Write to ${receiver.role}`, 'wm-threads-target', () => write(receiver));
      pick.setAttribute('aria-pressed', String(receiver.id === target?.id));
      pick.dataset.agent = receiver.id;
      return pick;
    }));
  }

  function write(receiver) {
    if (receiver?.id !== target?.id) sentNote.textContent = '';
    target = receiver;
    for (const pick of replyTargets.children) {
      pick.setAttribute('aria-pressed', String(pick.dataset.agent === receiver?.id));
    }
    if (!chat) return;
    chat.section.hidden = !receiver;
    chat.follow(receiver, Boolean(receiver) && dialog.open && !doc.hidden);
  }

  function drawThread(value) {
    heading.textContent = value.subject || 'No subject';
    const notes = [];
    if (value.problem) notes.push(`${projectWords(value.project)} ${PROBLEMS[value.problem] ?? PROBLEMS.store}.`);
    if (value.earlier) notes.push(`${value.earlier} earlier messages are not shown.`);
    if (value.messages.some((message) => message.body === undefined)) {
      notes.push('For some messages only the subject is shown.');
    }
    threadNote.textContent = notes.join(' ');
    drawTargets(value);
    const signature = JSON.stringify(value.messages.map((row) => [row, ageWords(row.at, now())]));
    if (signature === drawnThread) return;
    drawnThread = signature;
    messages.replaceChildren(...value.messages.map((row) => {
      const item = element('li');
      const meta = element('p', 'wm-threads-meta',
        `${whoWords(row.from, value.you)} to ${whoWords(row.to, value.you)} · ${ageWords(row.at, now())}`);
      meta.title = row.at;
      item.append(meta, element('p', 'wm-threads-subject', row.subject || 'No subject'));
      if (row.body !== undefined) item.append(element('p', 'wm-threads-body', row.body));
      item.append(...badges(row));
      return item;
    }));
  }

  function showPane() {
    view.hidden = !chosen;
    // Narrow screens show one of the two (threads.css).
    dialog.dataset.pane = chosen ? 'thread' : 'list';
  }

  function choose(key) {
    const before = chosen;
    chosen = key;
    drawnThread = '';
    drawnTargets = '';
    heading.textContent = key ? 'Loading…' : '';
    messages.replaceChildren();
    replyTargets.replaceChildren();
    replyWords.textContent = '';
    threadNote.textContent = '';
    write(null);
    for (const [id, node] of rows) node.setAttribute('aria-current', String(id === key));
    showPane();
    if (key) {
      heading.focus();
      void refresh();
    } else rows.get(before)?.focus();
  }

  async function refresh() {
    request?.abort();
    clearTimeout(timer);
    if (!dialog.open || doc.hidden) return;
    const current = new AbortController();
    request = current;
    const key = chosen;
    const readList = stale || !wanted.q.trim();
    try {
      const [found, thread] = await Promise.all([
        readList ? read(listQuery(wanted), current.signal) : null,
        key ? read(new URLSearchParams({ thread: key }).toString(), current.signal).catch((error) => {
          if (error.status !== 404) throw error;
          return null;
        }) : null,
      ]);
      if (request !== current) return;
      lastRead = now();
      status.textContent = '';
      if (found) {
        stale = false;
        shownList = found;
        lastSearch = lastRead;
      }
      // Also without a new read: the ages move on.
      drawList(shownList);
      if (key && thread) drawThread({ ...thread, you: shownList.you });
      else if (key) {
        heading.textContent = 'This thread is no longer in what is read.';
        messages.replaceChildren();
      }
    } catch (error) {
      if (request !== current || current.signal.aborted) return;
      status.textContent = [401, 403].includes(error.status)
        ? 'This page no longer has access to messages.'
        : lastRead === null ? 'Messages could not be read.'
          : `Messages could not be read. Shown is what was read ${ageWords(new Date(lastRead).toISOString(), now())}.`;
    }
    timer = setTimeout(refresh, REFRESH);
  }

  function open() {
    if (dialog.open) return;
    dialog.showModal();
    showPane();
    if (target) write(target);
    search.focus();
    stale = true;
    void refresh();
  }

  function narrow(change) {
    Object.assign(wanted, change, { limit: PAGE });
    stale = true;
    void refresh();
  }

  search.addEventListener('input', () => {
    clearTimeout(typing);
    typing = setTimeout(() => narrow({ q: search.value }), SEARCH_PAUSE);
  });
  teams.addEventListener('change', () => narrow({ team: teams.value }));
  agents.addEventListener('change', () => narrow({ agent: agents.value }));
  unread.addEventListener('change', () => narrow({ unread: unread.checked }));
  // A hidden tab polls nothing.
  doc.addEventListener?.('visibilitychange', () => {
    if (!dialog.open) return;
    if (doc.hidden) {
      request?.abort();
      request = null;
      clearTimeout(timer);
      chat?.follow(target, false);
    } else {
      if (target) write(target);
      void refresh();
    }
  });
  // The map's own keys must not act while somebody types or moves in here.
  dialog.addEventListener('keydown', (event) => event.stopPropagation());
  dialog.addEventListener('close', () => {
    request?.abort();
    request = null;
    clearTimeout(timer);
    clearTimeout(typing);
    chat?.follow(target, false);
    entry.focus();
  });
  showPane();

  return {
    button: entry,
    dialog,
    addRecentMail(reveal) {
      head.insertBefore(button('Recent mail', 'wm-threads-recent', () => {
        dialog.addEventListener('close', reveal, { once: true });
        dialog.close();
      }), head.lastElementChild);
    },
    setUnread(value) {
      const known = Number.isFinite(value);
      unreadBadge.textContent = known ? value : '–';
      if (!entry.contains(unreadBadge)) entry.append(unreadBadge);
      entry.setAttribute('aria-label', known ? `Messages, ${value} unread` : 'Messages, unread count not known yet');
    },
    hasUnsentText: () => Boolean(chat?.hasUnsentText()),
  };
}
