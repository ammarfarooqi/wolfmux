import assert from 'node:assert/strict';
import { once } from 'node:events';
import { mkdir, readFile, writeFile } from 'node:fs/promises';
import { createServer } from 'node:http';
import { extname, resolve, sep } from 'node:path';
import { setTimeout as delay } from 'node:timers/promises';
import { openFixtureBrowser } from './chromium-fixture.mjs';

const web = resolve('config/wolfmux/map/web');
const output = resolve(process.env.MAP_BAR_OUTPUT ?? 'config/wolfmux/map/app/build/map-bar-check');
await mkdir(output, { recursive: true });
const at = new Date().toISOString();
const project = 'harbor';
const teams = ['map', 'core', 'support'].map((name) => ({
  id: project + '/' + name, name, state: 'running',
  agents: ['lead', 'builder', 'review'].map((role) => ({
    id: project + '/' + name + '/' + role, role,
    state: role === 'review' ? 'stopped' : 'running',
    kind: role === 'lead' ? 'lead' : 'worker', model: 'sol', tasks: [], wrote_at: at,
    ...(role === 'builder' ? { doing: { kind: 'testing', at, text: 'Checking the release view' } } : {}),
  })),
  counts: {},
}));
const snapshot = { at, served_at: at, projects: [{ id: project, name: 'Harbor', teams }],
  problems: [], trouble: [{ kind: 'human_mail', count: 4 }], recent_events: [], activity_events: [], prs: [],
  unread: 0, machine_status: {}, stale_seconds: 0 };
const data = new Map([
  ['/api/snapshot', snapshot], ['/api/events', { cursor: '0', events: [] }],
  ['/api/commands', {}], ['/api/coming', {}], ['/api/asks', { asks: [], count: 2, summary: [], receipts: [] }],
  ['/api/hire', { templates: [], models: [], routes: [], roles: [], permission: 'skip', lead_running: false }],
  ['/api/threads', { threads: [] }], ['/api/schedules', { schedules: [] }],
  ['/api/board', { at, tasks: [], unavailable: [], counts: { open: 0, in_progress: 0, review: 0, blocked: 0, closed: 0 }, total: 0, page: 1 }],
]);
const mime = { '.html': 'text/html', '.js': 'text/javascript', '.mjs': 'text/javascript',
  '.css': 'text/css', '.png': 'image/png', '.svg': 'image/svg+xml', '.webp': 'image/webp' };
