import assert from 'node:assert/strict';
import { afterEach, beforeEach, mock, test } from 'node:test';
import { createSendBoxes, textProblem } from './send-box.mjs';

// All names and texts here are invented. No test reaches a server.
const TEXT = 'Please look at the invented harbor plan.';
const worker = { id: 'p1/bay/keeper', project: 'harbor', team: 'bay', role: 'keeper', isLead: false };
const lead = { id: 'p1/bay/lead', project: 'harbor', team: 'bay', role: 'lead', isLead: true };

class Element {
  constructor(tag) {
    Object.assign(this, {
      tag, children: [], attributes: {}, listeners: {}, dataset: {}, className: '',
      hidden: false, disabled: false, text: '', value: '', focused: 0,
    });
  }
  get textContent() { return this.text + this.children.map((child) => child.textContent).join(''); }
  set textContent(value) { this.children = []; this.text = String(value); }
  set innerHTML(_value) { throw new Error('innerHTML is forbidden'); }
  append(...children) { this.children.push(...children); }
  setAttribute(name, value) { this.attributes[name] = value; }
  addEventListener(name, listener) { this.listeners[name] = listener; }
  focus() { this.focused += 1; }
  click() { if (!this.disabled && !this.hidden) this.listeners.click(); }
  find(name) {
    if (this.className.split(' ').includes(name)) return this;
    for (const child of this.children) {
      const found = child.find(name);
      if (found) return found;
    }
    return null;
  }
}

const flush = async () => { for (let turn = 0; turn < 8; turn += 1) await Promise.resolve(); };
const refusal = (why, retry) => Object.assign(new Error('HTTP error'), { why, retry });
const stored = (id, copy = null) => ({ status: 'stored', id, copy });

function harness(first = worker) {
  const calls = [];
  const boxes = createSendBoxes((message, signal) => new Promise((resolve, reject) => {
    calls.push({ message, signal, resolve, reject });
    signal.addEventListener('abort', () => reject(signal.reason), { once: true });
  }), { createElement: (tag) => new Element(tag) });
  boxes.follow(first);
  const part = (name) => {
    const selector = 'bay-send-' + name;
    return name.startsWith('ping-') ? boxes.ping.find(selector) : boxes.section.find(selector);
  };
  return {
    calls, boxes, part,
    type(text) { part('text').value = text; part('text').listeners.input(); },
    check() { part('check').click(); },
    async ping() { part('ping-button').click(); await flush(); },
    async confirm() { mock.timers.tick(500); part('confirm').click(); await flush(); },
    async submit(text) { this.type(text); this.check(); await this.confirm(); },
    async answer(value) { calls.at(-1).resolve(value); await flush(); },
    async fail(error) { calls.at(-1).reject(error); await flush(); },
  };
}

beforeEach(() => mock.timers.enable({ apis: ['setTimeout'] }));
afterEach(() => mock.timers.reset());

test('writing shows the full receiver, the sender and that the message approves nothing', () => {
  const { boxes, part } = harness();
  assert.equal(part('to').textContent, 'To: harbor / bay / keeper');
  assert.match(boxes.section.textContent, /Sent as ‘the map’, not as proven you\./);
  assert.equal(part('note').textContent, 'Sent as ‘the map’, not as proven you. It approves nothing.');
  assert.equal(boxes.section.find('bay-send-ping'), null);
  assert.equal(boxes.ping.className, 'bay-send-ping');
  assert.match(boxes.section.textContent, /The lead assigns work\. bay lead gets a copy\./);
});

test('a lead gets no line about a copy', () => {
  assert.equal(harness(lead).part('copy').hidden, true);
});

test('nothing is sent before the second button, and it sends exactly what was checked', async () => {
  const page = harness();
  page.type(`  ${TEXT}\n`);
  assert.equal(page.part('confirm').hidden, true);
  page.check();
  await flush();
  assert.equal(page.calls.length, 0);
  assert.equal(page.part('preview').textContent, TEXT);
  assert.equal(page.part('text').hidden, true);
  assert.equal(page.part('confirm').textContent, 'Send to bay keeper');
  await page.confirm();
  assert.equal(page.calls.length, 1);
  const { message } = page.calls[0];
  assert.deepEqual(Object.keys(message).sort(), ['agent', 'id', 'text']);
  assert.equal(message.agent, worker.id);
  assert.equal(message.text, TEXT);
  assert.match(message.id, /^[A-Za-z0-9_-]{22,64}$/);
});

test('a double click or held Enter on Check does not reach Send', async () => {
  const page = harness();
  page.type(TEXT);
  page.check();
  assert.equal(page.part('confirm').disabled, true);
  assert.equal(page.part('confirm').focused, 0);
  assert.equal(page.part('to').focused, 1);
  page.part('confirm').listeners.click();
  await flush();
  assert.equal(page.calls.length, 0);
});

