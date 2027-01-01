// "New team": project, name, job, model. The page only asks. The app shows the whole text, and the finger there
// founds the team. The team comes onto the Map from the snapshot, when its lead runs, never from here.
import { openSheet } from './sheet.js';

const NAME = /^[a-z0-9]([a-z0-9-]{0,48}[a-z0-9])?$/;
const JOB_LIMIT = 4000;

const WORDS = {
  done: (name) => `${name} has started. Its lead is running.`,
  running: (name) => `${name} is still being started. It comes onto the Map when its lead runs.`,
  unknown: () => 'What came of it is not known. Look for the team on the Map before you try again.',
};
const TROUBLE = {
  partly: 'the team is half made. The Wolfmux window says what is left.',
  failed: 'the lead did not start, and no team is left. The Wolfmux window says why.',
  refused: 'Wolfmux refused it and changed nothing. The Wolfmux window says why.',
  busy: 'another Touch ID window is open. Finish that one first.',
  off: 'this works only in the Mac app with Touch ID set up.',
};

// What is wrong with the entries, by field. teamctl checks all of it again.
export function wrongEntries({ project, name, purpose }, taken = []) {
  const wrong = {};
  if (!NAME.test(name)) wrong.name = 'Use 1 to 50 small letters or digits. Hyphens go inside the name.';
  else if (name === 'cto') wrong.name = 'This name belongs to the CTO team.';
  else if (taken.includes(name)) wrong.name = 'This project already has a team with this name, running or stopped.';
  if (!purpose) wrong.purpose = 'Write one sentence about the team’s job.';
  else if ([...purpose].length > JOB_LIMIT) wrong.purpose = `Use at most ${JOB_LIMIT} characters.`;
  if (project === '') wrong.project = 'Choose a project.';
  return wrong;
}

// requestOptions(signal) -> {projects, models, default}; act -> one word; teamNames(projectId) -> names on the Map
export function openNewTeam({ requestOptions, act, teamNames = () => [], project = '', document: doc = globalThis.document }) {
  const make = (tag, className, text) => {
    const node = doc.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  };
  const loading = new AbortController();
  const body = make('div', 'wm-team-form');
  const status = make('p', 'wm-team-status');
  status.setAttribute('role', 'status');
  const fields = {};
  let options = null;
  let asking = false;
  const sheet = openSheet({ title: 'New team', body, document: doc, onClose: () => loading.abort() });
  const cancel = { label: 'Cancel', onClick: () => sheet.close() };

  function field(key, label, control, help = '') {
    const box = make('div', 'wm-field');
    const title = make('label', '', label);
    control.id = `wm-team-${key}`;
    title.setAttribute('for', control.id);
    const hint = make('p', 'wm-hint', help);
    hint.id = `${control.id}-hint`;
    control.setAttribute('aria-describedby', hint.id);
    box.append(title, control, hint);
    fields[key] = { control, hint, help };
    // A corrected entry loses its mark at once; the next press looks again.
    for (const type of ['input', 'change']) control.addEventListener(type, () => show(key, ''));
    return box;
  }

  function choice(rows, chosen) {
    const select = make('select');
    for (const [value, text] of rows) {
      const option = make('option', '', text);
      option.value = value;
      select.append(option);
    }
    select.value = chosen;
    return select;
  }

  function form() {
    const { projects, models } = options;
    const rows = projects.map(({ id, name }) => [id, name]);
    const known = projects.some(({ id }) => id === project) ? project : projects.length === 1 ? projects[0].id : '';
    if (projects.length && !known) rows.unshift(['', 'Choose a project']);
    const name = make('input');
    Object.assign(name, { type: 'text', autocomplete: 'off', spellcheck: false, placeholder: 'garden' });
    name.setAttribute('autocapitalize', 'none');
    const purpose = make('textarea');
    purpose.placeholder = 'Check every link in the field guide.';
    const preset = models.find(({ key }) => key === options.default);
    const modelRows = models.map(({ key, name: text }) => [key, text + (key === options.default ? ' · Default' : '')]);
    if (!preset) modelRows.unshift(['', 'The default of Wolfmux']);
    body.replaceChildren(
      ...(projects.length ? [field('project', 'Project', choice(rows, known))] :
        [make('p', '', 'Wolfmux knows no project yet. The Mac app asks for the project’s folder next.')]),
      field('name', 'Team name', name, 'Up to 50 small letters, digits or hyphens.'),
      field('purpose', 'Job', purpose, 'What should this team do? One sentence is enough. Its lead reads it first.'),
      field('model', 'Lead model', choice(modelRows, preset ? preset.key : '')),
      status,
    );
    sheet.setActions([cancel, { label: 'Start team', primary: true, onClick: send }]);
    (fields.project && !known ? fields.project : fields.name).control.focus();
  }

  function show(key, text) {
    const { control, hint, help } = fields[key];
    hint.textContent = text || help;
    hint.className = text ? 'wm-hint wm-wrong' : 'wm-hint';
    control.setAttribute('aria-invalid', String(Boolean(text)));
  }

  function mark(wrong) {
    for (const key of Object.keys(fields)) show(key, wrong[key] ?? '');
    const first = Object.keys(fields).find((key) => wrong[key]);
    if (first) fields[first].control.focus();
    return !first;
  }

  async function send() {
    if (asking) return;
    // null: no project is known, and the app asks for a folder. The page never names one.
    const wish = {
      project: fields.project ? fields.project.control.value : null, name: fields.name.control.value.trim(),
      purpose: fields.purpose.control.value.trim(), model: fields.model.control.value,
    };
    if (!mark(wrongEntries(wish, teamNames(wish.project)))) return;
    asking = true;
    sheet.setError('');
    sheet.setBusy(true);
    status.textContent = 'Look at the Wolfmux window: it shows what starts and asks for your finger.';
    let word;
    try {
      word = await act({ act: 'team-found', project: wish.project, team: wish.name, wish: { purpose: wish.purpose, model: wish.model } });
    } catch {
      word = 'unknown';
    }
    asking = false;
    sheet.setBusy(false);
    status.textContent = WORDS[word]?.(wish.name) ?? '';
    sheet.setError(word === 'cancelled' || WORDS[word] ? '' : TROUBLE[word] ?? TROUBLE.refused);
    // After these, pressing "Start team" again would ask for what may be there already.
    if (WORDS[word] || word === 'partly') sheet.setActions([{ label: 'Done', primary: true, onClick: () => sheet.close() }]);
  }

  async function load() {
    body.replaceChildren(status);
    status.textContent = 'Reading projects and models…';
    sheet.setError('');
    sheet.setActions([cancel]);
    try {
      const said = await requestOptions(loading.signal);
      if (!Array.isArray(said?.projects) || !Array.isArray(said.models)) throw new Error('Invalid answer');
      if (loading.signal.aborted) return;
      options = said;
    } catch {
      if (loading.signal.aborted) return;
      status.textContent = '';
      sheet.setError('the projects and models could not be read.');
      sheet.setActions([cancel, { label: 'Try again', primary: true, onClick: load }]);
      return;
    }
    status.textContent = '';
    form();
  }
  return load();
}