let missingBoardRequests = 0;
let failCast = false;
let missingCastRequests = 0;
const server = createServer(async (req, res) => {
  const { pathname: path, searchParams } = new URL(req.url, 'http://localhost');
  if (req.method !== 'GET') return res.writeHead(405).end();
  if (path === '/api/board' && searchParams.get('team') === 'harbor/ended') {
    missingBoardRequests++;
    return res.writeHead(404, { 'content-type': 'application/json' }).end('{"error":"Team unavailable."}');
  }
  if (failCast && path === '/assets/scene/parcel-line/cast.webp') {
    missingCastRequests++;
    return res.writeHead(404).end();
  }
  if (path.startsWith('/api/')) {
    return res.writeHead(200, { 'content-type': 'application/json' }).end(JSON.stringify(data.get(path) ?? {}));
  }
  const file = resolve(web, path === '/' ? 'index.html' : path.replace(/^\/assets\//, ''));
  if (!file.startsWith(web + sep)) return res.writeHead(404).end();
  try {
    const bytes = await readFile(file);
    res.writeHead(200, { 'content-type': mime[extname(file)] ?? 'application/octet-stream' }).end(bytes);
  } catch {
    res.writeHead(404).end();
  }
}).listen(0, '127.0.0.1');
await once(server, 'listening');
const base = 'http://127.0.0.1:' + server.address().port;
const browser = await openFixtureBrowser(base, output);
const { send, evaluate, waitFor } = browser;
const selector = (name) => `[data-map-view="${name}"]`;
const menuToggle = '.map-bar-more > button';
const click = (target) => evaluate(`document.querySelector(${JSON.stringify(target)}).click()`);
const visible = (target) => evaluate(`Boolean(document.querySelector(${JSON.stringify(target)})?.getClientRects().length)`);
const key = async (name, code) => {
  await send('Input.dispatchKeyEvent', { type: 'rawKeyDown', key: name, code: name, windowsVirtualKeyCode: code });
  await send('Input.dispatchKeyEvent', { type: 'keyUp', key: name, code: name, windowsVirtualKeyCode: code });
};

async function openDestination(name) {
  const target = selector(name);
  if (!await visible(target)) await click(menuToggle);
  await click(target);
}

async function checkDestinations(theme, width) {
  const expected = {
    board: 'dialog.parcel-line', messages: 'dialog.wm-threads', agents: 'dialog.mon', search: 'dialog.map-search',
    schedules: 'dialog.wm-schedules', warnings: 'dialog.wm-breaker-dialog',
    rules: 'dialog.bay-rules', theme: 'dialog.theme-dialog',
  };
  for (const [name, dialog] of Object.entries(expected)) {
    await openDestination(name);
    assert.equal(await visible(dialog + '[open]'), true, `${theme} ${width}: ${name} did not open`);
    assert.equal(await visible('#map-more-menu'), false, 'More closes when launching a view');
    await evaluate(`document.querySelector(${JSON.stringify(dialog)}).close()`);
  }
  await openDestination('detail');
  assert.equal(await evaluate('document.querySelector(".map-bar-detail").closest("details").open'), true);
  await click(selector('detail'));
  await key('Escape', 27);
  await click('.map-bar-attention');
  assert.equal(await visible('dialog.map-questions-dialog[open]'), true);
  await evaluate('document.querySelector("dialog.map-questions-dialog").close()');
}

async function checkSearch(theme) {
  const searchInput = 'dialog.map-search .map-search-input';
  await openDestination('search');
  await evaluate(`(() => {
    const input = document.querySelector(${JSON.stringify(searchInput)});
    input.value = 'map builder';
    input.dispatchEvent(new Event('input', { bubbles: true }));
  })()`);
  const agents = await evaluate(`[...document.querySelectorAll('.map-search-jump')].map(el => el.textContent)`);
  assert.equal(agents.length, 2, 'The search contains a team and a matching agent');
  assert.match(agents[1], /builder.*map/);
  await evaluate('document.querySelectorAll(".map-search-jump")[1].click()');
  assert.equal(await visible('dialog.map-search[open]'), false);
  assert.equal(await visible('.wm-focus-entry'), true, theme + ': Search jumped to the agent');
  await click('.wm-focus-entry');
  assert.equal(await visible('dialog.wm-focus-view[open]'), true, theme + ': Focus opens');
  await evaluate('document.querySelector("dialog.wm-focus-view header button").click()');
  await openDestination('search');
  await click('.map-search-jump');
  const teamCard = theme === 'archipelago' ? '.bay-drawer' : '.wm-detail';
  assert.equal(await evaluate(`[...document.querySelector(${JSON.stringify(teamCard)}).querySelectorAll('button')].some(el => {
    if (!el.textContent.includes('Add agent')) return false;
    el.click();
    return true;
  })`), true, theme + ': Search jumped to the team');
  assert.equal(await visible('dialog.wm-sheet[open]'), true, theme + ': Add agent opens');
  await evaluate('document.querySelector("dialog.wm-sheet[open]").close()');
}

async function checkKeyboard(width) {
  await evaluate('document.querySelector(".map-bar-brand button").focus()');
  await key('Tab', 9);
  assert.equal(await evaluate('document.activeElement.innerText'), width <= 1100 ? 'More' : 'Board');
  await evaluate(`document.querySelector(${JSON.stringify(menuToggle)}).focus()`);
  await key('Enter', 13);
  assert.equal(await evaluate('document.activeElement.dataset.mapView'), width <= 1100 ? 'board' : 'schedules');
  await key('ArrowDown', 40);
  assert.equal(await evaluate('document.activeElement.dataset.mapView'), width <= 1100 ? 'messages' : 'warnings');
  await key('Escape', 27);
  assert.equal(await evaluate('document.activeElement.textContent'), 'More');
  assert.equal(await visible('#map-more-menu'), false);
  await key('ArrowUp', 38);
  assert.equal(await evaluate('document.activeElement.dataset.mapView'), 'detail');
  await key('Escape', 27);
}
try {
  await send('Page.enable');
  await send('Runtime.enable');
  await send('Network.enable');
  for (const theme of ['archipelago', 'islands', 'minimal', 'placeholder']) {
    const pictures = theme === 'archipelago' || theme === 'islands';
    const sizes = pictures ? [[1440, 900], [1101, 820], [768, 820], [320, 740]] : [[320, 740]];
    for (const [width, height] of sizes) {
      await send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false });
      await send('Page.navigate', { url: base + '/?theme=' + theme + '&w=' + width + '#key=local-fixture' });
      await waitFor('document.querySelector(".map-bar-theme") && document.querySelector(".map-questions-count")?.textContent === "2"');
      await evaluate('document.fonts.ready.then(() => new Promise(requestAnimationFrame))');
      const checks = await evaluate(`(() => {
        const bar = document.querySelector('.map-bar');
        const rect = (el) => {
          const {left, right, top, bottom, width, height} = el.getBoundingClientRect();
          return [left, right, top, bottom, width, height].map(Math.round);
        };
        const children = [...bar.children].map((el) => [el.className, rect(el)]);
        return { children, viewport: document.documentElement.scrollWidth,
          unread: bar.querySelector('.map-bar-count').textContent,
          attention: bar.querySelector('.map-questions-count').textContent };
      })()`);
      console.log(theme, width, JSON.stringify(checks));
      assert.equal(checks.viewport, width);
      for (const [name, [left, right, , , , height]] of checks.children) {
        assert.ok(left >= 0 && right <= width && height === 44, `${theme} ${width} ${name} ${left} ${right} ${height}`);
      }
      await checkKeyboard(width);
      for (const state of ['closed', 'open']) {
        if (state === 'open') {
          await evaluate('document.querySelector(".map-bar-more > button").click()');
          await waitFor('!document.querySelector(".map-bar-menu").hidden');
          const bounds = await evaluate('(() => { const r = document.querySelector(".map-bar-menu").getBoundingClientRect(); return [r.left, r.right, r.bottom]; })()');
          assert.ok(bounds[0] >= 0 && bounds[1] <= width && bounds[2] <= height, JSON.stringify(bounds));
        }
        if (pictures && width !== 1101) {
          const { data: encoded } = await send('Page.captureScreenshot', { format: 'png', captureBeyondViewport: false });
          await writeFile(resolve(output, theme + '-' + width + '-' + state + '.png'), Buffer.from(encoded, 'base64'));
        }
      }
      await key('Escape', 27);
      await checkDestinations(theme, width);
      if (width === 1440) await checkSearch(theme);
    }
  }
  data.set('/api/asks', { asks: [], count: 0, summary: [], receipts: [] });
  await send('Page.navigate', { url: base + '/?quiet#key=local-fixture' });
  await waitFor('document.querySelector(".map-questions-count")?.textContent === "0"');
  assert.equal(await evaluate('document.querySelector(".map-bar-attention").hasAttribute("data-has-requests")'), false);
  data.set('/api/asks', {});
  await send('Page.navigate', { url: base + '/?unknown#key=local-fixture' });
  await waitFor('document.querySelector(".map-bar-theme") && document.querySelector(".map-questions-count")?.textContent === "—"');
  assert.equal(await evaluate('document.querySelector(".map-bar-attention").hasAttribute("data-has-requests")'), false);

  await send('Page.navigate', { url: base + '/?theme=placeholder&board=harbor%2Fended%2Fbuilder#key=local-fixture' });
  await waitFor('document.querySelector(".parcel-line[open] .parcel-connection")?.textContent === "This team is not on the Map any more"');
  await delay(4300);
  assert.equal(missingBoardRequests, 1, 'a missing board scope is read once');
  await evaluate(`[...document.querySelectorAll('.parcel-line[open] button')]
    .find((button) => !button.hidden && button.textContent === 'All teams').click()`);
  await waitFor('document.querySelector(".parcel-line[open] .parcel-connection")?.textContent.startsWith("Read ")');
  assert.equal(await evaluate('new URLSearchParams(location.search).get("board")'), 'all');
  console.log('A missing board scope stops polling and can open All teams.');

  failCast = true;
  await send('Network.setCacheDisabled', { cacheDisabled: true });
  await send('Emulation.setEmulatedMedia', { features: [{ name: 'prefers-reduced-motion', value: 'no-preference' }] });
  await send('Page.navigate', { url: base + '/?theme=placeholder&board=all&missing-cast=1#key=local-fixture' });
  await waitFor(`new URLSearchParams(location.search).has('missing-cast') &&
    document.querySelector('.parcel-line[open] .parcel-caption') &&
    document.querySelector('.parcel-connection')?.textContent.startsWith('Read ')`);
  await waitFor('performance.getEntriesByType("resource").some(({ name }) => name.endsWith("/parcel-line/cast.webp"))');
  assert.equal(missingCastRequests, 1);
  const current = data.get('/api/board');
  data.set('/api/board', { ...current, counts: { ...current.counts, open: 1 },
    tasks: [{ key: 'harbor/t1', id: 't1', project, status: 'open', title: 'New parcel', role: 'builder' }] });
  await waitFor('document.querySelector(".parcel-line[open] .parcel-change:not([hidden])")?.textContent === "New parcel · arrived"');
  console.log('A live board change shows a plain caption when the cast artwork fails to load.');
  assert.deepEqual(browser.errors, []);
  assert.deepEqual([...browser.external], []);
} finally {
  await browser.close();
  server.close();
}
