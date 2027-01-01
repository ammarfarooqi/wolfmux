// The Theme button, its picker and the editor for an own theme. Everything that is shown
// is set as text. A theme from a file goes through parseTheme before anything uses it.
import {
  BASES, BASE_LABELS, COLOR_LABELS, MAX_FILE_BYTES, SCENERY_LABELS, contrastProblems,
  defaultTheme, effectiveColors, exportTheme, parseTheme, saveSaved, serialTheme,
} from './custom.mjs';

const BASE_NOTES = {
  archipelago: 'Islands on the sea, with figures.',
  islands: 'Islands in the sky.',
  placeholder: 'Plain blocks.',
  minimal: 'No scenery: teams, work and context. The lightest on a slow Mac.',
};

export function createPicker({ window, choice, accessKey, teamNames, hasUnsentText, sounds }) {
  const document = window.document;
  const app = window.webkit?.messageHandlers?.mapTheme;
  let custom = choice.custom;
  let draft = null;

  function element(tag, className, value) {
    const node = document.createElement(tag);
    if (className) node.className = className;
    if (value != null) node.textContent = value;
    return node;
  }

  function button(label, activate, className = 'theme-button') {
    const node = element('button', className, label);
    node.type = 'button';
    node.addEventListener('click', activate);
    return node;
  }

  function field(label, control) {
    const node = element('label', 'theme-field');
    node.append(element('span', '', label), control);
    return node;
  }

  function select(options, value, change) {
    const node = element('select');
    for (const [key, label] of options) {
      const option = element('option', '', label);
      option.value = key;
      node.append(option);
    }
    node.value = value;
    node.addEventListener('change', () => change(node.value));
    return node;
  }

  /** A small drawing of a theme. The team, work and numbers in it are made up and labelled so. */
  function preview(theme) {
    const colors = effectiveColors(theme);
    const node = element('div', 'theme-preview');
    node.dataset.base = theme.base;
    node.setAttribute('aria-hidden', 'true');
    for (const [key, color] of Object.entries(colors)) node.style.setProperty('--p-' + key, color);
    const scenery = theme.base === 'archipelago' ? theme.scenery : 0;
    for (let index = 0; index < scenery * 4; index += 1) {
      const dot = element('span', 'theme-dot');
      dot.style.setProperty('--at', index);
      node.append(dot);
    }
    if (theme.motion && theme.base !== 'minimal') node.append(element('span', 'theme-wave'));
    const team = element('div', 'theme-card');
    const name = Object.values(theme.names)[0] ?? 'Sample team';
    team.append(
      element('strong', '', name),
      element('span', 'theme-sample-muted', 'Sample work · Context 40%'),
      element('span', 'theme-sample-accent', '» Working'),
      element('span', 'theme-sample-warn', '? Waits'),
      element('span', 'theme-sample-danger', '! Blocked'),
    );
    node.append(team);
    return node;
  }

  const open = button('Theme', () => {
    draft = null;
    showPicker();
    dialog.showModal();
  }, 'theme-open');
  open.setAttribute('aria-haspopup', 'dialog');

  const dialog = element('dialog', 'theme-dialog');
  dialog.setAttribute('aria-label', 'Theme');
  // The page's own shortcuts must not act on what is typed here.
  dialog.addEventListener('keydown', (event) => event.stopPropagation());
  const status = element('p', 'theme-status');
  status.setAttribute('role', 'status');
  const say = (text) => { status.textContent = text; };
  const body = element('div', 'theme-body');
  const question = element('div', 'theme-actions');
  dialog.append(body, status, question);
  const wrap = element('div', 'theme-entry');
  wrap.append(open, dialog);
  if (choice.broken) wrap.append(element('p', 'theme-broken', 'Saved theme unreadable: default in use.'));

  /** The tab usually keeps the key over a reload. Where it cannot, the address carries it across. */
  function keyIsKept() {
    try {
      return window.sessionStorage.getItem('wolfmux-map-key') === accessKey;
    } catch {
      return false;
    }
  }

  function askBeforeLosing(current, next) {
    say('You have typed text that is not sent. Changing the theme loads the page again and loses it.');
    const keep = button('Keep my text', () => {
      question.replaceChildren();
      say('Theme not changed.');
    });
    question.replaceChildren(keep, button('Change theme and lose the text', () => use(current, next, true)));
    keep.focus?.();
  }

  /** Both scenes and panels are built once, so a theme takes effect by loading the page again. */
  async function use(current, next = custom, lose = false) {
    question.replaceChildren();
    if (!lose && hasUnsentText?.()) {
      askBeforeLosing(current, next);
      return;
    }
    const saved = saveSaved(choice.store, { choice: current, custom: next });
    if (!saved || (await choice.store.saved) === false) {
      say('This page cannot save the choice. Export your theme to keep it.');
      return;
    }
    // Text may have been typed while the choice was being saved.
    if (!lose && hasUnsentText?.()) {
      askBeforeLosing(current, next);
      return;
    }
    const address = new URL(window.location.href);
    address.searchParams.delete('theme');
    address.hash = accessKey && !keyIsKept() ? new URLSearchParams({ key: accessKey }).toString() : '';
    window.history.replaceState(null, '', address.href);
    window.location.reload();
  }

  function choiceCard(key, theme, label, note) {
    const card = element('li', 'theme-choice');
    const current = choice.current === key;
    const pick = button(current ? 'In use ✓' : 'Use', () => use(key));
    pick.setAttribute('aria-label', (current ? 'In use: ' : 'Use ') + label);
    pick.setAttribute('aria-pressed', String(current));
    card.append(preview(theme), element('h3', '', label), element('p', '', note), pick);
    return card;
  }

  function soundSettings() {
    const settings = element('div', 'theme-sounds');
    const enabled = element('input');
    enabled.type = 'checkbox';
    enabled.checked = sounds.enabled;
    enabled.addEventListener('change', () => sounds.setEnabled(enabled.checked));
    const label = element('label');
    label.append(enabled, element('span', '', 'Character sounds'));
    const credits = element('details');
    const list = element('ul');
    for (const [character, authors] of Object.entries(sounds.credits)) {
      if (!authors) continue;
      const name = character[0].toUpperCase() + character.slice(1);
      const item = element('li');
      item.append(element('strong', '', name), ' · ' + authors);
      list.append(item);
    }
    credits.append(element('summary', '', 'Sound credits'), list);
    settings.append(label, credits);
    return settings;
  }

  function showPicker() {
    say(choice.broken ? 'The saved theme could not be read, so the default one is used.' : '');
    const list = element('ul', 'theme-choices');
    for (const base of BASES) {
      list.append(choiceCard(base, defaultTheme(base), BASE_LABELS[base], BASE_NOTES[base]));
    }
    if (custom) {
      list.append(choiceCard('custom', custom, custom.name, 'Your own, based on ' + BASE_LABELS[custom.base] + '.'));
    }
    const actions = element('div', 'theme-actions');
    actions.append(
      button(custom ? 'Edit my theme' : 'Create your own', () => {
        const base = choice.base;
        draft = structuredClone(custom ?? defaultTheme(base));
        showEditor();
      }),
      button('Import from file', readFile),
      button('Close', () => dialog.close()),
    );
    body.replaceChildren(element('h2', '', 'Theme'), list, ...(sounds ? [soundSettings()] : []), actions);
  }

  async function chooseText() {
    if (app) return app.postMessage({ do: 'import' });
    return new Promise((resolve) => {
      const input = element('input');
      input.type = 'file';
      input.accept = '.json,application/json';
      input.addEventListener('change', async () => {
        const file = input.files?.[0];
        // A file too large to be a theme is not read at all.
        resolve(file ? (file.size > MAX_FILE_BYTES ? ' '.repeat(MAX_FILE_BYTES + 1) : await file.text()) : null);
      });
      input.click();
    });
  }

  async function readFile() {
    let text;
    try {
      text = await chooseText();
    } catch {
      say('The file could not be read.');
      return;
    }
    if (typeof text !== 'string') return;
    const { theme, error } = parseTheme(text);
    if (error) {
      say('Not imported. ' + error);
      return;
    }
    // Files carry no area names: those set here stay.
    draft = { ...theme, names: Object.keys(theme.names).length ? theme.names : { ...(draft ?? custom)?.names } };
    showEditor();
    say('Imported. Check it, then choose Save and use.');
  }

  async function writeFile() {
    const { theme, error } = parseTheme(serialTheme(draft));
    if (error) {
      say('Not exported. ' + error);
      return;
    }
    const text = exportTheme(theme);
    if (app) {
      const answer = await app.postMessage({ do: 'export', text });
      say(answer === 'saved' ? 'Theme file saved.' : 'No file was saved.');
      return;
    }
    const address = window.URL.createObjectURL(new window.Blob([text], { type: 'application/json' }));
    const link = element('a');
    link.href = address;
    link.download = 'wolfmux-theme.json';
    dialog.append(link);
    link.click();
    link.remove();
    window.setTimeout(() => window.URL.revokeObjectURL(address), 1000);
    say('Theme file sent to your downloads.');
  }

  function showEditor() {
    say('');
    const form = element('form', 'theme-form');
    const live = element('div', 'theme-live');
    const warnings = element('ul', 'theme-warnings');
    warnings.setAttribute('aria-live', 'polite');

    function refresh() {
      live.replaceChildren(preview(draft), element('p', '', 'Preview with sample data'));
      const problems = contrastProblems(draft);
      warnings.replaceChildren(...(problems.length ? problems : ['Contrast is good.'])
        .map((line) => element('li', '', (problems.length ? '⚠ ' : '✓ ') + line)));
    }

    const name = element('input');
    name.value = draft.name;
    name.maxLength = 40;
    name.addEventListener('input', () => { draft.name = name.value; });

    const base = select(BASES.map((key) => [key, BASE_LABELS[key]]), draft.base, (value) => {
      draft = { ...draft, base: value, colors: {} };
      showEditor();
    });

    const colors = element('fieldset', 'theme-colors');
    colors.append(element('legend', '', 'Colours'));
    const shown = effectiveColors(draft);
    const usual = effectiveColors(defaultTheme(draft.base));
    for (const [key, label] of Object.entries(COLOR_LABELS)) {
      const input = element('input');
      input.type = 'color';
      input.value = shown[key];
      input.addEventListener('input', () => {
        const color = input.value.toLowerCase();
        if (color === usual[key]) delete draft.colors[key];
        else draft.colors[key] = color;
        refresh();
      });
      colors.append(field(label, input));
    }

    const scenery = select(SCENERY_LABELS.map((label, index) => [String(index), label]), String(draft.scenery),
      (value) => { draft.scenery = Number(value); refresh(); });
    scenery.disabled = draft.base !== 'archipelago';

    const motion = element('input');
    motion.type = 'checkbox';
    motion.checked = draft.motion;
    motion.addEventListener('change', () => { draft.motion = motion.checked; refresh(); });

    const areas = element('details', 'theme-areas');
    areas.append(element('summary', '', 'Names of areas on the map'));
    const teams = [...new Set([...teamNames(), ...Object.keys(draft.names)])];
    for (const team of teams) {
      const input = element('input');
      input.value = Object.hasOwn(draft.names, team) ? draft.names[team] : '';
      input.placeholder = team;
      input.maxLength = 40;
      input.addEventListener('input', () => {
        if (input.value.trim()) draft.names = { ...draft.names, [team]: input.value };
        else delete draft.names[team];
        refresh();
      });
      areas.append(field(team, input));
    }
    if (!teams.length) areas.append(element('p', '', 'No teams are shown yet.'));
    areas.append(element('p', 'theme-hint', (draft.base === 'minimal'
      ? 'Minimal shows these names on its cards.' : 'Lists and messages keep the real names.') +
      ' Names stay on this Mac: an exported file does not hold them.'));

    const actions = element('div', 'theme-actions');
    actions.append(
      button('Save and use', () => {
        const { theme, error } = parseTheme(serialTheme(draft));
        if (error) {
          say('Not saved. ' + error);
          return;
        }
        use('custom', theme);
      }, 'theme-button theme-main'),
      button('Reset', () => {
        draft = defaultTheme(draft.base);
        showEditor();
        say('Back to the ' + BASE_LABELS[draft.base] + ' defaults. Not saved yet.');
      }),
      button('Export to file', writeFile),
      button('Import from file', readFile),
      button('Back', showPicker),
    );

    form.addEventListener('submit', (event) => event.preventDefault());
    form.append(
      field('Name of the theme', name), field('Based on', base), colors,
      field(draft.base === 'archipelago' ? 'Scenery' : 'Scenery (Archipelago only)', scenery),
      field('Motion', motion), areas,
    );
    const columns = element('div', 'theme-columns');
    const side = element('div', 'theme-side');
    side.append(live, warnings);
    columns.append(form, side);
    refresh();
    const heading = element('h2', '', 'Your theme');
    heading.tabIndex = -1;
    body.replaceChildren(heading, columns, actions);
    heading.focus?.();
  }

  return { element: wrap, button: open, dialog };
}
