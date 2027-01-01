// "Add agent": the form in the shared sheet. It only reads; starting is the Mac app's signed
// act "agent-hire" (ui/act.mjs). Without that there is no button, only the terminal command.
import { openSheet } from './sheet.js';

const ACT = 'agent-hire';
const LIMIT = 4000;
const ROLE = /^[a-z0-9](?:[a-z0-9-]{0,30}[a-z0-9])?$/;
const WORDS = {
  done: 'Done: the agent is running. The map shows it.',
  partly: 'Done only partly: the app’s sheet says what is missing.',
  failed: 'Failed: no agent was started. The app’s sheet says why.',
  refused: 'teamctl refused it. The app’s sheet says why.',
  cancelled: 'Nothing was started.',
  busy: 'Another sheet is open in the app. Nothing was started.',
  off: 'Adding agents from the Map is not switched on. Nothing was started.',
  running: 'Still running: the app shows the result. It is not started again.',
  unknown: 'The result is not known. The app shows what it can; nothing is sent again.',
};

const loadActor = () => import('./act.mjs').catch(() => null);

export function roleProblem(role, taken) {
  if (!ROLE.test(role)) return 'A role uses small letters, digits and hyphens, at most 32.';
  if (role === 'lead') return 'That role name is reserved.';
  if (taken.includes(role)) return `${role} is already on record in this team, running or stopped.`;
  return '';
}

const quoted = (value) => `'${value.replaceAll("'", "'\\''")}'`;

export function terminalCommand(team, role, model, about) {
  const known = ROLE.test(role) ? role : 'ROLE';
  return `teamctl --team ${quoted(team)} spawn ${known} ${quoted(model || 'MODEL')}${about ? ` --about ${quoted(about)}` : ''}`;
}

