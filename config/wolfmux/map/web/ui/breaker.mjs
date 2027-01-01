const signals = {
  repeat_command: 'Command repeats',
  repeat_error: 'Error repeats',
  errors: 'Tool errors',
  tokens: 'New tokens',
  cache_tokens: 'Cache reads',
};

const number = new Intl.NumberFormat();

function node(tag, className, text) {
  const element = document.createElement(tag);
  if (className) element.className = className;
  if (text !== undefined) element.textContent = text;
  return element;
}

function ago(at, now) {
  if (!Number.isFinite(at)) return 'Reading not known';
  const seconds = Math.max(0, Math.floor(now - at));
  if (seconds < 60) return `${seconds}s ago`;
  if (seconds < 3600) return `${Math.floor(seconds / 60)}m ago`;
  if (seconds < 86400) return `${Math.floor(seconds / 3600)}h ago`;
  return `${Math.floor(seconds / 86400)}d ago`;
}

function option(value, label) {
  const element = node('option', '', label);
  element.value = value;
  return element;
}

function teamOf(agent) {
  return agent.slice(0, agent.lastIndexOf('/'));
}

function nameOf(id) {
  return id.split('/').at(-1);
}

function agentRow(agent, now, reset) {
  const card = node('article', 'wm-breaker-agent');
  const header = node('header', 'wm-breaker-agent-heading');
  const state = agent.state === 'stopped' ? ' · Stopped' : agent.state == null ? ' · State not known' : '';
  header.append(node('h3', '', nameOf(agent.agent)),
    node('span', 'wm-breaker-muted', `${nameOf(teamOf(agent.agent))}${state} · ${ago(agent.observed_at, now)}`));
  if (agent.partial) header.append(node('span', 'wm-breaker-muted', 'Partly known'));
  card.append(header);
  const metrics = node('dl', 'wm-breaker-metrics');
  for (const [key, label] of Object.entries(signals)) {
    const value = agent[key];
    const cell = node('div');
    cell.append(node('dt', '', label), node('dd', '', value == null ? 'Not known' : number.format(value)));
    if (key === 'tokens' && value != null) cell.append(node('span', 'wm-breaker-muted', ago(agent.tokens_at, now)));
    metrics.append(cell);
  }
  card.append(metrics);
  if (agent.tokens == null && agent.total_tokens != null) {
    card.append(node('p', 'wm-breaker-muted', `Reported total ${number.format(agent.total_tokens)} · ${ago(agent.tokens_at, now)}`));
  }
  if (agent.findings?.length) {
    const list = node('ul', 'wm-breaker-findings');
    for (const finding of agent.findings) {
      const reason = `${signals[finding.signal]} ${number.format(finding.count)} · limit ${number.format(finding.limit)} · ${ago(finding.observed_at, now)}`;
      const item = node('li', '', `${finding.stage_label ?? 'Threshold met'} · ${reason}`);
      if (reset && finding.id) {
        const button = node('button', 'wm-breaker-reset', 'Reset');
        button.type = 'button';
        button.dataset.incident = finding.id;
        button.setAttribute('aria-label', `Reset ${signals[finding.signal].toLowerCase()} warning for ${nameOf(agent.agent)}`);
        button.addEventListener('click', async () => {
          button.disabled = true;
          try { await reset(agent.agent, finding.id); } finally { button.disabled = false; }
        });
        item.append(button);
      }
      list.append(item);
    }
    card.append(list);
  }
  return card;
}

