// Use a local, invented question feed and the same browser bundle as the Map.
import assert from 'node:assert/strict';
import { execFileSync } from 'node:child_process';
import { createServer } from 'node:http';
import { mkdir, readFile } from 'node:fs/promises';
import { extname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const web = fileURLToPath(new URL('../../', import.meta.url));
const { chromium } = await import(process.env.PLAYWRIGHT ? pathToFileURL(resolve(process.env.PLAYWRIGHT)).href : 'playwright');
const output = process.env.MAP_SCREENSHOTS;
if (output) await mkdir(output, { recursive: true });
const now = Date.now();
const at = new Date(now - 10 * 60_000).toISOString();
const confirm = 'env WOLFMUX_HOME=/example/wolfmux teamctl map confirm';
const hiddenAnswer = 'Yes\u034f';
const rulesMissing = 'The page could not load its character rules. Reload the page.';
const hiddenMessage = (name) => 'The answer has a character that cannot be shown (' + name + ').';
const refusedCharacters = [['\t', 'U+0009'], ['\uFEFF', 'U+FEFF'], ['\u034f', 'U+034F'], ['\u115f', 'U+115F'],
  ['\u180b', 'U+180B'], ['\ufe00', 'U+FE00'], ['\u{e0100}', 'U+E0100'], ['\u{1343f}', 'U+1343F']];
const refusedAnswers = refusedCharacters.flatMap(([hidden, name]) => [['Yes' + hidden, name], [hidden + 'Yes', name]]);
const { refusals: [hiddenRefusal, ...answerRefusals], ranges } = JSON.parse(execFileSync('python3', ['-B', '-c', `
import json, sys
sys.path.insert(0, sys.argv[1])
from types import SimpleNamespace
from asks import MapAsks, item_problem
answers = json.loads(sys.argv[2])
print(json.dumps(dict(
    refusals=[item_problem(dict(project='lantern-yard-123abc', id='m101', digest='2' * 64, answer=answer)) for answer in answers],
    ranges=MapAsks(SimpleNamespace(human_requests=dict)).response()['refused_characters'])))
`, join(web, '..'), JSON.stringify([hiddenAnswer, ...refusedAnswers.map(([answer]) => answer)])],
{ encoding: 'utf8' }));
const refusalOf = new Map([[hiddenAnswer, hiddenRefusal], ...refusedAnswers.map(([answer], index) => [answer, answerRefusals[index]])]);
const tableWithout = (code) => ranges.flatMap(([first, last]) => first <= code && code <= last ?
  [[first, code - 1], [code + 1, last]].filter(([from, to]) => from <= to) : [[first, last]]);
const fixture = [
  { project: 'Paper Harbor', id: 'm101', digest: '1'.repeat(64), asker: 'dock.lead', at, tier: 'human', task: 't741', task_state: 'in_progress',
    subject: 'Open the visitor lane?', body: 'Open the visitor lane?\nThe crew finished painting the signs.\nMay we open the lane before noon?' },
  { project: 'Lantern Yard', id: 'm101', digest: '2'.repeat(64), asker: 'dock.lead', at, tier: 'human', task: '', task_state: '',
    subject: 'Which lanterns should we hang?', body: 'Which lanterns should we hang?\nThe choices are blue and amber.\nThe note says <b>Try both</b>.' },
  { project: 'Paper Harbor', id: 'm103', digest: '3'.repeat(64), asker: 'dock.lead', at, tier: 'human', task: 't742', task_state: 'closed',
    subject: 'Retire the old timetable?', body: 'Retire the old timetable?\nA replacement is ready for review.' },
].map((item) => ({
  ...item, kind: 'decision', action: item.subject, why: 'Your reply is needed.',
  context: ['The team is ready.', 'The team will read your reply.'],
  options: [{ label: 'Yes', effect: 'Start the work.' }, { label: 'No', effect: 'Hold the work.' }],
}));
const projects = [fixture[0].project, fixture[1].project].map((id, index) => ({
  id, teams: [{
    id: id + '/dock', name: index ? 'Lantern Yard' : 'Paper Harbor', state: 'running', is_hub: index === 0,
    counts: { open: 0, in_progress: 0, done_today: 0 },
    agents: [{
      id: id + '/dock/lead', role: 'lead', kind: 'lead', state: 'running', tasks: [],
      doing: { kind: 'waiting', text: 'Waiting for an answer', at },
    }],
  }],
}));
let asks;
let unread;
let refusedRanges = ranges;
let waiting;
let recent;
let posted;
const types = { '.html': 'text/html', '.css': 'text/css', '.js': 'text/javascript', '.mjs': 'text/javascript' };
const server = createServer(async (request, response) => {
  function json(body, status = 200) {
    response.writeHead(status, { 'Content-Type': 'application/json' });
    response.end(JSON.stringify(body));
  }
  const path = new URL(request.url, 'http://127.0.0.1').pathname;
  if (path === '/api/asks') return json({ asks, more: false, unread, refused_characters: refusedRanges });
  if (path === '/api/snapshot') return json({ projects, at: new Date(now).toISOString(), trouble: [], problems: [], blocked: [], recent_events: [] });
  if (path === '/api/events') return json({ events: [], cursor: 'fixture' });
  if (path === '/api/commands' && request.method === 'GET') return json({ confirm_command: confirm, waiting, recent });
  if (path === '/api/commands' && request.method === 'POST') {
    let body = '';
    for await (const chunk of request) body += chunk;
    const data = JSON.parse(body);
    posted.push(data);
    if (data.kind === 'discard') {
      const list = { ...waiting, state: 'discarded', items: waiting.items.map((item) => ({ ...item, state: 'not_run' })) };
      recent = [list, ...recent];
      waiting = null;
      return json({ confirm_command: confirm, list });
    }
    const n = data.items.findIndex(({ answer }) => refusalOf.has(answer));
    if (n !== -1) {
      const [code, text] = refusalOf.get(data.items[n].answer);
      return json({ error: { code: 'bad_request', items: [{ n, code, text }] } }, 400);
    }
    waiting = {
      id: data.id, kind: 'answer', check: '4821', state: 'waiting',
      created: new Date(now).toISOString(), expires: new Date(now + 600_000).toISOString(),
      items: data.items.map((item) => ({
        ...fixture.find((row) => row.project === item.project && row.id === item.id), ...item, answer: item.answer.trim(), state: 'pending',
      })),
    };
    return json({ confirm_command: confirm, list: waiting });
  }
  if (path === '/api/coming') return json({ items: [] });
  if (path.startsWith('/api/')) return json({ why: 'not_found' }, 404);
  const local = path === '/' ? 'index.html' : path.match(/^\/assets\/([\w./-]+)$/)?.[1];
  if (!local) return response.writeHead(404).end();
  try {
    const contents = await readFile(join(web, local));
    response.writeHead(200, { 'Content-Type': types[extname(local)] ?? 'application/octet-stream' });
    response.end(contents);
  } catch {
    response.writeHead(404).end();
  }
});
await new Promise((ready) => server.listen(0, '127.0.0.1', ready));
const address = 'http://127.0.0.1:' + server.address().port;
let browser;

async function checkConfirmationCopy(browser) {
  for (const inApp of [false, true]) {
    asks = fixture.slice();
    unread = [];
    waiting = null;
    recent = [];
    posted = [];
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, reducedMotion: 'reduce' });
    try {
      if (inApp) await page.addInitScript(() => {
        const initialState = new Promise((resolve) => {
          window.setConfirmationState = (state) => {
            window.confirmationState = state;
            resolve(state);
          };
        });
        window.webkit = { messageHandlers: { confirmAnswers: { async postMessage(message) {
          if (message !== 'state') throw new Error('Unexpected app request: ' + message);
          if (window.confirmationState === 'failed') throw new Error('Could not read Touch ID state');
          return window.confirmationState ?? initialState;
        } } } };
      });
      await page.goto(address + '/?theme=archipelago#key=fixture-key');
      await page.getByRole('button', { name: 'What needs me 3', exact: true }).click();
      const dialog = page.getByRole('dialog', { name: 'What needs me' });
      const card = (index) => dialog.getByRole('region', { name: fixture[index].subject, exact: true });
      const prepare = dialog.getByRole('button', { name: 'Prepare answers', exact: true });
      const terminal = dialog.getByText('Next, confirm in Terminal.', { exact: true });
      const neutral = dialog.getByText('Next, check and confirm.', { exact: true });
      await card(0).getByRole('button', { name: /^Yes\b/ }).click();
      await prepare.waitFor();
      if (!inApp) {
        await terminal.waitFor();
        continue;
      }

      await neutral.waitFor({ timeout: 8000 });
      await page.evaluate(() => window.setConfirmationState('setup'));
      await terminal.waitFor({ timeout: 8000 });
      await prepare.waitFor();
      await page.evaluate(() => window.setConfirmationState('failed'));
      await neutral.waitFor({ timeout: 8000 });
      await prepare.waitFor();

      await card(1).getByRole('button', { name: 'Write my own reply', exact: true }).click();
      const field = card(1).getByRole('textbox', { name: 'Your reply', exact: true });
      const draft = 'Amber by the stairs';
      await field.fill(draft);
      await field.evaluate((node) => node.setSelectionRange(0, 5));
      await page.evaluate(() => window.setConfirmationState('ready'));
      const checkAndSend = dialog.getByRole('button', { name: 'Check and send…', exact: true });
      await checkAndSend.waitFor({ timeout: 8000 });
      assert.equal(await field.inputValue(), draft);
      assert.deepEqual(await field.evaluate((node) => [node === document.activeElement, node.selectionStart, node.selectionEnd]),
        [true, 0, 5]);
      assert.equal(await checkAndSend.isDisabled(), true);
      await dialog.getByText('Add your written reply before preparing answers.', { exact: true }).waitFor();
      await card(1).getByRole('button', { name: 'Add reply', exact: true }).click();
      await dialog.getByText('Next, check your answers and send them.', { exact: true }).waitFor();
      await checkAndSend.click();
      await dialog.getByRole('button', { name: 'Confirm with Touch ID', exact: true }).waitFor();
      assert.equal(posted.length, 1);
    } finally {
      await page.close();
    }
  }
  console.log('Answer confirmation copy follows browser and app states and keeps the focused draft.');
}

