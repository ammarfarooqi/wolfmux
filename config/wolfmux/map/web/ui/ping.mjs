// "Ping": one press sends one fixed line to an agent, on the same way as the message box. The text
// is shown beside the button and nobody can change it, so there is no second button.
import { newId, sendMessage } from './send-outcome.mjs';

const PAUSE = 30_000;
const PING_TEXT = 'The human is looking at you on the map: report your state to ';

export const pingText = (isLead) => PING_TEXT + (isLead ? 'the CTO team' : 'your lead');

export function createPing(requestSend, receiver, element) {
  const { id: agent, isLead, team, role } = receiver;
  const text = pingText(isLead);
  let isOff = false;

  const section = element('div', 'bay-send-ping');
  const button = element('button', 'bay-send-button bay-send-ping-button', 'Ping');
  const result = element('div', 'bay-send-result bay-send-ping-result');
  button.type = 'button';
  button.setAttribute('aria-label', `Ping ${team} ${role}`);
  result.setAttribute('role', 'status');
  section.append(button, element('div', 'bay-send-note bay-send-ping-note', `Sends: “${text}”`), result);

  // Not the disabled attribute: that would drop the keyboard focus out of the panel.
  function setOff(next) {
    isOff = next;
    button.setAttribute('aria-disabled', String(next));
  }

  function say(words, tone = '') {
    result.dataset.tone = tone;
    result.textContent = words;
  }

  async function press() {
    if (isOff) return;
    setOff(true);
    say('Sending…');
    // Always a new id: a second ping is a new question, not a repeat of the first.
    const { words, tone } = await sendMessage(requestSend, { agent, text, id: newId() }, { isLead });
    say(words, tone);
    setTimeout(() => setOff(false), PAUSE);
  }

  button.addEventListener('click', press);
  setOff(false);
  return { section, isUnused: () => !isOff && !result.textContent };
}
