// "New team" and "End team" in the real panel, with made-up data and a made-up app. Pictures go to $MAP_SCREENSHOTS.
//   WOLFMUX_PREVIEW_CHROMIUM=<Chromium> MAP_SCREENSHOTS=<folder> node --experimental-websocket team-act-check.mjs
import assert from 'node:assert/strict';
import { createServer } from 'node:http';
import { mkdir, mkdtemp, readFile, rm, writeFile } from 'node:fs/promises';
import { tmpdir } from 'node:os';
import { extname, join, normalize } from 'node:path';
import { fileURLToPath } from 'node:url';
import { openFixtureBrowser } from './chromium-fixture.mjs';

const web = fileURLToPath(new URL('../../', import.meta.url));
const pictures = process.env.MAP_SCREENSHOTS;
if (pictures) await mkdir(pictures, { recursive: true });
const types = { '.css': 'text/css', '.js': 'text/javascript', '.mjs': 'text/javascript' };
const agents = ['lead', 'writer', 'checker'].map((role) => ({
  id: `shop-1/web/${role}`, role, kind: role === 'lead' ? 'lead' : 'worker', state: 'running', tasks: [] }));
const snapshot = { at: new Date().toISOString(), trouble: [], problems: [], recent_events: [], projects: [{
  id: 'shop-1', name: 'shop', teams: [{ id: 'shop-1/web', name: 'web', state: 'running', agents, counts: { open: 2, in_progress: 1, done_today: 3 } }] }] };
const page = `<!doctype html><html lang="en"><meta charset="utf-8"><meta name="viewport" content="width=device-width">
<link rel="stylesheet" href="/ui/panel.css"><link rel="stylesheet" href="/themes/coast/interface.css"><style>body{margin:0;height:100vh;background:#1d5a76}#panel{position:fixed;inset:0}</style>
<body><script>onerror = (text) => { window.broken = String(text); }</script><div id="panel"></div><script type="module">
import { createPanel } from '/themes/coast/panel.js';
window.asked = []; window.word = 'done';
const may = new URLSearchParams(location.search).get('may') !== 'no';
window.panel = createPanel(document.querySelector('#panel'), {
  requestTeamOptions: async () => ({ default: 'opus', projects: [{ id: 'shop-1', name: 'shop' }, { id: 'site-2', name: 'site' }],
    models: [{ key: 'opus', name: 'Opus 5.6' }, { key: 'haiku', name: 'Haiku 5.5' }] }),
  mapActs: may ? { canAct: () => true, act: async (wish) => { asked.push(wish); return word; } } : undefined,
});
panel.setSnapshot(${JSON.stringify(snapshot)});
window.ready = true;
</script>`;
const server = createServer(async (request, response) => {
  const path = new URL(request.url, 'http://x').pathname;
  try {
    const body = path === '/' ? page : await readFile(join(web, normalize(path)));
    response.writeHead(200, { 'Content-Type': types[extname(path)] ?? 'text/html' }).end(body);
  } catch { response.writeHead(404).end(); }
});
await new Promise((done) => { server.listen(0, '127.0.0.1', done); });
const base = `http://127.0.0.1:${server.address().port}`;
const scratch = await mkdtemp(join(tmpdir(), 'team-act-'));
const { send, evaluate, waitFor, errors, external, close } = await openFixtureBrowser(base, scratch);
const click = (label) => evaluate(`(() => { const b = [...document.querySelectorAll('button')].find((b) => b.getClientRects().length &&
  (b.textContent.trim() === ${JSON.stringify(label)} || b.getAttribute('aria-label') === ${JSON.stringify(label)})); b.focus(); b.click(); })()`);
const go = async (query = '') => { await send('Page.navigate', { url: base + '/' + query }); await waitFor('window.ready === true || window.broken'); assert.equal(await evaluate('window.broken'), undefined); };
const size = (width, height) => send('Emulation.setDeviceMetricsOverride', { width, height, deviceScaleFactor: 1, mobile: false });
const fits = (selector) => evaluate(`(() => { const e = document.querySelector('${selector}'); const r = e.getBoundingClientRect();
  return r.left >= 0 && r.right <= innerWidth && r.bottom <= innerHeight && e.scrollWidth <= e.clientWidth; })()`);
async function picture(name) {
  if (!pictures) return;
  const { data } = await send('Page.captureScreenshot', { format: 'png' });
  await writeFile(join(pictures, name + '.png'), Buffer.from(data, 'base64'));
}
try {
  await send('Runtime.enable');
  await send('Page.enable');
  await send('Emulation.setFocusEmulationEnabled', { enabled: true });
  await size(1440, 900);
  await go('?may=no');
  const seen = `[...document.querySelectorAll('button')].filter((b) => b.getClientRects().length).map((b) => b.textContent).join('|')`;
  assert.doesNotMatch(await evaluate(seen), /New team/);
  await go();
  assert.match(await evaluate(seen), /New team/);
  await picture('map');
  await click('New team');
  await waitFor(`document.querySelector('#wm-team-name')`);
  await click('Start team');
  assert.equal(await evaluate(`document.activeElement.getAttribute('aria-invalid')`), 'true');
  await picture('new-team-wrong');
  await evaluate(`document.querySelector('#wm-team-project').value = 'shop-1';
    document.querySelector('#wm-team-name').value = 'garden'; document.querySelector('#wm-team-purpose').value = 'Check every link in the field guide.';
    for (const e of document.querySelectorAll('.wm-sheet :is(input,select,textarea)')) e.dispatchEvent(new Event('input'));`);
  for (const [width, height] of [[1440, 900], [768, 900], [320, 640]]) {
    await size(width, height);
    assert.ok(await fits('.wm-sheet'), 'New team fits ' + width);
    await picture('new-team-' + width);
  }
  await size(1440, 900);
  await click('Start team');
  await waitFor(`document.body.innerText.includes('garden has started')`);
  assert.equal(await evaluate('asked.length'), 1);
  await send('Input.dispatchKeyEvent', { type: 'keyDown', key: 'Escape', code: 'Escape', windowsVirtualKeyCode: 27 });
  await waitFor(`!document.querySelector('.wm-sheet')`);
  assert.equal(await evaluate(`document.activeElement.textContent`), 'New team');
  await evaluate(`panel.selectTeam('shop-1/web')`);
  await picture('team');
  await click('End team…');
  assert.match(await evaluate(`document.querySelector('.wm-sheet').innerText`), /stops 3 agents/);
  for (const [width, height] of [[1440, 900], [320, 640]]) {
    await size(width, height);
    assert.ok(await fits('.wm-sheet'), 'End team fits ' + width);
    await picture('end-team-' + width);
  }
  await evaluate(`window.word = 'partly'`);
  await click('End team');
  await waitFor(`document.body.innerText.includes('may still run')`);
  assert.deepEqual(errors, []);
  assert.deepEqual([...external], []);
  console.log('team-act-check: ok');
} finally {
  await close();
  server.close();
  await rm(scratch, { recursive: true, force: true, maxRetries: 5, retryDelay: 200 });
}
