// "Message": writes to one agent as "the map", in two steps. The first button only shows what
// would be sent; only the second one sends.
// The text lives in the page only: never in a log, an error, a URL or browser storage.
import { createPing } from './ping.mjs';
import { TOO_LONG, newId, sendMessage } from './send-outcome.mjs';

const MAX_CHARACTERS = 4000;
const MAX_BODY_BYTES = 8192;
// The server takes no tabs.
const TAB = '    ';
// So that a double click on the first button cannot land on the second one.
const ARM_DELAY = 500;
const REFUSED_CHARACTER = /(?!\n)[\p{Cc}\p{Cf}\p{Cs}\p{Co}]/u;
// Why the server would refuse this text, or ''. Nothing is ever removed for the writer.
export function textProblem(raw, agent) {
  const found = REFUSED_CHARACTER.exec(raw);
  if (found) {
    const line = raw.slice(0, found.index).split('\n').length;
    const code = found[0].codePointAt(0).toString(16).toUpperCase().padStart(4, '0');
    return `There is a hidden character, U+${code} in line ${line}. Remove it first.`;
  }
  const text = raw.trim();
  const length = [...text].length;
  if (!length) return 'Write a message first.';
  if (length > MAX_CHARACTERS) return `This is ${length} characters. A message can have ${MAX_CHARACTERS}.`;
  // The id has a fixed length, so any id gives the size of the real request.
  const body = JSON.stringify({ agent, text, id: newId() });
  return new TextEncoder().encode(body).length > MAX_BODY_BYTES ? TOO_LONG : '';
}

// One box belongs to one agent for its whole life, so its text can never go to another.
function createSendBox(requestSend, receiver, doc, showComposer, note) {
  let step = 'write';
  let unsettled = null;
  let checkedText = '';
  let arming = null;

  function element(tag, className, text = '') {
    const created = doc.createElement(tag);
    created.className = className;
    created.textContent = text;
    return created;
  }

  function action(className, label, activate) {
    const created = element('button', 'bay-send-button ' + className, label);
    created.type = 'button';
    created.addEventListener('click', activate);
    return created;
  }

  const section = element('div', 'bay-section bay-send');
  const ping = createPing(requestSend, receiver, element);
  if (!showComposer) return { section: null, ping: ping.section, name() {}, leave() {}, isUnused: ping.isUnused };
  const to = element('div', 'bay-send-to');
  const copy = element('div', 'bay-send-copy');
  const sender = element('div', 'bay-send-note');
  const field = element('textarea', 'bay-send-text');
  const preview = element('div', 'bay-send-preview');
  const check = action('bay-send-check', 'Check message', showCheck);
  const change = action('bay-send-change', 'Change', () => { showWriting(); field.focus(); });
  const confirm = action('bay-send-confirm', '', send);
  const buttons = element('div', 'bay-send-buttons');
  const result = element('div', 'bay-send-result');
  to.setAttribute('tabindex', '-1');
  field.setAttribute('rows', '4');
  // Otherwise the browser may keep the text on disk, or give it to an outside service.
  field.setAttribute('autocomplete', 'off');
  field.setAttribute('spellcheck', 'false');
  field.setAttribute('translate', 'no');
  preview.setAttribute('translate', 'no');
  result.setAttribute('role', 'status');
  buttons.append(check, change, confirm);
  if (!note) section.append(element('div', 'bay-kicker', 'Message'));
  section.append(to, sender, field, preview, copy, buttons, result);

  // Names only: the agent's id never changes. What a person is checking does not change either.
  function name({ project, team, role, isLead }) {
    if (step !== 'write') return;
    to.textContent = `To: ${project} / ${team} / ${role}`;
    copy.textContent = `The lead assigns work. ${team} lead gets a copy.`;
    copy.hidden = note || isLead;
    sender.textContent = note ?
      'This goes as a note from the Map. It approves nothing.' + (isLead ? '' : ' The lead gets a copy.') :
      'Sent as ‘the map’, not as proven you. It approves nothing.';
    confirm.textContent = `Send to ${team} ${role}`;
    field.setAttribute('aria-label', `Message to ${team} ${role}`);
  }

  function say(words, tone = '') {
    result.dataset.tone = tone;
    if (result.textContent !== words) result.textContent = words;
  }

  function show(next) {
    clearTimeout(arming);
    step = next;
    section.dataset.step = next;
    const isWriting = next === 'write';
    field.hidden = check.hidden = !isWriting;
    preview.hidden = change.hidden = confirm.hidden = isWriting;
    preview.textContent = isWriting ? '' : checkedText;
    change.disabled = next === 'sending';
    confirm.disabled = true;
  }

  function showWriting() {
    checkedText = '';
    show('write');
  }

  function showCheck() {
    if (step !== 'write') return;
    const text = field.value.replaceAll('\t', TAB);
    const problem = textProblem(text, receiver.id);
    if (problem) {
      say(problem, 'bad');
      return;
    }
    if (result.dataset.tone !== 'unknown') say(text === field.value ? '' : 'Tabs are sent as spaces.');
    checkedText = text.trim();
    show('check');
    arming = setTimeout(() => { confirm.disabled = false; }, ARM_DELAY);
    // Not on a button: Enter alone must not send.
    to.focus();
  }

  async function send() {
    if (step !== 'check' || confirm.disabled) return;
    const message = { agent: receiver.id, text: checkedText, id: unsettled?.text === checkedText ? unsettled.id : newId() };
    const isRepeat = message.id === unsettled?.id;
    show('sending');
    // The pressed button goes away; without this the keyboard focus would leave the panel.
    to.focus();
    say('Sending…');
    const { words, tone } = await sendMessage(requestSend, message, { isLead: receiver.isLead, isRepeat });
    // The same text again keeps its number: the server then gives the first result, and stores nothing twice.
    unsettled = tone === 'unknown' ? { text: message.text, id: message.id } : null;
    if (tone === 'good') field.value = '';
    showWriting();
    say(words, tone);
  }

  field.addEventListener('input', () => { if (result.dataset.tone !== 'unknown') say(''); });
  section.addEventListener('keydown', (event) => {
    if (event.key !== 'Escape') return;
    // Escape that ends a half-composed character is not meant for the panel.
    if (event.isComposing) event.stopPropagation();
    else if (step === 'check') {
      event.stopPropagation();
      showWriting();
      field.focus();
    }
  });
  name(receiver);
  showWriting();
  say('');

  return {
    section,
    ping: ping.section,
    name,
    leave() { if (step === 'check') showWriting(); },
    hasUnsentText: () => Boolean(field.value),
    isUnused: () => step === 'write' && !field.value && !result.textContent && ping.isUnused(),
  };
}

// follow(receiver) says whose box the panel shows; null is none. The box of another agent keeps
// its text, but has to be checked again.
export function createSendBoxes(requestSend, doc = document, showComposer = true, { note = false } = {}) {
  const boxes = new Map();
  let current = null;

  return {
    get section() { return boxes.get(current)?.section ?? null; },
    get ping() { return boxes.get(current)?.ping ?? null; },
    hasUnsentText: () => [...boxes.values()].some((box) => box.hasUnsentText?.()),
    follow(receiver) {
      const next = receiver?.id ?? null;
      if (next !== current) {
        const left = boxes.get(current);
        left?.leave();
        if (left?.isUnused()) boxes.delete(current);
        current = next;
      }
      if (!requestSend || !receiver) return;
      if (boxes.has(next)) boxes.get(next).name(receiver);
      else boxes.set(next, createSendBox(requestSend, receiver, doc, showComposer, note));
    },
    dispose() {
      current = null;
      boxes.clear();
    },
  };
}
