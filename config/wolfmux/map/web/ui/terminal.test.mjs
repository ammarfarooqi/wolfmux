import assert from 'node:assert/strict';
import { askForTouch } from './terminal-access.mjs';
import test from 'node:test';
import { createTerminalDataGate, createTerminalWheel } from './terminal-renderer.mjs';
import { canPasteWithoutQuestion, cleanTerminalPaste, createTerminalGrant, createTerminalInput,
  readTerminalOutput, terminalSize } from './terminal-transport.mjs';

function frame(type, payload) {
  const value = Buffer.from(typeof payload === 'string' ? payload : JSON.stringify(payload));
  const header = Buffer.alloc(5);
  header[0] = type;
  header.writeUInt32BE(value.length, 1);
  return Buffer.concat([header, value]);
}

function fragmented(bytes) {
  return new ReadableStream({ start(controller) {
    for (const byte of bytes) controller.enqueue(Uint8Array.of(byte));
    controller.close();
  } });
}

test('framed stream preserves picture, bytes, actual shared size and terminal end across split chunks', async () => {
  const initial = { cols: 99, rows: 4, shared: true, reset: true };
  const resized = { cols: 100, rows: 20, shared: false, reset: false };
  const terminalEnd = { reason: 'pane_gone', text: 'The pane ended.' };
  const bytes = Buffer.concat([frame(2, initial), frame(1, 'harbor ©'), frame(2, resized),
    frame(1, ' next'), frame(3, terminalEnd)]);
  const result = [];
  let raw = [];
  const final = await readTerminalOutput(fragmented(bytes), {
    write(value) { raw.push(...value); },
    draw(value) { result.push(value); },
    picture() {
      result.push(Buffer.from(raw).toString());
      raw = [];
    },
  });
  assert.deepEqual(result, [initial, 'harbor ©', resized]);
  assert.equal(Buffer.from(raw).toString(), ' next');
  assert.deepEqual(final, terminalEnd);
  assert.deepEqual(terminalSize({ cols: 18, rows: 205 }), { cols: 20, rows: 200 });
  assert.deepEqual(terminalSize({ cols: NaN, rows: 19.5 }), { cols: 80, rows: 19 });
});

test('unframed, truncated and oversized terminal control data fail closed', async () => {
  const invalid = [
    frame(1, 'unexpected first frame'),
    frame(2, { cols: 80, rows: 25, reset: true }).subarray(0, -1),
    frame(3, 'x'.repeat(16_385)),
  ];
  for (const bytes of invalid) {
    await assert.rejects(readTerminalOutput(fragmented(bytes), { write() {}, draw() {}, picture() {} }),
      /Unreadable terminal output|terminal output was cut short/);
  }
});

test('the initial approval ticket and later grant only travel as request metadata', async () => {
  const calls = [];
  let refused = false;
  const grant = createTerminalGrant(async (path, options) => {
    calls.push({ path, ...options });
    if (path === '/ask') return { state: 'asked', ticket: 'fake-ticket', code: 'DEMO-1234', command: 'teamctl map terminal' };
    if (path === '/state') return { state: 'open', secret: 'fake-grant' };
    if (refused) throw Object.assign(new Error('Terminal access ended.'), { status: 403, code: 'grant' });
    return { ok: true };
  });
  const { signal } = new AbortController();
  await assert.rejects(grant.call('/session/out'), /Terminal access ended/);
  assert.equal(calls.length, 0);
  await grant.ask(signal);
  assert.deepEqual(grant.challenge, { command: 'teamctl map terminal', code: 'DEMO-1234' });
  await grant.check(signal);
  assert.equal(calls.at(-1).ticket, 'fake-ticket');
  assert.equal(calls.at(-1).body, undefined);
  assert.equal(grant.challenge, null);
  await grant.call('/session/out', { stream: true, signal });
  assert.equal(calls.at(-1).secret, 'fake-grant');
  refused = true;
  await assert.rejects(grant.call('/session/in', { body: { seq: 1, data: 'YQ==' } }), /access ended/);
  assert.equal(grant.open, false);
  await assert.rejects(grant.call('/session/out'), /access ended/);
  assert.equal(calls.filter(({ path }) => path === '/session/out').length, 1);
});

test('input retries an uncertain send with the same sequence and drains later keys in order', async () => {
  const calls = [];
  let rejectFirst;
  let finishRetry;
  let complete;
  const done = new Promise((resolve) => { complete = resolve; });
  const input = createTerminalInput((payload) => {
    calls.push(payload);
    if (calls.length === 1) return new Promise((_, reject) => { rejectFirst = reject; });
    if (calls.length === 2) return new Promise((resolve) => { finishRetry = resolve; });
    complete();
    return Promise.resolve();
  }, { failed: assert.fail, refused: assert.fail });
  input.write('é');
  input.write('\t');
  assert.equal(calls.length, 1);
  rejectFirst(new TypeError('test connection error'));
  await Promise.resolve();
  assert.deepEqual(calls[1], calls[0]);
  finishRetry();
  await done;
  assert.deepEqual(calls.map(({ seq, data }) => [seq, Buffer.from(data, 'base64').toString()]),
    [[1, 'é'], [1, 'é'], [2, '\t']]);
  input.close();
});

