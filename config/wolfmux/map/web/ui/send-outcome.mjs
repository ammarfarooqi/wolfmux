// The one way a message leaves the page, and the words for what came back. Used by the message box
// and by Ping, so that both say the same thing about the same answer.
const ID_BYTES = 24;
// The server ends its own work after 10 s.
const TIME_LIMIT = 20_000;
const NOT_KNOWN = 'Not known whether it was sent. Look at the letters before you send again.';
export const TOO_LONG = 'This message is too long for the map. Letters outside a-z, emoji and line breaks take more room.';
// The answers after which nothing was written. Every other failure is "not known".
const FAILURES = new Map([
  ['session', 'The map could not be reached.'],
  ['request', 'The map did not understand this page.'],
  ['text', 'The map did not accept this text.'],
  ['refused', 'The map did not accept this page.'],
  ['token', 'The map did not accept this page.'],
  ['agent', 'This agent is not on the map now.'],
  ['id', 'The map already had another message with this number.'],
  ['size', TOO_LONG],
  ['rate', 'Too many messages. The map takes 1 in 3 seconds and 20 in 10 minutes.'],
  ['failed', 'The message could not be stored.'],
  ['busy', 'The map is closing.'],
]);
// The answers to a repeat that also settle the first try. The others can come before the server
// looks at the message's number, so they say nothing about it.
const SETTLED = new Set(['failed', 'id']);
const STILL_NOT_KNOWN = ' It is still not known whether the first try was sent.';
const MESSAGE_ID = /^[A-Za-z0-9._-]{1,64}$/;

export function newId() {
  const bytes = crypto.getRandomValues(new Uint8Array(ID_BYTES));
  return btoa(String.fromCharCode(...bytes)).replaceAll('+', '-').replaceAll('/', '_');
}

const isMessageId = (value) => typeof value === 'string' && MESSAGE_ID.test(value);

function storedWords(answer, isLead) {
  if (answer?.status !== 'stored' || !isMessageId(answer.id)) return null;
  if (answer.copy == null) return `Stored as ${answer.id}` + (isLead ? '' : '. No copy to the lead was reported.');
  return isMessageId(answer.copy) ? `Stored as ${answer.id} (copy ${answer.copy})` : null;
}

function failureWords(error, isRepeat) {
  const words = FAILURES.get(error?.why);
  if (!words) return NOT_KNOWN;
  if (isRepeat && !SETTLED.has(error.why)) return words + STILL_NOT_KNOWN;
  const wait = error.why === 'rate' && Number.isInteger(error.retry) && error.retry > 0
    ? ` Try again in ${error.retry} s.` : '';
  return words + ' Nothing was sent.' + wait;
}

// Sends once. isRepeat: the message has the id of an earlier try whose outcome is not known.
export async function sendMessage(requestSend, message, { isLead, isRepeat = false }) {
  const controller = new AbortController();
  const limit = setTimeout(() => controller.abort(), TIME_LIMIT);
  try {
    const words = storedWords(await requestSend(message, controller.signal), isLead);
    return words ? { words, tone: 'good' } : { words: NOT_KNOWN, tone: 'unknown' };
  } catch (error) {
    const words = failureWords(error, isRepeat);
    const isKnown = words !== NOT_KNOWN && !words.endsWith(STILL_NOT_KNOWN);
    return { words, tone: isKnown ? 'bad' : 'unknown' };
  } finally {
    clearTimeout(limit);
  }
}