export function createHireView({ request, actor = loadActor, watch, doc = globalThis.document }) {
  const element = (tag, className, text) => {
    const node = doc.createElement(tag);
    if (className) node.className = className;
    if (text !== undefined) node.textContent = text;
    return node;
  };
  let serial = 0;
  const field = (name, label, control, hint) => {
    const box = element('div', 'wm-field');
    const title = element('label', '', label);
    control.id = `wm-hire-${name}-${++serial}`;
    control.setAttribute('data-field', name);
    title.htmlFor = control.id;
    box.append(title, control);
    if (hint) {
      hint.id = `${control.id}-hint`;
      control.setAttribute('aria-describedby', hint.id);
      box.append(hint);
    }
    return box;
  };
  const input = (maxLength) => {
    const node = element('input');
    node.maxLength = maxLength;
    node.autocomplete = 'off';
    return node;
  };
  const option = (value, label) => {
    const node = element('option', '', label);
    node.value = value;
    return node;
  };

  function form(sheet, data, project, team, act) {
    const templates = data.templates;
    const role = input(32);
    const about = input(120);
    const template = element('select');
    template.append(...templates.map((t) => option(t.kind, t.label)));
    const model = element('select');
    model.append(option('', 'Choose a model'), ...data.models.map((m) => option(m.key, m.label)));
    const briefing = element('textarea');
    briefing.maxLength = LIMIT;
    const hasTask = element('input');
    hasTask.type = 'checkbox';
    const taskTitle = input(200);
    const taskText = element('textarea');
    taskText.maxLength = LIMIT;

    const roleHint = element('p', 'wm-hint', 'Small letters, digits and hyphens.');
    const modelHint = element('p', 'wm-hint');
    const briefingHint = element('p', 'wm-hint');
    const command = element('code', 'wm-hire-command');
    const status = element('p', 'wm-hire-status');
    status.setAttribute('role', 'status');

    const chosen = () => templates.find((t) => t.kind === template.value);
    const route = () => data.routes.find((r) => r.class === chosen()?.class);
    let ownModel = false;
    let filled = '';
    const explain = () => {
      const usual = route();
      modelHint.textContent = model.value && model.value !== usual?.model
        ? `You chose it. The routing default for this job: ${usual?.model || 'none'}.`
        : usual?.reason || '';
      command.textContent = terminalCommand(team, role.value, model.value, about.value);
    };
    const pick = () => {
      if (briefing.value === filled) briefing.value = filled = chosen().text;
      const usual = route()?.model || '';
      if (!ownModel) model.value = data.models.some((m) => m.key === usual) ? usual : '';
      briefingHint.textContent = chosen().unreadable
        ? 'Your saved version of this template could not be read; this is the built-in text.'
        : chosen().edited ? 'Your own version of this template.' : 'Built-in template. Change it as you like.';
      explain();
    };
    template.value = templates[0].kind;
    briefing.value = '';
    pick();

    const taskBox = element('div', 'wm-hire-task');
    taskBox.append(field('taskTitle', 'Task title', taskTitle), field('taskText', 'What to do', taskText));
    taskBox.hidden = true;
    const toggle = element('label', 'wm-hire-toggle');
    hasTask.setAttribute('data-field', 'hasTask');
    toggle.append(hasTask, element('span', '', 'Give it a first task'));

    template.addEventListener('change', pick);
    model.addEventListener('change', () => { ownModel = true; explain(); });
    hasTask.addEventListener('change', () => { taskBox.hidden = !hasTask.checked; });
    for (const node of [role, about]) node.addEventListener('input', explain);

    const mode = element('p', 'wm-hire-mode', data.permission === 'skip'
      ? 'It will work without asking for permission (mode skip).'
      : `Permission mode: ${data.permission}.`);
    const box = element('div', 'wm-hire');
    box.append(
      field('role', 'Role (its name)', role, roleHint),
      field('about', 'What it is for, in one line', about),
      field('template', 'Briefing template', template),
      field('model', 'Model', model, modelHint),
      field('briefing', 'Briefing', briefing, briefingHint),
      toggle, taskBox, mode, status,
    );
    sheet.body.replaceChildren(box);
    role.focus();

    if (!data.lead_running) {
      status.textContent = 'This team’s lead is not running, so no agent can be added.';
      return;
    }
    if (!act) {
      const terminal = element('div', 'wm-field');
      terminal.append(element('p', 'wm-hint',
        'Adding from here needs the Mac app with this act switched on. In a terminal:'), command);
      box.append(terminal);
      return;
    }

    let waiting = false;
    const submit = async () => {
      if (waiting) return;
      const wish = { role: role.value, model: model.value, about: about.value.trim(), briefing: briefing.value };
      if (hasTask.checked) wish.task = { title: taskTitle.value.trim(), text: taskText.value };
      const problem = roleProblem(wish.role, data.roles)
        || (!wish.about && 'Say in one line what it is for.')
        || (!wish.model && 'Choose a model.')
        || (!wish.briefing.trim() && 'The briefing is empty.')
        || (wish.task && !wish.task.title && 'The first task needs a title.') || '';
      sheet.setError(problem);
      if (problem) return;
      waiting = true;
      sheet.setBusy(true);
      status.textContent = 'Waiting for you in the app’s sheet.';
      let word;
      try {
        word = await act.act({ act: ACT, project, team, wish });
      } catch {
        word = 'unknown';
      }
      waiting = false;
      sheet.setBusy(false);
      status.textContent = WORDS[word] || WORDS.unknown;
      // After anything that may have started the agent, a second press would be a second hire.
      if (['done', 'partly', 'running', 'unknown'].includes(word)) sheet.setActions([]);
    };
    sheet.setActions([{ label: 'Add agent', primary: true, onClick: submit }]);
  }

  return {
    async open(project, team) {
      const abort = new AbortController();
      const waiting = element('p', 'wm-hint', 'Reading the team…');
      waiting.setAttribute('role', 'status');
      const sheet = openSheet({
        title: 'Add agent', subtitle: `Team ${team}`, body: waiting, document: doc, onClose: () => abort.abort(),
      });
      watch?.(sheet.body.parentNode);
      try {
        const [data, loaded] = await Promise.all([request(project, team, abort.signal), actor()]);
        if (abort.signal.aborted) return;
        form(sheet, data, project, team, loaded?.canAct(ACT) ? loaded : null);
      } catch {
        if (!abort.signal.aborted) {
          waiting.textContent = 'The team could not be read, so nothing can be added. Close and try again.';
        }
      }
    },
  };
}
