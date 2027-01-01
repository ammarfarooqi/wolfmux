// The search sheet also offers jumps to teams and agents in the current Map snapshot.
// Every string from the server is set as text.

import { groupDirectory, isReadingStateProblem } from './model.mjs';
import { githubDirectory } from './github.mjs';

const PAUSE = 250;
const KINDS = [['', 'All'], ['memory', 'Memories'], ['decision', 'Decisions'], ['task', 'Tasks'], ['report', 'Reports']];
const NAMES = { memory: 'Memory', decision: 'Decision', task: 'Task', report: 'Report' };
const CUT = 'This text is very long: only its newest part was searched.';
const HINT = 'Type words to find. All of them must be there. Put "quotes" around words that belong together.';

const projectName = (id) => id.replace(/-[0-9a-f]{6}$/, '');
const day = new Intl.DateTimeFormat(undefined, { year: 'numeric', month: 'short', day: 'numeric' });
const time = new Intl.DateTimeFormat(undefined, { hour: '2-digit', minute: '2-digit', hourCycle: 'h23' });

function when(value, format) {
  const stamp = Date.parse(value);
  return Number.isNaN(stamp) ? '' : format.format(stamp);
}

function where(item) {
  const ref = item.kind === 'task' || item.kind === 'report' ? ' ' + item.ref : '';
  return [NAMES[item.kind] + ref, projectName(item.project), item.team, item.status, when(item.at, day)]
    .filter(Boolean).join(' · ');
}

export function mapSearchResults(projects, words, project = '') {
  return groupDirectory(projects.filter(({ id }) => !project || id === project), words).flatMap((group) => {
    const { team, project, running, notKnown, stopped } = group;
    const where = project.name ?? projectName(project.id);
    const teamResult = { name: team.name, where, target: { team: team.id } };
    if (!words.trim()) return [teamResult];
    return [teamResult, ...[...running, ...notKnown, ...stopped].map(({ id, role }) => ({
      name: role, where: `${team.name} · ${where}`, target: { agent: id },
    }))];
  });
}