async function checkRefusedCharacters(browser) {
  assert.deepEqual(answerRefusals, refusedAnswers.map(([, name]) => ['bad_reason', hiddenMessage(name)]));
  asks = fixture.slice();
  unread = [];
  waiting = null;
  recent = [];
  posted = [];
  const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, reducedMotion: 'reduce' });
  try {
    await page.goto(address + '/?theme=archipelago#key=fixture-key');
    await page.getByRole('button', { name: 'What needs me 3', exact: true }).click();
    const dialog = page.getByRole('dialog', { name: 'What needs me' });
    const card = dialog.getByRole('region', { name: fixture[0].subject, exact: true });
    const write = card.getByRole('button', { name: 'Write my own reply', exact: true });
    await write.click();
    const field = card.getByRole('textbox', { name: 'Your reply', exact: true });
    const add = card.getByRole('button', { name: 'Add reply', exact: true });
    const prepare = dialog.getByRole('button', { name: 'Prepare answers', exact: true });
    const validation = card.locator('.map-questions-input-hint');
    await field.fill('Yes');
    await add.and(dialog.locator(':enabled')).waitFor();
    const results = [];
    for (const [raw, name] of refusedAnswers) {
      await field.fill(raw);
      assert.equal(await field.inputValue(), raw);
      results.push({ name, canPrepare: await add.isEnabled(), note: await validation.textContent() });
    }
    assert.deepEqual(results, refusedAnswers.map(([, name]) => ({ name, canPrepare: false, note: hiddenMessage(name) })));
    assert.deepEqual(posted, []);
    await field.fill('  Yes \n');
    await add.click();
    await prepare.click();
    await dialog.getByText('Ready to send 1 answer after you confirm:', { exact: true }).waitFor();
    assert.equal(posted[0].items[0].answer, '  Yes \n');
    assert.equal(waiting.items[0].answer, 'Yes');
    console.log('Every refused character, first or last, is named before preparing. The server drops ordinary outer spaces.');

    // A page whose table lacks a character sends the draft as written; the refusal of the server names it too.
    for (const [draft, name] of [[hiddenAnswer, 'U+034F'], ...refusedAnswers.slice(0, 4)]) {
      waiting = null;
      posted = [];
      refusedRanges = tableWithout(parseInt(name.slice(2), 16));
      await page.goto('about:blank');
      await page.goto(address + '/?theme=archipelago#key=fixture-key');
      await page.getByRole('button', { name: 'What needs me 3', exact: true }).click();
      await write.click();
      await field.fill(draft);
      await add.click();
      await prepare.click();
      await dialog.getByText(hiddenMessage(name), { exact: true }).waitFor();
      assert.equal(await field.inputValue(), draft);
      assert.equal(waiting, null);
      assert.equal(posted[0].items[0].answer, draft);
    }
    console.log('A draft is sent as written, and a refusal by the server names the character as well.');

    // Without a sound table nothing can be prepared, the page says so in one line, and it recovers by itself.
    posted = [];
    for (const table of [undefined, null, [], [null], [['0', '1114111']], [[9, 0]], [[0, 0x110000]]]) {
      refusedRanges = table;
      await page.goto('about:blank');
      await page.goto(address + '/?theme=archipelago#key=fixture-key');
      await page.getByRole('button', { name: 'What needs me 3', exact: true }).click();
      await dialog.getByText(rulesMissing, { exact: true }).waitFor();
      await write.click();
      for (const draft of ['Yes', 'Yes\uFEFF', '\tYes']) {
        await field.fill(draft);
        assert.equal(await add.isDisabled(), true);
        assert.equal(await prepare.count(), 0);
        assert.equal(await dialog.getByText(rulesMissing, { exact: true }).count(), 1);
      }
    }
    assert.deepEqual(posted, []);
    await field.fill('Yes');
    refusedRanges = ranges;
    await add.and(dialog.locator(':enabled')).waitFor();
    await add.click();
    await prepare.and(dialog.locator(':enabled')).waitFor();
    assert.equal(await dialog.getByText(rulesMissing, { exact: true }).count(), 0);
    console.log('Without a sound table no answer can be prepared, and one line says why.');
  } finally {
    waiting = null;
    refusedRanges = ranges;
    await page.close();
  }
}

