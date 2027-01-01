// The Monitor: one row per agent of all teams, and every fact on one of them. Read only.
import { ageText, snapshotAge, stateLabel, timeSince } from './model.mjs';
import { agentRows, groupRows } from './monitor-model.mjs';

const SORT_CHOICES = [['worst', 'Worst first'], ['context', 'Fullest context'], ['memory', 'Most memory'],
  ['cpu', 'Most CPU'], ['write', 'Longest without writing'], ['name', 'Team and name']];
const COLUMNS = ['Agent', 'Model', 'Context', 'CPU', 'Memory', 'Wrote', 'Task', 'Trouble'];
const STATE_WORDS = { running: '▶ Running', stopped: '■ Stopped', unknown: '? State not known' };

const STOPPED_AS = { exited: '■ Stopped, program ended', 'auth-failed': '■ Stopped, sign-in failed' };
const stateWords = (row) => STOPPED_AS[row.stoppedAs] ?? STATE_WORDS[row.state];
const context = (row) => (row.contextPercent == null ? 'Context not known' : `${row.contextPercent}% full`);
const cpu = (row) => (row.cpu == null ? 'Not known' : `${row.cpu}%`);
const memory = (row) => (row.memoryKb == null ? 'Not known' : row.memoryKb >= 1048576
  ? `${(row.memoryKb / 1048576).toFixed(1)} GB` : `${Math.round(row.memoryKb / 1024)} MB`);
const wrote = (row) => (row.wroteAt ? ageText(timeSince(row.wroteAt)) : 'Not known');
const taskText = (task) => (task ? `${task.id} ${task.title ?? ''}` : 'No open task');

// Puts the button beside the other header buttons of whichever panel is in use.
export function mountMonitor(host, mountButton) {
  const view = createMonitorView();
  const ui = host.querySelector(':scope > :is(.wm-ui, .bay-ui)') ?? host;
  if (mountButton) mountButton(view.button);
  else (ui.querySelector('.bay-header, header') ?? ui).append(view.button);
  ui.append(view.dialog); // Inside the panel, so the theme's colours reach it.
  return view;
}

