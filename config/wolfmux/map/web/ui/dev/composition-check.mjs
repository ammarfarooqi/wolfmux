// Headless Chromium composition checks against the actual Map page and an invented feed.
// MAP_WEB_DIRECTORY can point to web assets from an earlier build.
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { extname, join, resolve } from 'node:path';
import { fileURLToPath, pathToFileURL } from 'node:url';

const web = process.env.MAP_WEB_DIRECTORY ? resolve(process.env.MAP_WEB_DIRECTORY) :
  fileURLToPath(new URL('../../', import.meta.url));
const { chromium } = await import(process.env.PLAYWRIGHT ?
  pathToFileURL(resolve(process.env.PLAYWRIGHT)).href : 'playwright');
const at = new Date().toISOString();
const team = { id: 'shoal/dock', name: 'Lantern dock', state: 'running', is_hub: true,
  counts: { open: 1, in_progress: 0, blocked: 1, review: 0, done_today: 0 }, agents: [] };
const agent = { id: team.id + '/keeper', role: 'keeper', kind: 'lead', state: 'running', tasks: [],
  doing: { kind: 'waiting', text: 'Waiting for an answer', at } };
team.agents.push(agent);
const blocked = { project: 'shoal', team: team.id, agent: agent.id, task: 't12', since: at,
  title: 'Review the chart', why: 'Waiting for the field notes.', agent_running: true };
const question = { project: 'shoal', id: 'm101', digest: '1'.repeat(64), asker: 'dock.keeper',
  at, tier: 'human', task: 't12', task_state: 'in_progress', subject: 'Which chart?',
  kind: 'question', action: 'Which chart?', reply_label: 'Your reply',
  body: 'Which chart?\nWe can use either edition.' };
const arrival = { ...question, id: 'm102', digest: '2'.repeat(64), action: 'Open the dock?',
  subject: 'Open the dock?', body: 'Open the dock?' };
const latest = { ...arrival, id: 'm103', digest: '3'.repeat(64), action: 'Call the crew?',
  subject: 'Call the crew?', body: 'Call the crew?' };
const mime = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript', '.css': 'text/css' };
const server = createServer(async (request, response) => {
  const path = new URL(request.url, 'http://127.0.0.1').pathname;
  const file = path === '/' ? 'index.html' : path.match(/^\/assets\/([\w./-]+)$/)?.[1];
  if (!file || file.split('/').includes('..')) return response.writeHead(404).end();
  try {
    const bytes = await readFile(join(web, file));
    response.writeHead(200, { 'Content-Type': mime[extname(file)] ?? 'application/octet-stream' });
    response.end(bytes);
  } catch {
    response.writeHead(404).end();
  }
});
await new Promise((ready) => server.listen(0, '127.0.0.1', ready));
const origin = 'http://127.0.0.1:' + server.address().port;
let browser;

async function fixture(page) {
  const state = { asks: [question], snapshot: {
    at, stale_seconds: 0, problems: [], recent_events: [], projects: [{ id: 'shoal', teams: [team] }],
    blocked: [blocked], trouble: [{ kind: 'blocked', agent: agent.id, team: team.id, text: blocked.title }],
  }, posted: [], waiting: null, messages: [] };
  await page.route('**/api/**', async (route) => {
    const request = route.request();
    switch (new URL(request.url()).pathname) {
      case '/api/snapshot': return route.fulfill({ json: state.snapshot });
      case '/api/asks': return route.fulfill({ json: { asks: state.asks, unread: [], more: false,
        count: state.asks.length, refused_characters: [[0, 9], [11, 31]] } });
      case '/api/events': return route.fulfill({ json: { events: [], cursor: 'composition-fixture', received_at: at } });
      case '/api/coming': return route.fulfill({ json: { items: [] } });
      case '/api/chat': return route.fulfill({ json: { messages: state.messages, more: false } });
      case '/api/commands': {
        if (request.method() === 'POST') {
          const sent = request.postDataJSON();
          state.posted.push(sent);
          state.waiting = { ...sent, state: 'waiting', check: '8250', expires: new Date(Date.now() + 60_000).toISOString(),
            items: sent.items.map((item) => ({ ...question, ...item, state: 'waiting' })) };
          return route.fulfill({ json: { list: state.waiting } });
        }
        return route.fulfill({ json: { waiting: state.waiting, recent: [] } });
      }
      default: return route.fulfill({ status: 404, json: { why: 'not_found' } });
    }
  });
  await page.goto(origin + '/?theme=archipelago#key=composition-fixture');
  return state;
}