export function createSearchView(requestSearch, {
  doc = document, onTeam = () => {}, hasTeam = () => false, getSnapshot,
  getProjects = getSnapshot && (() => getSnapshot()?.projects ?? []), getSignals = () => [], onJump,
} = {}) {
  function element(tag, className, text) {
    const node = doc.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  }

  function action(className, text, activate) {
    const node = element('button', className, text);
    node.type = 'button';
    node.addEventListener('click', activate);
    return node;
  }

  const button = action('map-search-trigger', 'Search', () => {
    dialog.showModal();
    showLocal();
    input.focus();
  });
  button.setAttribute('aria-haspopup', 'dialog');

  const dialog = element('dialog', 'map-search bay-card');
  dialog.setAttribute('aria-labelledby', 'map-search-title');
  const header = element('div', 'map-search-header');
  const heading = element('h2', '', 'Search');
  heading.id = 'map-search-title';
  header.append(heading, action('map-search-close', 'Close', close));

  const input = element('input', 'map-search-input');
  input.type = 'search';
  input.maxLength = 200;
  input.placeholder = getProjects ? 'Find a team, agent or shared record' : 'Words';
  input.autocomplete = 'off';
  input.setAttribute('aria-label', 'Words to find');

  const kinds = element('div', 'map-search-kinds');
  kinds.setAttribute('role', 'group');
  kinds.setAttribute('aria-label', 'Show only');
  let kind = '';
  const kindButtons = KINDS.map(([value, label]) => {
    const node = action('map-search-kind', label, () => {
      kind = value;
      pressKinds();
      search();
    });
    return { value, label, node };
  });
  kinds.append(...kindButtons.map(({ node }) => node));

  const project = element('select', 'map-search-project');
  project.setAttribute('aria-label', 'Project');
  project.addEventListener('change', () => search());
  let projects = null;
  let remoteProjects = [];

  const status = element('p', 'map-search-status', HINT);
  status.setAttribute('role', 'status');
  const results = element('ul', 'map-search-results');
  const detail = element('section', 'map-search-detail');
  detail.setAttribute('aria-label', 'Opened result');
  detail.tabIndex = -1;
  detail.hidden = true;
  const panes = element('div', 'map-search-panes');
  const lists = element('div', 'map-search-lists');
  const local = element('section', 'map-search-local');
  const localResults = element('ul', 'map-search-local-results');
  const localNotes = element('div', 'map-search-local-notes');
  local.append(element('h3', '', 'On the Map'), localResults, localNotes);
  local.hidden = true;
  lists.append(local, results);
  panes.append(lists, detail);
  const note = element('p', 'map-search-note',
    'Exact words, not meaning. Private team memory and mail texts are not searched.');
  const filters = element('div', 'map-search-filters');
  filters.append(kinds, project);
  dialog.append(header, input, filters, status, panes, note);

  let timer;
  let searching;
  let opening;

  function pressKinds(counts = {}) {
    const all = Object.values(counts).reduce((sum, count) => sum + count, 0);
    for (const { value, label, node } of kindButtons) {
      const count = value ? counts[value] ?? 0 : all;
      node.textContent = Object.keys(counts).length ? `${label} ${count}` : label;
      node.setAttribute('aria-pressed', value === kind);
    }
  }

  function clearDetail() {
    opening?.abort();
    detail.hidden = true;
    detail.replaceChildren();
  }

  function close() {
    clearTimeout(timer);
    searching?.abort();
    clearDetail();
    dialog.close();
    button.focus();
  }

  function listProjects(ids) {
    remoteProjects = ids;
    ids = [...new Set([...ids, ...(getProjects?.() ?? []).map(({ id }) => id)])];
    if (projects === ids.join()) return;
    projects = ids.join();
    const chosen = project.value;
    project.replaceChildren(...[['', 'All projects'], ...ids.map((id) => [id, projectName(id)])].map(([value, text]) => {
      const option = element('option', '', text);
      option.value = value;
      return option;
    }));
    project.value = ids.includes(chosen) ? chosen : '';
  }

  function showLocal() {
    if (!getProjects) return;
    const words = input.value.trim();
    const matches = mapSearchResults(getProjects(), words, project.value);
    const term = words.toLowerCase();
    if (!project.value) {
      for (const signal of getSignals()) {
        if (signal.title.toLowerCase().includes(term)) matches.push({
          name: signal.title, where: 'Map signal', target: { signal },
        });
      }
    }
    localResults.replaceChildren(...matches.map(({ name, where, target }) => {
      const item = element('li', 'map-search-row');
      const open = action('map-search-result map-search-jump', undefined, (event) => {
        close();
        onJump(target, event);
      });
      open.append(element('strong', 'map-search-name', name), element('span', 'map-search-where', where));
      item.append(open);
      return item;
    }));
    const snapshot = getSnapshot?.();
    const issues = (snapshot?.problems ?? []).filter((issue) => !isReadingStateProblem(issue) &&
      (!project.value || issue.project === project.value));
    const prs = snapshot && !project.value ? githubDirectory(snapshot, words) : null;
    localNotes.replaceChildren(...issues.map(({ what }) => element('p', 'map-search-where', `Data issue · ${what}`)),
      ...(prs ? [prs] : []));
    local.hidden = Boolean(kind) || (!matches.length && !issues.length && !prs);
  }

  function setProjects() {
    listProjects(remoteProjects);
    if (dialog.open && !local.contains(doc.activeElement)) showLocal();
  }

  function row(item) {
    const node = element('li', 'map-search-row');
    const open = action('map-search-result', undefined, () => openResult(item, open));
    const snippet = element('span', 'map-search-snippet');
    snippet.append(...item.snippet.map(([text, hit]) =>
      element(hit ? 'mark' : 'span', hit ? 'map-search-hit' : '', text)));
    open.append(element('strong', 'map-search-name', item.title), element('span', 'map-search-where', where(item)),
      snippet);
    if (item.cut) open.append(element('span', 'map-search-where', CUT));
    node.append(open);
    return node;
  }

  function show(value) {
    listProjects(value.projects);
    pressKinds(value.counts);
    results.replaceChildren(...value.results.map(row));
    const count = value.total === 0 ? (getProjects ? 'No shared records found' : 'No result') :
      value.total === 1 ? '1 result' : `${value.total} results`;
    const shown = value.total > value.results.length ? `, best ${value.results.length} shown` : '';
    const unread = value.unread.length ?
      ` Could not read ${value.unread.map(projectName).join(', ')} now; anything shown from there is from the last read.` : '';
    status.textContent = `${count}${shown}. Read at ${when(value.read_at, time)}.${unread}`;
  }

  async function search() {
    clearTimeout(timer);
    searching?.abort();
    clearDetail();
    const words = input.value.trim();
    showLocal();
    if (!words) {
      results.replaceChildren();
      pressKinds();
      status.textContent = HINT;
      return;
    }
    const request = new AbortController();
    searching = request;
    const query = new URLSearchParams({ q: words });
    if (kind) query.set('kind', kind);
    if (project.value) query.set('project', project.value);
    try {
      const value = await requestSearch(query.toString(), request.signal);
      if (!request.signal.aborted) show(value);
    } catch {
      if (!request.signal.aborted) {
        results.replaceChildren();
        status.textContent = 'Search did not work. Open the Map again if this stays.';
      }
    }
  }

  async function openResult(item, from) {
    opening?.abort();
    const request = new AbortController();
    opening = request;
    let value;
    try {
      value = await requestSearch(new URLSearchParams({ open: item.id }).toString(), request.signal);
    } catch {
      if (!request.signal.aborted) status.textContent = 'This result could not be opened. It may be gone.';
      return;
    }
    if (request.signal.aborted) return;
    const back = action('map-search-back', 'Back to results', () => {
      clearDetail();
      from.focus();
    });
    const actions = element('div', 'map-search-actions');
    actions.append(back);
    if (value.team && hasTeam(value.project, value.team)) {
      actions.append(action('map-search-team', `Show team ${value.team} on the Map`, () => {
        close();
        onTeam(value.project, value.team);
      }));
    }
    const who = value.who ? ` · ${value.who}` : '';
    detail.replaceChildren(actions, element('h3', '', value.title), element('p', 'map-search-where', where(value) + who),
      ...(value.cut ? [element('p', 'map-search-where', CUT)] : []),
      element('pre', 'map-search-body', value.text));
    detail.hidden = false;
    detail.focus();
  }

  input.addEventListener('input', () => {
    showLocal();
    clearTimeout(timer);
    timer = setTimeout(search, PAUSE);
  });
  input.addEventListener('keydown', (event) => {
    if (event.key === 'Enter') search();
  });
  dialog.addEventListener('cancel', (event) => {
    event.preventDefault();
    close();
  });
  dialog.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape') return;
    event.preventDefault();
    event.stopPropagation();
    close();
  });
  pressKinds();
  listProjects([]);
  return { button, dialog, setProjects };
}