export function createMonitorView(doc = document) {
  function element(tag, className, text) {
    const node = doc.createElement(tag);
    if (className) node.className = className;
    if (text != null) node.textContent = text;
    return node;
  }
  function action(text, activate, className) {
    const node = element('button', className, text);
    node.type = 'button';
    node.addEventListener('click', activate);
    return node;
  }
  function select(label, choices, change) {
    const node = element('select');
    node.setAttribute('aria-label', label);
    fill(node, choices);
    node.value = choices[0][0];
    node.addEventListener('change', change);
    return node;
  }
  function fill(node, choices) {
    node.replaceChildren(...choices.map(([value, text]) => {
      const option = element('option', '', text);
      option.value = value;
      return option;
    }));
  }

  let snapshot;
  let receivedAt = Date.now();
  let connection = 'pending';
  let chosen = null;
  let teamsShown = '';

  const button = action('Agents', open, 'bay-card mon-trigger');
  button.setAttribute('aria-haspopup', 'dialog');
  const dialog = element('dialog', 'mon');
  dialog.setAttribute('aria-labelledby', 'mon-heading');
  const heading = element('h2', '', 'Agents');
  heading.id = 'mon-heading';
  const header = element('header', 'mon-header');
  header.append(heading, action('Close', () => dialog.close(), 'mon-close'));

  const search = element('input');
  search.type = 'search';
  search.placeholder = 'Search agents';
  search.setAttribute('aria-label', 'Search agents');
  search.autofocus = true;
  search.addEventListener('input', render);
  const sort = select('Sort by', SORT_CHOICES, render);
  const team = select('Team', [['', 'All teams']], render);
  const engine = select('Engine', [['', 'Any engine'], ['claude', 'Claude'], ['codex', 'Codex']], render);
  const attention = element('input');
  attention.type = 'checkbox';
  attention.addEventListener('change', render);
  const attentionLabel = element('label', 'mon-check');
  attentionLabel.append(attention, element('span', '', 'Only agents with a problem'));
  const other = element('input');
  other.type = 'checkbox';
  other.setAttribute('role', 'switch');
  other.addEventListener('change', render);
  const otherText = element('span', '', 'Show other stopped agents');
  const otherLabel = element('label', 'mon-check');
  otherLabel.append(other, otherText);
  const filters = element('div', 'mon-filters');
  filters.append(search, sort, team, engine, attentionLabel, otherLabel);

  const status = element('p', 'mon-status');
  status.setAttribute('role', 'status');
  const jump = action('', () => {
    withWorkGroup.open = true;
    withWorkSummary.focus();
    withWorkGroup.scrollIntoView?.({ block: 'start' });
  }, 'mon-jump');
  const columns = element('div', 'mon-columns');
  columns.setAttribute('aria-hidden', 'true');
  columns.append(...COLUMNS.map((name) => element('span', 'mon-head-' + name.toLowerCase(), name)));
  const running = element('ul', 'mon-rows');
  const withWork = element('ul', 'mon-rows');
  const withWorkSummary = element('summary');
  const withWorkGroup = element('details', 'mon-group');
  withWorkGroup.append(withWorkSummary, withWork);
  const rest = element('ul', 'mon-rows');
  const restGroup = element('div', 'mon-group');
  restGroup.append(element('h3', '', 'Other stopped agents'), rest);
  const empty = element('p', 'mon-hint', 'No agent matches these choices.');
  const list = element('div', 'mon-list');
  list.append(columns, running, empty, withWorkGroup, restGroup);
  const detail = element('section', 'mon-detail');
  detail.setAttribute('aria-label', 'Chosen agent');
  const body = element('div', 'mon-body');
  body.append(list, detail);
  const summary = element('div', 'mon-summary');
  summary.append(status, jump);
  dialog.append(header, filters, summary, body);
  // The ages move on while nothing else changes.
  let timer;
  dialog.addEventListener('close', () => { stopClock(); button.focus(); });
  // The ages move on every 5 seconds, but only while somebody can see them.
  doc.addEventListener?.('visibilitychange', () => {
    stopClock();
    if (!dialog.open || doc.hidden) return;
    render();
    startClock();
  });

  function startClock() {
    if (!doc.hidden) timer = doc.defaultView?.setInterval(render, 5000);
  }

  function stopClock() {
    doc.defaultView?.clearInterval(timer);
  }

  function open() {
    if (dialog.open) return;
    dialog.showModal();
    render();
    search.focus();
    startClock();
  }

  function cell(label, value, className = '') {
    const node = element('span', 'mon-cell ' + className);
    if (value != null) {
      node.append(element('span', 'mon-label', label + ' '), element('span', '', value));
      node.title = value;
    }
    return node;
  }

  function listRow(row) {
    const node = action(null, () => { chosen = row.key; render(); }, 'mon-row');
    node.setAttribute('aria-pressed', String(row.key === chosen));
    const who = element('span', 'mon-who');
    who.append(element('strong', 'mon-name', row.role), element('span', 'mon-team', ` ${row.team} · ${row.project}`));
    who.title = `${row.role} ${row.team} · ${row.project}`;
    const live = row.state !== 'stopped';
    // A note is shown where trouble would be, but is not marked as trouble.
    const trouble = row.reasons;
    const [note] = row.notes;
    node.append(who,
      cell('Model', row.model ?? (live ? 'Not known' : null)),
      cell('Context', live ? (row.contextPercent == null ? 'Not known' : context(row)) : null),
      cell('CPU', live ? cpu(row) : null, 'mon-cpu'),
      cell('Memory', live ? memory(row) : null, 'mon-memory'),
      cell('Wrote', live ? wrote(row) : null),
      cell('Task', row.task ? taskText(row.task) : null, 'mon-task'),
      trouble.length || !note
        ? cell('Trouble', trouble.length ? '! ' + trouble[0] + (trouble.length > 1 ? ` +${trouble.length - 1}` : '') : null, 'mon-trouble')
        : cell('Note', note, 'mon-trouble mon-quiet'));
    return node;
  }

  function showDetail(row) {
    if (!row) {
      detailOf = null;
      detail.replaceChildren(element('p', 'mon-hint', 'Choose an agent to see all its facts.'));
      return;
    }
    const facts = element('dl', 'mon-facts');
    const stopped = row.state === 'stopped';
    // A stopped agent has no process and no reading: what does not exist is left out.
    const fact = (name, value, known = true) => {
      if (known || !stopped) facts.append(element('dt', '', name), element('dd', '', value));
    };
    fact('Team', `${row.team} · ${row.project}`);
    fact('Kind', stateLabel(row.kind));
    fact('State', stateWords(row));
    if (row.reasons.length) fact('Trouble', row.reasons.join(', '));
    if (row.notes.length) fact('Note', row.notes.join(', '));
    fact('Model', row.model ?? 'Not known', row.model != null);
    fact('Engine', row.engine ?? 'Not known', row.engine != null);
    fact('Context', context(row), row.contextPercent != null);
    fact('Tokens in context', row.contextTokens ?? 'Not known', row.contextTokens != null);
    fact('Total tokens spent', 'Not recorded', false);
    fact('CPU', cpu(row), row.cpu != null);
    fact('Memory', memory(row), row.memoryKb != null);
    fact('Last transcript write', wrote(row), row.wroteAt != null);
    fact('Branch', row.branch ?? 'Not known', row.branch != null);
    fact('Current step', row.doing?.text ? `${row.doing.text}${row.doing.at ? ', ' + ageText(timeSince(row.doing.at)) : ''}` : 'Not known',
      Boolean(row.doing?.text));
    if (row.about) fact('About', row.about);
    const tasks = element('ul', 'mon-tasks');
    tasks.append(...row.tasks.map((task) => element('li', '', `${taskText(task)} (${stateLabel(task.status)})`)));
    const parts = [element('h3', '', row.role), facts,
      element('h4', '', row.tasks.length ? 'Open tasks' : 'No open task'), tasks,
      element('p', 'mon-note', 'To change the model, open Settings in the Mac app. It asks for Touch ID.'),
      element('p', 'mon-note', 'Restart is not offered here. The lead can run teamctl restart.')];
    if (detailOf === row.key) update(detail, parts);
    else detail.replaceChildren(...parts);
    detailOf = row.key;
  }

  let detailOf = null; // whose facts the detail pane holds

  // Brings the shown nodes up to the new ones and keeps those that stay: focus and selected text live in them.
  function update(shown, parts) {
    const old = [...shown.children];
    const kept = parts.map((next, index) => {
      const node = old[index];
      if (!node || (node.nodeName ?? node.tag) !== (next.nodeName ?? next.tag)) return next;
      node.className = next.className ?? '';
      node.disabled = next.disabled ?? false;
      if (next.children.length) update(node, [...next.children]);
      else if (node.textContent !== next.textContent || node.children.length) node.textContent = next.textContent;
      return node;
    });
    if (kept.length !== old.length || kept.some((node, index) => node !== old[index])) shown.replaceChildren(...kept);
  }

  function statusText(rows, groups) {
    if (!snapshot) return 'Waiting for the first reading.';
    const age = snapshotAge(snapshot, receivedAt);
    const live = rows.filter((row) => row.state !== 'stopped').length;
    const parts = [`${groups.running.length} of ${live} running agents`, `Read ${ageText(age)}`];
    if (connection === 'lost') parts.push('Connection lost. These are the last values received.');
    for (const problem of snapshot.problems ?? []) if (problem.project == null) parts.push(problem.what);
    return parts.join(' · ');
  }

  const keys = new Map();

  function render() {
    if (!dialog.open) return;
    const rows = agentRows(snapshot);
    const teams = [...new Map(rows.map((row) => [row.teamId, `${row.team} · ${row.project}`]))].sort((a, b) => a[1].localeCompare(b[1]));
    if (JSON.stringify(teams) !== teamsShown) {
      teamsShown = JSON.stringify(teams);
      const value = team.value;
      fill(team, [['', 'All teams'], ...teams]);
      team.value = teams.some(([id]) => id === value) ? value : '';
    }
    const groups = groupRows(rows, { sort: sort.value, team: team.value,
      engine: engine.value, attention: attention.checked, query: search.value });
    status.textContent = statusText(rows, groups);

    const focused = [...keys].find(([node]) => node === doc.activeElement)?.[1];
    keys.clear();
    const items = (shown) => shown.map((row) => {
      const node = listRow(row);
      keys.set(node, row.key);
      const item = element('li');
      item.append(node);
      return item;
    });
    running.replaceChildren(...items(groups.running));
    withWork.replaceChildren(...items(groups.stoppedWithWork));
    rest.replaceChildren(...items(other.checked ? groups.stopped : []));
    withWorkSummary.textContent = `Stopped with open work (${groups.stoppedWithWork.length})`;
    withWorkGroup.hidden = !groups.stoppedWithWork.length;
    jump.textContent = `Stopped with open work: ${groups.stoppedWithWork.length}. Show them`;
    jump.hidden = !groups.stoppedWithWork.length;
    otherText.textContent = `Show other stopped agents (${groups.stopped.length})`;
    restGroup.hidden = !other.checked || !groups.stopped.length;
    empty.hidden = !rows.length || groups.running.length > 0;
    if (focused) [...keys].find(([, key]) => key === focused)?.[0].focus();
    showDetail(rows.find((row) => row.key === chosen));
  }

  return {
    button,
    dialog,
    setSnapshot(value) { snapshot = value; receivedAt = Date.now(); render(); },
    setConnection(value) { connection = value; render(); },
  };
}