async function checkSlots(width, scenario) {
  const page = await browser.newPage({ viewport: { width, height: width === 390 ? 630 : 900 }, reducedMotion: 'reduce' });
  const errors = [];
  page.on('pageerror', (error) => errors.push(error.message));
  const stalePointer = scenario === 'stale pointer';
  const changedDraft = scenario === 'digest' || stalePointer;
  const count = scenario === 'cap' ? 50 : 8;
  const rows = Array.from({ length: count }, (_, index) => {
    const subject = 'Check lantern ' + (count - index) + '?';
    const project = index === count - 2 ? 'Lantern Yard' : 'Paper Harbor';
    return { ...fixture[0], id: 'm' + (200 - index), project, subject, action: subject, body: subject + '\nThe path is ready for inspection.' };
  });
  const last = rows.at(-1);
  const above = rows.at(-2);
  const arrival = { ...last, id: 'm201', action: 'A new lantern?', subject: 'A new lantern?', body: 'A new lantern?\nThe path is ready for inspection.' };
  let feed = { asks: rows, more: scenario === 'cap' || scenario === 'clear more', unread: [] };
  let failing = false;
  try {
    await page.route('**/api/asks', (route) => route.fulfill({ status: failing ? 503 : 200,
      json: { ...feed, refused_characters: ranges } }));
    await page.goto(address + '/?theme=archipelago#key=fixture-key');
    const entry = page.locator('.map-questions-entry');
    const initialLabel = feed.asks.length + (feed.more ? '+' : '');
    await entry.getByText(initialLabel, { exact: true }).waitFor();
    await entry.click();
    const dialog = page.getByRole('dialog', { name: 'What needs me' });
    const scroll = dialog.locator('.map-questions-scroll');
    const card = (row) => dialog.getByRole('region', { name: row.subject, exact: true });
    const yes = (row) => card(row).getByRole('button', { name: /^Yes\b/ });
    await dialog.getByRole('button', { name: 'Show ' + (rows.length - 5) + ' more requests', exact: true }).click();
    if (scenario === 'draft') {
      await card(above).getByRole('button', { name: 'Write my own reply' }).click();
      const field = card(above).getByRole('textbox');
      await field.fill('Keep the spare lantern.\nTest it again after dark.');
      await field.evaluate((node) => { node.style.height = '136px'; });
    }
    if (changedDraft) await yes(above).click();
    if (scenario === 'clear unread') {
      feed = { ...feed, asks: rows.filter((row) => row !== above), unread: [above.project] };
      await dialog.getByText(/Questions may be missing/).waitFor();
    }
    if (scenario === 'clear error') {
      failing = true;
      await dialog.getByText('Could not read questions.', { exact: true }).waitFor();
    }
    const scrollTop = await scroll.evaluate((node) => (node.scrollTop = node.scrollHeight));
    assert.ok(scrollTop > 0);
    const scrollHeight = await scroll.evaluate((node) => node.scrollHeight);
    const before = await yes(last).boundingBox();
    assert.ok(before);
    const point = { x: before.x + before.width / 2, y: before.y + before.height / 2 };
    const buttonAtPoint = () => page.evaluate(({ x, y }) => {
      const button = document.elementFromPoint(x, y)?.closest('button[data-question-choice]');
      const card = button?.closest('[data-question-key]');
      return card && card.dataset.questionKey + ':' + button.dataset.questionChoice;
    }, point);
    const label = JSON.stringify([last.project, last.id]) + ':0';
    assert.equal(await buttonAtPoint(), label, 'The last Yes is visible after scrolling to the bottom');

    async function poll(update) {
      const received = page.waitForResponse((response) => new URL(response.url()).pathname === '/api/asks');
      update();
      await received;
    }
    async function holdsPosition() {
      assert.ok([label, null, undefined].includes(await buttonAtPoint()), 'A different Yes moved under the pointer');
      assert.deepEqual(await yes(last).boundingBox(), before, 'The bottom Yes moved');
    }
    if (changedDraft || ['linked task', 'clear unread', 'clear more', 'clear error'].includes(scenario)) {
      if (changedDraft) {
        if (stalePointer) {
          await page.mouse.move(point.x, point.y);
          // Model a layout change that clears hover before the boundary event reaches the scroller.
          await scroll.evaluate((node) => document.addEventListener('pointerleave', (event) => {
            if (event.target !== node) return;
            node.dataset.heldPointerLeave = 'true';
            event.stopPropagation();
          }, true));
        }
        await page.mouse.move(1, 1);
        if (stalePointer) assert.equal(await scroll.evaluate((node) =>
          node.dataset.heldPointerLeave === 'true' && !node.matches(':hover')), true);
        await yes(last).focus();
        await yes(last).and(dialog.locator(':focus')).waitFor();
      } else if (scenario === 'clear more') {
        await page.mouse.move(1, 1);
        await dialog.getByRole('button', { name: 'Close questions' }).focus();
      } else {
        await page.mouse.move(point.x, point.y);
      }
      if (scenario === 'linked task') {
        await poll(() => { feed = { ...feed, asks: rows.map((row) => row === above ? { ...row, task_state: 'closed' } : row) }; });
        await card(above).getByText('Linked task closed', { exact: true }).waitFor();
      } else if (changedDraft) {
        await poll(() => { feed = { ...feed, asks: rows.map((row) => row === above ? { ...row, digest: '9'.repeat(64) } : row) }; });
        await card(above).getByText('This question changed. Review it and choose your answer again.', { exact: true })
          .waitFor({ timeout: 5000 }).catch((error) => { throw new Error(errors.join('\n'), { cause: error }); });
      } else if (scenario === 'clear unread') {
        await dialog.getByText(/Questions may be missing/).waitFor();
        await poll(() => { feed = { asks: rows, more: false, unread: [] }; });
        await dialog.getByText(/Questions may be missing/).waitFor({ state: 'hidden' });
      } else if (scenario === 'clear more') {
        await dialog.getByText('More open questions will appear as these are answered.').waitFor();
        await poll(() => { feed = { ...feed, more: false }; });
        await dialog.getByText('More open questions will appear as these are answered.').waitFor({ state: 'hidden' });
      } else {
        await poll(() => { failing = false; });
        await dialog.getByText('Could not read questions.', { exact: true }).waitFor({ state: 'hidden' });
      }
      const after = await yes(last).boundingBox();
      assert.ok(after && Math.abs(after.y - before.y) <= 1 && Math.abs(after.x - before.x) <= 1,
        'The bottom Yes moved from ' + before.y + ' to ' + after?.y);
      assert.equal(await buttonAtPoint(), label);
      assert.ok(await scroll.evaluate((node) => node.scrollHeight) >= scrollHeight, 'The scroll area shrank');
    } else if (scenario === 'focus close' || scenario === 'focus unread' || scenario === 'focus remove') {
      if (scenario === 'focus remove') await yes(last).click();
      else await yes(last).focus();
      const unread = scenario === 'focus unread' ? [last.project] : [];
      await poll(() => { feed = { ...feed, asks: rows.slice(0, -1), unread }; });
      await card(last).getByText(scenario === 'focus close' ? 'This question closed.' :
        scenario === 'focus unread' ? 'Could not check this question.' : 'This question closed. Your draft is saved here.',
      { exact: true }).waitFor();
      const after = await yes(last).boundingBox();
      if (scenario === 'focus remove') {
        const remove = card(last).getByRole('button', { name: 'Remove reply for ' + last.subject });
        await remove.focus();
        await page.keyboard.press('Enter');
        assert.equal(await remove.count(), 0);
      }
      assert.equal(await card(last).evaluate((node) => node === document.activeElement), true, 'Focus should return to the card');
      assert.ok(after && Math.abs(after.y - before.y) <= 1, 'The disabled Yes moved');
    } else if (scenario === 'cap') {
      await poll(() => { feed = { ...feed, asks: [arrival, ...rows.slice(0, -1)] }; });
      await yes(last).and(dialog.locator(':disabled')).waitFor();
      assert.equal(await card(arrival).count(), 0);
      await holdsPosition();
      assert.equal(await yes(last).isDisabled(), true);
      await card(last).getByText('This question is outside the current list.', { exact: true }).waitFor();
      assert.equal(await dialog.getByRole('heading', { name: arrival.subject, exact: true }).count(), 0);
      await page.keyboard.press('Escape');
      await entry.click();
      assert.equal(await card(last).count(), 0);
      assert.equal(await dialog.getByRole('heading', { level: 3 }).first().textContent(), arrival.subject);
    } else if (scenario === 'error') {
      await poll(() => { failing = true; });
      await dialog.getByText('Could not read questions.', { exact: true }).waitFor();
      const whileFailing = await yes(last).boundingBox();
      const buttonWhileFailing = await buttonAtPoint();
      const disabledWhileFailing = await yes(last).isDisabled();
      await poll(() => { failing = false; });
      await dialog.getByText('Could not read questions.', { exact: true }).waitFor({ state: 'hidden' });
      await holdsPosition();
      assert.deepEqual(whileFailing, before, 'The error banner moved the bottom Yes');
      assert.ok([label, null, undefined].includes(buttonWhileFailing));
      assert.ok(disabledWhileFailing);
      assert.equal(await yes(last).isEnabled(), true);
    } else {
      await poll(() => { feed = { ...feed, asks: rows.filter((row) => row !== above),
        unread: scenario === 'unread' ? [above.project] : [] }; });
      await entry.getByText(String(count - 1), { exact: true }).waitFor();
      const after = await yes(last).boundingBox();
      const buttonAfter = await buttonAtPoint();
      const aboveDisabled = await yes(above).count() === 1 && await yes(above).isDisabled();
      const cause = scenario === 'unread' ? 'Could not check this question.' : 'This question closed.';
      const reason = cause + (scenario === 'draft' ? ' Your draft is saved here.' : '');
      const showsReason = await card(above).getByText(reason, { exact: true }).count();
      if (scenario === 'unread') {
        await poll(() => { feed = { asks: rows, more: false, unread: [] }; });
        await entry.getByText(String(count), { exact: true }).waitFor();
        await holdsPosition();
        assert.equal(await yes(above).isEnabled(), true);
        assert.deepEqual(await dialog.getByRole('heading', { level: 3 }).allTextContents(), rows.map((row) => row.subject));
      }
      assert.deepEqual(after, before, 'Losing the card above moved the bottom Yes');
      assert.ok([label, null, undefined].includes(buttonAfter));
      assert.ok(aboveDisabled, 'The unavailable card kept its disabled Yes');
      assert.equal(showsReason, 1);
      if (scenario === 'draft') {
        assert.equal(await card(above).getByRole('textbox').inputValue(), 'Keep the spare lantern.\nTest it again after dark.');
        assert.equal(await card(above).getByRole('textbox').getAttribute('readonly'), '');
        assert.equal(await dialog.getByRole('button', { name: 'Prepare answers' }).count(), 0);
      }
    }
    assert.deepEqual(errors, []);
    console.log('Stable question slots at ' + width + ': ' + scenario);
  } finally {
    await page.close();
  }
}