test('an input refusal drops queued keys and the next key uses the expected sequence', async () => {
  const calls = [];
  let rejectFirst;
  let showRefusal;
  const reported = new Promise((resolve) => { showRefusal = resolve; });
  const input = createTerminalInput((payload) => {
    calls.push(payload);
    if (calls.length === 1) return new Promise((_, reject) => { rejectFirst = reject; });
    return Promise.resolve();
  }, { failed: assert.fail, refused: showRefusal });
  input.write('a');
  input.write('drop');
  const refusal = Object.assign(new Error('Only the first part was typed. Look at the pane before you go on.'),
    { status: 409, expected: 4 });
  rejectFirst(refusal);
  assert.equal(await reported, refusal);
  input.write('resume');
  assert.deepEqual(calls.map(({ seq, data }) => [seq, Buffer.from(data, 'base64').toString()]),
    [[1, 'a'], [4, 'resume']]);
  input.close();
});

test('xterm data accepts the exact trusted composition only once and before it expires', () => {
  const typed = [];
  const data = createTerminalDataGate((value) => typed.push(value));
  data.compositionEnd({ isTrusted: false, data: 'synthetic' });
  data.accept('synthetic');
  data.compositionEnd({ isTrusted: true, data: '\x1b[1;1R' });
  data.accept('\x1b[1;1R');
  const expireFirst = data.compositionEnd({ isTrusted: true, data: 'é' });
  data.accept('different text');
  data.accept('é');
  data.accept('é');
  const expireNext = data.compositionEnd({ isTrusted: true, data: '日本' });
  expireFirst();
  data.accept('日本');
  data.accept('日本');
  expireNext();
  const expired = data.compositionEnd({ isTrusted: true, data: 'late' });
  expired();
  data.accept('late');
  assert.deepEqual(typed, ['é', '日本']);
});

const turn = (more = {}) => ({ isTrusted: true, ctrlKey: false, deltaMode: 0, deltaY: 20, timeStamp: 0, ...more });

test('a trusted wheel turn is one of two fixed codes, wherever the pointer is', () => {
  const sent = [];
  const wheel = createTerminalWheel((value) => sent.push(value));
  wheel(turn({ clientX: 125, clientY: 95 }));
  wheel(turn({ deltaY: -20, timeStamp: 100 }));
  wheel(turn({ deltaMode: 1, deltaY: 1, timeStamp: 200 }));
  assert.deepEqual(sent, ['\x1b[<65;5;5M', '\x1b[<64;5;5M', '\x1b[<65;5;5M']);
});

test('a scripted, sideways, pinching or unmeasurable wheel event sends nothing', () => {
  const wheel = createTerminalWheel(assert.fail);
  wheel(turn({ isTrusted: false }));
  wheel(turn({ deltaY: 0, deltaX: 900 }));
  wheel(turn({ ctrlKey: true }));
  wheel(turn({ deltaY: NaN }));
});

test('small trackpad moves add up to a step, and turning back starts again', () => {
  const sent = [];
  const wheel = createTerminalWheel((value) => sent.push(value));
  for (let n = 0; n < 3; n += 1) wheel(turn({ deltaY: 6, timeStamp: n * 100 }));
  wheel(turn({ deltaY: -6, timeStamp: 300 }));
  wheel(turn({ deltaY: 6, timeStamp: 400 }));
  assert.deepEqual(sent, []);
  wheel(turn({ deltaY: 14, timeStamp: 500 }));
  assert.deepEqual(sent, ['\x1b[<65;5;5M']);
});

test('a slow swipe of many small moves scrolls about as far as the fingers go', () => {
  const sent = [];
  const wheel = createTerminalWheel((value) => sent.push(value));
  for (let n = 0; n < 60; n += 1) wheel(turn({ deltaY: 8, timeStamp: n * 16 }));
  const codes = sent.join('').match(/M/g).length;
  assert.ok(codes >= 20 && codes <= 24, `${codes} lines for 480 pixels`);
});