async function startComposition(page, cdp, field, text = 'に', container = '.map-commands-workbench') {
  await field.focus();
  await field.evaluate((input, containerSelector) => {
    const probe = { input, redraws: 0, events: [] };
    const observer = new MutationObserver((records) => { probe.redraws += records.length; });
    observer.observe(input.closest(containerSelector), { childList: true });
    for (const type of ['compositionstart', 'compositionupdate', 'compositionend', 'blur']) {
      input.addEventListener(type, (event) => probe.events.push([type, event.data, event.isTrusted]));
    }
    window.compositionProbe = probe;
  }, container);
  await cdp.send('Input.imeSetComposition', { text, selectionStart: text.length, selectionEnd: text.length });
  const probe = await readProbe(page);
  assert.ok(probe.events.some(([type, , trusted]) => type === 'compositionstart' && trusted));
  assert.ok(probe.value.endsWith(text), 'the real composition populated the editor');
}

async function readProbe(page) {
  return page.evaluate(() => {
    const { input, redraws, events } = window.compositionProbe;
    return { connected: input.isConnected, focused: document.activeElement === input, value: input.value, redraws, events };
  });
}

function assertUninterrupted(probe) {
  assert.equal(probe.connected, true, 'background update detached the composing editor');
  assert.equal(probe.focused, true, 'background update moved focus from the composing editor');
  assert.equal(probe.redraws, 0, 'background update redrew the editor before composition finished');
}

async function askCount(page, count) {
  await page.locator('.map-questions-entry').getByText(String(count), { exact: true }).waitFor();
}

async function addApproval(page, state, subject) {
  state.snapshot = { ...state.snapshot, trouble: [...state.snapshot.trouble,
    { kind: 'approval', agent: agent.id, team: team.id, text: subject, since: at }] };
  const count = state.snapshot.trouble.filter(({ kind }) => kind === 'approval').length;
  await page.locator('.bay-alerts-slot').getByText('Approvals and alerts (' + count + ')', { exact: true })
    .waitFor({ state: 'attached' });
}

async function answer(page, cdp, state, scenario) {
  await askCount(page, 1);
  await page.getByRole('button', { name: 'What needs me 1', exact: true }).click();
  const dialog = page.getByRole('dialog', { name: 'What needs me', exact: true });
  const field = dialog.getByRole('textbox', { name: 'Your reply', exact: true });
  const prepare = dialog.getByRole('button', { name: 'Prepare answers', exact: true });
  if (scenario === 'cancel' || scenario === 'digest') await field.fill('Draft ');
  await startComposition(page, cdp, field, scenario === 'accent' ? '´' : 'に');
  state.asks = [arrival, question];
  await askCount(page, 2);
  if (scenario === 'answer') {
    state.asks = [latest, arrival, question];
    await askCount(page, 3);
  } else if (scenario === 'digest') {
    state.asks = [latest, arrival, { ...question, digest: '9'.repeat(64), body: 'Which chart?\nThese are different editions.' }];
    await askCount(page, 3);
  }
  const during = await readProbe(page);
  if (scenario === 'close') {
    await dialog.getByRole('button', { name: 'Close questions', exact: true }).evaluate((button) => button.click());
    await dialog.waitFor({ state: 'hidden' });
    await page.getByRole('button', { name: 'What needs me 2', exact: true }).click();
    await dialog.getByRole('region', { name: arrival.subject, exact: true }).waitFor();
    state.asks = [latest, arrival, question];
    await askCount(page, 3);
    assert.equal(await dialog.getByRole('region', { name: latest.subject, exact: true }).count(), 0);
    assertUninterrupted(during);
    return;
  }
  if (scenario === 'cancel') {
    await cdp.send('Input.imeSetComposition', { text: '', selectionStart: 0, selectionEnd: 0 });
  } else {
    await cdp.send('Input.insertText', { text: scenario === 'accent' ? 'é' : '日' });
  }
  const newCard = scenario === 'answer' || scenario === 'digest' ? latest : arrival;
  await page.waitForFunction(() => window.compositionProbe.redraws >= 1, null, { timeout: 12000 });
  assert.equal(await dialog.getByRole('region', { name: newCard.subject, exact: true }).count(), 0);
  if (scenario === 'digest') {
    await dialog.getByText(/This question changed/).waitFor();
    assert.equal(await field.inputValue(), 'Draft 日');
    assert.equal(await field.getAttribute('readonly'), '');
    assert.equal(await prepare.count(), 0, 'a draft must not acquire a newer digest through a redraw');
    assert.deepEqual(state.posted, []);
  } else {
    const expected = scenario === 'cancel' ? 'Draft ' : scenario === 'accent' ? 'é' : '日';
    assert.equal(await field.inputValue(), expected, 'the composition must leave only the committed or cancelled text');
  }
  assertUninterrupted(during);
  assert.equal((await readProbe(page)).redraws, 1, 'the pending updates should draw once');
  if (scenario === 'answer') {
    await dialog.getByRole('button', { name: 'Add reply', exact: true }).click();
    await prepare.click();
    await dialog.getByText('Check number 8250', { exact: true }).waitFor();
    assert.deepEqual(state.posted[0].items, [{ project: question.project, id: question.id, digest: question.digest, answer: '日' }]);
  }
}