test('sending keeps the keyboard focus in the box', async () => {
  const page = harness();
  page.type(TEXT);
  page.check();
  const before = page.part('to').focused;
  await page.confirm();
  assert.equal(page.part('to').focused, before + 1);
});

test('a name that arrives later is shown, but not while a message is checked', () => {
  const page = harness({ ...worker, project: 'p1' });
  page.boxes.follow(worker);
  assert.equal(page.part('to').textContent, 'To: harbor / bay / keeper');
  page.type(TEXT);
  page.check();
  page.boxes.follow({ ...worker, project: 'other' });
  assert.equal(page.part('to').textContent, 'To: harbor / bay / keeper');
});

test('a second click while sending sends nothing more', async () => {
  const page = harness();
  await page.submit(TEXT);
  page.part('confirm').listeners.click();
  await flush();
  assert.equal(page.calls.length, 1);
});

test('Change goes back to the same text', () => {
  const page = harness();
  page.type(TEXT);
  page.check();
  page.part('change').click();
  assert.equal(page.part('text').hidden, false);
  assert.equal(page.part('text').value, TEXT);
  assert.equal(page.part('confirm').hidden, true);
});

test('Escape leaves the check step only, and never reaches the panel while a character is composed', () => {
  const page = harness();
  const press = (isComposing = false) => {
    const event = { key: 'Escape', isComposing, stopped: false, stopPropagation() { this.stopped = true; } };
    page.boxes.section.listeners.keydown(event);
    return event.stopped;
  };
  assert.equal(press(), false);
  assert.equal(press(true), true);
  page.type(TEXT);
  page.check();
  assert.equal(press(), true);
  assert.equal(page.part('text').hidden, false);
});

test('each agent keeps its own text and a switch takes back the check', async () => {
  const page = harness();
  page.type(TEXT);
  page.check();
  const first = page.boxes.section;
  const oldConfirm = page.part('confirm');
  page.boxes.follow(lead);
  assert.notEqual(page.boxes.section, first);
  assert.equal(page.part('text').value, '');
  mock.timers.tick(1000);
  oldConfirm.listeners.click();
  await flush();
  assert.equal(page.calls.length, 0);
  await page.submit('For the lead only');
  assert.equal(page.calls[0].message.agent, lead.id);
  assert.equal(page.calls[0].message.text, 'For the lead only');
  page.boxes.follow(worker);
  assert.equal(page.boxes.section, first);
  assert.equal(page.part('text').value, TEXT);
  assert.equal(page.part('text').hidden, false);
});

test('a new snapshot keeps the same box, its text and the check', () => {
  const page = harness();
  page.type(TEXT);
  page.check();
  const before = page.boxes.section;
  page.boxes.follow({ ...worker });
  assert.equal(page.boxes.section, before);
  assert.equal(page.part('preview').textContent, TEXT);
  assert.equal(page.part('confirm').hidden, false);
});

test('the text survives while the panel shows something else', () => {
  const page = harness();
  page.type(TEXT);
  page.boxes.follow(null);
  assert.equal(page.boxes.section, null);
  assert.equal(page.boxes.hasUnsentText(), true);
  page.boxes.follow(worker);
  assert.equal(page.part('text').value, TEXT);
  page.type('');
  assert.equal(page.boxes.hasUnsentText(), false);
});

test('a late answer goes to the box it was sent from', async () => {
  const page = harness();
  await page.submit(TEXT);
  page.boxes.follow(lead);
  await page.answer(stored('m123', 'm124'));
  assert.equal(page.part('result').textContent, '');
  page.boxes.follow(worker);
  assert.equal(page.part('result').textContent, 'Stored as m123 (copy m124)');
});

test('a stored message shows its ids and empties the box', async () => {
  const page = harness();
  await page.submit(TEXT);
  assert.equal(page.part('result').textContent, 'Sending…');
  assert.equal(page.boxes.hasUnsentText(), true);
  await page.answer(stored('m123', 'm124'));
  assert.equal(page.part('result').textContent, 'Stored as m123 (copy m124)');
  assert.equal(page.part('text').value, '');
  assert.equal(page.boxes.hasUnsentText(), false);
  assert.equal(page.part('preview').textContent, '');
});

test('a message to a lead shows one id', async () => {
  const page = harness(lead);
  await page.submit(TEXT);
  await page.answer(stored('m7'));
  assert.equal(page.part('result').textContent, 'Stored as m7');
});