export function createBreakerView(host, read, mountButton) {
  const css = node('link');
  css.rel = 'stylesheet';
  css.href = new URL('./breaker.css', import.meta.url).href;
  document.head.append(css);

  const dialog = node('dialog', 'wm-breaker-dialog');
  dialog.setAttribute('aria-labelledby', 'wm-breaker-title');
  const open = node('button', 'wm-breaker-open', 'Token warnings');
  open.type = 'button';
  open.setAttribute('aria-haspopup', 'dialog');
  const buttonText = node('span', 'wm-breaker-button-label', 'Token warnings');
  const shortText = node('span', 'wm-breaker-button-short', 'Limits');
  open.replaceChildren(buttonText, shortText);
  open.setAttribute('aria-label', 'Token warnings');
  const header = node('header', 'wm-breaker-heading');
  const title = node('h2', '', 'Token warnings');
  title.id = 'wm-breaker-title';
  const close = node('button', 'wm-breaker-close', 'Close');
  close.type = 'button';
  close.autofocus = true;
  header.append(title, close);

  const toolbar = node('div', 'wm-breaker-toolbar');
  const select = node('select');
  select.setAttribute('aria-label', 'Team');
  const showStopped = node('input');
  showStopped.type = 'checkbox';
  const stoppedLabel = node('label', 'wm-breaker-stopped');
  stoppedLabel.append(showStopped, 'Show stopped');
  const settings = node('button', '', 'Settings');
  settings.type = 'button';
  settings.setAttribute('aria-expanded', 'false');
  const settingPanel = node('section', 'wm-breaker-settings');
  settingPanel.hidden = true;
  settingPanel.id = 'wm-breaker-settings';
  settings.setAttribute('aria-controls', settingPanel.id);
  settingPanel.append(node('h3', '', 'Limits and actions'));
  const scope = node('select');
  const scopeLabel = node('label', '', 'Scope');
  scopeLabel.append(scope);
  const limit = node('input');
  limit.type = 'number';
  limit.min = '0';
  limit.readOnly = true;
  const limitLabel = node('label');
  const limitTitle = node('span', '', 'New token limit');
  limitLabel.append(limitTitle, limit);
  const leadWarnings = node('p');
  settingPanel.append(scopeLabel, limitLabel, leadWarnings,
    node('p', 'wm-breaker-muted', 'Change limits and lead warnings in Wolfmux Settings with Touch ID.'));

  const status = node('p', 'wm-breaker-summary');
  const coverage = node('p', 'wm-breaker-muted wm-breaker-coverage');
  const brief = node('p', 'wm-breaker-muted', 'Checks for repeated command results in 3 minutes, repeated errors in 10 minutes, and high token use over a session.');
  const tokenNote = node('p', 'wm-breaker-muted wm-breaker-token-note',
    'New tokens count fresh input and output in a session. Cache reads count input read again.');
  const list = node('div', 'wm-breaker-list');
  toolbar.append(select, stoppedLabel, settings);
  dialog.append(header, brief, toolbar, settingPanel, status, coverage, tokenNote, list);
  if (mountButton) mountButton(open);
  else (host.querySelector('.bay-header, .wm-header') ?? host).append(open);
  host.append(dialog);
  let view;
  let teams = '';
  let scopes = '';
  let signed;
  let reader;
  let nextRead;
  const inFlight = new Set();

  async function reset(agent, incident) {
    if (inFlight.has(incident)) return;
    const [project, team, role] = agent.split('/');
    inFlight.add(incident);
    try {
      await signed.act({ act: 'breaker-reset', project, team, wish: { role, incident } });
    } finally {
      inFlight.delete(incident);
    }
  }

  function updateSettings() {
    const options = view?.settings?.[scope.value] ?? {};
    limitTitle.textContent = options.inherited ? 'New token limit (team default)' : 'New token limit';
    limit.value = options.tokens || '';
    limit.placeholder = 'Off';
    leadWarnings.textContent = `Lead warnings ${options.enabled ? 'on' : 'off'}`;
  }

  function update() {
    const agents = view?.agents ?? [];
    const teamNames = [...new Set(agents.map(({ agent }) => teamOf(agent)))];
    const teamKey = JSON.stringify(teamNames);
    if (teamKey !== teams) {
      const selected = select.value;
      select.replaceChildren(option('', 'All teams'), ...teamNames.map((team) => option(team, nameOf(team))));
      select.value = teamNames.includes(selected) ? selected : '';
      teams = teamKey;
    }
    const scopeNames = [...teamNames, ...agents.map(({ agent }) => agent)];
    const scopeKey = JSON.stringify(scopeNames);
    if (scopeKey !== scopes) {
      const selected = scope.value;
      scope.replaceChildren(...scopeNames.map((id) => option(id, teamNames.includes(id)
        ? nameOf(id) : `${nameOf(teamOf(id))} / ${nameOf(id)}`)));
      scope.value = scopeNames.includes(selected) ? selected : scopeNames[0] ?? '';
      scopes = scopeKey;
    }
    updateSettings();
    const selected = agents.filter(({ agent, state }) => (!select.value || teamOf(agent) === select.value)
      && (showStopped.checked || state === 'running'));
    const flagged = selected.filter(({ findings }) => findings?.length).length;
    status.textContent = !view ? 'Waiting for a reading.' : !selected.length ? 'No agents in this view.'
      : flagged ? `${flagged} of ${selected.length} agents flagged` : 'No agents flagged.';
    const sampled = agents.filter((agent) => [...Object.keys(signals), 'total_tokens']
      .some((key) => Number.isFinite(agent[key]))).length;
    coverage.textContent = agents.length && sampled !== agents.length ? `Readings for ${sampled} of ${agents.length} registered agents.` : '';
    tokenNote.hidden = !selected.length;
    const now = Date.now() / 1000;
    const ordered = [...selected].sort((left, right) => Number(Boolean(right.findings?.length)) - Number(Boolean(left.findings?.length))
      || (right.tokens ?? -1) - (left.tokens ?? -1));
    list.classList.toggle('wm-breaker-list-compact', !flagged);
    const focused = document.activeElement?.dataset.incident;
    const resetAction = signed?.canAct('breaker-reset') ? reset : null;
    list.replaceChildren(...ordered.map((agent) => agentRow(agent, now, resetAction)));
    if (focused) {
      (Array.from(list.querySelectorAll('button')).find((button) => button.dataset.incident === focused) ?? close).focus();
    }
  }

  select.addEventListener('change', update);
  showStopped.addEventListener('change', update);
  scope.addEventListener('change', updateSettings);
  settings.addEventListener('click', () => {
    settingPanel.hidden = !settingPanel.hidden;
    settings.setAttribute('aria-expanded', String(!settingPanel.hidden));
  });
  open.addEventListener('click', () => {
    update();
    dialog.showModal();
    startReading();
  });
  close.addEventListener('click', () => dialog.close());
  dialog.addEventListener('close', () => {
    stopReading();
    open.focus();
  });
  document.addEventListener('visibilitychange', () => {
    if (document.hidden) stopReading();
    else if (dialog.open) startReading();
  });

  function stopReading() {
    reader?.abort();
    reader = undefined;
    clearTimeout(nextRead);
  }

  function startReading() {
    if (!read || document.hidden || reader) return;
    reader = new AbortController();
    refresh(reader.signal);
  }

  async function refresh(signal) {
    try {
      const value = await read(signal);
      if (!signal.aborted && dialog.open) {
        view = value;
        update();
      }
    } catch {
      if (!signal.aborted && dialog.open) status.textContent = 'The latest reading is not known.';
    }
    if (!signal.aborted && dialog.open) nextRead = setTimeout(() => refresh(signal), 8000);
  }

  if (window.webkit?.messageHandlers?.mapAct) {
    import('./act.mjs').then((api) => {
      signed = api;
      if (dialog.open) update();
    }).catch(() => {});
  }

  return {
    setSnapshot(value) {
      view = value;
      if (dialog.open) update();
    },
  };
}
