const DAYS = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
export function describeRepeat({ days, time }) {
  const repeat = days.length === 7 ? 'Every day'
    : days.join() === '0,1,2,3,4' ? 'Weekdays' : days.map((day) => DAYS[day]).join(', ');
  return `${repeat} at ${time}`;
}

export function formatScheduleTime(at, timeZone, locale) {
  if (!Number.isSafeInteger(at)) return 'Time unavailable';
  try {
    const zone = timeZone ? { timeZone } : {};
    return new Intl.DateTimeFormat(locale, {
      ...zone, weekday: 'short', month: 'short', day: 'numeric',
      year: 'numeric', hour: 'numeric', minute: '2-digit', timeZoneName: 'short',
    }).format(at * 1000);
  } catch {
    return 'Time unavailable';
  }
}

export function nextRunLabel(item, now) {
  if (item.expired) return 'Expired';
  if (item.paused) return 'Paused';
  if (item.next_at == null) return 'Not known';
  const date = formatScheduleTime(item.next_at, item.zone);
  return item.next_at <= now ? `Due · ${date}` : date;
}

export function resultLabel(result, reason) {
  switch (result) {
    case 'unknown': return 'Started, outcome unknown';
    case 'missed': return 'Missed';
    case 'sent': return 'Message sent';
    case 'created': return 'Task created';
    case 'refused':
      switch (reason) {
        case 'approval': return 'Paused, approval unavailable';
        case 'receiver': return 'Paused, receiver changed';
        case 'risky': return 'Paused, needs approval at run time';
        case 'risk-check': return 'Paused, safety check unavailable';
        default: return 'Refused';
      }
    case 'failed': return 'Failed';
    case 'limited': return 'Skipped, run limit reached';
    case null: return 'Never run';
    default: return 'Outcome unavailable';
  }
}

export function createSchedulesView(load) {
  const make = (tag, text = '') => {
    const node = document.createElement(tag);
    node.textContent = text;
    return node;
  };
  const button = (text, action) => {
    const control = make('button', text);
    control.type = 'button';
    control.addEventListener('click', action);
    return control;
  };
  const open = button('Schedules', () => {
    dialog.showModal();
    refresh();
  });
  open.className = 'wm-surface wm-drawer-button';
  open.setAttribute('aria-haspopup', 'dialog');

  const dialog = make('dialog');
  dialog.className = 'wm-schedules';
  const title = make('h2', 'Schedules');
  title.id = 'wm-schedules-title';
  dialog.setAttribute('aria-labelledby', title.id);
  const header = make('header');
  const close = button('Close', () => dialog.close());
  close.autofocus = true;
  header.append(title, close);
  const status = make('p');
  status.className = 'wm-schedules-status';
  status.setAttribute('role', 'status');
  const list = make('ul');
  list.className = 'wm-schedules-rows';
  const toolbar = make('div');
  toolbar.className = 'wm-schedules-actions';
  const refreshButton = button('Refresh', () => refresh());
  toolbar.append(refreshButton);
  const availability = make('p', 'You can look at schedules here, not change them yet.');
  let loading;

  dialog.append(header, toolbar, availability,
    make('p', 'Schedules run only while Wolfmux is running on this Mac.'));
  dialog.append(status, list);
  dialog.addEventListener('close', () => {
    loading?.abort();
    loading = null;
    open.focus({ preventScroll: true });
  });

  function render(items, at) {
    list.replaceChildren(...items.map((item) => {
      const entry = make('li');
      const title = make('h3', item.title);
      const target = make('p', `${item.action === 'task' ? 'Task' : 'Message'} for ${item.project} / ${item.team} / ${item.role}`);
      const repeat = make('p', `${describeRepeat(item)} · ${item.zone}`);
      const details = make('dl');
      const result = resultLabel(item.last_result, item.last_reason);
      const last = item.last_at == null ? result : `${result} · ${formatScheduleTime(item.last_at, item.zone)}`;
      for (const [label, value] of [
        ['Next run', nextRunLabel(item, at)],
        ['Last result', last],
        ['Missed run', item.catch_up ? 'Run once' : 'Skip'],
        ['Ends', formatScheduleTime(item.expires_at, item.zone)],
      ]) {
        details.append(make('dt', label), make('dd', value));
      }
      entry.append(title, target, repeat, details);
      return entry;
    }));
  }

  async function refresh() {
    loading?.abort();
    const controller = new AbortController();
    loading = controller;
    if (list.contains(document.activeElement)) refreshButton.focus();
    list.replaceChildren();
    status.textContent = 'Loading schedules…';
    try {
      const { schedules, at } = await load(controller.signal);
      if (loading !== controller) return;
      render(schedules, at);
      status.textContent = schedules.length
        ? `Read ${formatScheduleTime(at)}` : 'No schedules yet.';
    } catch {
      if (loading === controller) status.textContent = 'Could not read schedules.';
    } finally {
      if (loading === controller) loading = null;
    }
  }

  return { button: open, dialog };
}
