const preferenceKey = 'wolfmux-map-detail';

export function displayPolicy(choice, status) {
  return {
    mode: choice === 'light' ? 'light' : 'full',
    powerSaving: choice === 'auto' && (status?.on_battery === true || status?.busy === true),
  };
}

export function createDisplayMode(apply, doc = document) {
  const element = doc.createElement('div');
  element.className = 'bay-render-mode';
  const picker = doc.createElement('details');
  const note = doc.createElement('span');
  note.className = 'bay-render-note';
  note.setAttribute('role', 'status');
  note.hidden = true;
  element.append(picker, note);
  const summary = doc.createElement('summary');
  summary.className = 'bay-card';
  const menu = doc.createElement('div');
  menu.className = 'bay-render-menu bay-card';
  menu.setAttribute('role', 'group');
  menu.setAttribute('aria-label', 'Map detail');
  const status = doc.createElement('p');
  status.setAttribute('role', 'status');
  menu.append(status);
  picker.append(summary, menu);

  let choice = 'auto';
  try {
    const stored = doc.defaultView.localStorage.getItem(preferenceKey);
    if (stored === 'light' || stored === 'full') choice = stored;
  } catch {
    // The switch remains usable in a browser that blocks storage.
  }
  let machine;
  let requested;
  let appliedMode;
  let loadError = '';
  let overviewNote = '';
  let version = 0;
  const controls = new Map();

  function showAppliedMode() {
    const label = appliedMode === 'light' ? 'Light' : appliedMode === 'full' ? 'Full' : 'Map detail';
    summary.textContent = label;
    summary.setAttribute('aria-label', {
      light: 'Map detail: Light, your choice', full: 'Map detail: Full',
    }[appliedMode] ?? label);
    status.textContent = appliedMode === 'light' ? 'Light: your choice' : label;
  }

  function showNote() {
    note.textContent = loadError || overviewNote;
    note.hidden = !note.textContent;
  }

  function show() {
    const policy = displayPolicy(choice, machine);
    for (const [value, button] of controls) button.setAttribute('aria-pressed', String(value === choice));
    if (requested?.mode === policy.mode && requested.powerSaving === policy.powerSaving) return;
    requested = policy;
    const requestVersion = ++version;
    Promise.resolve().then(() => apply(policy.mode, { powerSaving: policy.powerSaving })).then(
      () => {
        if (version !== requestVersion) return;
        appliedMode = policy.mode;
        loadError = '';
        showAppliedMode();
        showNote();
      },
      () => {
        if (version !== requestVersion) return;
        loadError = (policy.mode === 'light' ? 'Light' : 'Full') + ' could not load.';
        showNote();
      },
    );
  }

  for (const [value, title] of [['auto', 'Automatic'], ['full', 'Full'], ['light', 'Light']]) {
    const button = doc.createElement('button');
    button.type = 'button';
    button.textContent = title;
    button.addEventListener('click', () => {
      picker.open = false;
      summary.focus();
      if (value === choice && !loadError) return;
      choice = value;
      requested = undefined;
      try {
        if (choice === 'auto') doc.defaultView.localStorage.removeItem(preferenceKey);
        else doc.defaultView.localStorage.setItem(preferenceKey, choice);
      } catch {
        // Keep the explicit preference for this page.
      }
      show();
    });
    controls.set(value, button);
    menu.append(button);
  }
  picker.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape' || !picker.open) return;
    event.stopPropagation();
    event.preventDefault();
    picker.open = false;
    summary.focus();
  });
  showAppliedMode();
  show();

  return {
    element,
    setOverviewDetail(detail) {
      overviewNote = {
        loading: 'Loading detailed figures…',
        priority: 'Full: detail prioritizes leads and active figures',
        partial: 'Some detailed figures are unavailable',
        unavailable: 'Detailed figures are unavailable',
      }[detail] ?? '';
      showNote();
    },
    setMachineStatus(value) {
      machine = value;
      if (choice === 'auto') show();
    },
  };
}