test('a long swipe is limited, and what is over the limit is never sent later', () => {
  const sent = [];
  const wheel = createTerminalWheel((value) => sent.push(value));
  for (let at = 0; at < 1000; at += 5) wheel(turn({ deltaY: 6000, timeStamp: at }));
  assert.ok(sent.length > 1 && sent.length <= 20, `${sent.length} requests in a second`);
  for (const value of sent) assert.match(value, /^(\x1b\[<65;5;5M){1,3}$/);
  const { length } = sent;
  wheel(turn({ deltaY: 1, timeStamp: 5000 }));
  assert.equal(sent.length, length);
});

test('paste removes control bytes and requires consent for multiline when mode is off or unknown', () => {
  const clean = cleanTerminalPaste('first\r\n\x1b[201~second\tlast\u0003');
  assert.equal(clean, 'first\n[201~second\tlast');
  assert.equal(canPasteWithoutQuestion(clean, true), true);
  assert.equal(canPasteWithoutQuestion(clean, false), false);
  assert.equal(canPasteWithoutQuestion(clean, null), false);
  assert.equal(canPasteWithoutQuestion('only one line', null), true);
});

const TOUCHED = { state: 'open', until: 2, secret: 'touch-secret', touch: { agent: 'made/map/reader', access: 'read' } };
const READER = { project: 'made', team: 'map', role: 'reader' };

function touchSetting(answer, collected = TOUCHED) {
  const calls = [];
  const asked = [];
  const grant = createTerminalGrant(async (path, options) => {
    calls.push({ path, ...options });
    if (path !== '/collect') return { ok: true };
    if (collected instanceof Error) throw collected;
    return collected;
  });
  const app = { async postMessage(body) {
    asked.push(body);
    if (answer instanceof Error) throw answer;
    return answer;
  } };
  return { calls, asked, grant, app };
}

test('a touch opens one agent: the app gets five fixed words, and the page collects with its own ticket', async () => {
  const { calls, asked, grant, app } = touchSetting({ state: 'open', text: '' });
  assert.equal(await askForTouch(app, grant, READER, 'read'), '');
  assert.deepEqual(Object.keys(asked[0]).sort(), ['access', 'project', 'role', 'team', 'ticket']);
  assert.equal(asked[0].access, 'read');
  assert.match(asked[0].ticket, /^[A-Za-z0-9_-]{32,64}$/);
  assert.deepEqual(calls, [{ path: '/collect', body: {}, ticket: asked[0].ticket }]);
  assert.equal(grant.open, true);
  assert.equal(grant.standing, false);
  assert.deepEqual(grant.touch, TOUCHED.touch);
  await askForTouch(app, grant, READER, 'read');
  assert.notEqual(asked[1].ticket, asked[0].ticket);
  grant.forget();
  assert.equal(grant.touch, null);
});

test('without an open answer nothing is collected, and the words of the app are shown', async () => {
  for (const [answer, words] of [
    [{ state: 'cancelled', text: '' }, /cancelled/],
    [{ state: 'failed', text: 'This agent has no running pane.' }, /^This agent has no running pane\.$/],
    [{ state: 'failed', text: '' }, /stays closed/],
    [{ state: 'setup', text: 'Set up Touch ID first.' }, /^Set up Touch ID first\.$/],
    ['open', /stays closed/], [new Error('gone'), /stays closed/],
  ]) {
    const { calls, grant, app } = touchSetting(answer);
    assert.match(await askForTouch(app, grant, READER, 'type'), words);
    assert.equal(calls.length, 0);
    assert.equal(grant.open, false);
  }
});

test('"open" is no proof: without the right of the server, or with one for something else, nothing is open', async () => {
  for (const collected of [
    Object.assign(new Error('Terminals are locked. Ask again.'), { status: 403, code: 'grant' }),
    { ...TOUCHED, secret: '' }, { ...TOUCHED, touch: undefined },
    { ...TOUCHED, touch: { agent: 'made/map/lead', access: 'read' } },
    { ...TOUCHED, touch: { agent: 'made/map/reader', access: 'type' } },
  ]) {
    const { grant, app } = touchSetting({ state: 'open', text: '' }, collected);
    assert.notEqual(await askForTouch(app, grant, READER, 'read'), '');
    assert.equal(grant.open, false);
  }
});

test('a lock while the prompt is open wins over the touch', async () => {
  const { calls, grant } = touchSetting();
  const app = { async postMessage() { grant.forget(); return { state: 'open', text: '' }; } };
  assert.notEqual(await askForTouch(app, grant, READER, 'type'), '');
  assert.equal(calls.length, 0);
  assert.equal(grant.open, false);
});

test('a terminal that opens after its right was forgotten can still be closed', async () => {
  const { calls, grant, app } = touchSetting({ state: 'open', text: '' });
  await askForTouch(app, grant, READER, 'read');
  const own = grant.bound();
  grant.forget();
  await own('/0123456789abcdef/close', { body: {} });
  assert.deepEqual(calls.at(-1), { path: '/0123456789abcdef/close', body: {}, secret: 'touch-secret' });
});