const UNKNOWN = 'Not known whether it was sent. Look at the letters before you send again.';
for (const [name, value] of [
  ['nothing', null], ['no status', { id: 'm1', copy: null }], ['no id', stored(undefined)], ['an empty id', stored('')],
  ['an id that is no id', stored('m1 <b>')], ['a broken copy id', stored('m1', 7)],
]) {
  test(`an answer with ${name} is never called stored`, async () => {
    const page = harness();
    await page.submit(TEXT);
    await page.answer(value);
    assert.equal(page.part('result').textContent, UNKNOWN);
    assert.equal(page.part('text').value, TEXT);
  });
}

for (const [why, words] of [
  ['session', /could not be reached/], ['request', /did not understand/], ['text', /not accept this text/],
  ['refused', /not accept this page/], ['token', /not accept this page/], ['agent', /not on the map now/],
  ['id', /already had another/], ['size', /too long/], ['rate', /Too many messages/],
  ['failed', /could not be stored/], ['busy', /is closing/],
]) {
  test(`a definite failure (${why}) says so and keeps the text`, async () => {
    const page = harness();
    await page.submit(TEXT);
    await page.fail(refusal(why));
    assert.match(page.part('result').textContent, words);
    assert.match(page.part('result').textContent, /Nothing was sent\./);
    assert.equal(page.part('text').value, TEXT);
    assert.equal(page.part('text').hidden, false);
  });
}

for (const why of ['unknown', 'something new', undefined]) {
  test(`a failure with why ${why} is not known`, async () => {
    const page = harness();
    await page.submit(TEXT);
    await page.fail(refusal(why));
    assert.equal(page.part('result').textContent, UNKNOWN);
  });
}

test('too many messages says how long to wait', async () => {
  const page = harness();
  await page.submit(TEXT);
  await page.fail(refusal('rate', 3));
  assert.match(page.part('result').textContent, /Nothing was sent\. Try again in 3 s\./);
});

test('tabs are sent as spaces, and the page says so', async () => {
  const page = harness();
  page.type('a\tb');
  page.check();
  assert.equal(page.part('preview').textContent, 'a    b');
  assert.equal(page.part('result').textContent, 'Tabs are sent as spaces.');
  await page.confirm();
  assert.equal(page.calls[0].message.text, 'a    b');
});

test('after the time limit the request ends, the outcome is not known and stays in sight', async () => {
  const page = harness();
  await page.submit(TEXT);
  mock.timers.tick(20_000);
  await flush();
  assert.equal(page.calls[0].signal.aborted, true);
  assert.equal(page.part('result').textContent, UNKNOWN);
  page.type(TEXT + ' Again.');
  page.check();
  assert.equal(page.part('result').textContent, UNKNOWN);
});

const sentIds = (page) => page.calls.map(({ message }) => message.id);

test('after an outcome that is not known, the same text keeps its id until the result is known', async () => {
  const page = harness();
  await page.submit(TEXT);
  await page.fail(new Error('connection lost'));
  await page.submit(TEXT);
  await page.fail(refusal('rate', 2));
  assert.match(page.part('result').textContent, /still not known whether the first try was sent/);
  assert.doesNotMatch(page.part('result').textContent, /Nothing was sent/);
  await page.submit(TEXT);
  await page.answer(stored('m7', 'm8'));
  await page.submit(TEXT);
  const [first, second, third, afterStored] = sentIds(page);
  assert.equal(second, first);
  assert.equal(third, first);
  assert.notEqual(afterStored, first);
});

test('after an outcome that is not known, a changed text has a new id', async () => {
  const page = harness();
  await page.submit(TEXT);
  await page.fail(new Error('connection lost'));
  await page.submit(TEXT + '!');
  const [first, second] = sentIds(page);
  assert.notEqual(second, first);
});

test('a repeat that the store refused is known: nothing was sent, and the next id is new', async () => {
  const page = harness();
  await page.submit(TEXT);
  await page.fail(new Error('connection lost'));
  await page.submit(TEXT);
  await page.fail(refusal('failed'));
  assert.match(page.part('result').textContent, /Nothing was sent/);
  await page.submit(TEXT);
  assert.equal(new Set(sentIds(page)).size, 2);
});

test('for a worker, a stored answer without a copy says that no copy was reported', async () => {
  const page = harness();
  await page.submit(TEXT);
  await page.answer(stored('m7'));
  assert.equal(page.part('result').textContent, 'Stored as m7. No copy to the lead was reported.');
});

test('every send has a new id', async () => {
  const page = harness();
  for (let turn = 0; turn < 3; turn += 1) {
    await page.submit(TEXT);
    await page.fail(refusal('rate'));
  }
  assert.equal(new Set(page.calls.map(({ message }) => message.id)).size, 3);
});