async function unblock(page, cdp, state, scenario) {
  await page.getByRole('button', { name: /^What needs me \d+$/ }).click();
  const drawer = page.getByRole('dialog', { name: 'What needs me', exact: true });
  const fold = drawer.getByRole('button', { name: /^Waiting on others / });
  if (await fold.count()) await fold.click();
  await drawer.getByRole('checkbox', { name: /Review the chart/ }).check();
  let field = drawer.getByRole('textbox', { name: 'Reason for selected tasks', exact: true });
  if (scenario === 'blur') {
    await drawer.getByRole('button', { name: 'Change reason for this task', exact: true }).click();
    field = drawer.getByRole('textbox', { name: 'Reason for t12', exact: true });
  }
  await startComposition(page, cdp, field);
  await addApproval(page, state, 'Review the new permission request');
  const during = await readProbe(page);
  if (scenario === 'close-reason') {
    await drawer.getByRole('button', { name: 'Close questions', exact: true }).evaluate((button) => button.click());
    await drawer.waitFor({ state: 'hidden' });
    await page.getByRole('button', { name: /^What needs me \d+$/ }).click();
    await drawer.getByRole('button', { name: 'Approvals and alerts (1)', exact: true }).waitFor();
    await addApproval(page, state, 'Another permission request');
    await drawer.getByRole('button', { name: 'Approvals and alerts (2)', exact: true }).waitFor();
    assertUninterrupted(during);
    return;
  }
  if (scenario === 'blur') await drawer.getByRole('button', { name: 'Close questions', exact: true }).focus();
  else await cdp.send('Input.insertText', { text: '日' });
  await drawer.getByRole('button', { name: 'Approvals and alerts (1)', exact: true }).waitFor();
  if (scenario === 'unblock') assert.equal(await field.inputValue(), '日', 'the reason should contain only the commit');
  else assert.equal(await field.inputValue(), (await readProbe(page)).value, 'blur should keep the native editor value');
  assertUninterrupted(during);
  assert.equal((await readProbe(page)).redraws, 1, 'the pending update should draw once');
}

async function notes(page, cdp, state) {
  await page.getByRole('button', { name: 'Find teams and agents' }).click();
  const directory = page.getByRole('region', { name: 'Directory' });
  await directory.getByRole('searchbox').fill('keeper');
  await directory.getByRole('button', { name: /^keeper / }).click();
  const pane = page.getByRole('region', { name: 'keeper', exact: true });
  await pane.getByText('Send a note', { exact: true }).click();
  const field = pane.getByRole('textbox', { name: 'Message', exact: true });
  await field.and(page.locator(':enabled')).waitFor();
  await startComposition(page, cdp, field, 'に', '.bay-agent-notes');
  await addApproval(page, state, 'Permission request while writing a note');
  state.messages = [{ id: 'm20', text: 'The dock is ready.', direction: 'in', at }];
  await pane.getByText('The dock is ready.', { exact: true }).waitFor();
  assertUninterrupted(await readProbe(page));
  await cdp.send('Input.insertText', { text: '日' });
  assert.equal(await field.inputValue(), '日');
}

try {
  browser = await chromium.launch({ executablePath: process.env.CHROME_BINARY || undefined, headless: true,
    args: ['--use-mock-keychain', '--password-store=basic', '--enable-unsafe-swiftshader'] });
  const cases = process.argv.slice(2);
  const failures = [];
  const defaults = ['answer', 'unblock', 'digest', 'cancel', 'close', 'close-reason', 'blur', 'accent', 'notes'];
  for (const scenario of cases.length ? cases : defaults) {
    const page = await browser.newPage({ viewport: { width: 1440, height: 900 }, reducedMotion: 'reduce' });
    page.setDefaultTimeout(12_000);
    try {
      const state = await fixture(page);
      const cdp = await page.context().newCDPSession(page);
      if (['unblock', 'blur', 'close-reason'].includes(scenario)) await unblock(page, cdp, state, scenario);
      else if (scenario === 'notes') await notes(page, cdp, state);
      else await answer(page, cdp, state, scenario);
      console.log('Passed real composition: ' + scenario);
    } catch (error) {
      const probe = await page.evaluate(() => window.compositionProbe && {
        value: window.compositionProbe.input.value, redraws: window.compositionProbe.redraws, events: window.compositionProbe.events,
      });
      failures.push(new Error(scenario + ': ' + JSON.stringify(probe), { cause: error }));
    } finally {
      await page.close();
    }
  }
  if (failures.length) throw new AggregateError(failures, 'Map editor composition');
} finally {
  await browser?.close();
  await new Promise((done) => server.close(done));
}