try {
  browser = await chromium.launch({
    executablePath: process.env.CHROME_BINARY || undefined,
    args: ['--use-mock-keychain', '--password-store=basic', '--enable-unsafe-swiftshader'],
  });
  if (!process.env.QUESTIONS_SLOTS_ONLY && !process.env.QUESTIONS_POSITION_ONLY) await checkConfirmationCopy(browser);
  if (!process.env.QUESTIONS_POSITION_ONLY && (!process.env.QUESTIONS_SLOTS_ONLY ||
      process.env.QUESTIONS_SLOTS_ONLY === 'trailing')) await checkRefusedCharacters(browser);
  const slotFailures = [];
  const retainedCases = ['cap', 'closed', 'unread', 'draft', 'error'];
  const positionCases = ['linked task', 'clear unread', 'clear more', 'clear error', 'focus close', 'focus unread', 'focus remove', 'digest', 'stale pointer'];
  const scopes = { stale: ['stale pointer'], trailing: [], position: positionCases };
  const scope = process.env.QUESTIONS_SLOTS_ONLY || (process.env.QUESTIONS_POSITION_ONLY ? 'position' : '');
  const scenarios = scopes[scope] ?? [...retainedCases, ...positionCases];
  await Promise.all([390, 1440].map(async (width) => {
    for (const scenario of scenarios) {
      try {
        await checkSlots(width, scenario);
        console.log('Question slots at ' + width + ' px: ' + scenario + ' passed');
      } catch (error) {
        slotFailures.push(new Error(width + ' px, ' + scenario, { cause: error }));
      }
    }
  }));
  if (slotFailures.length) throw new AggregateError(slotFailures, 'Question slot regressions');
  const views = [['archipelago', 1440], ['archipelago', 390], ['archipelago', 320],
    ['islands', 1440], ['islands', 390], ['islands', 320]];
  for (const [theme, width] of process.env.QUESTIONS_SLOTS_ONLY || process.env.QUESTIONS_POSITION_ONLY ? [] : views) {
    asks = fixture.slice();
    unread = [];
    waiting = null;
    recent = [];
    posted = [];
    const page = await browser.newPage({ viewport: { width, height: width === 1440 ? 900 : 844 }, reducedMotion: 'reduce' });
    const errors = [];
    const sends = [];
    page.on('pageerror', (error) => errors.push(error.message));
    page.on('request', (request) => {
      if (new URL(request.url()).pathname === '/api/send') sends.push(request.url());
    });
    await page.addInitScript(() => Object.defineProperty(navigator, 'clipboard', {
      value: { async writeText(text) { window.fixtureClipboard = text; } },
    }));
    await page.goto(address + '/?theme=' + theme + '#key=fixture-key');
    const entry = page.getByRole('button', { name: 'What needs me 3', exact: true });
    await entry.waitFor();
    if (width === 320) {
      await page.getByRole('button', { name: theme === 'archipelago' ? 'Find teams and agents' : 'Directory', exact: true }).click();
      await page.getByRole('region', { name: 'Directory', exact: true }).waitFor();
    }
    const box = await entry.boundingBox();
    assert.ok(box.x >= 0 && box.x + box.width <= width, theme + ' question entry fits at ' + width);
    if (theme === 'archipelago' && width <= 390) {
      assert.ok(await entry.evaluate((button) => {
        const { left, right } = button.getBoundingClientRect();
        return [...button.parentElement.children].filter((item) => item !== button).every((item) => {
          const sibling = item.getBoundingClientRect();
          return sibling.right <= left || sibling.left >= right;
        });
      }), 'the primary request control fits beside the other map controls');
    }
    if (output && width !== 320) await page.screenshot({ path: join(output, theme + '-entry-' + width + '.png') });
    const dialog = page.getByRole('dialog', { name: 'What needs me' });
    if (width === 1440) {
      await page.getByRole('button', {
        name: theme === 'archipelago' ? 'Find teams and agents' : 'Directory', exact: true,
      }).click();
      const directory = page.getByRole('region', { name: 'Directory', exact: true });
      await directory.getByRole('searchbox').fill('Paper Harbor');
      await directory.getByRole('button', { name: /^lead\b/i }).first().click();
      const link = page.getByRole('link', { name: 'Waiting for an answer', exact: true })
        .and(page.locator('.map-questions-waiting'));
      await link.waitFor();
      assert.equal(await page.getByText('Waiting for an answer', { exact: true }).filter({ visible: true }).count(), 1);
      await link.click();
      const target = dialog.getByRole('region', { name: fixture[0].subject });
      await target.and(dialog.locator(':focus')).waitFor({ timeout: 3000 });
      await page.keyboard.press('Escape');
      await dialog.waitFor({ state: 'hidden' });
      await link.and(page.locator(':focus')).waitFor({ timeout: 3000 });
      asks = asks.map((row) => row.project === fixture[0].project && row.id === fixture[0].id ?
        { ...row, task_state: 'closed' } : row);
      await link.waitFor({ state: 'hidden' });
      assert.equal(await link.count(), 0);
    }
    await entry.focus();
    await page.keyboard.press('Enter');
    await dialog.waitFor();
    const question = (index) => dialog.getByRole('region', { name: fixture[index].subject });
    const choose = (index, label) => question(index).getByRole('button', { name: new RegExp('^' + label + '\\b') });
    await question(0).getByText(/since \d\d:\d\d/).waitFor();
    await question(1).getByText('Details', { exact: true }).click();
    await question(1).getByText('The note says <b>Try both</b>.', { exact: false }).waitFor();
    assert.equal(await question(1).locator('b').count(), 0);
    await question(1).getByText('Details', { exact: true }).click();
    await question(2).getByText('Linked task closed').waitFor();
    if (theme === 'archipelago' && width === 1440) {
      const arrival = { ...fixture[0], id: 'm104', digest: '4'.repeat(64), at: new Date(now).toISOString(),
        action: 'Close the south gate?', subject: 'Close the south gate?', body: 'Close the south gate?' };
      const headings = dialog.getByRole('heading', { level: 3 });
      const subjects = asks.map(({ subject }) => subject);
      const before = await choose(0, 'Yes').boundingBox();
      assert.ok(before);
      asks = [arrival, ...asks];
      await page.locator('.map-questions-entry').getByText('4', { exact: true }).waitFor();
      assert.deepEqual(await headings.allTextContents(), subjects);
      assert.deepEqual(await choose(0, 'Yes').boundingBox(), before);
      await page.keyboard.press('Escape');
      await page.getByRole('button', { name: 'What needs me 4', exact: true }).click();
      assert.deepEqual(await headings.allTextContents(), [arrival.subject, ...subjects]);
      asks = asks.slice(1);
      await dialog.getByRole('region', { name: arrival.subject }).getByText('This question closed.').waitFor();
      assert.equal(await dialog.getByRole('region', { name: arrival.subject }).getByRole('button', { name: /^Yes\b/ }).isDisabled(), true);
      await page.keyboard.press('Escape');
      await entry.click();
      await dialog.getByRole('heading', { name: arrival.subject, exact: true }).waitFor({ state: 'detached' });
    }
    assert.equal(await page.evaluate(() => document.querySelector('.map-questions-scroll').scrollWidth >
      document.querySelector('.map-questions-scroll').clientWidth), false);
    if (output && width !== 320) await page.screenshot({ path: join(output, theme + '-questions-' + width + '.png') });
    if (width === 320) {
      await page.keyboard.press('Escape');
      await dialog.waitFor({ state: 'hidden' });
      assert.equal(await page.getByRole('region', { name: 'Directory', exact: true }).isVisible(), true);
      assert.equal(await entry.evaluate((node) => node === document.activeElement), true);
      await page.close();
      console.log(theme + ' at 320: dialog fits and Escape returns keyboard focus');
      continue;
    }
    await choose(0, 'No').click();
    await choose(0, 'Yes').click();
    await choose(1, 'Write my own reply').click();
    const field = question(1).getByRole('textbox', { name: 'Your reply' });
    const add = question(1).getByRole('button', { name: 'Add reply' });
    if (theme === 'archipelago' && width === 1440) {
      await field.fill('🪵'.repeat(2001));
      assert.equal(await add.isEnabled(), false);
      await field.fill('🪵'.repeat(2000));
      assert.equal(await add.isEnabled(), true);
      await field.fill(hiddenAnswer);
      assert.equal(await add.isEnabled(), false);
      await dialog.getByText(hiddenMessage('U+034F'), { exact: true }).waitFor();
      assert.equal(await field.inputValue(), hiddenAnswer);
    }
    await field.fill('Hang amber by the stairs.\nKeep blue for later.');
    await add.click();
    await choose(2, 'No').click();
    await question(2).getByRole('button', { name: 'Remove reply for ' + fixture[2].subject }).click();
    await choose(2, 'No').click();

    if (theme === 'archipelago' && width === 1440) {
      unread = [fixture[2].project];
      asks = [fixture[1]];
      await dialog.getByText('Questions may be missing. Could not read Paper Harbor.').waitFor();
      await question(2).getByText('Could not check this question. Your draft is saved here.').waitFor();
      assert.equal(await question(2).getByText('Draft: No', { exact: true }).count(), 1);
      unread = [];
    }
    asks = fixture.slice(0, 2);
    await dialog.getByText('This question closed. Your draft is saved here.').waitFor();
    assert.equal(await field.inputValue(), 'Hang amber by the stairs.\nKeep blue for later.');
    assert.equal(posted.length, 0);
    await dialog.getByRole('button', { name: 'Prepare answers' }).click();
    const ready = dialog.getByRole('heading', { name: 'Ready to send 2 answers after you confirm:' });
    await ready.waitFor();
    assert.equal(await ready.evaluate((node) => node === document.activeElement), true);
    assert.deepEqual(posted[0].items, fixture.slice(0, 2).map(({ project, id, digest }, index) => ({
      project, id, digest, answer: index ? 'Hang amber by the stairs.\nKeep blue for later.' : 'Yes',
    })));
    assert.equal(posted[0].kind, 'answer');
    assert.match(posted[0].id, /^[a-f0-9]{32}$/);
    await dialog.getByText('Nothing is sent until you confirm in your own Terminal.').waitFor();
    await dialog.getByRole('button', { name: 'Copy command' }).click();
    assert.equal(await page.evaluate(() => window.fixtureClipboard), confirm);
    if (output) await page.screenshot({ path: join(output, theme + '-prepared-' + width + '.png') });

    const stillOpen = width === 1440;
    const rejected = stillOpen ? 'The reply could not be delivered.' : 'Another answer already closed this question.';
    recent = [{ ...waiting, state: 'finished', items: waiting.items.map((item, index) => ({
      ...item, state: index ? (stillOpen ? 'failed' : 'skipped') : 'done', text: index ? rejected : '',
    })) }];
    waiting = null;
    asks = stillOpen ? [fixture[1]] : [];
    await dialog.getByText('Sent.', { exact: true }).waitFor();
    await dialog.getByText((stillOpen ? 'Failed. ' : 'Skipped. ') + rejected, { exact: true }).waitFor();
    assert.equal(await dialog.getByRole('heading', { name: 'Results', exact: true })
      .evaluate((node) => node === document.activeElement), true);
    if (output) await page.screenshot({ path: join(output, theme + '-results-' + width + '.png') });
    await dialog.getByRole('button', { name: 'Back to questions' }).click();
    await dialog.locator('header').getByText(stillOpen ? '1' : '0', { exact: true }).waitFor();
    assert.equal(await field.inputValue(), 'Hang amber by the stairs.\nKeep blue for later.');
    if (stillOpen) {
      await add.click();
      await dialog.getByText('1 answer ready, not sent yet', { exact: true }).waitFor();
      await question(1).getByRole('button', { name: 'Remove reply for ' + fixture[1].subject }).click();
    }
    await dialog.getByText('Draft: No', { exact: true }).waitFor();
    await dialog.getByRole('button', { name: 'Remove reply for ' + fixture[2].subject }).click();

    await page.keyboard.press('Escape');
    await dialog.waitFor({ state: 'hidden' });
    // The failed reply and the next fixture can both produce a count of one.
    asks = [];
    await page.getByRole('button', { name: 'What needs me 0', exact: true }).waitFor();
    asks = [{ ...fixture[0], id: 'm105', digest: '5'.repeat(64) }];
    await page.getByRole('button', { name: 'What needs me 1', exact: true }).click();
    await choose(0, 'No').click();
    await dialog.getByRole('button', { name: 'Prepare answers' }).click();
    await dialog.getByRole('button', { name: 'Discard list' }).waitFor();
    recent = [{ ...waiting, state: 'expired', items: waiting.items.map((item) => ({ ...item, state: 'not_run' })) }, ...recent];
    waiting = null;
    await dialog.getByText('Expired before confirmation.', { exact: true }).waitFor();
    await dialog.getByRole('button', { name: 'Back to questions' }).click();
    await choose(0, 'Yes').click();
    await dialog.getByRole('button', { name: 'Prepare answers' }).click();
    await dialog.getByRole('button', { name: 'Discard list' }).click();
    await dialog.getByText('Results · Discarded', { exact: true }).waitFor();
    assert.equal(posted.at(-1).kind, 'discard');
    assert.deepEqual(sends, []);
    assert.deepEqual(errors, []);
    await page.close();
    console.log(theme + ' at ' + width + ': questions, drafts, confirm command, results, expiry and discard passed');
  }
} finally {
  await browser?.close();
  await new Promise((done) => server.close(done));
}