for (const [name, text, words] of [
  ['empty', ' \n ', /Write a message first/],
  ['4001 characters', 'a'.repeat(4001), /4001 characters.*4000/],
  ['too many bytes', 'क'.repeat(3000), /too long/],
  ['a hidden character', 'one\na\u202Eb', /U\+202E in line 2/],
  ['a lone surrogate', 'a\uD800', /U\+D800/],
]) {
  test(`the page refuses ${name} and stays at writing`, () => {
    const page = harness();
    page.type(text);
    page.check();
    assert.match(page.part('result').textContent, words);
    assert.equal(page.part('confirm').hidden, true);
    assert.equal(page.part('text').value, text);
  });
}

test('plain text with quotes, code, newlines and emoji is accepted, counted as characters', () => {
  assert.equal(textProblem('-x "$(id)" `ls`\n<b>é</b> 🐺', worker.id), '');
  assert.equal(textProblem('a'.repeat(4000), worker.id), '');
  assert.equal(textProblem('🐺'.repeat(2001), worker.id), '');
});

test('the browser is told not to keep, check or translate the text', () => {
  const { part } = harness();
  assert.equal(part('text').attributes.autocomplete, 'off');
  assert.equal(part('text').attributes.spellcheck, 'false');
  assert.equal(part('text').attributes.translate, 'no');
  assert.equal(part('preview').attributes.translate, 'no');
});

test('without a request there is no box', () => {
  const boxes = createSendBoxes(undefined, { createElement: (tag) => new Element(tag) });
  boxes.follow(worker);
  assert.equal(boxes.section, null);
});

const PINGS = [
  [worker, 'The human is looking at you on the map: report your state to your lead'],
  [lead, 'The human is looking at you on the map: report your state to the CTO team'],
];
for (const [receiver, text] of PINGS) {
  test(`a ping to ${receiver.isLead ? 'a lead' : 'a worker'} sends its fixed text with one press, and shows it before`, async () => {
    const page = harness(receiver);
    assert.equal(page.part('ping-note').textContent, `Sends: “${text}”`);
    await page.ping();
    assert.equal(page.calls.length, 1);
    const { agent, text: sent, id } = page.calls[0].message;
    assert.deepEqual({ agent, sent }, { agent: receiver.id, sent: text });
    assert.match(id, /^[A-Za-z0-9_-]{22,64}$/);
    assert.equal(textProblem(text, receiver.id), '');
  });
}

test('ping is off while it is on its way and for 30 seconds after the answer, then on with a new id', async () => {
  const page = harness();
  await page.ping();
  mock.timers.tick(15_000);
  await page.ping();
  assert.equal(page.calls.length, 1);
  await page.answer(stored('m7', 'm8'));
  assert.equal(page.part('ping-result').textContent, 'Stored as m7 (copy m8)');
  mock.timers.tick(29_999);
  await page.ping();
  assert.equal(page.calls.length, 1);
  assert.equal(page.part('ping-button').attributes['aria-disabled'], 'true');
  mock.timers.tick(1);
  assert.equal(page.part('ping-button').attributes['aria-disabled'], 'false');
  await page.ping();
  assert.equal(new Set(sentIds(page)).size, 2);
});

test('the pause belongs to one agent and stays when the panel shows another one', async () => {
  const page = harness();
  await page.ping();
  await page.fail(refusal('rate', 2));
  page.boxes.follow(lead);
  await page.ping();
  assert.equal(page.calls.length, 2);
  page.boxes.follow(worker);
  await page.ping();
  assert.equal(page.calls.length, 2);
});

test('a ping leaves half-written and checked text alone', async () => {
  const page = harness();
  page.type('half a tho');
  await page.ping();
  await page.answer(stored('m7', 'm8'));
  assert.equal(page.part('text').value, 'half a tho');
  assert.equal(page.part('result').textContent, '');
  mock.timers.tick(30_000);
  page.check();
  await page.ping();
  await page.fail(refusal('rate'));
  assert.equal(page.part('confirm').hidden, false);
  assert.equal(page.part('preview').textContent, 'half a tho');
});

test('a ping says the same words as the box for the same failure', async () => {
  for (const error of [refusal('agent'), refusal('rate', 2), refusal('failed'), new Error('connection lost')]) {
    const box = harness();
    await box.submit(TEXT);
    await box.fail(error);
    const ping = harness();
    await ping.ping();
    await ping.fail(error);
    assert.equal(ping.part('ping-result').textContent, box.part('result').textContent);
    assert.equal(ping.part('ping-result').dataset.tone, box.part('result').dataset.tone);
  }
});
